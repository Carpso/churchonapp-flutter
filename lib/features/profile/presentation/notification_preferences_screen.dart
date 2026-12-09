import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:shimmer/shimmer.dart';
import '../../../core/services/notification_service.dart';

class NotificationPreferencesScreen extends ConsumerStatefulWidget {
  const NotificationPreferencesScreen({super.key});
  @override
  ConsumerState<NotificationPreferencesScreen> createState() => _NotificationPreferencesScreenState();
}

class _NotificationPreferencesScreenState extends ConsumerState<NotificationPreferencesScreen> {
  Map<String, bool> _prefs = {};
  bool _loading = true;
  PermissionStatus? _osPermission;

  static const _channels = [
    // These ids MUST be the real Android channel ids (see
    // core/services/notification_service.dart and channelForType in
    // supabase/functions/push-notifications). The old unprefixed ids could
    // never match a delivered push, so every toggle was a no-op.
    {'id': 'coa_live_stream_v2', 'name': 'Live Services', 'icon': LucideIcons.radio, 'desc': 'Alerts when a service goes live, and when it ends with a recording'},
    {'id': 'coa_announcements_v2', 'name': 'Announcements', 'icon': LucideIcons.megaphone, 'desc': 'Church-wide announcements and alerts'},
    {'id': 'coa_chat_v2', 'name': 'Chat Messages', 'icon': LucideIcons.messageCircle, 'desc': 'Direct messages and group chats'},
    {'id': 'coa_posts_v2', 'name': 'Social Posts', 'icon': LucideIcons.users, 'desc': 'New posts from church community'},
    {'id': 'coa_klips_v2', 'name': 'Klips', 'icon': LucideIcons.video, 'desc': 'New short video uploads'},
    {'id': 'coa_events_v2', 'name': 'Events', 'icon': LucideIcons.calendar, 'desc': 'Event reminders and updates'},
    {'id': 'coa_prayers_v2', 'name': 'Prayers', 'icon': LucideIcons.heart, 'desc': 'Prayer request notifications'},
    {'id': 'coa_testimonies_v2', 'name': 'Testimonies', 'icon': LucideIcons.star, 'desc': 'New testimonies shared'},
    {'id': 'coa_payments_v2', 'name': 'Payments', 'icon': LucideIcons.wallet, 'desc': 'Payment confirmations and receipts'},
    {'id': 'coa_orders_v2', 'name': 'Orders', 'icon': LucideIcons.shoppingBag, 'desc': 'Bookshop and marketplace orders'},
    {'id': 'coa_fasting_v2', 'name': 'Fasting', 'icon': LucideIcons.clock, 'desc': 'Fasting reminders and updates'},
    {'id': 'coa_reminders_v2', 'name': 'Daily Reminders', 'icon': LucideIcons.sun, 'desc': 'Daily Bible study and devotion reminders'},
    {'id': 'coa_quiz_v2', 'name': 'Bible Quiz & Competition', 'icon': LucideIcons.trophy, 'desc': 'PvP challenges, tournament and leaderboard updates'},
    {'id': 'coa_volunteers_v2', 'name': 'Volunteer Roster', 'icon': LucideIcons.users, 'desc': 'Shift assignments and reminders'},
    {'id': 'coa_roles_v2', 'name': 'Roles & Approvals', 'icon': LucideIcons.shieldCheck, 'desc': 'Role changes, approvals and account status'},
    {'id': 'coa_jobs_v2', 'name': 'Jobs', 'icon': LucideIcons.briefcase, 'desc': 'Job posts, applications and updates'},
    {'id': 'coa_rides_v2', 'name': 'Carpso Rides & Deliveries', 'icon': LucideIcons.car, 'desc': 'Ride and delivery status updates'},
    {'id': 'coa_worship_v2', 'name': 'Worship & Setlists', 'icon': LucideIcons.music, 'desc': 'Worship setlists and team updates'},
    // Not an Android channel: weather warnings are a separate alert type.
    {'id': 'weather', 'name': 'Weather', 'icon': LucideIcons.cloudSun, 'desc': 'Weather warnings you asked for (heat, cold, rain, wind)'},
  ];

  @override
  void initState() {
    super.initState();
    _loadPrefs();
    _loadOsPermission();
  }

  Future<void> _loadOsPermission() async {
    try {
      final status = await Permission.notification.status;
      if (mounted) setState(() => _osPermission = status);
    } catch (_) {}
  }

  Future<void> _requestOsPermission() async {
    try {
      final status = await Permission.notification.request();
      if (mounted) setState(() => _osPermission = status);
    } catch (_) {
      await openAppSettings();
    }
  }

  Future<void> _loadPrefs() async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) { setState(() => _loading = false); return; }
    try {
      final data = await Supabase.instance.client
          .from('notification_preferences')
          .select('channel_id, enabled')
          .eq('user_id', user.id);
      final map = <String, bool>{};
      for (final row in data) {
        map[row['channel_id'] as String] = row['enabled'] as bool;
      }
      setState(() { _prefs = map; _loading = false; });
    } catch (e) {
      debugPrint('Failed to load prefs: $e');
      setState(() => _loading = false);
    }
  }

  Future<void> _toggle(String channelId, bool value) async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;
    setState(() => _prefs[channelId] = value);
    try {
      await Supabase.instance.client.from('notification_preferences').upsert({
        'user_id': user.id,
        'channel_id': channelId,
        'enabled': value,
      }, onConflict: 'user_id,channel_id');
      try {
        ref.read(notificationServiceProvider).clearPreferenceCache();
      } catch (_) {}
    } catch (e) {
      debugPrint('Failed to update pref: $e');
      setState(() => _prefs[channelId] = !value);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final user = Supabase.instance.client.auth.currentUser;
    if (_loading) {
      return Scaffold(
      appBar: AppBar(title: const Text('Notification Preferences')),
      body: Shimmer.fromColors(
        baseColor: Colors.grey.shade300,
        highlightColor: Colors.grey.shade100,
        child: const Padding(
          padding: EdgeInsets.all(20),
          child: Column(
            children: [
              SizedBox(width: double.infinity, height: 60, child: DecoratedBox(decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.all(Radius.circular(16))))),
              SizedBox(height: 12),
              SizedBox(width: double.infinity, height: 60, child: DecoratedBox(decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.all(Radius.circular(16))))),
              SizedBox(height: 12),
              SizedBox(width: double.infinity, height: 60, child: DecoratedBox(decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.all(Radius.circular(16))))),
            ],
          ),
        ),
      ),
    );
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Notification Preferences')),
      body: user == null
          ? const Center(child: Text('Sign in to manage notification preferences.'))
          : ListView(
        padding: const EdgeInsets.all(20),
        children: [
          if (_osPermission != null && !_osPermission!.isGranted)
            Container(
              margin: const EdgeInsets.only(bottom: 16),
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.orange.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: Colors.orange.withValues(alpha: 0.3)),
              ),
              child: Row(
                children: [
                  const Icon(LucideIcons.bellOff, color: Colors.orange),
                  const SizedBox(width: 12),
                  const Expanded(child: Text('Device notifications are off. Enable them to receive alerts.', style: TextStyle(fontSize: 13))),
                  TextButton(
                    onPressed: _osPermission!.isPermanentlyDenied ? openAppSettings : _requestOsPermission,
                    child: Text(_osPermission!.isPermanentlyDenied ? 'Settings' : 'Enable'),
                  ),
                ],
              ),
            ),
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              gradient: LinearGradient(colors: [theme.primaryColor, theme.primaryColor.withValues(alpha: 0.7)]),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(LucideIcons.bell, color: Colors.white, size: 28),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('Notification Preferences', style: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold)),
                          const SizedBox(height: 4),
                          Text('Control which notifications you receive', style: TextStyle(color: Colors.white.withValues(alpha: 0.8), fontSize: 13)),
                        ],
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),
          ..._channels.map((ch) => Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: Colors.grey.withValues(alpha: 0.1)),
            ),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: theme.primaryColor.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(ch['icon'] as IconData, color: theme.primaryColor, size: 22),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(ch['name'] as String, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                      Text(ch['desc'] as String, style: const TextStyle(color: Colors.grey, fontSize: 11)),
                    ],
                  ),
                ),
                Switch(
                  value: _prefs[ch['id'] as String] ?? true,
                  onChanged: (v) => _toggle(ch['id'] as String, v),
                  activeThumbColor: theme.primaryColor,
                ),
              ],
            ),
          )),
        ],
      ),
    );
  }
}
