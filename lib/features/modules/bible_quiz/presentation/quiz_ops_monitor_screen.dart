import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';

import 'package:church_on_app/features/modules/bible_quiz/data/quiz_hosting_service.dart';

/// COA operator console for Bible quiz competitions.
///
/// One screen answering "is anything on fire right now?" over the live RPC
/// `get_quiz_ops_overview`: tournament states, live/stuck matches, legs in
/// progress, spectators, matchmaking queue, integrity flags, and the list of
/// stuck fixtures with a remediation action per dead leg.
///
/// Staff only (the RPC re-checks the role server-side).
class QuizOpsMonitorScreen extends ConsumerStatefulWidget {
  const QuizOpsMonitorScreen({super.key});

  @override
  ConsumerState<QuizOpsMonitorScreen> createState() =>
      _QuizOpsMonitorScreenState();
}

class _QuizOpsMonitorScreenState extends ConsumerState<QuizOpsMonitorScreen> {
  Timer? _poll;
  int _days = 7;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _poll = Timer.periodic(const Duration(seconds: 30), (_) {
      ref.invalidate(quizOpsOverviewProvider(_days));
    });
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  void _refresh() {
    ref.invalidate(quizOpsOverviewProvider(_days));
    ref.invalidate(quizChatReportsProvider);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final async = ref.watch(quizOpsOverviewProvider(_days));

    return Scaffold(
      backgroundColor: theme.colorScheme.surface,
      appBar: AppBar(
        title: const Text('Quiz Operations'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: _refresh,
            icon: const Icon(LucideIcons.refreshCw),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async => _refresh(),
        child: async.when(
          data: (data) {
            if (data['error'] == 'not_allowed') {
              return ListView(children: const [
                SizedBox(height: 140),
                Icon(LucideIcons.lock, size: 44, color: Colors.grey),
                SizedBox(height: 10),
                Center(child: Text('COA team only')),
              ]);
            }
            return _buildBody(theme, data);
          },
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) => ListView(children: [
            const SizedBox(height: 140),
            Center(child: Text('Could not load operations data: $e')),
          ]),
        ),
      ),
    );
  }

  Widget _buildBody(ThemeData theme, Map<String, dynamic> data) {
    final tournaments = _map(data['tournaments']);
    final matches = _map(data['matches']);
    final spectators = _map(data['spectators']);
    final queue = _map(data['queue']);
    final flags = (data['flags'] as List?) ?? const [];
    final stuck = (data['stuck_list'] as List?) ?? const [];
    final topChurches = (data['top_churches'] as List?) ?? const [];

    final highFlags = flags.where((f) => _map(f)['severity'] == 'high').length;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          children: [7, 30, 90].map((d) {
            final selected = d == _days;
            return Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                label: Text('${d}d', style: const TextStyle(fontSize: 11)),
                selected: selected,
                onSelected: (_) {
                  setState(() => _days = d);
                  _refresh();
                },
              ),
            );
          }).toList(),
        ),
        const SizedBox(height: 12),
        _banner(theme, highFlags, flags.length),
        const SizedBox(height: 16),
        _sectionTitle('PLATFORM', theme),
        Wrap(spacing: 8, runSpacing: 8, children: [
          _kpi(theme, 'Live tournaments',
              icon: LucideIcons.trophy,
              value: tournaments['live']?.toString() ?? '0'),
          _kpi(theme, 'Live matches',
              icon: LucideIcons.activity,
              value: matches['pvp_live_now']?.toString() ?? '0'),
          _kpi(theme, 'Stuck',
              icon: LucideIcons.alertTriangle,
              value: matches['stuck']?.toString() ?? '0',
              color: (matches['stuck'] as num? ?? 0) > 0
                  ? Colors.red
                  : Colors.green),
          _kpi(theme, 'Legs in play',
              icon: LucideIcons.users,
              value: matches['legs_in_progress']?.toString() ?? '0'),
          _kpi(theme, 'Spectators now',
              icon: LucideIcons.eye,
              value: spectators['now']?.toString() ?? '0'),
          _kpi(theme, 'Queue waiting',
              icon: LucideIcons.timer,
              value: queue['waiting']?.toString() ?? '0'),
          _kpi(theme, 'Avg match',
              icon: LucideIcons.gauge,
              value: '${matches['avg_duration_min'] ?? '-'} min'),
          _kpi(theme, 'Inter-church',
              icon: LucideIcons.signal,
              value: matches['cross_tenant_window']?.toString() ?? '0'),
        ]),
        const SizedBox(height: 20),
        _sectionTitle('INTEGRITY FLAGS', theme),
        if (flags.isEmpty)
          _emptyCard(theme, LucideIcons.checkCircle, 'No issues detected',
              color: Colors.green)
        else
          ...flags.map((f) => _flagCard(theme, _map(f))),
        const SizedBox(height: 20),
        _sectionTitle('CHAT REPORTS', theme),
        ..._buildChatReports(theme),
        const SizedBox(height: 20),
        _sectionTitle('STUCK FIXTURES', theme),
        if (stuck.isEmpty)
          _emptyCard(theme, LucideIcons.checkCircle, 'Nothing stuck',
              color: Colors.green)
        else
          ...stuck.map((s) => _stuckCard(theme, _map(s))),
        const SizedBox(height: 20),
        _sectionTitle('MOST ACTIVE CHURCHES', theme),
        if (topChurches.isEmpty)
          _emptyCard(theme, LucideIcons.server, 'No activity in this window')
        else
          ...topChurches.map((c) {
            final row = _map(c);
            return ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: const Icon(LucideIcons.users, size: 18),
              title: Text(row['church']?.toString() ?? 'Unknown',
                  style: const TextStyle(fontSize: 13)),
              trailing: Text('${row['tournaments']} tournaments',
                  style: const TextStyle(fontSize: 11)),
            );
          }),
        const SizedBox(height: 30),
      ],
    );
  }

  // ── Pieces ────────────────────────────────────────────────────────────────

  Map<String, dynamic> _map(dynamic v) =>
      v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};

  Widget _sectionTitle(String text, ThemeData theme) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(text,
            style: TextStyle(
                fontSize: 11,
                fontWeight: FontWeight.w900,
                letterSpacing: 1.2,
                color: theme.colorScheme.onSurface.withValues(alpha: 0.5))),
      );

  Widget _banner(ThemeData theme, int high, int total) {
    if (total == 0) {
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
            color: Colors.green.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(14)),
        child: const Row(children: [
          Icon(LucideIcons.checkCircle, size: 18, color: Colors.green),
          SizedBox(width: 8),
          Expanded(child: Text('All systems nominal')),
        ]),
      );
    }
    final color = high > 0 ? Colors.red : Colors.orange;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
          color: color.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(14)),
      child: Row(children: [
        Icon(LucideIcons.shieldAlert, size: 18, color: color),
        const SizedBox(width: 8),
        Expanded(
          child: Text('$total issue${total == 1 ? '' : 's'} detected'
              '${high > 0 ? ' · $high critical' : ''}'),
        ),
      ]),
    );
  }

  Widget _kpi(ThemeData theme, String label,
      {required String value, IconData? icon, Color? color}) {
    return Container(
      width: 104,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(14)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon ?? LucideIcons.activity,
              size: 14, color: color ?? theme.primaryColor),
          const SizedBox(height: 6),
          Text(value,
              style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w900,
                  color: color)),
          Text(label,
              maxLines: 2,
              style: TextStyle(
                  fontSize: 9,
                  fontWeight: FontWeight.w700,
                  color:
                      theme.colorScheme.onSurface.withValues(alpha: 0.55))),
        ],
      ),
    );
  }

  Widget _flagCard(ThemeData theme, Map<String, dynamic> flag) {
    final severity = flag['severity']?.toString() ?? 'low';
    final color = severity == 'high'
        ? Colors.red
        : severity == 'medium'
            ? Colors.orange
            : Colors.blue;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
          color: color.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withValues(alpha: 0.3))),
      child: Row(
        children: [
          Icon(LucideIcons.alertTriangle, size: 16, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                    (flag['code']?.toString() ?? '').replaceAll('_', ' '),
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w900,
                        color: color)),
                Text(flag['detail']?.toString() ?? '',
                    style: const TextStyle(fontSize: 11)),
              ],
            ),
          ),
          Text('${flag['count']}',
              style: TextStyle(
                  fontSize: 15, fontWeight: FontWeight.w900, color: color)),
        ],
      ),
    );
  }

  Widget _stuckCard(ThemeData theme, Map<String, dynamic> s) {
    final legs = (s['legs'] as List?) ?? const [];
    final started = DateTime.tryParse(s['started_at']?.toString() ?? '');
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(14)),
      child: ExpansionTile(
        shape: const Border(),
        leading: const Icon(LucideIcons.alertTriangle,
            size: 18, color: Colors.orange),
        title: Text(s['tournament']?.toString() ?? 'Tournament',
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
        subtitle: Text(
            started != null ? 'Started ${_ago(started)}' : 'Stuck fixture',
            style: const TextStyle(fontSize: 11)),
        children: legs.map((l) {
          final leg = _map(l);
          final open = leg['status'] != 'completed' && leg['status'] != 'void';
          return ListTile(
            dense: true,
            title: Text('Leg ${leg['leg_no']} · ${leg['status']}',
                style: const TextStyle(fontSize: 12)),
            trailing: open
                ? TextButton(
                    onPressed: _busy ? null : () => _voidLeg(leg['id'].toString()),
                    child: const Text('VOID', style: TextStyle(fontSize: 11)),
                  )
                : const Text('done',
                    style: TextStyle(fontSize: 11, color: Colors.grey)),
          );
        }).toList(),
      ),
    );
  }

  /// COA moderation queue: reported messages with hide / dismiss.
  List<Widget> _buildChatReports(ThemeData theme) {
    final async = ref.watch(quizChatReportsProvider);
    return async.when(
      data: (rows) {
        if (rows.isEmpty) {
          return [
            _emptyCard(theme, LucideIcons.checkCircle, 'No reported messages',
                color: Colors.green)
          ];
        }
        return rows.map((r) {
          final chatId = r['chat_id'].toString();
          final reasons = ((r['reasons'] as List?) ?? const [])
              .map((e) => e.toString())
              .join(', ');
          return Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(12)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Icon(LucideIcons.users, size: 14),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(r['author_name']?.toString() ?? 'Member',
                          style: const TextStyle(
                              fontSize: 12, fontWeight: FontWeight.w800)),
                    ),
                    Text('${r['report_count']} report(s)',
                        style:
                            const TextStyle(fontSize: 10, color: Colors.red)),
                  ],
                ),
                const SizedBox(height: 4),
                Text(r['body']?.toString() ?? '',
                    style: const TextStyle(fontSize: 12)),
                const SizedBox(height: 2),
                Text(
                    [
                      if (r['tournament_title'] != null)
                        r['tournament_title'].toString(),
                      if (reasons.isNotEmpty) reasons,
                      if (r['is_hidden'] == true) 'already hidden',
                    ].join(' · '),
                    style: const TextStyle(fontSize: 9, color: Colors.grey)),
                const SizedBox(height: 6),
                Row(
                  children: [
                    TextButton(
                      onPressed: _busy
                          ? null
                          : () => _resolveReport(chatId, hide: false),
                      child: const Text('DISMISS',
                          style: TextStyle(fontSize: 11)),
                    ),
                    const Spacer(),
                    FilledButton.tonal(
                      onPressed: _busy
                          ? null
                          : () => _resolveReport(chatId, hide: true),
                      child: const Text('HIDE MESSAGE',
                          style: TextStyle(fontSize: 11)),
                    ),
                  ],
                ),
              ],
            ),
          );
        }).toList();
      },
      loading: () => [
        const Padding(
            padding: EdgeInsets.all(8), child: LinearProgressIndicator())
      ],
      error: (e, _) => [
        _emptyCard(theme, LucideIcons.alertTriangle,
            'Could not load chat reports')
      ],
    );
  }

  Future<void> _resolveReport(String chatId, {required bool hide}) async {
    setState(() => _busy = true);
    try {
      await ref
          .read(quizHostingServiceProvider)
          .resolveChatReport(chatId, hide: hide, reason: 'moderated');
      ref.invalidate(quizChatReportsProvider);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(hide ? 'Message hidden' : 'Report dismissed')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _emptyCard(ThemeData theme, IconData icon, String text,
      {Color? color}) {    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(14)),
      child: Row(children: [
        Icon(icon, size: 18, color: color ?? Colors.grey),
        const SizedBox(width: 8),
        Text(text, style: const TextStyle(fontSize: 12)),
      ]),
    );
  }

  String _ago(DateTime t) {
    final d = DateTime.now().difference(t);
    if (d.inHours > 0) return '${d.inHours}h ${d.inMinutes % 60}m ago';
    if (d.inMinutes > 0) return '${d.inMinutes}m ago';
    return 'just now';
  }

  Future<void> _voidLeg(String legId) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Void this leg?'),
        content: const Text(
            'The dead match is cancelled and the fixture is settled from the legs that were actually played. This cannot be undone.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('CANCEL')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('VOID')),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    setState(() => _busy = true);
    try {
      final res = await ref
          .read(quizHostingServiceProvider)
          .voidStuckLeg(legId);
      _refresh();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(res['ok'] == true
                ? (res['legs_remaining'] != null
                    ? 'Leg voided · ${res['legs_remaining']} leg(s) still open'
                    : 'Leg voided · fixture settled')
                : 'Could not void: ${res['reason'] ?? 'unknown'}')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }
}
