import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

/// First-party product analytics.
///
/// Every event lands in `app_events` (RLS: a user inserts only their own rows,
/// only superadmin/COA employees can read), which is what makes "how is this
/// feature actually used?" answerable by the COA team without a third party.
///
/// Design rules:
///  * **Batched** - events are buffered and written in one insert, so tracking a
///    screen does not cost a round trip per tap.
///  * **Bounded** - the queue is capped; analytics never grows without limit.
///  * **Silent** - any failure is swallowed and retried on the next flush.
///  * **Anonymous-safe** - no free-text user content is ever attached; only
///    event names, screen names and small scalar properties.
class AnalyticsService {
  AnalyticsService(this._client);

  final SupabaseClient _client;
  final List<Map<String, dynamic>> _queue = [];

  Timer? _flushTimer;
  String? _sessionId;
  String? _appVersion;
  bool _flushing = false;

  static const int _maxBatch = 200;
  static const int _maxQueued = 500;
  static const Duration _flushAfter = Duration(seconds: 10);

  String get sessionId => _sessionId ??= const Uuid().v4();

  String get _platform {
    if (kIsWeb) return 'web';
    return defaultTargetPlatform.name;
  }

  Future<void> _ensureMeta() async {
    if (_appVersion != null) return;
    try {
      final info = await PackageInfo.fromPlatform();
      _appVersion = '${info.version}+${info.buildNumber}';
    } catch (_) {
      _appVersion = 'unknown';
    }
  }

  /// Records one event. No-op when signed out (the RLS policy requires a user).
  void track(
    String event, {
    String? screen,
    Map<String, dynamic> properties = const {},
    String? tenantId,
    int? durationMs,
  }) {
    final user = _client.auth.currentUser ?? _client.auth.currentSession?.user;
    if (user == null) return;
    if (_queue.length >= _maxQueued) _queue.removeAt(0);
    _queue.add({
      'event': event,
      'user_id': user.id,
      'tenant_id': tenantId ?? user.userMetadata?['tenant_id']?.toString(),
      'properties': properties,
      'session_id': sessionId,
      if (screen != null && screen.isNotEmpty) 'screen': screen,
      if (durationMs != null && durationMs >= 0) 'duration_ms': durationMs,
    });
    _scheduleFlush();
  }

  /// A screen was opened (fired by [AnalyticsRouteObserver] for every route).
  void trackScreen(String screen) => track('screen_view', screen: screen);

  void _scheduleFlush() {
    if (_queue.length >= 20) {
      unawaited(flush());
      return;
    }
    _flushTimer ??= Timer(_flushAfter, () {
      _flushTimer = null;
      unawaited(flush());
    });
  }

  /// Writes the buffered events. Safe to call at any time (also from a
  /// lifecycle pause): overlapping calls are ignored.
  Future<void> flush() async {
    if (_flushing || _queue.isEmpty) return;
    if ((_client.auth.currentUser ?? _client.auth.currentSession?.user) == null) {
      _queue.clear();
      return;
    }

    _flushing = true;
    final batch = _queue.take(_maxBatch).toList();
    try {
      await _ensureMeta();
      await _client.from('app_events').insert([
        for (final e in batch)
          {
            ...e,
            'platform': _platform,
            if (_appVersion != null) 'app_version': _appVersion,
          },
      ]);
      _queue.removeRange(0, batch.length);
    } catch (_) {
      // Keep them queued (bounded) for the next attempt. Analytics must never
      // surface an error to the user.
    } finally {
      _flushing = false;
      if (_queue.isNotEmpty) _scheduleFlush();
    }
  }

  /// Backwards-compatible single-event API used by the payment flow.
  Future<void> logEvent(
    String event, {
    Map<String, dynamic> properties = const {},
    String? tenantId,
  }) async {
    track(event, properties: properties, tenantId: tenantId);
  }
}

final analyticsServiceProvider = Provider<AnalyticsService>((ref) {
  return AnalyticsService(Supabase.instance.client);
});

/// Records every route the navigator opens (and how long it stayed).
///
/// Attached to the GoRouter so "which features are actually used" is answered
/// by the app itself, for every screen, without instrumenting each one.
class AnalyticsRouteObserver extends NavigatorObserver {
  AnalyticsRouteObserver(this._analytics);

  final AnalyticsService _analytics;
  final Map<Route<dynamic>, DateTime> _entered = {};

  static String? _nameOf(Route<dynamic>? route) {
    final name = route?.settings.name;
    if (name != null && name.isNotEmpty) return name;
    return null;
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _entered[route] = DateTime.now();
    final name = _nameOf(route);
    if (name != null) _analytics.trackScreen(name);
    super.didPush(route, previousRoute);
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    _close(oldRoute);
    if (newRoute != null) {
      _entered[newRoute] = DateTime.now();
      final name = _nameOf(newRoute);
      if (name != null) _analytics.trackScreen(name);
    }
    super.didReplace(newRoute: newRoute, oldRoute: oldRoute);
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _close(route);
    super.didPop(route, previousRoute);
  }

  void _close(Route<dynamic>? route) {
    if (route == null) return;
    final entered = _entered.remove(route);
    final name = _nameOf(route);
    if (name == null || entered == null) return;
    _analytics.track(
      'screen_exit',
      screen: name,
      durationMs: DateTime.now().difference(entered).inMilliseconds,
    );
  }
}
