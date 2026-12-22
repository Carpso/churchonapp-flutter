import 'package:flutter/widgets.dart';
import 'package:go_router/go_router.dart';

/// The destination a visitor was heading to before being asked to sign in.
///
/// Auth screens are reached as `/login?redirect=%2Fregister-church` (and the
/// same for `/signup`). After a successful sign-in the app MUST go back there
/// instead of a hardcoded `/`, otherwise a visitor who tapped "register church"
/// lands in a church home / tenant picker and their form is gone.
///
/// Returns `'/'` when there is no redirect, or when it is not a safe in-app
/// path (never `//host` or an absolute URL).
String authRedirectTarget(BuildContext context) {
  String? raw;
  try {
    raw = GoRouterState.of(context).uri.queryParameters['redirect'];
  } catch (_) {
    // Not mounted under a GoRouter (e.g. a widget test pumping the screen
    // directly) - fall back to the default destination.
    raw = null;
  }
  if (raw == null || raw.isEmpty) return '/';

  var decoded = raw;
  try {
    decoded = Uri.decodeComponent(raw);
  } catch (_) {
    decoded = raw;
  }

  if (!decoded.startsWith('/')) return '/';
  if (decoded.startsWith('//')) return '/';
  // Auth screens themselves would loop.
  final path = Uri.parse(decoded).path;
  if (path == '/login' ||
      path == '/signup' ||
      path == '/splash' ||
      path == '/two-factor-verify' ||
      path == '/two-factor-setup') {
    return '/';
  }
  return decoded;
}

/// [route] with the current redirect carried along, for multi-step auth
/// (password login -> 2FA verify/setup).
String withAuthRedirect(BuildContext context, String route) {
  final target = authRedirectTarget(context);
  if (target == '/') return route;
  return '$route?redirect=${Uri.encodeComponent(target)}';
}
