import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/providers/auth_provider.dart';

/// Thrown when TOTP enrollment is unavailable — the API replies 422 with code
/// `mfa_totp_enroll_not_enabled`. TOTP IS enabled on this project (dashboard:
/// MFA Enabled, TOTP Enabled, max 10 factors), so this only guards genuine
/// misconfiguration / transient server states; the client surfaces it
/// gracefully instead of leaking an [AuthApiException].
class TotpUnavailableException implements Exception {
  static const String userMessage =
      'Two-factor is not enabled for this project yet — ask an administrator.';
  const TotpUnavailableException();

  @override
  String toString() => userMessage;
}

/// Thrown when the MFA API is called without a usable user session.
///
/// GoTrue has NO anonymous form of `/factors`: with no user access token the
/// request goes out bearing the ANON key and the server answers
/// `403 bad_jwt: invalid claim: missing sub claim`. That is not a user error
/// and not something a retry fixes, so it gets its own type and message
/// instead of a raw [AuthApiException] (or, worse, an enroll attempt that
/// always fails).
class MfaSessionRequiredException implements Exception {
  static const String userMessage =
      'You need to be signed in to manage two-factor authentication.';
  const MfaSessionRequiredException();

  @override
  String toString() => userMessage;
}

/// Two-factor authentication backed by Supabase Auth native MFA.
///
/// The TOTP secret lives ONLY on the Supabase Auth server (enroll/verify/
/// unenroll via the MFA API). Nothing secret is ever stored in `profiles`
/// or derived client-side, so no RLS policy can leak it and no client
/// can forge verification.
class TwoFactorService {
  final SupabaseClient _client;

  TwoFactorService(this._client);

  /// A real user session is required for every `/factors` call. The token can
  /// be mid-refresh (empty) right after start-up or a session recovery, which
  /// is exactly when this used to fire an anon-key request and 403.
  bool get hasSession {
    final token = _client.auth.currentSession?.accessToken ?? '';
    return token.isNotEmpty;
  }

  /// True when the server rejected the call because the bearer token was not
  /// a usable user token (401 expired / 403 missing `sub` claim).
  static bool isSessionError(Object error) {
    if (error is MfaSessionRequiredException) return true;
    return error is AuthApiException &&
        (error.statusCode == '401' || error.statusCode == '403');
  }

  /// Enroll a new TOTP factor. Returns the QR code (SVG data URI) +
  /// raw secret shown once to the user. The factor is not active until
  /// [verifyAndActivate] succeeds.
  Future<AuthMFAEnrollResponse> enroll() async {
    if (!hasSession) throw const MfaSessionRequiredException();
    try {
      return await _client.auth.mfa.enroll(
        factorType: FactorType.totp,
        issuer: 'ChurchOnApp',
      );
    } on AuthApiException catch (e) {
      if (isTotpUnavailableError(e)) throw const TotpUnavailableException();
      if (isSessionError(e)) throw const MfaSessionRequiredException();
      rethrow;
    }
  }

  /// Detects the project-level "TOTP enrollment disabled" response
  /// (`mfa_totp_enroll_not_enabled`, HTTP 422).
  static bool isTotpUnavailableError(Object error) {
    if (error is TotpUnavailableException) return true;
    if (error is AuthApiException) {
      if (error.code == 'mfa_totp_enroll_not_enabled') return true;
      final msg = error.message.toLowerCase();
      if (msg.contains('totp') &&
          (msg.contains('not enabled') || msg.contains('disabled'))) {
        return true;
      }
    }
    final s = error.toString().toLowerCase();
    return s.contains('mfa_totp_enroll_not_enabled') ||
        s.contains('enroll is disabled');
  }

  /// Confirm enrollment (and complete the login challenge when signing in)
  /// with the 6-digit code from the authenticator app. Server-side check.
  Future<void> verifyAndActivate({required String factorId, required String code}) async {
    if (!hasSession) throw const MfaSessionRequiredException();
    await _client.auth.mfa.challengeAndVerify(factorId: factorId, code: code);
  }

  /// Verified TOTP factors read from the locally cached user object.
  ///
  /// Mirrors GoTrue's `listFactors()` result (`factor_type == totp` AND
  /// `status == verified`) WITHOUT its unconditional
  /// `await _client.refreshSession()` — that forced refresh on every auth
  /// emission was the 429 refresh-token storm / freeze (2026-12-30). The
  /// user's `factors` come from the sign-in / refresh / challengeAndVerify
  /// response, which is the same data listFactors() would fetch.
  List<Factor> _verifiedTotpFactors() {
    final user = _client.auth.currentUser;
    if (user == null) return const <Factor>[];
    final factors = user.factors ?? const <Factor>[];
    return factors
        .where(
          (f) =>
              f.factorType == FactorType.totp &&
              f.status == FactorStatus.verified,
        )
        .toList();
  }

  /// Disable 2FA: unenroll all verified totp factors.
  Future<void> disable2fa() async {
    if (!hasSession) throw const MfaSessionRequiredException();
    for (final factor in _verifiedTotpFactors()) {
      await _client.auth.mfa.unenroll(factor.id);
    }
  }

  /// Whether the current user has an active (verified) totp factor.
  Future<bool> is2faEnabled() async {
    // Deliberately NOT `false` when signed out: a false here makes the setup
    // screen try to enroll, which can only ever 403 with the anon key.
    if (!hasSession) throw const MfaSessionRequiredException();
    return _verifiedTotpFactors().isNotEmpty;
  }
}

final twoFactorServiceProvider = Provider((ref) {
  return TwoFactorService(Supabase.instance.client);
});

/// Keyed to the signed-in user id only: watching the whole auth state re-ran
/// this on every token emission (and the old implementation force-refreshed
/// the session on each run).
final is2faEnabledProvider = FutureProvider<bool>((ref) {
  final userId = ref.watch(authProvider.select((s) => s.user?.id));
  if (userId == null) return Future.value(false);
  return ref.watch(twoFactorServiceProvider).is2faEnabled();
});