import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// One existing-hardware video found during a YouTube migration fetch.
class ImportedVideo {
  final String title;
  final String watchUrl;
  final String thumbnailUrl;
  final String? publishedAt;
  final String? authorName;

  const ImportedVideo({
    required this.title,
    required this.watchUrl,
    required this.thumbnailUrl,
    this.publishedAt,
    this.authorName,
  });
}

/// One product draft found on an online shop (Shopify / WooCommerce / OG).
class ImportedProductDraft {
  final String name;
  final String description;
  final String imageUrl;
  final double price;
  final String platform;

  const ImportedProductDraft({
    required this.name,
    required this.description,
    required this.imageUrl,
    required this.price,
    required this.platform,
  });
}

String _stripTags(String html) => html
    .replaceAll(RegExp(r'<[^>]*>'), ' ')
    .replaceAll('&amp;', '&')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

String? _youtubeIdFromUrl(String url) {
  final m = RegExp(
    r'(?:v=|youtu\.be/|shorts/|embed/|live/)([\w-]{11})',
  ).firstMatch(url);
  return m?.group(1);
}

/// Migration fetches for churches/bookshops that already have content
/// elsewhere (2026-12-09): sermons living on a YouTube channel/playlist and
/// products living on Shopify/WooCommerce storefronts. Everything is
/// fetched as DRAFTS first — the migration screen previews before inserting
/// anything, and imports dedupe against what the tenant already has.
///
/// Note on web: YouTube/shop servers generally block browser CORS, so on
/// web the paste-links mode (also supported here) is the reliable path; the
/// channel/shop fetchers fail with an honest pointer to it.
class MigrationImportService {
  static const _ua = {
    'User-Agent':
        'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124 Safari/537.36',
  };

  /// Resolve a channel handle / channel URL / playlist URL / pasted link
  /// list into video drafts. Throws [Exception] with user-facing copy when
  /// nothing could be fetched.
  Future<List<ImportedVideo>> fetchYouTube(String rawInput) async {
    final input = rawInput.trim();
    if (input.isEmpty) throw Exception('Paste a channel, playlist or video links first');

    // 1) Pasted links (one per line or space-separated): works everywhere,
    // including web where YouTube channel fetches are CORS-blocked.
    final lines =
        input.split(RegExp(r'\s+')).where((s) => s.isNotEmpty).toList();
    if (lines.length > 1) {
      final ids = <String>[];
      for (final line in lines) {
        final id = _youtubeIdFromUrl(line) ??
            (RegExp(r'^[\w-]{11}$').hasMatch(line) ? line : null);
        if (id != null && !ids.contains(id)) ids.add(id);
      }
      if (ids.isNotEmpty) {
        final out = <ImportedVideo>[];
        for (final id in ids.take(50)) {
          out.add(await _videoDraftFromId(id));
        }
        return out;
      }
    }
    if (RegExp(r'^[\w-]{11}$').hasMatch(input)) {
      return [await _videoDraftFromId(input)];
    }

    final uri = Uri.tryParse(input);
    if (uri == null || uri.host.isEmpty) {
      throw Exception('That does not look like a YouTube link');
    }

    // 2) Playlist (watch?v=..&list=PL.. or /playlist?list=PL..).
    final playlistId = uri.queryParameters['list'];
    if (playlistId != null && playlistId.isNotEmpty) {
      final videos = await _fetchRss('playlist_id=$playlistId');
      if (videos.isNotEmpty) return videos;
      throw Exception('No videos found in that playlist (it may be private)');
    }

    // 3) Single video link.
    final singleId = _youtubeIdFromUrl(input);
    if (singleId != null && !input.contains('@')) {
      return [await _videoDraftFromId(singleId)];
    }

    // 4) Channel: /channel/UC… directly, or @handle → resolve to UC id.
    String? channelId;
    final segs = uri.pathSegments;
    if (segs.length >= 2 && segs.first == 'channel') {
      channelId = segs[1];
    } else {
      final page = await http
          .get(uri, headers: _ua)
          .timeout(const Duration(seconds: 20));
      if (page.statusCode != 200) {
        throw Exception(
          'Could not open that channel page (HTTP ${page.statusCode}). '
          'On web, paste the video links instead.',
        );
      }
      final html = page.body;
      channelId = RegExp(r'"channelId":"(UC[\w-]{10,})"').firstMatch(html)?.group(1) ??
          RegExp(r'/channel/(UC[\w-]{10,})').firstMatch(html)?.group(1);
    }
    if (channelId == null || channelId.isEmpty) {
      throw Exception(
        'Could not identify the channel. Paste individual video links instead.',
      );
    }
    final videos = await _fetchRss('channel_id=$channelId');
    if (videos.isEmpty) {
      throw Exception('No public videos returned for that channel');
    }
    return videos;
  }

  Future<List<ImportedVideo>> _fetchRss(String query) async {
    final res = await http
        .get(Uri.parse('https://www.youtube.com/feeds/videos.xml?$query'), headers: _ua)
        .timeout(const Duration(seconds: 25));
    if (res.statusCode != 200) {
      throw Exception('YouTube feed request failed (HTTP ${res.statusCode})');
    }
    final body = res.body;
    final out = <ImportedVideo>[];
    for (final item in RegExp(r'<item>(.*?)</item>', dotAll: true).allMatches(body)) {
      final chunk = item.group(1)!;
      String? pick(String tag) =>
          RegExp('<$tag>(.*?)</$tag>', dotAll: true).firstMatch(chunk)?.group(1)?.trim();
      final link = pick('link');
      final id = link != null ? _youtubeIdFromUrl(link) : null;
      if (id == null) continue;
      final thumb = RegExp(r'media:thumbnail url="([^"]+)"').firstMatch(chunk)?.group(1);
      out.add(
        ImportedVideo(
          title: (pick('title') ?? 'Untitled video').trim(),
          watchUrl: 'https://www.youtube.com/watch?v=$id',
          thumbnailUrl: thumb ?? 'https://i.ytimg.com/vi/$id/hqdefault.jpg',
          publishedAt: pick('published') ?? pick('pubDate'),
        ),
      );
      if (out.length >= 100) break;
    }
    return out;
  }

  /// Build a draft from a bare video id, enriching the title via oEmbed when
  /// reachable (best-effort — the id alone still imports).
  Future<ImportedVideo> _videoDraftFromId(String id) async {
    var title = 'YouTube video';
    String? author;
    try {
      final res = await http
          .get(
            Uri.parse(
              'https://www.youtube.com/oembed?url=${Uri.encodeQueryComponent('https://www.youtube.com/watch?v=$id')}&format=json',
            ),
            headers: _ua,
          )
          .timeout(const Duration(seconds: 12));
      if (res.statusCode == 200) {
        final j = jsonDecode(res.body) as Map<String, dynamic>;
        title = (j['title'] as String?)?.trim().isNotEmpty == true
            ? j['title'] as String
            : title;
        author = j['author_name'] as String?;
      }
    } catch (e) {
      debugPrint('oEmbed lookup failed for $id (non-fatal): $e');
    }
    return ImportedVideo(
      title: title,
      watchUrl: 'https://www.youtube.com/watch?v=$id',
      thumbnailUrl: 'https://i.ytimg.com/vi/$id/hqdefault.jpg',
      authorName: author,
    );
  }

  /// Fetch product drafts from a Shopify or WooCommerce storefront, falling
  /// back to OpenGraph meta for a single product page.
  Future<List<ImportedProductDraft>> fetchShopProducts(String rawUrl) async {
    final uri = Uri.tryParse(rawUrl.trim());
    if (uri == null || uri.host.isEmpty) {
      throw Exception('Paste a full shop URL (https://…)');
    }
    final origin = '${uri.scheme}://${uri.host}';

    // Shopify public catalogue JSON.
    try {
      final res = await http
          .get(Uri.parse('$origin/products.json?limit=250'), headers: _ua)
          .timeout(const Duration(seconds: 25));
      if (res.statusCode == 200) {
        final j = jsonDecode(res.body) as Map<String, dynamic>;
        final list = (j['products'] as List?) ?? const [];
        if (list.isNotEmpty) {
          return list.map<ImportedProductDraft>((p) {
            final m = Map<String, dynamic>.from(p as Map);
            final images = (m['images'] as List?) ?? const [];
            final variants = (m['variants'] as List?) ?? const [];
            final firstVariant = variants.isNotEmpty
                ? Map<String, dynamic>.from(variants.first as Map)
                : const <String, dynamic>{};
            return ImportedProductDraft(
              name: (m['title'] as String?)?.trim() ?? 'Product',
              description: _stripTags((m['body_html'] as String?) ?? ''),
              imageUrl: images.isNotEmpty
                  ? ((images.first as Map)['src'] as String?) ?? ''
                  : '',
              price: double.tryParse('${firstVariant['price'] ?? ''}') ?? 0,
              platform: 'Shopify',
            );
          }).toList();
        }
      }
    } catch (e) {
      debugPrint('Shopify probe failed (trying Woo/OG): $e');
    }

    // WooCommerce Store API (public catalogue).
    try {
      final res = await http
          .get(
            Uri.parse('$origin/wp-json/wc/store/v1/products?per_page=100'),
            headers: _ua,
          )
          .timeout(const Duration(seconds: 25));
      if (res.statusCode == 200 && res.body.trim().startsWith('[')) {
        final list = jsonDecode(res.body) as List;
        if (list.isNotEmpty) {
          return list.map<ImportedProductDraft>((p) {
            final m = Map<String, dynamic>.from(p as Map);
            final images = (m['images'] as List?) ?? const [];
            final prices = (m['prices'] as Map?)?.cast<String, dynamic>() ?? const {};
            final minor = int.tryParse('${prices['price'] ?? ''}') ?? 0;
            final decimals = int.tryParse('${prices['currency_minor_unit'] ?? 2}') ?? 2;
            return ImportedProductDraft(
              name: _stripTags((m['name'] as String?) ?? 'Product'),
              description: _stripTags(
                (m['short_description'] as String?) ??
                    (m['description'] as String?) ??
                    '',
              ),
              imageUrl: images.isNotEmpty
                  ? ((images.first as Map)['src'] as String?) ?? ''
                  : '',
              price: minor / (decimals == 0 ? 1 : (decimals == 2 ? 100 : 100)),
              platform: 'WooCommerce',
            );
          }).toList();
        }
      }
    } catch (e) {
      debugPrint('WooCommerce probe failed (trying OG): $e');
    }

    // Single product page via OpenGraph.
    final res = await http
        .get(uri, headers: _ua)
        .timeout(const Duration(seconds: 25));
    if (res.statusCode != 200) {
      throw Exception(
        'Could not open that shop (HTTP ${res.statusCode}). '
        'Check the URL — or import a CSV via Data Import instead.',
      );
    }
    String og(String prop) =>
        RegExp('<meta[^>]+property="$prop"[^>]+content="([^"]*)"', caseSensitive: false)
                .firstMatch(res.body)
                ?.group(1) ??
            RegExp('<meta[^>]+content="([^"]*)"[^>]+property="$prop"', caseSensitive: false)
                .firstMatch(res.body)
                ?.group(1) ??
            '';
    final title = og('og:title');
    if (title.isEmpty) {
      throw Exception(
        'No products found there. Shopify/WooCommerce catalogues import '
        'automatically; other shops: paste one product URL at a time, or '
        'use Data Import with a CSV export.',
      );
    }
    return [
      ImportedProductDraft(
        name: title.trim(),
        description: og('og:description'),
        imageUrl: og('og:image'),
        price: double.tryParse(og('product:price:amount')) ?? 0,
        platform: 'Web page',
      ),
    ];
  }
}
