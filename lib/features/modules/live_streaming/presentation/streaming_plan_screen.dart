import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:church_on_app/core/services/unified_stream_service.dart';
import 'package:church_on_app/core/services/tenant_service.dart';

/// What this church's streaming plan actually includes, and what it has used.
///
/// Every number comes from the server (`get_streaming_entitlement` resolves the
/// plan, `get_streaming_plan_catalog` lists the tiers, `get_tenant_delivery_usage`
/// the real delivered minutes), so the screen can never advertise something the
/// platform does not enforce.
class StreamingPlanScreen extends ConsumerStatefulWidget {
  const StreamingPlanScreen({super.key});

  @override
  ConsumerState<StreamingPlanScreen> createState() => _StreamingPlanScreenState();
}

class _StreamingPlanScreenState extends ConsumerState<StreamingPlanScreen> {
  StreamingEntitlement? _entitlement;
  Map<String, dynamic>? _delivery;
  List<Map<String, dynamic>> _catalog = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final tenant = ref.read(currentTenantProvider);
      final tenantId = tenant?.id;
      if (tenantId == null) throw Exception('No church selected');

      final client = Supabase.instance.client;
      final ent = await ref
          .read(unifiedStreamServiceProvider)
          .fetchStreamingEntitlement(tenantId);

      Map<String, dynamic>? delivery;
      try {
        final d = await client.rpc('get_tenant_delivery_usage',
            params: {'p_church_id': tenantId, 'p_days': 30});
        if (d is Map) delivery = Map<String, dynamic>.from(d);
      } catch (_) {}

      List<Map<String, dynamic>> catalog = const [];
      try {
        final c = await client.rpc('get_streaming_plan_catalog');
        if (c is List) {
          catalog = c.map((e) => Map<String, dynamic>.from(e as Map)).toList();
        }
      } catch (_) {}

      if (!mounted) return;
      setState(() {
        _entitlement = ent;
        _delivery = delivery;
        _catalog = catalog;
      });
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not load your plan: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Streaming plan')),
      body: RefreshIndicator(
        onRefresh: _load,
        child: _loading
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text(_error!,
                          style: TextStyle(color: theme.colorScheme.error)),
                    ),
                  _hero(theme),
                  const SizedBox(height: 16),
                  _usage(theme),
                  const SizedBox(height: 20),
                  Text('WHAT YOUR PLAN INCLUDES',
                      style: theme.textTheme.titleSmall
                          ?.copyWith(fontWeight: FontWeight.w800, letterSpacing: 1)),
                  const SizedBox(height: 8),
                  _capabilities(theme),
                  const SizedBox(height: 24),
                  if (_catalog.isNotEmpty) ...[
                    Text('PLANS',
                        style: theme.textTheme.titleSmall
                            ?.copyWith(fontWeight: FontWeight.w800, letterSpacing: 1)),
                    const SizedBox(height: 8),
                    ..._catalog.map((p) => _planRow(theme, p)),
                  ],
                  const SizedBox(height: 20),
                  FilledButton.icon(
                    onPressed: () => context.push('/subscription'),
                    icon: const Icon(LucideIcons.crown),
                    label: const Text('MANAGE SUBSCRIPTION'),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'Watching is always free for your members. Your plan sets how much you can produce: live minutes, quality, viewers, retention, clips and co-hosts.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
                    ),
                  ),
                ],
              ),
      ),
    );
  }

  Widget _hero(ThemeData theme) {
    final ent = _entitlement;
    final label = ent?.planLabel ?? 'Silver';
    final isPaid = ent?.isPaid ?? false;
    final lapsed = ent != null && !ent.planActive && ent.billedPlan != null;
    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        gradient: LinearGradient(colors: isPaid
            ? const [Color(0xFFFFD700), Color(0xFFFFA000)]
            : [theme.colorScheme.surfaceContainerHighest, theme.colorScheme.surface]),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(isPaid ? LucideIcons.crown : LucideIcons.timer,
                  color: isPaid ? Colors.black : theme.colorScheme.onSurface),
              const SizedBox(width: 8),
              Text(
                '$label plan',
                style: theme.textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.w900,
                  color: isPaid ? Colors.black : theme.colorScheme.onSurface,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            lapsed
                ? 'Your ${ent.billedPlan} plan has lapsed - you are on trial rules until it is renewed.'
                : isPaid
                    ? 'Active - your allowance renews weekly.'
                    : 'Trial - you have free streaming minutes to start with.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: isPaid ? Colors.black87 : theme.colorScheme.onSurface.withValues(alpha: 0.7),
            ),
          ),
        ],
      ),
    );
  }

  Widget _usage(ThemeData theme) {
    final ent = _entitlement;
    if (ent == null) return const SizedBox.shrink();
    final weekly = ent.unlimitedWeekly
        ? '${ent.weeklyUsed} min (unlimited)'
        : '${ent.weeklyUsed} / ${ent.weeklyMax} min this week';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _line(theme, LucideIcons.activity, 'Live this week', weekly),
        _line(theme, LucideIcons.timer,
            ent.isPaid ? 'Trial minutes' : 'Trial minutes left',
            '${ent.trialRemaining} of ${ent.trialTotalEffective} min'),
        if (_delivery != null)
          _line(theme, LucideIcons.users, 'Delivered (30 days)',
              '${_delivery!['delivered_minutes'] ?? 0} min · ${_delivery!['unique_viewers'] ?? 0} viewers'),
        const SizedBox(height: 4),
        Text(
          ent.canStream ? 'You can start a broadcast now.' : 'No streaming minutes left - upgrade or use RECORD ONLY.',
          style: theme.textTheme.bodySmall?.copyWith(
            fontWeight: FontWeight.w700,
            color: ent.canStream ? const Color(0xFF059669) : theme.colorScheme.error,
          ),
        ),
      ],
    );
  }

  Widget _line(ThemeData theme, IconData icon, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Icon(icon, size: 15, color: theme.colorScheme.onSurfaceVariant),
          const SizedBox(width: 8),
          Expanded(child: Text(label, style: theme.textTheme.bodySmall)),
          Text(value,
              style: theme.textTheme.bodySmall
                  ?.copyWith(fontWeight: FontWeight.w800)),
        ],
      ),
    );
  }

  Widget _capabilities(ThemeData theme) {
    final ent = _entitlement;
    if (ent == null) {
      return Text('No streaming allowance found for this church.',
          style: theme.textTheme.bodySmall);
    }
    final caps = <String, String>{
      'Live streams at once': '${ent.concurrentStreams}',
      'Max quality': '${ent.maxQuality}p',
      'Viewers (fair use)': '${ent.maxViewers}',
      'Replay retention': '${ent.retentionDays} days',
      'Clips per month': '${ent.clipsPerMonth}',
      'Co-hosts': '${ent.cohostsMax}',
      'Chat moderation': ent.moderationLevel,
      'Ticketed streams': ent.canTicketed ? 'Yes' : 'No',
    };
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        for (final e in caps.entries)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: theme.colorScheme.surface,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: theme.colorScheme.outlineVariant),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(e.value,
                    style: theme.textTheme.titleSmall
                        ?.copyWith(fontWeight: FontWeight.w900)),
                Text(e.key,
                    style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurface.withValues(alpha: 0.6))),
              ],
            ),
          ),
      ],
    );
  }

  Widget _planRow(ThemeData theme, Map<String, dynamic> p) {
    final plan = p['plan']?.toString() ?? '';
    final current = plan == (_entitlement?.plan ?? 'silver');
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: current ? theme.primaryColor : theme.colorScheme.outlineVariant,
          width: current ? 1.6 : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text(plan.toUpperCase(),
                  style: theme.textTheme.titleSmall
                      ?.copyWith(fontWeight: FontWeight.w900)),
              if (current) ...[
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: theme.primaryColor,
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: const Text('YOUR PLAN',
                      style: TextStyle(fontSize: 9, fontWeight: FontWeight.w900)),
                ),
              ],
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '${p['minutes_per_week']} min/week · ${p['max_quality']}p · '
            '${p['max_viewers']} viewers · ${p['retention_days']}d replay · '
            '${p['clips_per_month']} clips · ${p['cohosts']} co-hosts · '
            '${p['concurrent_streams']} live',
            style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurface.withValues(alpha: 0.7)),
          ),
        ],
      ),
    );
  }
}
