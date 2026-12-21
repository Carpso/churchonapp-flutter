import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:church_on_app/core/services/unified_stream_service.dart';
import 'package:church_on_app/features/modules/live_streaming/data/lower_third_service.dart';
import 'package:church_on_app/features/modules/live_streaming/data/stream_engagement_service.dart';

/// Broadcast controls for one live service: who can watch, slow mode, co-hosts
/// and the blocked-word list.
///
/// Every action is a server RPC (`set_stream_visibility`, `moderate_stream_chat`,
/// `add_stream_cohost`, ...) so the plan level and the caller's role are checked
/// in Postgres, never here.
class StreamSettingsScreen extends ConsumerStatefulWidget {
  const StreamSettingsScreen({super.key, required this.streamId});

  final String streamId;

  @override
  ConsumerState<StreamSettingsScreen> createState() =>
      _StreamSettingsScreenState();
}

class _StreamSettingsScreenState extends ConsumerState<StreamSettingsScreen> {
  Map<String, dynamic>? _row;
  StreamingEntitlement? _entitlement;
  List<String> _blocked = const [];
  List<Map<String, dynamic>> _reports = const [];
  List<Map<String, dynamic>> _events = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final row = await Supabase.instance.client
          .from('live_streams')
          .select('id, church_id, title, status, visibility, chat_slow_seconds, event_id, is_ticketed')
          .eq('id', widget.streamId)
          .maybeSingle();
      final churchId = row?['church_id']?.toString();
      StreamingEntitlement? ent;
      List<String> blocked = const [];
      List<Map<String, dynamic>> events = const [];
      if (churchId != null) {
        ent = await ref
            .read(unifiedStreamServiceProvider)
            .fetchStreamingEntitlement(churchId);
        blocked = await ref
            .read(streamEngagementServiceProvider)
            .blockedWords(ent?.resolvedChurchId ?? churchId);
        // Events this church can attach the stream to (own tenant only).
        final rows = await Supabase.instance.client
            .from('events')
            .select('id, title, date')
            .eq('tenant_id', churchId)
            .order('date', ascending: false)
            .limit(50);
        events = (rows as List)
            .map((r) => Map<String, dynamic>.from(r as Map))
            .toList();
      }
      if (!mounted) return;
      setState(() {
        _row = row;
        _entitlement = ent;
        _blocked = blocked;
        _events = events;
      });
      await _loadReports();
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not load settings: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _toast(String message, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(message),
      backgroundColor: error ? Colors.red.shade700 : null,
    ));
  }

  String _friendly(Object e) {
    final raw = e.toString();
    if (raw.contains('moderation_requires_plan')) {
      return 'This tool is not included in your plan.';
    }
    if (raw.contains('cohosts_requires_plan')) {
      return 'Co-hosts are a Platinum feature.';
    }
    if (raw.contains('cohosts_limit_reached')) {
      return 'Your plan\'s co-host limit is reached.';
    }
    if (raw.contains('cohost_not_a_member')) {
      return 'That person is not a member of this church.';
    }
    if (raw.contains('visibility_requires_plan')) {
      return 'Your plan only allows members-only streams.';
    }
    if (raw.contains('not_authorized')) {
      return 'Only leaders of this church can change these settings.';
    }
    return 'Something went wrong: $e';
  }

  Future<void> _setVisibility(String value) async {
    try {
      await ref
          .read(streamEngagementServiceProvider)
          .setVisibility(widget.streamId, value);
      if (!mounted) return;
      setState(() => _row = {...?_row, 'visibility': value});
    } catch (e) {
      _toast(_friendly(e), error: true);
    }
  }

  Future<void> _setSlow(int seconds) async {
    try {
      await ref.read(streamEngagementServiceProvider).moderate(
            streamId: widget.streamId,
            action: 'slow',
            minutes: seconds,
          );
      if (!mounted) return;
      setState(() => _row = {...?_row, 'chat_slow_seconds': seconds});
    } catch (e) {
      _toast(_friendly(e), error: true);
    }
  }

  Future<void> _linkEvent(String? eventId, bool ticketed) async {
    try {
      final res = await Supabase.instance.client.rpc('set_stream_event', params: {
        'p_stream_id': widget.streamId,
        'p_event_id': eventId,
        'p_ticketed': ticketed,
      });
      final map = res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
      if (!mounted) return;
      setState(() => _row = {
            ...?_row,
            'event_id': map['event_id'],
            'is_ticketed': map['is_ticketed'],
          });
    } catch (e) {
      _toast(_friendly(e), error: true);
    }
  }

  Future<void> _addCohost() async {
    final churchId = _row?['church_id']?.toString();
    if (churchId == null) return;
    final picked = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _MemberPicker(
        churchId: _entitlement?.resolvedChurchId ?? churchId,
      ),
    );
    if (picked == null) return;
    try {
      await ref.read(streamEngagementServiceProvider).addCohost(
            streamId: widget.streamId,
            userId: picked['id'].toString(),
          );
      _toast('${picked['full_name'] ?? 'Member'} can now co-host.');
    } catch (e) {
      _toast(_friendly(e), error: true);
    }
  }

  Future<void> _addBlockedWord() async {
    final controller = TextEditingController();
    final word = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Block a word'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'e.g. scam'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, controller.text),
            child: const Text('Add'),
          ),
        ],
      ),
    );
    final tenant = _entitlement?.resolvedChurchId ?? _row?['church_id']?.toString();
    if (word == null || word.trim().isEmpty || tenant == null) return;
    try {
      await ref.read(streamEngagementServiceProvider).addBlockedWord(tenant, word);
      final list = await ref.read(streamEngagementServiceProvider).blockedWords(tenant);
      if (mounted) setState(() => _blocked = list);
    } catch (e) {
      _toast(_friendly(e), error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cohosts = ref.watch(streamEngagementServiceProvider).watchCohosts(widget.streamId);
    final lowerThirds = ref.watch(lowerThirdsProvider(widget.streamId));

    return Scaffold(
      appBar: AppBar(title: const Text('Broadcast settings')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (_error != null)
                  Text(_error!, style: TextStyle(color: theme.colorScheme.error)),
                _section(theme, 'WHO CAN WATCH',
                    'Members of your church can always watch. Higher plans can also publish publicly or share an unlisted link.'),
                _chips(
                  options: const {
                    'members': 'Members only',
                    'public': 'Public',
                    'unlisted': 'Unlisted link',
                  },
                  selected: _row?['visibility']?.toString() ?? 'members',
                  allowed: _allowedVisibilities(),
                  onSelected: _setVisibility,
                ),
                const SizedBox(height: 20),
                _section(theme, 'SLOW MODE',
                    'Limits how often each member can post in chat.'),
                _chips(
                  options: const {'0': 'Off', '15': '15 s', '30': '30 s', '60': '60 s'},
                  selected: (_row?['chat_slow_seconds'] ?? 0).toString(),
                  allowed: _entitlement?.moderationLevel == 'basic'
                      ? {'0'}
                      : const {'0', '15', '30', '60'},
                  onSelected: (v) => _setSlow(int.tryParse(v) ?? 0),
                ),
                const SizedBox(height: 20),
                _section(theme, 'EVENT & TICKETS',
                    'Sell this stream through an event ticket. Ticket holders can watch; your own members always can.'),
                Builder(builder: (context) {
                  final current = _row?['event_id']?.toString();
                  final safe = _events.any((e) => e['id'].toString() == current)
                      ? current
                      : null;
                  return DropdownButtonFormField<String>(
                    initialValue: safe,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Linked event',
                      border: OutlineInputBorder(),
                    ),
                    items: [
                      const DropdownMenuItem<String>(
                        value: null,
                        child: Text('No event'),
                      ),
                      for (final e in _events)
                        DropdownMenuItem<String>(
                          value: e['id'].toString(),
                          child: Text(
                            e['title']?.toString() ?? 'Event',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: (v) =>
                        _linkEvent(v, _row?['is_ticketed'] == true),
                  );
                }),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Require a ticket'),
                  subtitle: Text(_entitlement?.canTicketed == true
                      ? 'Only ticket holders (and your members) can watch.'
                      : 'Included from Gold.'),
                  value: _row?['is_ticketed'] == true,
                  onChanged: _entitlement?.canTicketed == true
                      ? (v) => _linkEvent(_row?['event_id']?.toString(), v)
                      : null,
                ),
                const SizedBox(height: 20),
                Row(
                  children: [
                    Expanded(
                      child: _section(theme, 'CO-HOSTS',
                          'They can help run this broadcast from their own account. Limit: ${_entitlement?.cohostsMax ?? 0}.'),
                    ),
                    IconButton(
                      tooltip: 'Add co-host',
                      icon: const Icon(LucideIcons.userPlus),
                      onPressed: _addCohost,
                    ),
                  ],
                ),
                StreamBuilder<List<Map<String, dynamic>>>(
                  stream: cohosts,
                  builder: (context, snapshot) {
                    final rows = snapshot.data ?? const [];
                    if (rows.isEmpty) {
                      return Text('No co-hosts yet.',
                          style: theme.textTheme.bodySmall);
                    }
                    return Column(
                      children: [
                        for (final c in rows)
                          ListTile(
                            dense: true,
                            leading: const Icon(LucideIcons.users, size: 18),
                            title: Text(c['user_id'].toString().substring(0, 8)),
                            subtitle: Text(c['role'].toString()),
                            trailing: IconButton(
                              icon: const Icon(LucideIcons.x, size: 16),
                              onPressed: () => ref
                                  .read(streamEngagementServiceProvider)
                                  .removeCohost(widget.streamId, c['user_id'].toString())
                                  .catchError((Object e) {
                                _toast(_friendly(e), error: true);
                              }),
                            ),
                          ),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 20),
                const SizedBox(height: 20),
                _section(theme, 'CHAT REPORTS',
                    'Messages your members flagged. Deleting a message resolves its report.'),
                if (_reports.isEmpty)
                  Text('No open reports.', style: theme.textTheme.bodySmall)
                else
                  Column(
                    children: [
                      for (final r in _reports) _reportTile(theme, r),
                    ],
                  ),
                const SizedBox(height: 20),
                Row(
                  children: [
                    Expanded(
                      child: _section(theme, 'LOWER THIRDS & LYRICS',
                          'Text banners and lyric slides you can put on the projector while you broadcast.'),
                    ),
                    IconButton(
                      tooltip: 'Add text',
                      icon: const Icon(LucideIcons.type),
                      onPressed: _addLowerThird,
                    ),
                    IconButton(
                      tooltip: 'Import lyrics',
                      icon: const Icon(LucideIcons.music),
                      onPressed: _importLyrics,
                    ),
                    IconButton(
                      tooltip: 'Clear queue',
                      icon: const Icon(LucideIcons.trash2),
                      onPressed: _clearLowerThirds,
                    ),
                  ],
                ),
                lowerThirds.when(
                  data: (rows) => rows.isEmpty
                      ? Text('Nothing queued.', style: theme.textTheme.bodySmall)
                      : Column(
                          children: [
                            for (final r in rows) _lowerThirdTile(theme, r),
                          ],
                        ),
                  loading: () => const Padding(
                    padding: EdgeInsets.all(8),
                    child: LinearProgressIndicator(),
                  ),
                  error: (e, _) => Text('Could not load the queue',
                      style: theme.textTheme.bodySmall),
                ),
                Row(
                  children: [
                    Expanded(
                      child: _section(theme, 'BLOCKED WORDS',
                          'Masked in chat automatically (stars), never silently dropped.'),
                    ),
                    IconButton(
                      tooltip: 'Block a word',
                      icon: const Icon(LucideIcons.plus),
                      onPressed: _addBlockedWord,
                    ),
                  ],
                ),
                if (_blocked.isEmpty)
                  Text('No blocked words.', style: theme.textTheme.bodySmall)
                else
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final w in _blocked)
                        Chip(
                          label: Text(w),
                          onDeleted: () async {
                            final tenant = _entitlement?.resolvedChurchId ??
                                _row?['church_id']?.toString();
                            if (tenant == null) return;
                            try {
                              await ref
                                  .read(streamEngagementServiceProvider)
                                  .removeBlockedWord(tenant, w);
                              final list = await ref
                                  .read(streamEngagementServiceProvider)
                                  .blockedWords(tenant);
                              if (mounted) setState(() => _blocked = list);
                            } catch (e) {
                              _toast(_friendly(e), error: true);
                            }
                          },
                        ),
                    ],
                  ),
              ],
            ),
    );
  }

  Set<String> _allowedVisibilities() {
    switch (_entitlement?.visibilityMax ?? 'members') {
      case 'all':
        return {'members', 'public', 'unlisted'};
      case 'members_public':
        return {'members', 'public'};
      default:
        return {'members'};
    }
  }

  Future<void> _loadReports() async {
    try {
      final rows = await ref
          .read(streamEngagementServiceProvider)
          .openReports(widget.streamId);
      if (mounted) setState(() => _reports = rows);
    } catch (e) {
      debugPrint('chat reports load failed: $e');
    }
  }

  Future<void> _resolveReport(String id, String status) async {
    try {
      await ref.read(streamEngagementServiceProvider).resolveReport(id, status);
      await _loadReports();
    } catch (e) {
      _toast(_friendly(e), error: true);
    }
  }

  Future<void> _deleteReportedMessage(String messageId) async {
    try {
      await ref.read(streamEngagementServiceProvider).moderate(
            streamId: widget.streamId,
            action: 'delete',
            messageId: messageId,
          );
      final report = _reports.firstWhere(
        (r) => r['message_id']?.toString() == messageId,
        orElse: () => const {},
      );
      if (report['id'] != null) {
        await _resolveReport(report['id'].toString(), 'actioned');
      } else {
        await _loadReports();
      }
    } catch (e) {
      _toast(_friendly(e), error: true);
    }
  }

  Widget _reportTile(ThemeData theme, Map<String, dynamic> r) {
    final details = r['details']?.toString().trim() ?? '';
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      leading: const Icon(LucideIcons.flag, size: 18),
      title: Text(r['reason']?.toString() ?? 'Reported message'),
      subtitle: Text(
        details.isEmpty ? 'No details given' : details,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodySmall,
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: 'Delete the message',
            icon: const Icon(LucideIcons.trash2, size: 16),
            onPressed: () =>
                _deleteReportedMessage(r['message_id'].toString()),
          ),
          IconButton(
            tooltip: 'Dismiss',
            icon: const Icon(LucideIcons.x, size: 16),
            onPressed: () => _resolveReport(r['id'].toString(), 'dismissed'),
          ),
        ],
      ),
    );
  }

  Widget _lowerThirdTile(ThemeData theme, Map<String, dynamic> row) {
    final status = row['status']?.toString() ?? 'queued';
    final body = row['body']?.toString().trim() ?? '';
    final label = body.isNotEmpty
        ? body
        : [row['title'], row['subtitle']]
            .where((e) => e != null && e.toString().trim().isNotEmpty)
            .join(' · ');
    return ListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        status == 'live'
            ? LucideIcons.radio
            : row['kind'] == 'lyric'
                ? LucideIcons.music
                : LucideIcons.type,
        size: 18,
        color: status == 'live' ? Colors.red : null,
      ),
      title: Text(label, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Text(status.toUpperCase(),
          style: theme.textTheme.labelSmall?.copyWith(letterSpacing: 1)),
      trailing: status == 'live'
          ? IconButton(
              tooltip: 'Take off air',
              icon: const Icon(LucideIcons.square, size: 16),
              onPressed: () => _setLowerThird(row['id'].toString(), 'done'),
            )
          : IconButton(
              tooltip: 'Put on air',
              icon: const Icon(LucideIcons.play, size: 16),
              onPressed: () => _setLowerThird(row['id'].toString(), 'live'),
            ),
    );
  }

  Future<void> _setLowerThird(String id, String status) async {
    try {
      await ref.read(lowerThirdServiceProvider).setStatus(id, status);
    } catch (e) {
      _toast(_friendly(e), error: true);
    }
  }

  Future<void> _addLowerThird() async {
    final titleC = TextEditingController();
    final subtitleC = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Lower third'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: titleC,
              autofocus: true,
              decoration: const InputDecoration(labelText: 'Main text'),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: subtitleC,
              decoration: const InputDecoration(labelText: 'Subtitle (optional)'),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Queue')),
        ],
      ),
    );
    final title = titleC.text.trim();
    final subtitle = subtitleC.text.trim();
    titleC.dispose();
    subtitleC.dispose();
    if (ok != true || title.isEmpty) return;
    try {
      await ref.read(lowerThirdServiceProvider).enqueue(
            streamId: widget.streamId,
            title: title,
            subtitle: subtitle.isEmpty ? null : subtitle,
          );
    } catch (e) {
      _toast(_friendly(e), error: true);
    }
  }

  Future<void> _importLyrics() async {
    final controller = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Import lyrics'),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Paste the lyrics. Each blank line starts a new slide; long blocks are split automatically.',
                style: TextStyle(fontSize: 12),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: controller,
                maxLines: 8,
                decoration: const InputDecoration(
                  border: OutlineInputBorder(),
                  hintText: 'Amazing grace, how sweet the sound\n\nThat saved a wretch like me',
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Queue slides')),
        ],
      ),
    );
    final raw = controller.text;
    controller.dispose();
    if (ok != true || raw.trim().isEmpty) return;
    try {
      final n = await ref
          .read(lowerThirdServiceProvider)
          .importLyrics(streamId: widget.streamId, raw: raw);
      _toast('$n slide${n == 1 ? '' : 's'} queued.');
    } catch (e) {
      _toast(_friendly(e), error: true);
    }
  }

  Future<void> _clearLowerThirds() async {
    try {
      final n = await ref.read(lowerThirdServiceProvider).clear(widget.streamId);
      _toast('$n item${n == 1 ? '' : 's'} cleared.');
    } catch (e) {
      _toast(_friendly(e), error: true);
    }
  }

  Widget _section(ThemeData theme, String title, String subtitle) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title,
              style: theme.textTheme.titleSmall
                  ?.copyWith(fontWeight: FontWeight.w800, letterSpacing: 1)),
          const SizedBox(height: 4),
          Text(subtitle,
              style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.6))),
        ],
      ),
    );
  }

  Widget _chips({
    required Map<String, String> options,
    required String selected,
    required Set<String> allowed,
    required void Function(String) onSelected,
  }) {
    return Wrap(
      spacing: 8,
      children: [
        for (final entry in options.entries)
          ChoiceChip(
            label: Text(entry.value),
            selected: selected == entry.key,
            onSelected: allowed.contains(entry.key)
                ? (_) => onSelected(entry.key)
                : null,
          ),
      ],
    );
  }
}

/// Searchable picker over the members of a church.
class _MemberPicker extends ConsumerStatefulWidget {
  const _MemberPicker({required this.churchId});

  final String churchId;

  @override
  ConsumerState<_MemberPicker> createState() => _MemberPickerState();
}

class _MemberPickerState extends ConsumerState<_MemberPicker> {
  final _search = TextEditingController();
  List<Map<String, dynamic>> _members = const [];
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _fetch() async {
    setState(() => _loading = true);
    try {
      final rows = await ref
          .read(streamEngagementServiceProvider)
          .churchMembers(widget.churchId, query: _search.text);
      if (mounted) setState(() => _members = rows);
    } catch (_) {
      if (mounted) setState(() => _members = const []);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: MediaQuery.of(context).size.height * 0.65,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: TextField(
              controller: _search,
              decoration: InputDecoration(
                hintText: 'Search members',
                prefixIcon: const Icon(LucideIcons.search),
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  icon: const Icon(LucideIcons.arrowRight),
                  onPressed: _fetch,
                ),
              ),
              onSubmitted: (_) => _fetch(),
            ),
          ),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : ListView.builder(
                    itemCount: _members.length,
                    itemBuilder: (context, i) {
                      final m = _members[i];
                      return ListTile(
                        leading: const Icon(LucideIcons.user),
                        title: Text(m['full_name']?.toString() ?? 'Member'),
                        subtitle: Text(m['role']?.toString() ?? ''),
                        onTap: () => Navigator.pop(context, m),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
