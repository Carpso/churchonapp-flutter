import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:go_router/go_router.dart';
import 'package:church_on_app/core/theme/app_theme.dart';
import '../../admin/data/login_history_service.dart';
import '../../../core/services/device_info_service.dart';

class SecurityScreen extends ConsumerStatefulWidget {
  const SecurityScreen({super.key});

  @override
  ConsumerState<SecurityScreen> createState() => _SecurityScreenState();
}

class _SecurityScreenState extends ConsumerState<SecurityScreen> {
  bool _showLoginHistory = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: AppBar(
        leading: IconButton(icon: Icon(Icons.arrow_back, color: scheme.onSurface), onPressed: () => context.pop()),
        title: Text("Security & Privacy", style: TextStyle(color: scheme.onSurface, fontWeight: FontWeight.bold)),
      ),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          _section(theme, "Two-Factor Authentication", [
            _buildMenu(
              theme,
              LucideIcons.shield,
              "Setup 2FA",
              "Protect your account with TOTP authentication",
              theme.primaryColor,
              () => context.push('/two-factor-setup'),
            ),
          ]),
          const SizedBox(height: 24),
          _section(theme, "Active Sessions", [
            _buildMenu(
              theme,
              LucideIcons.monitor,
              "Manage Active Sessions",
              "View and manage all your active login sessions",
              scheme.info,
              () => context.push('/active-sessions'),
            ),
          ]),
          const SizedBox(height: 24),
          _section(theme, "Login History", [
            _buildMenu(
              theme,
              LucideIcons.clock,
              _showLoginHistory ? "Hide Login History" : "View Login History",
              "Check your recent sign-in activity",
              scheme.neutral,
              () => setState(() => _showLoginHistory = !_showLoginHistory),
            ),
            if (_showLoginHistory) _buildLoginHistoryList(theme),
          ]),
        ],
      ),
    );
  }

  Widget _section(ThemeData theme, String title, List<Widget> children) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 12, left: 4),
          child: Text(title, style: TextStyle(color: theme.primaryColor, fontSize: 12, fontWeight: FontWeight.bold, letterSpacing: 1.5)),
        ),
        ...children,
      ],
    );
  }

  Widget _buildMenu(ThemeData theme, IconData icon, String title, String subtitle, Color color, VoidCallback onTap) {
    final scheme = theme.colorScheme;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: scheme.surface,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: scheme.onSurface.withValues(alpha: 0.05)),
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: color.withValues(alpha: 0.1), shape: BoxShape.circle),
              child: Icon(icon, color: color, size: 20),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title, style: TextStyle(color: scheme.onSurface, fontWeight: FontWeight.bold, fontSize: 14)),
                  Text(subtitle, style: TextStyle(color: scheme.onSurface.withValues(alpha: 0.4), fontSize: 11)),
                ],
              ),
            ),
            Icon(LucideIcons.chevronRight, color: scheme.onSurface.withValues(alpha: 0.2), size: 16),
          ],
        ),
      ),
    );
  }

  Widget _buildInfo(ThemeData theme, String text, Color color) {
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Text(text, style: TextStyle(color: color, fontSize: 13)),
    );
  }

  Widget _buildLoginHistoryList(ThemeData theme) {
    final scheme = theme.colorScheme;
    return FutureBuilder<List<LoginRecord>>(
      future: ref.read(loginHistoryServiceProvider).getLoginHistory(),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return _buildInfo(theme, "Loading...", scheme.onSurface.withValues(alpha: 0.4));
        }
        if (!snapshot.hasData || snapshot.data!.isEmpty) {
          return _buildInfo(theme, "No login history yet", scheme.onSurface.withValues(alpha: 0.4));
        }
        return Column(
          children: snapshot.data!.map((record) {
            final info = DeviceInfoService.parse(record.deviceInfo);
            return Container(
            margin: const EdgeInsets.only(bottom: 6),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: scheme.surface,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: scheme.onSurface.withValues(alpha: 0.05)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(
                      record.status == 'success' ? LucideIcons.checkCircle : LucideIcons.xCircle,
                      color: record.status == 'success' ? scheme.success : scheme.error,
                      size: 14,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _deviceLabel(info),
                        style: TextStyle(
                            color: scheme.onSurface,
                            fontWeight: FontWeight.bold,
                            fontSize: 12),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    Text(_formatDate(record.createdAt),
                        style: TextStyle(color: scheme.onSurface.withValues(alpha: 0.4), fontSize: 10)),
                  ],
                ),
                const SizedBox(height: 4),
                ..._deviceDetails(info, record).map((line) => Padding(
                      padding: const EdgeInsets.only(left: 22, bottom: 2),
                      child: Text(line,
                          style: TextStyle(
                              color: scheme.onSurface.withValues(alpha: 0.55), fontSize: 10.5)),
                    )),
              ],
            ),
          );
          }).toList(),
        );
      },
    );
  }

  /// "Pixel 7 · Android" style label; legacy rows only stored free text.
  String _deviceLabel(Map<String, dynamic> info) {
    final model = (info['model'] ?? '').toString().trim();
    final os = (info['os'] ?? '').toString().trim();
    final legacy = (info['legacy'] ?? '').toString().trim();
    if (model.isEmpty && os.isEmpty) {
      return legacy.isNotEmpty ? legacy : 'Unknown device';
    }
    return [if (model.isNotEmpty) model, if (os.isNotEmpty) os].join(' · ');
  }

  /// Everything the device reported, plus the IP the server saw.
  List<String> _deviceDetails(Map<String, dynamic> info, LoginRecord record) {
    final lines = <String>[];
    final osVersion = (info['os_version'] ?? '').toString().trim();
    if (osVersion.isNotEmpty) lines.add('OS: $osVersion');
    final app = (info['app_version'] ?? '').toString().trim();
    if (app.isNotEmpty) lines.add('App: $app');
    final browser = (info['browser'] ?? '').toString().trim();
    if (browser.isNotEmpty) lines.add('Browser: $browser');
    final screen = (info['screen'] ?? '').toString().trim();
    if (screen.isNotEmpty) lines.add('Screen: $screen');
    final tz = (info['timezone'] ?? '').toString().trim();
    if (tz.isNotEmpty) lines.add('Time zone: $tz');
    final locale = (info['locale'] ?? '').toString().trim();
    if (locale.isNotEmpty) lines.add('Language: $locale');
    lines.add('IP: ${record.ipAddress ?? 'not recorded'}');
    if ((record.userAgent ?? '').isNotEmpty) lines.add(record.userAgent!);
    if ((record.failureReason ?? '').isNotEmpty) lines.add('Reason: ${record.failureReason}');
    return lines;
  }

  String _formatDate(DateTime date) {
    return '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')} ${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
  }
}
