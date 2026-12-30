import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'dart:convert';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../config/env.dart';
import '../services/fresh_auth_header.dart';
import '../services/device_info_service.dart';
import '../services/tenant_service.dart';

/// Roles that must enroll MFA before using the app.
///
/// ONE source of truth: [AuthNotifier.signIn] and the router's MFA gate both
/// use [roleNeedsMfaSetup]. When they disagreed, an ordinary member who signed
/// in with Google was forced to `/two-factor-setup` and bounced there forever
/// (the "stuck routing to and from" report), while the password flow only
/// protected leadership roles.
const Set<String> kMfaProtectedRoles = {
  'superadmin', 'coa_employee', 'admin', 'pastor', 'bishop', 'apostle',
  'prophet', 'general_secretary', 'general_treasurer', 'treasurer', 'leader',
  'department_leader', 'worship_leader', 'praise_team_leader',
  'assistant_pastor', 'assistant_bishop',
};

/// True when [role] is a protected (leadership / platform staff) role.
bool roleNeedsMfaSetup(String? role) =>
    kMfaProtectedRoles.contains((role ?? '').toLowerCase());


class AuthState {
  final User? user;
  final bool isLoading;
  final String? errorMessage;
  final bool requires2FA;
  final bool requiresMfaSetup;

  AuthState({this.user, this.isLoading = false, this.errorMessage, this.requires2FA = false, this.requiresMfaSetup = false});

  AuthState copyWith({User? user, bool? isLoading, String? errorMessage, bool? requires2FA, bool? requiresMfaSetup}) {
    return AuthState(
      user: user ?? this.user,
      isLoading: isLoading ?? this.isLoading,
      errorMessage: errorMessage ?? this.errorMessage,
      requires2FA: requires2FA ?? this.requires2FA,
      requiresMfaSetup: requiresMfaSetup ?? this.requiresMfaSetup,
    );
  }
}

class AuthNotifier extends Notifier<AuthState> {
  SupabaseClient get _client => Supabase.instance.client;

  bool _recoveringSession = false;

  /// Set by [signOut] so the auth listener never "recovers" a logout the user
  /// actually asked for.
  bool _explicitSignOut = false;

  /// Last session we know was valid. gotrue deletes the session from memory
  /// when a token refresh fails, so this snapshot is the only way back without
  /// a page reload.
  Session? _lastGoodSession;

  /// Bumped per recovery run so a superseded run cannot overwrite newer state.
  int _recoverySeq = 0;

  /// Whether the SDK emitted its first auth event (INITIAL_SESSION) yet.
  bool _sawInitialAuthEvent = false;

  /// Redirect target for OAuth flows.
  /// Web uses the current origin so localhost, pages.dev and custom domains
  /// all round-trip correctly (the origin must be allowed in Supabase Auth).
  /// Mobile uses the app deep link scheme.
  static const String _fallbackWebAuthOrigin = 'https://churchonapp.carpsosolutions.store';
  String get _oauthRedirectTo {
    if (!kIsWeb) return 'io.supabase.churchonapp://login-callback';
    final origin = Uri.base.origin;
    if (origin.startsWith('http://') || origin.startsWith('https://')) {
      return origin;
    }
    return _fallbackWebAuthOrigin;
  }

  @override
  AuthState build() {
    try {
      final client = _client;
      _lastGoodSession = client.auth.currentSession;
      client.auth.onAuthStateChange.listen((data) {
        if (data.event == AuthChangeEvent.initialSession) {
          _sawInitialAuthEvent = true;
        }
        if (data.session != null) {
          _lastGoodSession = data.session;
          _explicitSignOut = false;
        }
        // A logout the user asked for is final.
        if (_explicitSignOut) {
          state = AuthState(user: null, isLoading: false);
          return;
        }
        // On web, ignore null-session events during the initial restore window
        // so a late-arriving INITIAL_SESSION (with null) doesn't log the user out.
        if (kIsWeb &&
            data.session == null &&
            state.isLoading &&
            !_recoveringSession &&
            !_sawInitialAuthEvent) {
          return;
        }
        // Mid-session loss (rate-limited token refresh 429, network blip, or a
        // refresh token rotated by another tab): gotrue has ALREADY dropped the
        // session from memory by the time this event fires. Do not drop the
        // signed-in user with it — recover, and only sign out when the server
        // says the token is definitively invalid. Dropping the user here is the
        // "it keeps logging me out" report.
        if (data.session == null && state.user != null) {
          _startSessionRecovery();
          return;
        }
        state = state.copyWith(
          user: data.session?.user,
          isLoading: false,
          requires2FA: data.session == null ? false : state.requires2FA,
          requiresMfaSetup: data.session == null ? false : state.requiresMfaSetup,
        );
      });

      // On web, the persisted session is restored asynchronously from
      // localStorage. Block briefly so the router never sees a false "null
      // user" on a page refresh (which logged users out on every reload).
      if (kIsWeb) {
        Future(() async {
          try {
            // Wait for the SDK's own restore: a session appearing in
            // currentSession, or the first auth event saying there is none.
            // Bounded (8 s) so a genuinely signed-out visitor is never stuck.
            for (int i = 0; i < 80; i++) {
              await Future<void>.delayed(const Duration(milliseconds: 100));
              final u = client.auth.currentUser;
              if (u != null) {
                state = AuthState(user: u, isLoading: false);
                return;
              }
              if (_sawInitialAuthEvent && client.auth.currentSession == null) {
                break;
              }
            }
            // Re-read right before publishing: a sign-in may have landed while
            // the last iteration was finishing.
            //
            // NEVER clobber a session the auth listener already restored. This
            // poll runs for up to 8 s and used to overwrite a good state with
            // `user: null`, which the router answers by bouncing Home -> landing
            // -> Home (the "blinking back and forth" report).
            if (state.user == null) {
              state = AuthState(user: client.auth.currentUser, isLoading: false);
            } else {
              state = state.copyWith(isLoading: false);
            }
          } catch (e) {
            debugPrint('Web session restore failed: $e');
            if (state.user == null) {
              state = AuthState(user: client.auth.currentUser, isLoading: false);
            } else {
              state = state.copyWith(isLoading: false);
            }
          }
        });
        return AuthState(isLoading: true, user: null);
      }

      // Mobile: session is synchronous from secure storage.
      if ((client.auth.currentUser ?? client.auth.currentSession?.user) == null) {
        Future(() async {
          await Future<void>.delayed(const Duration(seconds: 2));
          state = AuthState(user: client.auth.currentUser);
        });
        return AuthState(isLoading: true, user: null);
      }
      return AuthState(user: client.auth.currentUser);
    } catch (e) {
      debugPrint("AuthNotifier build error: $e");
      return AuthState(user: null);
    }
  }

  /// Keeps a signed-in user signed in after the SDK dropped the session.
  ///
  /// gotrue removes the session from memory whenever a refresh fails for a
  /// non-retryable reason (a 429 rate limit counts), and only a page reload
  /// restores it from storage. That is why users "keep being logged out".
  /// This retries the refresh, falls back to restoring the last known good
  /// session, and decides on evidence:
  ///   * session restored       -> stay signed in
  ///   * rate limit / network   -> stay signed in (nothing proves the token is
  ///                              dead, and the persisted session survives)
  ///   * token rejected (400/401) -> sign out for real
  void _startSessionRecovery() {
    if (_recoveringSession) return;
    _recoveringSession = true;
    final seq = ++_recoverySeq;
    // Deliberately does NOT set isLoading: the user is still signed in while we
    // retry, and the router treats isLoading as "go to the splash screen"
    // (mobile), which is a visible blink for what is usually a silent refresh.
    Future(() async {
      // 1) If the last known-good session's access token is still valid,
      // recoverSession restores it locally WITHOUT any network call (and
      // therefore cannot re-hit a 429).
      final saved = _lastGoodSession;
      if (saved != null && !saved.isExpired) {
        try {
          await _client.auth.recoverSession(jsonEncode(saved.toJson()));
        } catch (e) {
          debugPrint('[Auth] local session restore failed: $e');
        }
        if (seq != _recoverySeq) return;
        if (_client.auth.currentSession != null) {
          _recoveringSession = false;
          state = AuthState(user: _client.auth.currentUser);
          return;
        }
      }

      // 2) ONE guarded refresh. FreshAuthHeader shares a single in-flight
      // call and refuses to issue ANY refresh while a failure/rate-limit
      // cooldown is active — recovery used to fire up to 3 forced refreshes
      // with sub-second backoff, which is exactly what turned a mid-refresh
      // null event into the 429 refresh storm ("auth endpoint unreachable" /
      // frozen tab). Never again: one attempt, distributed via the helper.
      Object? lastError;
      try {
        await FreshAuthHeader.refreshNow(_client, force: true);
      } catch (e) {
        lastError = e;
      }
      if (seq != _recoverySeq) return;
      if (_client.auth.currentSession != null) {
        _recoveringSession = false;
        state = AuthState(user: _client.auth.currentUser);
        return;
      }

      // 3) Transient failure (rate limit / network / 5xx): stay signed in
      // and schedule ONE delayed retry after the cooldown. _recoveringSession
      // stays true during the wait so overlapping null-session events cannot
      // start parallel recovery loops.
      if (_isRetryableAuthFailure(lastError)) {
        final cooldown = FreshAuthHeader.cooldownRemaining ??
            (FreshAuthHeader.isRateLimitError(lastError)
                ? const Duration(seconds: 60)
                : const Duration(seconds: 15));
        debugPrint(
          '[Auth] session recovery postponed (${cooldown.inSeconds}s, staying signed in): $lastError',
        );
        state = state.copyWith(isLoading: false);
        Future.delayed(cooldown, () {
          _recoveringSession = false;
          if (seq != _recoverySeq || _explicitSignOut) return;
          if (_client.auth.currentSession != null) return;
          if (state.user == null) return;
          _startSessionRecovery();
        });
        return;
      }

      // 4) Definitive rejection (bad/expired refresh token): sign out.
      _recoveringSession = false;
      state = AuthState(user: null, isLoading: false);
    });
  }

  /// True when [error] does NOT prove the refresh token is invalid.
  static bool _isRetryableAuthFailure(Object? error) {
    if (error == null) return true;
    if (error is AuthRetryableFetchException) return true;
    if (error is AuthApiException) {
      final status = error.statusCode ?? '';
      if (status == '429' || status.startsWith('5')) return true;
      final code = (error.code ?? '').toLowerCase();
      if (code.contains('rate') || code.contains('timeout')) return true;
      return false;
    }
    if (error is AuthSessionMissingException) return false;
    final msg = error.toString().toLowerCase();
    return msg.contains('429') ||
        msg.contains('rate limit') ||
        msg.contains('timeout') ||
        msg.contains('socket') ||
        msg.contains('network') ||
        msg.contains('failed host lookup') ||
        msg.contains('clientexception');
  }

  Future<void> signIn(String email, String password) async {
    _explicitSignOut = false;
    state = AuthState(user: state.user, isLoading: true, errorMessage: null);

    try {
      final authResult = await _client.auth.signInWithPassword(email: email, password: password);
      // A fresh credential sign-in gets a brand-new session: clear any
      // failure cooldown left by the previous session's rate limit.
      FreshAuthHeader.reset();

      try {
        final uid = (_client.auth.currentUser ?? _client.auth.currentSession?.user)?.id;
        if (uid != null) {
          await _client.from('login_history').insert({
            'user_id': uid,
            'status': 'success',
            'device_info': await DeviceInfoService.describe(),
            'user_agent': await DeviceInfoService.userAgent(),
          });
        }
      } catch (logErr) {
        debugPrint('Failed to log login history: $logErr');
      }

      // Check if 2FA is enabled (server-side factor check) - if so, do NOT
      // set user yet; the session is at AAL1 until the code is verified.
      // Admin/leader roles must enroll MFA (protected accounts).
      final signedInUser = authResult.user;
      if (signedInUser != null) {
        try {
          final factors = signedInUser.factors ?? const <Factor>[];
          final requires2fa =
              factors.any((f) => f.status == FactorStatus.verified);
          if (requires2fa) {
            state = AuthState(user: null, isLoading: false, requires2FA: true);
            return;
          }
          final profile = await _client
              .from('profiles')
              .select('role')
              .eq('id', signedInUser.id)
              .maybeSingle();
          final role = (profile?['role'] as String? ?? '').toLowerCase();
          if (roleNeedsMfaSetup(role)) {
            state = AuthState(
                user: signedInUser, isLoading: false, requiresMfaSetup: true);
            return;
          }
        } catch (e) {
          debugPrint('2FA check failed, proceeding without 2FA: $e');
        }
      }

      state = AuthState(user: signedInUser, isLoading: false);
    } catch (e) {
      var message = _friendlyAuthError(e);
      state = AuthState(user: state.user, isLoading: false, errorMessage: message);
      rethrow;
    }
  }

  static String _friendlyAuthError(Object e) {
    final msg = e.toString();
    final lower = msg.toLowerCase();
    if (lower.contains('invalid login credentials') || lower.contains('invalid_credentials')) {
      return 'Wrong email or password. Please check and try again.';
    }
    if (lower.contains('email not confirmed')) {
      return 'Please confirm your email address first, then sign in.';
    }
    if (lower.contains('rate limit') || lower.contains('too many')) {
      return 'Too many attempts. Please wait a minute and try again.';
    }
    if (e is AuthException && e.message.isNotEmpty) {
      return e.message;
    }
    return msg;
  }

  Future<void> signInWithGoogle() async {
    _explicitSignOut = false;
    state = AuthState(user: state.user, isLoading: true, errorMessage: null);
    try {
      // The web plugin's deprecated signIn flow can produce a blank popup and
      // does not reliably return an ID token. Supabase owns the web OAuth
      // redirect and PKCE callback, so use it directly on web.
      if (kIsWeb) {
        final started = await _client.auth.signInWithOAuth(
          OAuthProvider.google,
          redirectTo: '$_oauthRedirectTo/auth/callback',
        );
        if (!started) {
          state = AuthState(
            user: state.user,
            isLoading: false,
            errorMessage:
                'Google sign-in could not be started. Please try again.',
          );
        }
        // On success deliberately keep isLoading=true: the browser is
        // navigating to Google. Clearing it here made the button flash back to
        // idle mid-redirect (part of the "stuck routing to and from" report).
        return;
      }

      final rawClientId = Env.googleWebClientId.trim();
      final webClientId = rawClientId.isNotEmpty ? rawClientId : null;
      final googleSignIn = GoogleSignIn(serverClientId: webClientId);

      GoogleSignInAccount? googleUser;
      try {
        googleUser = await googleSignIn.signIn();
      } catch (nativeError) {
        // Plugin missing/Play services unavailable: fall back to the system
        // browser OAuth flow instead of leaving the user on a dead button.
        debugPrint(
            'Native Google Sign-In failed: $nativeError. Falling back to OAuth redirect.');
        await _client.auth.signInWithOAuth(
          OAuthProvider.google,
          redirectTo: _oauthRedirectTo,
        );
        return;
      }
      if (googleUser == null) {
        // The user dismissed the account picker.
        state = AuthState(user: state.user, isLoading: false);
        return;
      }

      final googleAuth = await googleUser.authentication;
      final idToken = googleAuth.idToken;
      final accessToken = googleAuth.accessToken;
      if (idToken == null) {
        await _client.auth.signInWithOAuth(
          OAuthProvider.google,
          redirectTo: _oauthRedirectTo,
        );
        return;
      }

      final response = await _client.auth.signInWithIdToken(
        provider: OAuthProvider.google,
        idToken: idToken,
        accessToken: accessToken,
      );
      FreshAuthHeader.reset();
      state = AuthState(user: response.user ?? state.user, isLoading: false);

      try {
        final uid = (_client.auth.currentUser ?? _client.auth.currentSession?.user)?.id;
        if (uid != null) {
          await _client.from('login_history').insert({
            'user_id': uid,
            'status': 'success',
            'device_info': await DeviceInfoService.describe(),
            'user_agent': '${await DeviceInfoService.userAgent()} · Google sign-in',
          });
        }
      } catch (logErr) {
        debugPrint('Failed to log login history: $logErr');
      }
    } catch (e) {
      state = AuthState(
          user: state.user,
          isLoading: false,
          errorMessage: _friendlyAuthError(e));
      rethrow;
    }
  }

  Future<void> signUp(String email, String password, String name) async {
    state = AuthState(user: state.user, isLoading: true, errorMessage: null);
    try {
      await _client.auth.signUp(
        email: email,
        password: password,
        data: {'full_name': name},
        emailRedirectTo: kIsWeb ? '$_oauthRedirectTo/reset-password' : null,
      );
    } catch (e) {
      state = AuthState(user: state.user, isLoading: false, errorMessage: e.toString());
      rethrow;
    } finally {
      state = AuthState(user: state.user, isLoading: false);
    }
  }

  Future<bool> complete2FA(String code) async {
    try {
      state = state.copyWith(isLoading: true);
      // Read the verified factors straight off the current user instead of
      // `mfa.listFactors()`: GoTrue 2.22's listFactors() force-refreshes the
      // session first, which during a rate limit is another 429. The user
      // object already carries `factors` from the sign-in / refresh response
      // (the same data listFactors() would return after its refresh).
      final factors = _client.auth.currentUser?.factors ?? const <Factor>[];
      final totpFactors = factors
          .where((f) =>
              f.factorType == FactorType.totp &&
              f.status == FactorStatus.verified)
          .toList();
      if (totpFactors.isEmpty) {
        state = state.copyWith(isLoading: false, errorMessage: "No 2FA factors found");
        return false;
      }
      final totpFactor = totpFactors.first;
      await _client.auth.mfa.challengeAndVerify(
        factorId: totpFactor.id,
        code: code,
      );
      state = state.copyWith(isLoading: false, requires2FA: false);
      return true;
    } catch (e) {
      state = state.copyWith(isLoading: false, errorMessage: e.toString());
      return false;
    }
  }

  Future<void> signOut() async {
    // A logout the user asked for must win over any in-flight recovery.
    _explicitSignOut = true;
    _recoverySeq++;
    _recoveringSession = false;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('remember_me');
    await prefs.remove('remembered_email');
    
    // Clear current tenant context to prevent data leakage on next login
    await ref.read(currentTenantProvider.notifier).setTenant(null);
    
    await _client.auth.signOut();
    if (!kIsWeb) await GoogleSignIn().signOut();
  }
}

final authProvider = NotifierProvider<AuthNotifier, AuthState>(() {
  return AuthNotifier();
});

/// True when the signed-in user has at least one verified MFA factor.
/// Fails open (returns true) when there is no usable session yet.
///
/// ROOT CAUSE FIX (2026-12-30) — the freeze / 429 refresh storm:
/// this provider used to `ref.watch(authProvider)` (the WHOLE state) and call
/// GoTrue's `mfa.listFactors()`, which in GoTrue 2.22 unconditionally awaits
/// `_client.refreshSession()` BEFORE returning `currentUser.factors`
/// (`gotrue_mfa_api.dart:162-165`). Every auth state emission (token refresh,
/// session recovery, `listFactors()` itself) rebuilt this provider → forced a
/// `POST /auth/v1/token?grant_type=refresh_token` → emitted another auth event
/// → rebuilt again → infinite refresh loop → HTTP 429 `over_request_rate_limit`
/// → the router's `_RouterRefresh` listener fired `GoRouter.refresh()` on each
/// recomputation, saturating the tab until it froze.
///
/// Now:
///  * watches ONLY the signed-in user id (`select`), so tenant switches,
///    navigation, token refreshes and other auth-state flags NEVER recompute it;
///  * reads `currentUser.factors` locally — the exact same list `listFactors()`
///    returns, WITHOUT the forced session refresh;
///  * is cached by Riverpod per watched user id until the id changes or it is
///    explicitly invalidated via `ref.invalidate(mfaEnrolledProvider)` after
///    MFA enrollment/verification (which reads the freshly updated local
///    factors saved by `challengeAndVerify`).
final mfaEnrolledProvider = FutureProvider<bool>((ref) async {
  final userId = ref.watch(authProvider.select((s) => s.user?.id));
  if (userId == null) return true;

  // GoTrue has NO anonymous form of `/factors`: with no user access token the
  // request would go out bearing the ANON key and answer `403 bad_jwt`. Only
  // evaluate when a real session exists; the user-id watch re-runs once the
  // session lands. This is a LOCAL read only — no network, no refresh. The
  // provider itself caches the answer per signed-in user id until the id
  // changes or it is explicitly invalidated (after MFA enrollment changes).
  final client = Supabase.instance.client;
  final session = client.auth.currentSession;
  final token = session?.accessToken ?? '';
  if (session == null || token.isEmpty) return true;

  try {
    final user = client.auth.currentUser ?? session.user;
    final factors = user.factors ?? const <Factor>[];
    return factors.any(
      (f) =>
          f.factorType == FactorType.totp &&
          f.status == FactorStatus.verified,
    );
  } catch (e) {
    // Local read can only fail on a malformed user object; fail open.
    debugPrint('mfaEnrolledProvider check failed (fail-open): $e');
    return true;
  }
});
