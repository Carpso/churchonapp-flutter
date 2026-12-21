import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Single production path for "fresh bearer token" headers on Edge Function
/// calls (2026-12-09).
///
/// The old per-service copies read `currentSession.accessToken`
/// synchronously — which can be EXPIRED after a web restore — and called
/// `refreshSession()` independently from many components (studio polls,
/// heartbeat, analytics, VOD…). Concurrent refreshes race Supabase Auth's
/// refresh-token rate limit: one tab's 429 rotation can invalidate the
/// session for every other caller → mass 401s → "Member…" names and empty
/// authenticated surfaces. This helper dedupes concurrent refreshes into
/// ONE in-flight call and throttles repeats (20s), so the app can never
/// hammer `grant_type=refresh_token`.
class FreshAuthHeader {
  static Future<void>? _inFlight;
  static DateTime? _lastRefreshAt;
  static const _throttle = Duration(seconds: 20);

  static Future<void> _refreshOnce(SupabaseClient client, {bool force = false}) {
    final last = _lastRefreshAt;
    if (!force &&
        last != null &&
        DateTime.now().difference(last) < _throttle) {
      return Future.value();
    }
    final existing = _inFlight;
    if (existing != null) return existing;
    final future = client.auth.refreshSession().then<void>((_) {
      _lastRefreshAt = DateTime.now();
    }).whenComplete(() => _inFlight = null);
    _inFlight = future;
    return future;
  }

  /// Authorization header with a guaranteed-fresh token, or null when there
  /// is no session at all (callers then fall back to the client's default
  /// apikey-only invocation, which the Edge functions reject as before).
  static Future<Map<String, String>?> headers(SupabaseClient client) async {
    var session = client.auth.currentSession;
    if (session == null) return null;
    if (session.isExpired) {
      try {
        await _refreshOnce(client);
      } catch (e) {
        debugPrint('[Auth] deduped session refresh failed: $e');
      }
      session = client.auth.currentSession;
      if (session == null) return null;
    }
    final token = session.accessToken;
    if (token.isEmpty) return null;
    return {'Authorization': 'Bearer $token'};
  }

  /// Explicit refresh (auth-state recovery path) — same dedupe, but [force]
  /// bypasses the throttle: a recovery attempt that silently no-ops because a
  /// refresh happened 19 s ago is exactly how a recoverable session used to be
  /// declared dead.
  static Future<void> refreshNow(SupabaseClient client, {bool force = false}) =>
      _refreshOnce(client, force: force);
}
