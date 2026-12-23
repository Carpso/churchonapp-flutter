import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';

import 'offline_map_store.dart';

/// Offline map manager: what has been cached, how much space it takes, and a
/// real way to reclaim it.
///
/// Cached tiles are keyed by tile URL, so a single area cannot be deleted on
/// its own - the screen is explicit about that instead of pretending. Removing
/// an entry forgets the bookmark; CLEAR CACHED MAP DATA actually deletes the
/// tile cache (it re-downloads on demand).
class OfflineMapsScreen extends StatefulWidget {
  const OfflineMapsScreen({super.key});

  @override
  State<OfflineMapsScreen> createState() => _OfflineMapsScreenState();
}

class _OfflineMapsScreenState extends State<OfflineMapsScreen> {
  List<OfflineMapArea> _areas = const [];
  int _bytes = 0;
  bool _loading = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final areas = await OfflineMapStore.load();
    final bytes = await OfflineMapStore.cacheSizeBytes();
    if (!mounted) return;
    setState(() {
      _areas = areas;
      _bytes = bytes;
      _loading = false;
    });
  }

  String get _sizeText {
    if (_bytes <= 0) return 'No cached tiles';
    if (_bytes < 1024 * 1024) return '${(_bytes / 1024).round()} KB cached';
    return '${(_bytes / (1024 * 1024)).toStringAsFixed(1)} MB cached';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Offline maps')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          const Icon(LucideIcons.hardDrive, size: 18),
                          const SizedBox(width: 8),
                          Text(_sizeText,
                              style: const TextStyle(
                                  fontWeight: FontWeight.w800,
                                  fontSize: 13)),
                          const Spacer(),
                          if (_bytes > 0)
                            TextButton(
                              onPressed: _busy ? null : _clear,
                              child: const Text('CLEAR',
                                  style: TextStyle(fontSize: 11)),
                            ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        kIsWeb
                            ? 'The web map uses a raster basemap, so there is no offline tile cache in the browser.'
                            : 'Cached map tiles work offline for 90 days and are capped at 250 MB. Clearing them only costs bandwidth the next time the map opens.',
                        style: TextStyle(
                            fontSize: 11,
                            color: theme.colorScheme.onSurface
                                .withValues(alpha: 0.6)),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                Text('SAVED AREAS',
                    style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 1.2,
                        color: theme.colorScheme.onSurface
                            .withValues(alpha: 0.5))),
                const SizedBox(height: 8),
                if (_areas.isEmpty)
                  Container(
                    padding: const EdgeInsets.all(20),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: const Text(
                        'No areas saved yet. On a map, tap the download button to cache the view you are looking at.',
                        style: TextStyle(fontSize: 12)),
                  )
                else
                  ..._areas.map((a) => ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(LucideIcons.mapPin, size: 18),
                        title: Text(a.label,
                            style: const TextStyle(
                                fontSize: 13, fontWeight: FontWeight.w700)),
                        subtitle: Text(
                            '${a.zoomLabel} · saved ${_dateText(a.savedAt)}',
                            style: const TextStyle(fontSize: 11)),
                        trailing: IconButton(
                          tooltip: 'Forget this area',
                          icon: const Icon(LucideIcons.x, size: 16),
                          onPressed: _busy
                              ? null
                              : () async {
                                  await OfflineMapStore.remove(a.id);
                                  await _load();
                                },
                        ),
                      )),
              ],
            ),
    );
  }

  String _dateText(DateTime d) =>
      '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';

  Future<void> _clear() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear cached map data?'),
        content: const Text(
            'Every offline map area will need to download again. Your saved places are kept.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('CANCEL')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('CLEAR')),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    final cleared = await OfflineMapStore.clearCache();
    if (!mounted) return;
    setState(() => _busy = false);
    await _load();
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(cleared ? 'Cached map data cleared' : 'Nothing to clear')));
  }
}
