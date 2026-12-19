import 'package:church_on_app/core/config/env.dart';
import 'package:flutter/foundation.dart' show kIsWeb;

/// Single source of truth for the public Android download links.
///
/// The APK lives in the PRIVATE R2 bucket `choa-app-builds`. Nothing links to
/// a raw object URL: every download goes through the download gateway, which
/// mints a short-lived signed URL and records analytics.
///
/// On the website the link is same-origin (`/download/android`, a Cloudflare
/// Pages Function that proxies the gateway and forwards the real visitor IP
/// and edge country). On any other platform (or if the origin is not an http
/// origin, e.g. a mobile landing screen) it falls back to the gateway Edge
/// Function directly.
class AppDownload {
  const AppDownload._();

  /// Latest APK download URL. [source] tags where the click came from
  /// (`landing`, `update`, `footer`, ...) so analytics can break downloads
  /// down by placement.
  static String apk({String source = 'landing'}) {
    final clean = _cleanSource(source);
    if (kIsWeb) {
      final origin = Uri.base.origin;
      if (origin.startsWith('http') && origin != 'null') {
        return '$origin/download/android?src=$clean';
      }
    }
    final base = Env.supabaseBase;
    return '$base/functions/v1/app-download?kind=apk&source=$clean';
  }

  /// Latest AAB (Google Play upload bundle). Internal/testing only — never
  /// linked from the public site.
  static String aab({String source = 'internal'}) {
    final clean = _cleanSource(source);
    if (kIsWeb) {
      final origin = Uri.base.origin;
      if (origin.startsWith('http') && origin != 'null') {
        return '$origin/download/appbundle?src=$clean';
      }
    }
    final base = Env.supabaseBase;
    return '$base/functions/v1/app-download?kind=aab&source=$clean';
  }

  static String _cleanSource(String raw) {
    final cleaned = raw.toLowerCase().replaceAll(RegExp(r'[^a-z0-9_-]+'), '-');
    final trimmed = cleaned.replaceAll(RegExp(r'^-+|-+$'), '');
    return trimmed.isEmpty ? 'direct' : trimmed;
  }
}
