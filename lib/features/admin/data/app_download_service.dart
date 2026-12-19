import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:church_on_app/core/services/app_download.dart';

/// State of the public APK download lane + the analytics around it.
///
/// Backed by:
///   * `app_release_config` (public columns `public_download_enabled`,
///     `public_download_message`, `latest_build`, `latest_version`)
///   * `get_apk_download_stats(days)` (staff-only RPC over `app_downloads`)
///   * `set_app_download_visibility(enabled, message)` (staff-only RPC)
///
/// Every download is served by the `app-download` Edge Function out of the
/// PRIVATE bucket `choa-app-builds`; nothing here ever sees an object URL.
/// The shared visibility model/provider live in
/// `core/services/app_download.dart` because the landing page uses them too.
///
/// One labelled slice of an analytics breakdown (source, country, ...).
class AppDownloadSlice {
  const AppDownloadSlice(this.label, this.count);
  final String label;
  final int count;
}

/// One day of the downloads series.
class AppDownloadDay {
  const AppDownloadDay(this.day, this.count, this.unique);
  final DateTime day;
  final int count;
  final int unique;
}

/// Aggregated download analytics returned by `get_apk_download_stats`.
class AppDownloadStats {
  const AppDownloadStats({
    required this.windowDays,
    required this.total,
    required this.uniqueVisitors,
    required this.apk,
    required this.aab,
    required this.today,
    required this.allTime,
    required this.bytesServed,
    required this.byDay,
    required this.bySource,
    required this.byPlatform,
    required this.byVersion,
    required this.byCountry,
  });

  final int windowDays;
  final int total;
  final int uniqueVisitors;
  final int apk;
  final int aab;
  final int today;
  final int allTime;
  final int bytesServed;
  final List<AppDownloadDay> byDay;
  final List<AppDownloadSlice> bySource;
  final List<AppDownloadSlice> byPlatform;
  final List<AppDownloadSlice> byVersion;
  final List<AppDownloadSlice> byCountry;

  static const AppDownloadStats empty = AppDownloadStats(
    windowDays: 30,
    total: 0,
    uniqueVisitors: 0,
    apk: 0,
    aab: 0,
    today: 0,
    allTime: 0,
    bytesServed: 0,
    byDay: [],
    bySource: [],
    byPlatform: [],
    byVersion: [],
    byCountry: [],
  );

  static List<AppDownloadSlice> _slices(dynamic raw) {
    if (raw is! List) return const [];
    return raw
        .whereType<Map>()
        .map((r) => AppDownloadSlice(
              (r['label'] ?? 'unknown').toString(),
              (r['count'] as num?)?.toInt() ?? 0,
            ))
        .toList();
  }

  factory AppDownloadStats.fromMap(Map<String, dynamic> m) {
    final days = <AppDownloadDay>[];
    final rawDays = m['by_day'];
    if (rawDays is List) {
      for (final d in rawDays.whereType<Map>()) {
        final parsed = DateTime.tryParse((d['day'] ?? '').toString());
        if (parsed == null) continue;
        days.add(AppDownloadDay(
          parsed,
          (d['count'] as num?)?.toInt() ?? 0,
          (d['unique'] as num?)?.toInt() ?? 0,
        ));
      }
    }
    return AppDownloadStats(
      windowDays: (m['window_days'] as num?)?.toInt() ?? 30,
      total: (m['total'] as num?)?.toInt() ?? 0,
      uniqueVisitors: (m['unique_visitors'] as num?)?.toInt() ?? 0,
      apk: (m['apk'] as num?)?.toInt() ?? 0,
      aab: (m['aab'] as num?)?.toInt() ?? 0,
      today: (m['today'] as num?)?.toInt() ?? 0,
      allTime: (m['all_time'] as num?)?.toInt() ?? 0,
      bytesServed: (m['bytes_served'] as num?)?.toInt() ?? 0,
      byDay: days,
      bySource: _slices(m['by_source']),
      byPlatform: _slices(m['by_platform']),
      byVersion: _slices(m['by_version']),
      byCountry: _slices(m['by_country']),
    );
  }
}

/// Result of a COA push announcement, for the dashboard's feedback line.
class AppUpdatePushResult {
  const AppUpdatePushResult({required this.ok, this.message});
  final bool ok;
  final String? message;
}

class AppDownloadService {
  final SupabaseClient _client;
  AppDownloadService(this._client);

  Future<AppDownloadVisibility> fetchVisibility() async {
    try {
      final row = await _client
          .from('app_release_config')
          .select('public_download_enabled, public_download_message, latest_build, latest_version')
          .limit(1)
          .maybeSingle();
      if (row == null) return AppDownloadVisibility.unknown;
      return AppDownloadVisibility.fromMap(row);
    } catch (e) {
      debugPrint('app download visibility fetch failed: $e');
      return AppDownloadVisibility.unknown;
    }
  }

  Future<AppDownloadStats> fetchStats({int days = 30}) async {
    final res = await _client
        .rpc('get_apk_download_stats', params: {'p_days': days});
    final map = res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
    return AppDownloadStats.fromMap(map);
  }

  /// COA switch. Returns the new state, or throws with a readable reason.
  Future<AppDownloadVisibility> setVisibility({
    required bool enabled,
    String? message,
  }) async {
    final res = await _client.rpc('set_app_download_visibility', params: {
      'p_enabled': enabled,
      'p_message': message,
    });
    final map = res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
    return AppDownloadVisibility.fromMap(map);
  }

  /// Announces the current release to every user. Staff-only on the server
  /// (`tenantId: '*'` is rejected for non-staff by `push-notifications`).
  Future<AppUpdatePushResult> sendUpdatePush({
    required String title,
    required String body,
  }) async {
    final res = await _client.functions.invoke('push-notifications', body: {
      'action': 'broadcast',
      'tenantId': '*',
      'title': title,
      'body': body,
      'type': 'apk_update',
      'data': {
        'type': 'apk_update',
        'route': '/download',
      },
    });
    final data = res.data;
    if (res.status >= 400) {
      final err = data is Map ? data['error']?.toString() : null;
      return AppUpdatePushResult(
        ok: false,
        message: err ?? 'Push failed (HTTP ${res.status})',
      );
    }
    final sent = data is Map ? (data['sent'] as num?)?.toInt() : null;
    return AppUpdatePushResult(
      ok: true,
      message: sent == null ? 'Announcement sent' : 'Sent to $sent devices',
    );
  }
}

final appDownloadServiceProvider = Provider<AppDownloadService>((ref) {
  return AppDownloadService(Supabase.instance.client);
});

/// Download analytics for the COA dashboard, keyed by window.
final appDownloadStatsProvider =
    FutureProvider.family<AppDownloadStats, int>((ref, days) async {
  return ref.watch(appDownloadServiceProvider).fetchStats(days: days);
});
