import 'package:church_on_app/core/config/env.dart';
import 'package:flutter/foundation.dart' show kIsWeb, debugPrint;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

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

/// Whether COA currently allows the PUBLIC APK download, plus the optional
/// message shown while it is paused.
///
/// Read from `app_release_config` (public SELECT policy) so the unauthenticated
/// landing page can honour it. Flipped by staff through
/// `set_app_download_visibility` in the App Downloads console.
class AppDownloadVisibility {
  const AppDownloadVisibility({
    this.enabled = true,
    this.message,
    this.latestBuild,
    this.latestVersion,
  });

  final bool enabled;
  final String? message;
  final int? latestBuild;
  final String? latestVersion;

  static const AppDownloadVisibility unknown = AppDownloadVisibility();

  factory AppDownloadVisibility.fromMap(Map<String, dynamic> m) {
    return AppDownloadVisibility(
      enabled: m['public_download_enabled'] != false,
      message: (m['public_download_message'] as String?)?.trim(),
      latestBuild: (m['latest_build'] as num?)?.toInt(),
      latestVersion: m['latest_version']?.toString(),
    );
  }
}

/// Fails OPEN (enabled) while loading or on error: a network blip must not
/// remove the download button from the website.
final appDownloadVisibilityProvider =
    FutureProvider<AppDownloadVisibility>((ref) async {
  try {
    final row = await Supabase.instance.client
        .from('app_release_config')
        .select(
          'public_download_enabled, public_download_message, latest_build, latest_version',
        )
        .limit(1)
        .maybeSingle();
    if (row == null) return AppDownloadVisibility.unknown;
    return AppDownloadVisibility.fromMap(row);
  } catch (e) {
    debugPrint('app download visibility fetch failed (defaulting to visible): $e');
    return AppDownloadVisibility.unknown;
  }
});
