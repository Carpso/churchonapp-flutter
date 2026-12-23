import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// One area of the map that was pre-cached for offline use.
class OfflineMapArea {
  final String id;
  final double lat;
  final double lng;
  final int minZoom;
  final int maxZoom;
  final DateTime savedAt;

  const OfflineMapArea({
    required this.id,
    required this.lat,
    required this.lng,
    required this.minZoom,
    required this.maxZoom,
    required this.savedAt,
  });

  String get label => '${lat.toStringAsFixed(3)}, ${lng.toStringAsFixed(3)}';
  String get zoomLabel => 'z$minZoom-$maxZoom';

  Map<String, dynamic> toJson() => {
        'id': id,
        'lat': lat,
        'lng': lng,
        'minZoom': minZoom,
        'maxZoom': maxZoom,
        'savedAt': savedAt.toIso8601String(),
      };

  factory OfflineMapArea.fromJson(Map<String, dynamic> m) => OfflineMapArea(
        id: (m['id'] ?? '').toString(),
        lat: (m['lat'] as num?)?.toDouble() ?? 0,
        lng: (m['lng'] as num?)?.toDouble() ?? 0,
        minZoom: (m['minZoom'] as num?)?.toInt() ?? 13,
        maxZoom: (m['maxZoom'] as num?)?.toInt() ?? 15,
        savedAt: DateTime.tryParse(m['savedAt']?.toString() ?? '') ??
            DateTime.now(),
      );
}

/// Offline map bookkeeping.
///
/// The vector tile layer caches tiles to disk on its own
/// (`<temp>/.vector_map`, 90-day TTL, 250 MB cap - see vector_map_tiles'
/// `cache_storage_function.dart`), but nothing exposed that to the user: they
/// could tap "download this area" and had no way to see what they had, how much
/// space it used, or how to reclaim it.
///
/// This keeps a small registry of downloaded areas and gives the app a single,
/// honest place to measure and clear the tile cache. It never pretends to
/// delete ONE area's tiles - the cache is keyed by tile URL, so the only real
/// operations are "clear everything" (tiles re-download on demand) or letting
/// the TTL/size cap evict them.
class OfflineMapStore {
  static const _key = 'map_offline_areas';
  static const _cacheFolder = '.vector_map';

  static Future<List<OfflineMapArea>> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      if (raw == null || raw.isEmpty) return [];
      final list = jsonDecode(raw);
      if (list is! List) return [];
      return list
          .whereType<Map>()
          .map((e) => OfflineMapArea.fromJson(Map<String, dynamic>.from(e)))
          .where((a) => a.id.isNotEmpty)
          .toList();
    } catch (e) {
      debugPrint('OfflineMapStore load failed: $e');
      return [];
    }
  }

  static Future<void> _save(List<OfflineMapArea> areas) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
        _key, jsonEncode(areas.map((a) => a.toJson()).toList()));
  }

  static Future<void> add(OfflineMapArea area) async {
    final areas = await load();
    areas.removeWhere((a) => a.id == area.id);
    areas.insert(0, area);
    if (areas.length > 50) areas.removeRange(50, areas.length);
    await _save(areas);
  }

  static Future<void> remove(String id) async {
    final areas = await load();
    areas.removeWhere((a) => a.id == id);
    await _save(areas);
  }

  /// Bytes used by the vector tile cache on disk (0 on web - no disk cache).
  static Future<int> cacheSizeBytes() async {
    if (kIsWeb) return 0;
    try {
      final dir = await _cacheDir();
      if (!await dir.exists()) return 0;
      var total = 0;
      await for (final e in dir.list(recursive: true, followLinks: false)) {
        if (e is File) {
          try {
            total += await e.length();
          } catch (_) {}
        }
      }
      return total;
    } catch (e) {
      debugPrint('OfflineMapStore size failed: $e');
      return 0;
    }
  }

  /// Removes every cached tile. They are re-downloaded when needed, so this is
  /// safe - it only costs bandwidth the next time the map is opened.
  static Future<bool> clearCache() async {
    if (kIsWeb) return false;
    try {
      final dir = await _cacheDir();
      if (await dir.exists()) await dir.delete(recursive: true);
      return true;
    } catch (e) {
      debugPrint('OfflineMapStore clear failed: $e');
      return false;
    }
  }

  static Future<Directory> _cacheDir() async {
    final tmp = await getTemporaryDirectory();
    return Directory('${tmp.path}/$_cacheFolder');
  }
}
