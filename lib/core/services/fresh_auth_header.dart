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
///
/// Failure cooldown (2026-12-30): a FAILED refresh (especially HTTP 429
/// `over_request_rate_limit`) also starts a cooldown — 10 s for generic
/// failures, 60 s for rate limits. During that window NO refresh is issued,
/// not even from `refreshNow(force: true)` (the session-recovery path):
/// `force` may bypass the success throttle but must never re-hit a rate
/// limit that is already active.
class FreshAuthHeader {
  static Future<void>? _inFlight;
  static DateTime? _lastRefreshAt;
  static DateTime? _lastFailureAt;
  static Object? _lastError;
  static bool _lastFailureRateLimited = false;
  static const _throttle = Duration(seconds: 20);
  static const _failureCooldown = Duration(seconds: 10);
  static const _rateLimitCooldown = Duration(seconds: 60);

  /// True when [error] is a Supabase Auth / PostgREST rate limit (HTTP 429).
  static bool isRateLimitError(Object? error) {
    if (error is AuthApiException) {
      if (error.statusCode == '429') return true;
      final code = (error.code ?? '').toLowerCase();
      if (code.contains('rate_limit') || code.contains('rate limit')) {
        return true;
      }
    }
    final msg = error.toString().toLowerCase();
    return msg.contains('429') ||
        msg.contains('rate limit') ||
        msg.contains('over_request_rate_limit');
  }

  /// Time left in the current failure/rate-limit cooldown, or null when a
  /// refresh attempt is allowed again.
  static Duration? get cooldownRemaining {
    final at = _lastFailureAt;
    if (at == null) return null;
    final window =
        _lastFailureRateLimited ? _rateLimitCooldown : _failureCooldown;
    final elapsed = DateTime.now().difference(at);
    if (elapsed >= window) return null;
    return window - elapsed;
  }

  static bool get isCoolingDown => cooldownRemaining != null;

  /// The error that started the current cooldown (null when none).
  static Object? get lastError => _lastError;

  /// Clears cooldown state (e.g. after a successful sign-in with a new
  /// session). Never required for correctness — a new successful refresh
  /// clears it automatically — but keeps a stale 429 from blocking a fresh
  /// login in the same process.
  static void reset() {
    _lastRefreshAt = null;
    _lastFailureAt = null;
    _lastError = null;
    _lastFailureRateLimited = false;
  }

  static Future<void> _refreshOnce(
    SupabaseClient client, {
    bool force = false,
  }) {
    final cooling = cooldownRemaining;
    if (cooling != null) {
      // Never hammer grant_type=refresh_token during a failure/rate-limit
      // window — share the last error instead so callers classify it the
      // same way (retryable rate limit vs dead token).
      final err = _lastError ??
          Exception(
            'Session refresh is cooling down (${cooling.inSeconds}s)',
          );
      return Future.error(err);
    }
    final last = _lastRefreshAt;
    if (!force &&
        last != null &&
        DateTime.now().difference(last) < _throttle) {
      return Future.value();
    }
    final existing = _inFlight;
    if (existing != null) return existing;
    final future = () async {
      try {
        await client.auth.refreshSession();
        _lastRefreshAt = DateTime.now();
        _lastFailureAt = null;
        _lastError = null;
        _lastFailureRateLimited = false;
      } catch (e) {
        _lastFailureAt = DateTime.now();
        _lastError = e;
        _lastFailureRateLimited = isRateLimitError(e);
        rethrow;
      } finally {
        _inFlight = null;
      }
    }();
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
  /// bypasses the success throttle: a recovery attempt that silently no-ops
  /// because a refresh happened 19 s ago is exactly how a recoverable session
  /// used to be declared dead. [force] NEVER bypasses the failure/rate-limit
  /// cooldown.
  static Future<void> refreshNow(SupabaseClient client, {bool force = false}) =>
      _refreshOnce(client, force: force);
}
