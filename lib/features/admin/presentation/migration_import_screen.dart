import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:church_on_app/core/services/tenant_service.dart';
import 'package:church_on_app/core/widgets/media_source_picker.dart';
import 'package:church_on_app/core/widgets/premium_ui.dart';
import 'package:church_on_app/features/admin/data/migration_import_service.dart';

/// "Migrate Existing Content" — bring a church/bookshop's EXISTING sermons
/// (on YouTube) and products (on Shopify/WooCommerce) into Church On App
/// without re-uploading anything (2026-12-09).
///
/// Both flows fetch DRAFTS first, preview them with checkboxes, then insert
/// only the selected rows — deduped against what the tenant already has.
/// Web note: YouTube/shop fetches may be CORS-blocked in a browser; the
/// paste-links mode (many URLs, one per line) always works.
class MigrationImportScreen extends ConsumerStatefulWidget {
  const MigrationImportScreen({super.key});

  @override
  ConsumerState<MigrationImportScreen> createState() =>
      _MigrationImportScreenState();
}

class _MigrationImportScreenState
    extends ConsumerState<MigrationImportScreen> {
  final _service = MigrationImportService();
  final _sourceCtrl = TextEditingController();
  final _speakerCtrl = TextEditingController();
  final _categoryCtrl = TextEditingController(text: 'general');
  final _stockCtrl = TextEditingController(text: '10');

  bool _sermonsMode = true;
  bool _busy = false;
  String? _status;
  List<ImportedVideo> _videos = const [];
  List<ImportedProductDraft> _products = const [];
  final Set<int> _selectedVideos = {};
  final Set<int> _selectedProducts = {};

  @override
  void dispose() {
    _sourceCtrl.dispose();
    _speakerCtrl.dispose();
    _categoryCtrl.dispose();
    _stockCtrl.dispose();
    super.dispose();
  }

  void _snack(String msg, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: error ? Colors.red.shade700 : Colors.green.shade700,
      ),
    );
  }

  Future<void> _fetch() async {
    final input = _sourceCtrl.text.trim();
    if (input.isEmpty) {
      _snack('Paste a link first', error: true);
      return;
    }
    setState(() {
      _busy = true;
      _status = _sermonsMode ? 'Fetching videos…' : 'Fetching products…';
    });
    try {
      if (_sermonsMode) {
        final videos = await _service.fetchYouTube(input);
        if (!mounted) return;
        setState(() {
          _videos = videos;
          _selectedVideos
            ..clear()
            ..addAll(videos.asMap().keys);
          _status = 'Found ${videos.length} video(s) — untick any to skip';
        });
      } else {
        final products = await _service.fetchShopProducts(input);
        if (!mounted) return;
        setState(() {
          _products = products;
          _selectedProducts
            ..clear()
            ..addAll(products.asMap().keys);
          _status =
              'Found ${products.length} product(s) on ${products.first.platform} — untick any to skip';
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _status = null);
      _snack('$e'.replaceFirst('Exception: ', ''), error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _importSermons() async {
    final tenant = ref.read(currentTenantProvider);
    if (tenant == null) {
      _snack('Select your church first', error: true);
      return;
    }
    final client = Supabase.instance.client;
    final chosen = [
      for (final i in _selectedVideos) _videos[i],
    ];
    if (chosen.isEmpty) {
      _snack('Select at least one video', error: true);
      return;
    }
    setState(() {
      _busy = true;
      _status = 'Importing…';
    });
    var ok = 0, skipped = 0, failed = 0;
    try {
      final existing = await client
          .from('sermons')
          .select('video_url')
          .eq('tenant_id', tenant.id)
          .inFilter('video_url', chosen.map((v) => v.watchUrl).toList());
      final have = {
        for (final r in (existing as List))
          (r as Map)['video_url']?.toString() ?? '',
      };
      final speaker = _speakerCtrl.text.trim().isNotEmpty
          ? _speakerCtrl.text.trim()
          : (chosen.first.authorName ?? tenant.name);
      for (final v in chosen) {
        if (have.contains(v.watchUrl)) {
          skipped++;
          continue;
        }
        try {
          await client.from('sermons').insert({
            'tenant_id': tenant.id,
            'church_id': tenant.id,
            'title': v.title,
            'speaker': speaker,
            'preacher': speaker,
            'video_url': v.watchUrl,
            'thumbnail_url': v.thumbnailUrl,
            'category': 'Sermon',
            'is_live': false,
            'viewer_count': 0,
            'duration_minutes': 0,
          });
          ok++;
        } catch (e) {
          failed++;
          debugPrint('migration sermon import failed (${v.watchUrl}): $e');
        }
        if (mounted) setState(() => _status = 'Importing… $ok done');
      }
    } catch (e) {
      failed++;
      debugPrint('migration sermon import failed: $e');
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _status = null;
    });
    _snack(
      'Imported $ok sermon(s)${skipped > 0 ? ' · skipped $skipped already present' : ''}${failed > 0 ? ' · $failed failed' : ''}',
      error: failed > 0 && ok == 0,
    );
    if (ok > 0) context.push('/sermons');
  }

  Future<void> _importProducts() async {
    final tenant = ref.read(currentTenantProvider);
    if (tenant == null) {
      _snack('Select your church/shop first', error: true);
      return;
    }
    final client = Supabase.instance.client;
    final user = client.auth.currentUser ?? client.auth.currentSession?.user;
    final chosen = [
      for (final i in _selectedProducts) _products[i],
    ];
    if (chosen.isEmpty) {
      _snack('Select at least one product', error: true);
      return;
    }
    final category = _categoryCtrl.text.trim().isEmpty
        ? 'general'
        : _categoryCtrl.text.trim().toLowerCase();
    final stock = int.tryParse(_stockCtrl.text.trim()) ?? 10;
    setState(() {
      _busy = true;
      _status = 'Importing…';
    });
    var ok = 0, skipped = 0, failed = 0;
    try {
      final existing = await client
          .from('marketplace_items')
          .select('name')
          .eq('tenant_id', tenant.id)
          .inFilter('name', chosen.map((p) => p.name).toList());
      final have = {
        for (final r in (existing as List))
          ((r as Map)['name']?.toString() ?? '').toLowerCase(),
      };
      for (final p in chosen) {
        if (have.contains(p.name.toLowerCase())) {
          skipped++;
          continue;
        }
        try {
          await client.from('marketplace_items').insert({
            'name': p.name,
            'description': p.description.length > 2000
                ? p.description.substring(0, 2000)
                : p.description,
            'price': p.price,
            'image': p.imageUrl.isEmpty ? null : p.imageUrl,
            'category': category,
            'market_type': 'general',
            'vendor_id': user?.id,
            'vendor_name': tenant.name,
            'tenant_id': tenant.id,
            'status': 'active',
            'stock': stock,
            'condition': 'new',
          });
          ok++;
        } catch (e) {
          failed++;
          debugPrint('migration product import failed (${p.name}): $e');
        }
        if (mounted) setState(() => _status = 'Importing… $ok done');
      }
    } catch (e) {
      failed++;
      debugPrint('migration product import failed: $e');
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _status = null;
    });
    _snack(
      'Imported $ok product(s)${skipped > 0 ? ' · skipped $skipped already listed' : ''}${failed > 0 ? ' · $failed failed' : ''}',
      error: failed > 0 && ok == 0,
    );
    if (ok > 0) context.push('/marketplace');
  }

  @override
  Widget build(BuildContext context) {
    final tenant = ref.watch(currentTenantProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Migrate Existing Content')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
        children: [
          PremiumHero(
            margin: EdgeInsets.zero,
            badge: 'Bring your content with you',
            title: 'Import from YouTube & your online shop',
            subtitle:
                'Sermons already on your YouTube channel and products already in your shop appear in the app — no re-uploading.',
            leading: Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(14),
              ),
              child: const Icon(
                LucideIcons.database,
                color: Color(0xFF1F1B00),
                size: 22,
              ),
            ),
          ),
          const SizedBox(height: 18),
          if (tenant == null)
            const PremiumCard(
              padding: EdgeInsets.zero,
              child: PremiumEmpty(
                dense: true,
                icon: LucideIcons.church,
                title: 'No church/shop selected',
                subtitle: 'Select your church or shop first, then migrate its content.',
              ),
            )
          else ...[
            SegmentedButton<bool>(
              segments: const [
                ButtonSegment(
                  value: true,
                  icon: Icon(LucideIcons.video, size: 15),
                  label: Text('Sermons · YouTube'),
                ),
                ButtonSegment(
                  value: false,
                  icon: Icon(LucideIcons.store, size: 15),
                  label: Text('Products · Shop'),
                ),
              ],
              selected: {_sermonsMode},
              onSelectionChanged: (s) => setState(() {
                _sermonsMode = s.first;
                _status = null;
              }),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _sourceCtrl,
              maxLines: _sermonsMode ? 4 : 1,
              keyboardType: TextInputType.url,
              decoration: InputDecoration(
                labelText: _sermonsMode
                    ? 'Channel / playlist URL — or paste video links (one per line)'
                    : 'Shop URL (Shopify, WooCommerce or product page)',
                border: const OutlineInputBorder(),
                prefixIcon: Icon(
                  _sermonsMode ? LucideIcons.video : LucideIcons.store,
                  size: 18,
                ),
              ),
            ),
            if (_sermonsMode) ...[
              const SizedBox(height: 12),
              TextField(
                controller: _speakerCtrl,
                decoration: const InputDecoration(
                  labelText: 'Speaker name (optional — defaults to channel/tenant)',
                  border: OutlineInputBorder(),
                ),
              ),
            ] else ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _categoryCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Category',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: _stockCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'Stock per item',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: FilledButton.icon(
                onPressed: _busy ? null : _fetch,
                icon: _busy
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(LucideIcons.search, size: 17),
                label: Text(
                  _busy
                      ? 'WORKING…'
                      : (_sermonsMode ? 'FETCH VIDEOS' : 'FETCH PRODUCTS'),
                ),
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(52),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
              ),
            ),
            if (_status != null) ...[
              const SizedBox(height: 12),
              Text(
                _status!,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
              ),
            ],
            if (_sermonsMode && _videos.isNotEmpty) ...[
              const SizedBox(height: 18),
              ..._videos.asMap().entries.map(
                    (e) => _previewRow(
                      checked: _selectedVideos.contains(e.key),
                      onChanged: (v) => setState(() {
                        v == true
                            ? _selectedVideos.add(e.key)
                            : _selectedVideos.remove(e.key);
                      }),
                      url: e.value.watchUrl,
                      title: e.value.title,
                      subtitle: e.value.publishedAt ?? '',
                    ),
                  ),
              const SizedBox(height: 14),
              _importButton(
                label: 'IMPORT ${_selectedVideos.length} SERMON(S)',
                onPressed: _busy ? null : _importSermons,
              ),
            ],
            if (!_sermonsMode && _products.isNotEmpty) ...[
              const SizedBox(height: 18),
              ..._products.asMap().entries.map(
                    (e) => _previewRow(
                      checked: _selectedProducts.contains(e.key),
                      onChanged: (v) => setState(() {
                        v == true
                            ? _selectedProducts.add(e.key)
                            : _selectedProducts.remove(e.key);
                      }),
                      url: e.value.imageUrl,
                      title: e.value.name,
                      subtitle: 'K${e.value.price.toStringAsFixed(2)}',
                    ),
                  ),
              const SizedBox(height: 14),
              _importButton(
                label: 'IMPORT ${_selectedProducts.length} PRODUCT(S)',
                onPressed: _busy ? null : _importProducts,
              ),
            ],
            const SizedBox(height: 22),
            PremiumCard(
              padding: const EdgeInsets.all(14),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    LucideIcons.info,
                    size: 16,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Imports keep the original hosted files in place (YouTube/shop servers) — the app previews and plays them from there, so nothing is re-uploaded. For bulk members/transactions, use Data Import.',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: Theme.of(context)
                                .colorScheme
                                .onSurfaceVariant,
                            height: 1.4,
                          ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _importButton({required String label, required VoidCallback? onPressed}) {
    return SizedBox(
      width: double.infinity,
      child: FilledButton(
        onPressed: onPressed,
        style: FilledButton.styleFrom(
          minimumSize: const Size.fromHeight(52),
          backgroundColor: const Color(0xFFFFDA03),
          foregroundColor: Colors.black,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          textStyle: const TextStyle(fontWeight: FontWeight.w800),
        ),
        child: Text(label),
      ),
    );
  }

  Widget _previewRow({
    required bool checked,
    required ValueChanged<bool?> onChanged,
    required String url,
    required String title,
    required String subtitle,
  }) {
    return PremiumCard(
      radius: 14,
      margin: const EdgeInsets.only(bottom: 8),
      padding: EdgeInsets.zero,
      child: CheckboxListTile(
        value: checked,
        onChanged: onChanged,
        controlAffinity: ListTileControlAffinity.leading,
        secondary: SizedBox(
          width: 76,
          child: url.startsWith('http')
              ? MediaPreview(url: url, height: 52)
              : const Icon(LucideIcons.imageOff),
        ),
        title: Text(
          title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
        ),
        subtitle: subtitle.isEmpty ? null : Text(subtitle),
      ),
    );
  }
}
