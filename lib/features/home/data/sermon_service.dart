import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:church_on_app/core/services/tenant_service.dart';

class Sermon {
  final String id;
  final String title;
  final String preacher;
  final String thumbnailUrl;
  final String videoUrl;
  final String audioUrl;
  final bool isLive;
  final int viewerCount;
  final int amenCount;
  final int insightCount;
  final String category;
  final int? durationMinutes;
  final String? transcript;
  final String? aiSummary;
  final String? description;
  /// R2 master/archive copy of the original source media (may equal videoUrl
  /// when Cloudflare Stream is not used).
  final String archiveUrl;
  /// Cloudflare Stream video UID for the adaptive HLS rendition.
  final String? cloudflareVideoId;
  final DateTime createdAt;

  Sermon({
    required this.id,
    required this.title,
    required this.preacher,
    required this.thumbnailUrl,
    required this.videoUrl,
    this.audioUrl = '',
    this.isLive = false,
    this.viewerCount = 0,
    this.amenCount = 0,
    this.insightCount = 0,
    this.category = 'General',
    this.durationMinutes,
    this.transcript,
    this.aiSummary,
    this.description,
    this.archiveUrl = '',
    this.cloudflareVideoId,
    required this.createdAt,
  });

  factory Sermon.fromMap(Map<String, dynamic> map) {
    return Sermon(
      id: map['id']?.toString() ?? '',
      title: map['title'] ?? 'Untitled Sermon',
      preacher: map['preacher'] ?? 'Unknown Preacher',
      thumbnailUrl: map['thumbnail_url'] ?? '',
      videoUrl: map['video_url'] ?? '',
      audioUrl: map['audio_url'] ?? '',
      isLive: map['is_live'] ?? false,
      viewerCount: map['viewer_count'] ?? 0,
      amenCount: (map['amen_count'] as num?)?.toInt() ?? 0,
      insightCount: (map['insight_count'] as num?)?.toInt() ?? 0,
      category: map['category'] ?? 'General',
      durationMinutes: map['duration_minutes'] as int?,
      transcript: map['transcript'],
      aiSummary: map['ai_summary'],
      description: map['description'],
      archiveUrl: map['archive_url'] ?? '',
      cloudflareVideoId: map['cloudflare_video_id']?.toString(),
      createdAt: DateTime.parse(map['created_at'] ?? DateTime.now().toIso8601String()),
    );
  }
}

class SermonService {
  final SupabaseClient _client;
  SermonService(this._client);

  Future<List<Sermon>> fetchLatestSermons({
    int offset = 0,
    int limit = 10,
    String? category,
    String? tenantId,
  }) async {
    try {
      final hasCategory = category != null && category.isNotEmpty;
      final hasTenant = tenantId != null && tenantId.isNotEmpty;

      // Tenant sermons are STRICTLY scoped to the selected church. Members see
      // other churches' sermons by switching churches (same as other
      // tenant-scoped content). Church social is the only cross-church feed.
      // No tenant => no sermons (never leak cross-tenant content).
      if (!hasTenant) return [];
      var query = _client.from('sermons').select().eq('tenant_id', tenantId);
      if (hasCategory) {
        query = query.eq('category', category);
      }

      final response = await query
          .order('created_at', ascending: false)
          .range(offset, offset + limit - 1);

      return (response as List).map((s) => Sermon.fromMap(s)).toList();
    } catch (e) {
      debugPrint('Failed to fetch sermons: $e');
      return [];
    }
  }

  /// Single sermon by id - used by the `/sermon/:id` deep link (push
  /// notifications, share links, mini-player "back to source").
  Future<Sermon?> fetchSermonById(String id) async {
    try {
      final row = await _client
          .from('sermons')
          .select()
          .eq('id', id)
          .maybeSingle();
      return row == null ? null : Sermon.fromMap(row);
    } catch (e) {
      debugPrint('fetchSermonById failed: $e');
      return null;
    }
  }

  /// Records a sermon view (deduped server-side to one per user per 6h) and
  /// increments the sermon's viewer_count. Fire-and-forget — a failure here
  /// must never block playback.
  Future<void> recordView(String sermonId) async {
    try {
      if ((_client.auth.currentUser ?? _client.auth.currentSession?.user) == null) return;
      await _client.rpc('record_sermon_view', params: {'p_sermon_id': sermonId});
    } catch (e) {
      debugPrint('recordView failed (non-fatal): $e');
    }
  }

  Future<List<String>> fetchCategories({String? tenantId}) async {
    if (tenantId == null || tenantId.isEmpty) return const [];
    try {
      final response = await _client
          .from('sermons')
          .select('category')
          .eq('tenant_id', tenantId)
          .limit(300);
      final categories = (response as List)
          .map((r) => (r['category'] ?? '').toString())
          .where((c) => c.isNotEmpty)
          .toSet()
          .toList()
        ..sort();
      return categories;
    } catch (e) {
      debugPrint('Failed to fetch sermon categories: $e');
      return const [];
    }
  }

  Future<void> reactToSermon(String sermonId, String type, {String? content}) async {
    final user = _client.auth.currentUser ?? _client.auth.currentSession?.user;
    if (user == null) {
      debugPrint('SermonService: No authenticated user');
      throw Exception('You must be logged in to react to sermons');
    }

    // Get user's tenant/church info for proper scoping
    String? tenantId;
    String? churchId;
    try {
      final profile = await _client.from('profiles').select('tenant_id, church_id').eq('id', user.id).maybeSingle();
      if (profile != null) {
        tenantId = profile['tenant_id'] as String?;
        churchId = profile['church_id'] as String?;
      }
    } catch (e) {
      debugPrint('SermonService: Could not fetch user tenant/church: $e');
    }

    // "Amen" is a toggle — one reaction per user per sermon so the count
    // reflects distinct worshippers, not taps. Tapping again removes it.
    if (type == 'amen') {
      final existing = await _client
          .from('sermon_reactions')
          .select('id')
          .eq('sermon_id', sermonId)
          .eq('user_id', user.id)
          .eq('reaction_type', 'amen')
          .maybeSingle();
      if (existing != null) {
        await _client.from('sermon_reactions').delete().eq('id', existing['id']);
        return;
      }
    }

    await _client.from('sermon_reactions').insert({
      'sermon_id': sermonId,
      'user_id': user.id,
      'reaction_type': type,
      'content': content,
      'tenant_id': tenantId,
      'church_id': churchId,
    });

    // Notify sermon author of insight/comment (fire-and-forget, non-amen only)
    if (type != 'amen' && content != null && content.isNotEmpty) {
      try {
        final sermon = await _client
            .from('sermons')
            .select('user_id, title')
            .eq('id', sermonId)
            .maybeSingle();
        final authorId = sermon?['user_id']?.toString();
        if (authorId != null && authorId != user.id) {
          final myName = user.userMetadata?['full_name'] ?? 'Someone';
          final preview = content.length > 60 ? '${content.substring(0, 60)}...' : content;
          _client.functions.invoke('push-notifications', body: {
            'userId': authorId,
            'title': 'Sermon Insight',
            'body': '$myName on "${sermon?['title'] ?? 'your sermon'}": $preview',
            'type': 'sermon',
            'referenceId': sermonId,
          });
        }
      } catch (_) {}
    }
  }

  Future<bool> hasUserReacted(String sermonId, String type) async {
    final user = _client.auth.currentUser ?? _client.auth.currentSession?.user;
    if (user == null) return false;
    try {
      final existing = await _client
          .from('sermon_reactions')
          .select('id')
          .eq('sermon_id', sermonId)
          .eq('user_id', user.id)
          .eq('reaction_type', type)
          .maybeSingle();
      return existing != null;
    } catch (e) {
      debugPrint('SermonService: hasUserReacted error: $e');
      return false;
    }
  }

  /// Live insight feed. NOTE: no `.order()` on realtime streams — ordering
  /// server-side caused refresh loops / duplicate renders (see social chat);
  /// sort client-side instead. Author profiles are enriched by the caller.
  Stream<List<Map<String, dynamic>>> streamSermonInsights(String sermonId) {
    return _client
        .from('sermon_reactions')
        .stream(primaryKey: ['id'])
        .eq('sermon_id', sermonId)
        .map((data) {
      final rows = data
          .where((e) => e['reaction_type'] == 'discuss')
          .toList()
        ..sort((a, b) {
          final ta = a['created_at']?.toString() ?? '';
          final tb = b['created_at']?.toString() ?? '';
          return tb.compareTo(ta);
        });
      return rows;
    });
  }

  /// Fetch display names/avatars for insight authors (batched, cached by
  /// PostgREST). Returns {user_id: {full_name, avatar_url}}.
  Future<Map<String, Map<String, dynamic>>> fetchInsightAuthors(
    List<String> userIds,
  ) async {
    final out = <String, Map<String, dynamic>>{};
    final ids = userIds.where((id) => id.isNotEmpty).toSet().toList();
    if (ids.isEmpty) return out;
    try {
      final res = await _client
          .from('profiles')
          .select('id, full_name, avatar_url')
          .inFilter('id', ids);
      for (final p in res as List) {
        out[p['id']?.toString() ?? ''] = {
          'full_name': p['full_name']?.toString() ?? 'Member',
          'avatar_url': p['avatar_url']?.toString(),
        };
      }
    } catch (e) {
      debugPrint('fetchInsightAuthors error: $e');
    }
    return out;
  }

  Future<List<Sermon>> searchSermons(String query, {String? tenantId}) async {
    if (tenantId == null || tenantId.isEmpty) return [];
    try {
      final response = await _client
          .from('sermons')
          .select()
          .eq('tenant_id', tenantId)
          .textSearch('fts', query, config: 'english')
          .order('created_at', ascending: false);
      return (response as List).map((s) => Sermon.fromMap(s)).toList();
    } catch (e) {
      final response = await _client
          .from('sermons')
          .select()
          .eq('tenant_id', tenantId)
          .or('title.ilike.%$query%,preacher.ilike.%$query%')
          .order('created_at', ascending: false);
      return (response as List).map((s) => Sermon.fromMap(s)).toList();
    }
  }
}

final sermonServiceProvider = Provider((ref) => SermonService(Supabase.instance.client));

final latestSermonsProvider = FutureProvider.autoDispose<List<Sermon>>((ref) async {
  final tenantId = ref.watch(currentTenantProvider)?.id;
  return ref.watch(sermonServiceProvider).fetchLatestSermons(limit: 1, tenantId: tenantId);
});

final sermonInsightsProvider = StreamProvider.family<List<Map<String, dynamic>>, String>((ref, sermonId) {
  return ref.watch(sermonServiceProvider).streamSermonInsights(sermonId);
});

