import 'package:universal_io/io.dart';
import 'dart:developer';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:device_info_plus/device_info_plus.dart';

class UserSession {
  final String id;
  final String userId;
  final String? deviceName;
  final String? deviceInfo;
  final String? ipAddress;
  final DateTime lastActiveAt;
  final DateTime createdAt;
  final bool isActive;
  final bool isCurrentSession;

  UserSession({
    required this.id,
    required this.userId,
    this.deviceName,
    this.deviceInfo,
    this.ipAddress,
    required this.lastActiveAt,
    required this.createdAt,
    required this.isActive,
    this.isCurrentSession = false,
  });

  factory UserSession.fromMap(Map<String, dynamic> map, {String? currentSessionId}) => UserSession(
    id: map['id']?.toString() ?? '',
    userId: map['user_id']?.toString() ?? '',
    deviceName: map['device_name']?.toString(),
    deviceInfo: map['device_info']?.toString() ?? map['user_agent']?.toString(),
    ipAddress: map['ip_address']?.toString() ?? map['ip']?.toString(),
    lastActiveAt: DateTime.tryParse(map['last_active_at']?.toString() ?? map['updated_at']?.toString() ?? '') ?? DateTime.now(),
    createdAt: DateTime.tryParse(map['created_at']?.toString() ?? '') ?? DateTime.now(),
    isActive: map['is_active'] == true || map['aal'] != null,
    isCurrentSession: map['is_current'] == true || (currentSessionId != null && map['id']?.toString() == currentSessionId),
  );
}

class SessionService {
  final SupabaseClient _client;
  final DeviceInfoPlugin _deviceInfo = DeviceInfoPlugin();
  String? _currentSessionId;

  SessionService(this._client);

  Future<String> _getDeviceName() async {
    try {
      if (kIsWeb) {
        final info = await _deviceInfo.webBrowserInfo;
        return '${info.browserName.name} on Web';
      } else if (Platform.isAndroid) {
        final info = await _deviceInfo.androidInfo;
        return '${info.brand} ${info.model}';
      } else if (Platform.isIOS) {
        final info = await _deviceInfo.iosInfo;
        return '${info.name} (${info.model})';
      } else if (Platform.isMacOS) {
        final info = await _deviceInfo.macOsInfo;
        return '${info.model} (macOS ${info.majorVersion}.${info.minorVersion})';
      } else if (Platform.isWindows) {
        final info = await _deviceInfo.windowsInfo;
        return 'Windows ${info.buildNumber}';
      } else if (Platform.isLinux) {
        final info = await _deviceInfo.linuxInfo;
        return '${info.name} (${info.version})';
      }
    } catch (e) {
      log('Error getting device name: $e');
    }
    return 'Unknown Device';
  }

  Future<String> _getDeviceInfo() async {
    try {
      if (kIsWeb) {
        final info = await _deviceInfo.webBrowserInfo;
        return info.userAgent ?? 'Web browser';
      } else if (Platform.isAndroid) {
        final info = await _deviceInfo.androidInfo;
        return 'Android ${info.version.release} | ${info.brand} ${info.model} | SDK ${info.version.sdkInt}';
      } else if (Platform.isIOS) {
        final info = await _deviceInfo.iosInfo;
        return 'iOS ${info.systemVersion} | ${info.name} ${info.model}';
      } else if (Platform.isMacOS) {
        final info = await _deviceInfo.macOsInfo;
        return 'macOS ${info.majorVersion}.${info.minorVersion}.${info.patchVersion} | ${info.model}';
      } else if (Platform.isWindows) {
        final info = await _deviceInfo.windowsInfo;
        return 'Windows ${info.buildNumber} | ${info.productName}';
      } else if (Platform.isLinux) {
        final info = await _deviceInfo.linuxInfo;
        return '${info.name} ${info.version}';
      }
    } catch (e) {
      log('Error getting device info: $e');
    }
    return Platform.operatingSystem;
  }

  /// Best-effort local session record (legacy table). Never throws.
  Future<void> recordSession({String? ipAddress}) async {
    final user = _client.auth.currentUser ?? _client.auth.currentSession?.user;
    if (user == null) return;
    try {
      final deviceName = await _getDeviceName();
      final deviceInfo = await _getDeviceInfo();
      final existingSession = await _client
          .from('user_sessions')
          .select('id')
          .eq('user_id', user.id)
          .eq('device_name', deviceName)
          .maybeSingle();
      if (existingSession != null) {
        await _client.from('user_sessions').update({
          'device_info': deviceInfo,
          'ip_address': ipAddress,
          'last_active_at': DateTime.now().toIso8601String(),
          'is_active': true,
        }).eq('id', existingSession['id']);
        _currentSessionId = existingSession['id']?.toString();
      } else {
        final res = await _client.from('user_sessions').insert({
          'user_id': user.id,
          'device_name': deviceName,
          'device_info': deviceInfo,
          'ip_address': ipAddress,
          'is_active': true,
        }).select('id').single();
        _currentSessionId = res['id']?.toString();
      }
    } catch (e) {
      log('Error recording session: $e');
    }
  }

  Future<void> pingSession() async {
    if (_currentSessionId == null) return;
    try {
      await _client.from('user_sessions').update({'last_active_at': DateTime.now().toIso8601String()}).eq('id', _currentSessionId!);
    } catch (_) {}
  }

  Future<void> logoutSession(String sessionId) async {
    // Prefer real auth-session revoke via Edge Function.
    try {
      final res = await _client.functions.invoke('manage-sessions', body: {'action': 'revoke', 'session_id': sessionId});
      final data = res.data;
      if (data is Map && data['error'] != null) throw Exception(data['error']);
      return;
    } catch (e) {
      log('manage-sessions revoke failed, falling back to user_sessions: $e');
    }
    await _client.from('user_sessions').update({
      'is_active': false,
      'last_active_at': DateTime.now().toIso8601String(),
    }).eq('id', sessionId);
  }

  Future<void> logoutOtherSessions() async {
    final user = _client.auth.currentUser ?? _client.auth.currentSession?.user;
    if (user == null) return;
    try {
      final res = await _client.functions.invoke('manage-sessions', body: {'action': 'revoke_others'});
      final data = res.data;
      if (data is Map && data['error'] != null) throw Exception(data['error']);
      return;
    } catch (e) {
      log('manage-sessions revoke_others failed, falling back: $e');
    }
    if (_currentSessionId == null) return;
    await _client.from('user_sessions')
        .update({'is_active': false, 'last_active_at': DateTime.now().toIso8601String()})
        .eq('user_id', user.id)
        .neq('id', _currentSessionId!);
  }

  Future<void> logoutAllSessions() async {
    final user = _client.auth.currentUser ?? _client.auth.currentSession?.user;
    if (user == null) return;
    try {
      await _client.functions.invoke('manage-sessions', body: {'action': 'revoke_others', 'keep_session_id': ''});
    } catch (_) {}
    try {
      await _client.from('user_sessions')
          .update({'is_active': false, 'last_active_at': DateTime.now().toIso8601String()})
          .eq('user_id', user.id)
          .eq('is_active', true);
    } catch (_) {}
    _currentSessionId = null;
  }

  // Returns a best-effort stream; real source is getAllSessions() via edge fn.
  Stream<List<UserSession>> getActiveSessions() async* {
    yield await getAllSessions();
  }

  Future<List<UserSession>> getAllSessions({String? userId}) async {
    final targetUserId = userId ?? (_client.auth.currentUser ?? _client.auth.currentSession?.user)?.id;
    if (targetUserId == null) return [];

    // Prefer real auth sessions from edge function.
    try {
      final res = await _client.functions.invoke('manage-sessions', body: {'action': 'list'});
      final data = res.data;
      if (data is Map && data['sessions'] is List) {
        final sessions = (data['sessions'] as List).map((m) {
          final map = Map<String, dynamic>.from(m as Map);
          map['is_active'] = true;
          map['last_active_at'] = map['updated_at'] ?? map['created_at'];
          map['device_name'] = _friendlyUserAgent(map['user_agent']?.toString());
          map['device_info'] = map['user_agent']?.toString();
          return UserSession.fromMap(map, currentSessionId: _currentSessionId);
        }).toList();
        sessions.sort((a, b) => b.lastActiveAt.compareTo(a.lastActiveAt));
        if (sessions.isNotEmpty) return sessions;
      }
    } catch (e) {
      log('manage-sessions list failed, falling back to user_sessions: $e');
    }

    try {
      final data = await _client
          .from('user_sessions')
          .select()
          .eq('user_id', targetUserId)
          .order('last_active_at', ascending: false);
      return data.map((map) => UserSession.fromMap(map, currentSessionId: _currentSessionId)).toList();
    } catch (e) {
      log('user_sessions fallback failed: $e');
      return [];
    }
  }

  String _friendlyUserAgent(String? ua) {
    if (ua == null || ua.isEmpty) return 'Unknown device';
    final s = ua.toLowerCase();
    String os = 'Device';
    if (s.contains('android')) {
      os = 'Android';
    } else if (s.contains('iphone') || s.contains('ipad') || s.contains('ios')) {
      os = 'iOS';
    } else if (s.contains('windows')) {
      os = 'Windows';
    } else if (s.contains('mac os') || s.contains('macintosh')) {
      os = 'Mac';
    } else if (s.contains('linux')) {
      os = 'Linux';
    }
    String browser = '';
    if (s.contains('edg/')) {
      browser = 'Edge';
    } else if (s.contains('chrome/')) {
      browser = 'Chrome';
    } else if (s.contains('firefox/')) {
      browser = 'Firefox';
    } else if (s.contains('safari/') && !s.contains('chrome')) {
      browser = 'Safari';
    }
    if (s.contains('dart/') || s.contains('flutter')) return '$os app';
    return browser.isEmpty ? os : '$browser on $os';
  }

  String? get currentSessionId => _currentSessionId;
}

final sessionServiceProvider = Provider((ref) => SessionService(Supabase.instance.client));

final activeSessionsProvider = StreamProvider<List<UserSession>>((ref) {
  return ref.watch(sessionServiceProvider).getActiveSessions();
});
