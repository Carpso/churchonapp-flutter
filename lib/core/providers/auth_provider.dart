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
      Object? lastError;
      for (var attempt = 0; attempt < 3; attempt++) {
        if (attempt > 0) {
          await Future<void>.delayed(Duration(milliseconds: 400 * (1 << attempt)));
        }
        if (seq != _recoverySeq) return;
        try {
          await FreshAuthHeader.refreshNow(_client, force: true);
        } catch (e) {
          lastError = e;
        }
        if (_client.auth.currentSession != null) {
          if (seq != _recoverySeq) return;
          _recoveringSession = false;
          state = AuthState(user: _client.auth.currentUser);
          return;
        }
      }

      // The refresh can no longer help (gotrue already cleared the session),
      // so restore the last session we know was good. If its access token is
      // still valid this is instant and offline; otherwise gotrue refreshes it.
      final saved = _lastGoodSession;
      if (saved != null) {
        try {
          await _client.auth.recoverSession(jsonEncode(saved.toJson()));
        } catch (e) {
          lastError ??= e;
        }
      }

      if (seq != _recoverySeq) return;
      _recoveringSession = false;
      if (_client.auth.currentSession != null) {
        state = AuthState(user: _client.auth.currentUser);
        return;
      }
      if (_isRetryableAuthFailure(lastError)) {
        debugPrint(
          '[Auth] session recovery postponed (retryable, staying signed in): $lastError',
        );
        state = state.copyWith(isLoading: false);
        return;
      }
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
      if (authResult.user != null) {
        try {
          final factors = authResult.user?.factors ?? const <Factor>[];
          final requires2fa =
              factors.any((f) => f.status == FactorStatus.verified);
          if (requires2fa) {
            state = AuthState(user: null, isLoading: false, requires2FA: true);
            return;
          }
          final uid = authResult.user!.id;
          final profile = await _client.from('profiles').select('role').eq('id', uid).maybeSingle();
          final role = (profile?['role'] as String? ?? '').toLowerCase();
          if (roleNeedsMfaSetup(role)) {
            state = AuthState(user: authResult.user, isLoading: false, requiresMfaSetup: true);
            return;
          }
        } catch (e) {
          debugPrint('2FA check failed, proceeding without 2FA: $e');
        }
      }

      state = AuthState(user: authResult.user, isLoading: false);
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
      final factors = await _client.auth.mfa.listFactors();
      final totpFactors = factors.totp;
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
/// Fails open on errors to avoid accidental lockout.
final mfaEnrolledProvider = FutureProvider<bool>((ref) async {
  final auth = ref.watch(authProvider);
  if (auth.user == null) return true;

  // GoTrue has NO anonymous form of `/factors`: with no user access token the
  // request goes out bearing the ANON key, and the server answers
  // `403 bad_jwt: invalid claim: missing sub claim`. That produced a red
  // console error on every app start while a session was still recovering
  // (the auth notifier deliberately keeps the user through a transient null
  // session event). Only ask when a real session exists — the next auth
  // emission re-runs this provider.
  final session = Supabase.instance.client.auth.currentSession;
  final token = session?.accessToken ?? '';
  if (token.isEmpty) return true;

  try {
    final factors = await Supabase.instance.client.auth.mfa.listFactors();
    return factors.totp.any((f) => f.status == FactorStatus.verified);
  } on AuthException catch (e) {
    // 401/403 here always means "token not usable yet" (mid-refresh or
    // recovery). Fail open silently instead of logging a scary error.
    if (e.statusCode == '401' || e.statusCode == '403') return true;
    debugPrint('mfaEnrolledProvider check failed (fail-open): $e');
    return true;
  } catch (e) {
    debugPrint('mfaEnrolledProvider check failed (fail-open): $e');
    return true;
  }
});
