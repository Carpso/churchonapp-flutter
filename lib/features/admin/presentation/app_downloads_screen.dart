import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';

import 'package:church_on_app/core/services/app_download.dart';
import 'package:church_on_app/features/admin/data/app_download_service.dart';

/// COA console for the Android download lane.
///
/// Three things in one place:
///   1. the ON/OFF switch for the public APK download on the website
///      (`app_release_config.public_download_enabled`; the gateway refuses
///      every download while it is off)
///   2. download analytics (`app_downloads` via `get_apk_download_stats`)
///   3. the "announce update" push helper (`push-notifications`, type
///      `apk_update`) used to tell members a new build exists
///
/// Staff-only: the RPCs themselves check `is_platform_staff()`.
class AppDownloadsScreen extends ConsumerStatefulWidget {
  const AppDownloadsScreen({super.key});

  @override
  ConsumerState<AppDownloadsScreen> createState() => _AppDownloadsScreenState();
}

class _AppDownloadsScreenState extends ConsumerState<AppDownloadsScreen> {
  int _days = 30;
  AppDownloadVisibility? _visibility;
  bool _loadingVisibility = true;
  bool _saving = false;
  bool _announcing = false;
  bool _enabledDraft = true;
  final TextEditingController _messageCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _loadVisibility();
  }

  @override
  void dispose() {
    _messageCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadVisibility() async {
    setState(() => _loadingVisibility = true);
    final v = await ref.read(appDownloadServiceProvider).fetchVisibility();
    if (!mounted) return;
    setState(() {
      _visibility = v;
      _enabledDraft = v.enabled;
      _messageCtrl.text = v.message ?? '';
      _loadingVisibility = false;
    });
  }

  Future<void> _saveVisibility() async {
    setState(() => _saving = true);
    try {
      final updated = await ref
          .read(appDownloadServiceProvider)
          .setVisibility(enabled: _enabledDraft, message: _messageCtrl.text);
      if (!mounted) return;
      setState(() {
        _visibility = updated;
        _enabledDraft = updated.enabled;
        _messageCtrl.text = updated.message ?? '';
      });
      ref.invalidate(appDownloadVisibilityProvider);
      _toast(updated.enabled
          ? 'Download is now VISIBLE on the website'
          : 'Download is now HIDDEN on the website');
    } catch (e) {
      if (mounted) _toast('Could not save: $e', isError: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _toast(String message, {bool isError = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(message),
      backgroundColor: isError ? Colors.red.shade700 : null,
    ));
  }

  Future<void> _announceUpdate() async {
    final version = _visibility?.latestVersion ?? '1.0.0';
    final build = _visibility?.latestBuild;
    final titleCtrl = TextEditingController(
      text: 'Church On App $version${build != null ? ' (+$build)' : ''} is ready',
    );
    final bodyCtrl = TextEditingController(
      text: 'A new version of Church On App is available. Tap to download the update.',
    );

    final send = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Announce update'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: titleCtrl,
              decoration: const InputDecoration(labelText: 'Title'),
              maxLength: 80,
            ),
            TextField(
              controller: bodyCtrl,
              decoration: const InputDecoration(labelText: 'Message'),
              maxLines: 3,
              maxLength: 200,
            ),
            const SizedBox(height: 4),
            const Text(
              'Sends to every member with notifications enabled.',
              style: TextStyle(fontSize: 11, color: Colors.grey),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Send'),
          ),
        ],
      ),
    );

    if (send == true) {
      setState(() => _announcing = true);
      try {
        final result = await ref.read(appDownloadServiceProvider).sendUpdatePush(
              title: titleCtrl.text.trim().isEmpty
                  ? 'Church On App update available'
                  : titleCtrl.text.trim(),
              body: bodyCtrl.text.trim().isEmpty
                  ? 'A new version of Church On App is available. Tap to download.'
                  : bodyCtrl.text.trim(),
            );
        _toast(result.message ?? (result.ok ? 'Sent' : 'Push failed'),
            isError: !result.ok);
      } catch (e) {
        _toast('Push failed: $e', isError: true);
      } finally {
        if (mounted) setState(() => _announcing = false);
        titleCtrl.dispose();
        bodyCtrl.dispose();
      }
    } else {
      titleCtrl.dispose();
      bodyCtrl.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final statsAsync = ref.watch(appDownloadStatsProvider(_days));

    return Scaffold(
      appBar: AppBar(
        title: const Text('App Downloads'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(LucideIcons.refreshCw, size: 18),
            onPressed: () {
              _loadVisibility();
              ref.invalidate(appDownloadStatsProvider(_days));
            },
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          await _loadVisibility();
          ref.invalidate(appDownloadStatsProvider(_days));
        },
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 60),
          children: [
            _buildSwitchCard(theme),
            const SizedBox(height: 20),
            Row(
              children: [
                Text('DOWNLOADS',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.8,
                      color: theme.colorScheme.primary,
                    )),
                const Spacer(),
                for (final d in const [7, 30, 90])
                  Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: ChoiceChip(
                      label: Text('${d}d'),
                      selected: _days == d,
                      onSelected: (_) => setState(() => _days = d),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 10),
            statsAsync.when(
              loading: () => const Padding(
                padding: EdgeInsets.all(40),
                child: Center(child: CircularProgressIndicator()),
              ),
              error: (e, _) => Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  children: [
                    const Text('Could not load download analytics'),
                    const SizedBox(height: 8),
                    Text('$e', style: const TextStyle(fontSize: 11, color: Colors.grey)),
                    TextButton(
                      onPressed: () => ref.invalidate(appDownloadStatsProvider(_days)),
                      child: const Text('RETRY'),
                    ),
                  ],
                ),
              ),
              data: (stats) => _buildStats(theme, stats),
            ),
          ],
        ),
      ),
    );
  }

  // ------------------------------------------------------------ switch card
  Widget _buildSwitchCard(ThemeData theme) {
    final on = _enabledDraft;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: on ? theme.colorScheme.primary.withValues(alpha: 0.35) : Colors.grey.shade300,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              CircleAvatar(
                backgroundColor: (on ? theme.colorScheme.primary : Colors.grey)
                    .withValues(alpha: 0.18),
                child: Icon(
                  on ? LucideIcons.download : LucideIcons.eyeOff,
                  size: 18,
                  color: on ? theme.colorScheme.primary : Colors.grey.shade600,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('Public APK download',
                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                    Text(
                      _loadingVisibility
                          ? 'Loading…'
                          : on
                              ? 'VISIBLE on the website'
                              : 'HIDDEN on the website',
                      style: TextStyle(
                        fontSize: 11,
                        color: on ? theme.colorScheme.primary : Colors.grey.shade600,
                      ),
                    ),
                  ],
                ),
              ),
              if (_loadingVisibility)
                const SizedBox(
                    width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
              else
                Switch(
                  value: on,
                  onChanged: (v) => setState(() => _enabledDraft = v),
                ),
            ],
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _messageCtrl,
            maxLength: 160,
            decoration: const InputDecoration(
              labelText: 'Message shown while it is off (optional)',
              hintText: 'New build coming Friday',
              isDense: true,
            ),
          ),
          Row(
            children: [
              Expanded(
                child: Text(
                  'Off blocks every download link (website and in-app) until you turn it back on.',
                  style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
                ),
              ),
              const SizedBox(width: 10),
              FilledButton(
                onPressed: _saving || _loadingVisibility ? null : _saveVisibility,
                child: _saving
                    ? const SizedBox(
                        width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Text('SAVE'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          const Divider(height: 1),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: _announcing ? null : _announceUpdate,
              icon: _announcing
                  ? const SizedBox(
                      width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(LucideIcons.bellRing, size: 18),
              label: const Text('Announce update (push notification)'),
            ),
          ),
        ],
      ),
    );
  }

  // ----------------------------------------------------------------- stats
  Widget _buildStats(ThemeData theme, AppDownloadStats s) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            _kpi(theme, 'In ${s.windowDays}d', s.total, LucideIcons.download),
            _kpi(theme, 'People', s.uniqueVisitors, LucideIcons.users),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            _kpi(theme, 'Today', s.today, LucideIcons.calendarDays),
            _kpi(theme, 'All time', s.allTime, LucideIcons.infinity),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            _kpi(theme, 'APK', s.apk, LucideIcons.smartphone),
            _kpi(theme, 'AAB', s.aab, LucideIcons.package),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          '${(s.bytesServed / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB served in ${s.windowDays} days',
          style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
        ),
        const SizedBox(height: 20),
        if (s.byDay.isNotEmpty) ...[
          Text('PER DAY',
              style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0.8,
                  color: theme.colorScheme.primary)),
          const SizedBox(height: 8),
          _dayBars(theme, s),
          const SizedBox(height: 20),
        ],
        _breakdown(theme, 'WHERE FROM', s.bySource),
        _breakdown(theme, 'PLATFORM', s.byPlatform),
        _breakdown(theme, 'VERSION', s.byVersion),
        _breakdown(theme, 'COUNTRY', s.byCountry),
        if (s.total == 0)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 24),
            child: Column(
              children: [
                Icon(LucideIcons.downloadCloud, size: 44, color: Colors.grey.shade400),
                const SizedBox(height: 10),
                Text(
                  'No downloads in the last ${s.windowDays} days.',
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _kpi(ThemeData theme, String label, int value, IconData icon) {
    return Expanded(
      child: Container(
        margin: const EdgeInsets.only(right: 10),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: theme.colorScheme.primary.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 16, color: theme.colorScheme.primary),
            const SizedBox(height: 8),
            Text('$value',
                style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
            Text(label,
                style: TextStyle(fontSize: 11, color: Colors.grey.shade700)),
          ],
        ),
      ),
    );
  }

  Widget _dayBars(ThemeData theme, AppDownloadStats s) {
    final days = s.byDay.take(14).toList();
    final max = days.fold<int>(1, (m, d) => d.count > m ? d.count : m);
    return SizedBox(
      height: 90,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (final d in days)
            Expanded(
              child: Tooltip(
                message: '${d.day.toIso8601String().split('T').first}: ${d.count} downloads (${d.unique} people)',
                child: Container(
                  margin: const EdgeInsets.symmetric(horizontal: 2),
                  height: 10 + (70 * d.count / max),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.primary,
                    borderRadius: const BorderRadius.vertical(top: Radius.circular(4)),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _breakdown(ThemeData theme, String title, List<AppDownloadSlice> slices) {
    if (slices.isEmpty) return const SizedBox.shrink();
    final max = slices.fold<int>(1, (m, s) => s.count > m ? s.count : m);
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title,
              style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0.8,
                  color: theme.colorScheme.primary)),
          const SizedBox(height: 8),
          for (final slice in slices)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                children: [
                  SizedBox(
                    width: 110,
                    child: Text(
                      slice.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: slice.count / max,
                        minHeight: 8,
                        backgroundColor: Colors.grey.shade200,
                        valueColor:
                            AlwaysStoppedAnimation(theme.colorScheme.primary),
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 40,
                    child: Text(
                      '${slice.count}',
                      textAlign: TextAlign.right,
                      style: const TextStyle(
                          fontSize: 12, fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
