import 'dart:convert';
import 'dart:ui' as ui;

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';

/// What this device/browser can actually tell us about itself.
///
/// The login history used to store the literal strings `'Flutter App'` and
/// `'ChurchOnApp/Flutter'`, so the list could only ever show an IP address -
/// and even that was never filled in. This collects the real device facts the
/// platform exposes (model, OS version, app version, screen, timezone, locale,
/// browser user agent on web) as one JSON document.
class DeviceInfoService {
  static Map<String, dynamic>? _cached;

  /// A JSON-encoded snapshot. Cached for the app run (the device does not
  /// change between logins).
  static Future<String> describe() async {
    try {
      final map = _cached ?? await _collect();
      _cached = map;
      return jsonEncode(map);
    } catch (e) {
      debugPrint('DeviceInfoService.describe failed: $e');
      return jsonEncode({'platform': _platformName(), 'note': 'device info unavailable'});
    }
  }

  /// Human one-liner for the `user_agent` column.
  static Future<String> userAgent() async {
    try {
      final map = _cached ?? await _collect();
      _cached = map;
      final app = map['app'] as String? ?? 'ChurchOnApp';
      final version = map['app_version'] as String? ?? '';
      final platform = map['platform'] as String? ?? _platformName();
      final model = map['model'] as String? ?? '';
      final browser = map['browser'] as String? ?? '';
      return [
        version.isEmpty ? app : '$app/$version',
        platform,
        if (model.isNotEmpty) model,
        if (browser.isNotEmpty) browser,
      ].join(' · ');
    } catch (_) {
      return 'ChurchOnApp · ${_platformName()}';
    }
  }

  static String _platformName() {
    if (kIsWeb) return 'web';
    return defaultTargetPlatform.name;
  }

  static Future<Map<String, dynamic>> _collect() async {
    final out = <String, dynamic>{
      'platform': _platformName(),
      'collected_at': DateTime.now().toUtc().toIso8601String(),
    };

    // Screen / display.
    try {
      final view = ui.PlatformDispatcher.instance.implicitView;
      final size = view?.physicalSize;
      final ratio = view?.devicePixelRatio;
      if (size != null && ratio != null && ratio > 0) {
        out['screen'] = '${(size.width / ratio).round()}x${(size.height / ratio).round()}';
        out['pixel_ratio'] = double.parse(ratio.toStringAsFixed(2));
      }
      out['locale'] = ui.PlatformDispatcher.instance.locale.toLanguageTag();
    } catch (e) {
      debugPrint('DeviceInfoService: display info failed: $e');
    }

    // Timezone.
    try {
      final now = DateTime.now();
      out['timezone'] = now.timeZoneName;
      out['timezone_offset_min'] = now.timeZoneOffset.inMinutes;
    } catch (_) {}

    // App version.
    try {
      final pkg = await PackageInfo.fromPlatform();
      out['app'] = pkg.appName.isNotEmpty ? pkg.appName : 'Church On App';
      out['app_version'] = '${pkg.version}+${pkg.buildNumber}';
      out['package'] = pkg.packageName;
    } catch (e) {
      debugPrint('DeviceInfoService: package info failed: $e');
    }

    // Device / OS.
    try {
      final plugin = DeviceInfoPlugin();
      if (kIsWeb) {
        final web = await plugin.webBrowserInfo;
        out['browser'] = web.browserName.name;
        out['browser_version'] = web.appVersion;
        out['os'] = web.platform ?? 'Web';
        out['user_agent'] = web.userAgent;
      } else if (defaultTargetPlatform == TargetPlatform.android) {
        final a = await plugin.androidInfo;
        out['model'] = '${a.manufacturer} ${a.model}'.trim();
        out['brand'] = a.brand;
        out['device'] = a.device;
        out['os'] = 'Android';
        out['os_version'] = '${a.version.release} (SDK ${a.version.sdkInt})';
        out['is_physical_device'] = a.isPhysicalDevice;
      } else if (defaultTargetPlatform == TargetPlatform.iOS) {
        final i = await plugin.iosInfo;
        out['model'] = i.utsname.machine;
        out['os'] = i.systemName;
        out['os_version'] = i.systemVersion;
        out['is_physical_device'] = i.isPhysicalDevice;
      } else if (defaultTargetPlatform == TargetPlatform.windows) {
        final w = await plugin.windowsInfo;
        out['model'] = 'PC';
        out['os'] = 'Windows';
        out['os_version'] = '${w.majorVersion}.${w.minorVersion}.${w.buildNumber}';
        out['cpu_cores'] = w.numberOfCores;
      } else if (defaultTargetPlatform == TargetPlatform.macOS) {
        final m = await plugin.macOsInfo;
        out['model'] = m.model;
        out['os'] = 'macOS';
        out['os_version'] = m.osRelease;
      } else if (defaultTargetPlatform == TargetPlatform.linux) {
        final l = await plugin.linuxInfo;
        out['model'] = l.prettyName;
        out['os'] = 'Linux';
        out['os_version'] = l.version;
      }
    } catch (e) {
      debugPrint('DeviceInfoService: device info failed: $e');
    }

    return out;
  }

  /// Parses a stored snapshot (legacy rows hold plain text like 'Flutter App').
  static Map<String, dynamic> parse(String? raw) {
    if (raw == null || raw.trim().isEmpty) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {
      // Legacy free text - keep it as a label.
    }
    return {'legacy': raw};
  }
}
