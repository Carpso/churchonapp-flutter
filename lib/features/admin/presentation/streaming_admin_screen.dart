import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:church_on_app/core/services/unified_stream_service.dart';
import 'package:church_on_app/core/widgets/premium_ui.dart';

/// COA streaming governance console (2026-12-09, migration 20261288;
/// tenancy-aware grants 2026-12-19, migration 20261290).
///
/// One tenant must never be able to burn the platform's whole Cloudflare
/// Stream budget: allowances are enforced SERVER-SIDE (trial+bonus drawdown
/// for unpaid churches, weekly cap for paid plans — see
/// `docs/STREAMING.md` §8). This screen is how the COA team manages them:
/// search a church OR a person → see the live allowance → grant top-up
/// minutes (ledgered) or set the plan caps. Both actions go through
/// staff-gated SECURITY DEFINER RPCs; amounts can never be set by the tenant
/// client.
///
/// Every streaming table is keyed by the TENANCY id (`tenants.id` ==
/// `churches.tenant_id`), which differs from `churches.id` for some churches.
/// The RPCs resolve either id, and the entitlement returns the resolved one.
class StreamingAdminScreen extends ConsumerStatefulWidget {
  const StreamingAdminScreen({super.key});

  @override
  ConsumerState<StreamingAdminScreen> createState() =>
      _StreamingAdminScreenState();
}

class _StreamingAdminScreenState extends ConsumerState<StreamingAdminScreen> {
  final _searchCtrl = TextEditingController();
  Timer? _debounce;
  String _query = '';
  bool _loading = true;
  List<Map<String, dynamic>> _churches = const [];
  List<Map<String, dynamic>> _memberMatches = const [];
  Map<String, dynamic>? _selectedChurch;
  Map<String, dynamic>? _config;
  StreamingEntitlement? _entitlement;
  List<Map<String, dynamic>> _grants = const [];
  Map<String, dynamic>? _platformUsage;
  /// Delivered-minute accounting for the selected church (30 days). This is the
  /// REAL cost driver: Cloudflare bills viewers x minutes, not broadcast
  /// minutes, so a plan's viewer number matters more than its minute cap.
  Map<String, dynamic>? _delivery;
  bool _busy = false;

  SupabaseClient get _client => Supabase.instance.client;

  @override
  void initState() {
    super.initState();
    _loadChurches();
    _loadPlatformUsage();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onSearch(String v) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      if (!mounted) return;
      setState(() => _query = v.trim());
      _loadChurches();
    });
  }

  /// Shared-account view: how much of the one Cloudflare Stream account the
  /// tenant base is consuming (plan counts, weekly capacity vs usage, delivery
  /// cost estimate). Staff-only server RPC.
  Future<void> _loadPlatformUsage() async {
    try {
      final res = await _client.rpc(
        'get_streaming_platform_usage',
        params: {'p_days': 30},
      );
      if (!mounted) return;
      final map = res is Map ? Map<String, dynamic>.from(res) : null;
      setState(() => _platformUsage = map);
    } catch (e) {
      debugPrint('streaming platform usage failed: $e');
    }
  }

  /// PostgREST `or=` filters treat commas/parens/quotes as syntax, so a typed
  /// `O'Brien, (Lusaka)` must be neutralised instead of breaking the query.
  static String _sanitize(String raw) =>
      raw.replaceAll(RegExp(r'''[,()*"\\%]'''), ' ').trim();

  static final _uuidLike =
      RegExp(r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$');

  Future<void> _loadChurches() async {
    setState(() => _loading = true);
    final q = _query;
    final safe = _sanitize(q);
    var members = <Map<String, dynamic>>[];
    final tenantIds = <String>{};
    try {
      if (q.isNotEmpty && safe.isNotEmpty) {
        // People search first, so "the pastor who called" can be found by
        // name / email / phone and reached through their church.
        final profiles = await _client
            .from('profiles')
            .select('id, full_name, email, phone_number, role, tenant_id')
            .or('full_name.ilike.%$safe%,email.ilike.%$safe%,phone_number.ilike.%$safe%')
            .limit(20);
        members = (profiles as List)
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();
        for (final m in members) {
          final t = m['tenant_id']?.toString();
          if (t != null && _uuidLike.hasMatch(t)) tenantIds.add(t);
        }
      }

      var query = _client
          .from('churches')
          .select('id, name, tenant_id, is_verified');
      if (q.isNotEmpty && safe.isNotEmpty) {
        if (tenantIds.isEmpty) {
          query = query.ilike('name', '%$safe%');
        } else {
          final ids = tenantIds.join(',');
          query = query.or('name.ilike.%$safe%,tenant_id.in.($ids)');
        }
      }
      final res = await query.order('name').limit(40);
      if (!mounted) return;
      setState(() {
        _churches = (res as List)
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();
        _memberMatches = members;
        _loading = false;
      });
    } catch (e) {
      debugPrint('streaming admin church list failed: $e');
      if (!mounted) return;
      setState(() {
        _churches = const [];
        _memberMatches = members;
        _loading = false;
      });
    }
  }

  /// Every streaming table is keyed by the tenancy id; `churches.id` can
  /// differ. Prefer the id the server resolved for the current selection.
  String _resolvedId(Map<String, dynamic> church) =>
      _entitlement?.resolvedChurchId ??
      church['tenant_id']?.toString() ??
      church['id'].toString();

  /// The id to hand to the RPC for a church row (it resolves either way).
  String _rpcId(Map<String, dynamic> church) =>
      church['tenant_id']?.toString() ?? church['id'].toString();

  Future<void> _selectChurch(Map<String, dynamic> church) async {
    setState(() {
      _selectedChurch = church;
      // Never show the previous church's numbers while this one loads.
      _config = null;
      _entitlement = null;
      _grants = const [];
      _delivery = null;
      _busy = true;
    });
    try {
      // The RPC resolves churches.id -> tenancy and provisions a baseline
      // config when the church has none, so a brand-new church is manageable.
      final ent = await UnifiedStreamService(_client)
          .fetchStreamingEntitlement(_rpcId(church));
      final key = ent?.resolvedChurchId ?? _rpcId(church);
      final cfg = await _client
          .from('church_stream_config')
          .select()
          .eq('church_id', key)
          .maybeSingle();
      final grants = await _client
          .from('streaming_minute_grants')
          .select('minutes, note, created_at')
          .eq('church_id', key)
          .order('created_at', ascending: false)
          .limit(10);
      // Delivered minutes (viewers x minutes) - the actual Cloudflare bill for
      // this church. Non-fatal: an empty card is better than a failed screen.
      Map<String, dynamic>? delivery;
      try {
        final d = await _client.rpc('get_tenant_delivery_usage',
            params: {'p_church_id': key, 'p_days': 30});
        if (d is Map) delivery = Map<String, dynamic>.from(d);
      } catch (e) {
        debugPrint('delivery usage failed (non-fatal): $e');
      }
      if (!mounted) return;
      setState(() {
        _config = cfg == null ? null : Map<String, dynamic>.from(cfg);
        _entitlement = ent;
        _grants = (grants as List)
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();
        _delivery = delivery;
        _busy = false;
      });
    } catch (e) {
      debugPrint('streaming admin load failed: $e');
      if (!mounted) return;
      setState(() => _busy = false);
      _snack(_friendlyError(e), error: true);
    }
  }

  Future<void> _openMember(Map<String, dynamic> member) async {
    final tenantId = member['tenant_id']?.toString();
    if (tenantId == null || tenantId.isEmpty) {
      _snack('This member is not linked to a church yet.', error: true);
      return;
    }
    Map<String, dynamic>? church;
    for (final c in _churches) {
      if (c['tenant_id']?.toString() == tenantId) {
        church = c;
        break;
      }
    }
    if (church == null) {
      try {
        final row = await _client
            .from('churches')
            .select('id, name, tenant_id, is_verified')
            .eq('tenant_id', tenantId)
            .maybeSingle();
        if (row != null) church = Map<String, dynamic>.from(row);
      } catch (e) {
        debugPrint('member church lookup failed: $e');
      }
    }
    if (church == null) {
      _snack('No church found for this member.', error: true);
      return;
    }
    await _selectChurch(church);
  }

  void _snack(String msg, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(msg),
        backgroundColor: error ? Colors.red.shade700 : Colors.green.shade700,
      ),
    );
  }

  /// Server error codes -> what COA should actually do about it.
  static String _friendlyError(Object e) {
    final raw = e.toString();
    const map = <String, String>{
      'platform_staff_only': 'Only COA staff can change streaming access.',
      'not_your_church': 'That church is not in your account.',
      'church_not_found': 'That church no longer exists.',
      'streaming_not_configured': 'Streaming is not set up for this church.',
      'invalid_minutes': 'Enter minutes between -100000 and 100000 (not 0).',
      'invalid_plan_values': 'One of the plan values is out of range.',
      'trial_minutes_exhausted': 'This church has no trial minutes left.',
      'weekly_minutes_exhausted': 'This church reached its weekly cap.',
      'upload_requires_plan': 'Publishing a replay needs an active plan.',
      'storage_capacity':
          'Cloudflare video storage is exhausted at platform level (not this church\'s plan). Use RECORD ONLY to capture services.',
    };
    for (final entry in map.entries) {
      if (raw.contains(entry.key)) return entry.value;
    }
    return raw.replaceFirst('Exception: ', '');
  }

  Future<void> _grant(int minutes, {String? note}) async {
    final church = _selectedChurch;
    if (church == null) return;
    setState(() => _busy = true);
    try {
      final res = await _client.rpc(
        'grant_streaming_minutes',
        params: {
          'p_church_id': _resolvedId(church),
          'p_minutes': minutes,
          'p_note': note ?? 'COA top-up',
        },
      );
      if (!mounted) return;
      final bonus = (res as Map?)?['bonus_minutes'];
      final applied = (res?['granted_minutes']) ?? minutes;
      _snack(
        'Granted $applied min — ${church['name']} bonus balance is now ${bonus ?? '?'} min',
      );
      await _selectChurch(church);
      _loadPlatformUsage();
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      _snack('Grant failed: ${_friendlyError(e)}', error: true);
    }
  }

  Future<void> _customGrant() async {
    if (_selectedChurch == null) return;
    final amountCtrl = TextEditingController();
    final noteCtrl = TextEditingController(text: 'COA top-up');
    final result = await showDialog<({int amount, String note})>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Grant streaming minutes'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: amountCtrl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(
                labelText: 'Minutes (+ top-up, − revoke)',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: noteCtrl,
              decoration: const InputDecoration(labelText: 'Reason (ledgered)'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('CANCEL'),
          ),
          FilledButton(
            onPressed: () {
              final amount = int.tryParse(amountCtrl.text.trim());
              if (amount == null || amount == 0) {
                Navigator.pop(ctx);
                return;
              }
              Navigator.pop(
                ctx,
                (amount: amount, note: noteCtrl.text.trim()),
              );
            },
            child: const Text('GRANT'),
          ),
        ],
      ),
    );
    amountCtrl.dispose();
    noteCtrl.dispose();
    if (result == null) return;
    await _grant(
      result.amount,
      note: result.note.isEmpty ? 'COA top-up' : result.note,
    );
  }

  Future<void> _editPlan() async {
    final church = _selectedChurch;
    if (church == null) return;
    final cfg = _config;
    final ent = _entitlement;
    var isPaid = ent?.isPaid ?? (cfg?['is_paid'] == true);
    final weeklyCtrl = TextEditingController(
        text: '${ent?.weeklyMax ?? cfg?['max_minutes_per_week'] ?? 0}');
    final viewersCtrl = TextEditingController(
        text: '${ent?.maxViewers ?? cfg?['max_viewers'] ?? 1000}');
    final retentionCtrl = TextEditingController(
        text: '${ent?.retentionDays ?? cfg?['retention_days'] ?? 90}');
    var quality = ent?.maxQuality ?? (cfg?['max_quality'] as num?)?.toInt() ?? 720;
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text('Streaming override — ${church['name']}'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Saving pins a custom allowance for this church (plan-managed OFF). '
                  'Use PLAN-MANAGED to let the church\'s subscription plan set it again.',
                  style: Theme.of(ctx).textTheme.bodySmall,
                ),
                const SizedBox(height: 8),
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  value: isPaid,
                  onChanged: (v) => setDlg(() => isPaid = v),
                  title: const Text('Paid plan'),
                  subtitle: const Text(
                      'Paid = weekly cap applies. Unpaid = trial minutes (+COA bonus) draw down.'),
                ),
                TextField(
                  controller: weeklyCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Weekly minutes cap (paid)',
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: viewersCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Max viewers'),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: retentionCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Retention days'),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<int>(
                  initialValue: quality,
                  decoration: const InputDecoration(labelText: 'Max quality'),
                  items: const [360, 480, 720, 1080]
                      .map((q) => DropdownMenuItem(value: q, child: Text('$q')))
                      .toList(),
                  onChanged: (v) => setDlg(() => quality = v ?? 1080),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('CANCEL'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('SAVE PLAN'),
            ),
          ],
        ),
      ),
    );
    if (saved != true) {
      weeklyCtrl.dispose();
      viewersCtrl.dispose();
      retentionCtrl.dispose();
      return;
    }
    final weekly = int.tryParse(weeklyCtrl.text.trim()) ?? 480;
    final viewers = int.tryParse(viewersCtrl.text.trim()) ?? 1000;
    final retention = int.tryParse(retentionCtrl.text.trim()) ?? 90;
    weeklyCtrl.dispose();
    viewersCtrl.dispose();
    retentionCtrl.dispose();
    setState(() => _busy = true);
    try {
      await _client.rpc(
        'set_streaming_plan',
        params: {
          'p_church_id': _resolvedId(church),
          'p_is_paid': isPaid,
          'p_weekly_minutes': weekly,
          'p_max_viewers': viewers,
          'p_retention_days': retention,
          'p_max_quality': quality,
        },
      );
      if (!mounted) return;
      _snack('Streaming override saved for ${church['name']}');
      await _selectChurch(church);
      _loadPlatformUsage();
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      _snack('Save failed: ${_friendlyError(e)}', error: true);
    }
  }

  Future<void> _setPlanManaged(bool managed) async {
    final church = _selectedChurch;
    if (church == null) return;
    setState(() => _busy = true);
    try {
      await _client.rpc(
        'set_streaming_plan_managed',
        params: {
          'p_church_id': _resolvedId(church),
          'p_managed': managed,
        },
      );
      if (!mounted) return;
      _snack(managed
          ? '${church['name']} now follows its subscription plan.'
          : '${church['name']} pinned to the current values.');
      await _selectChurch(church);
      _loadPlatformUsage();
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      _snack('Update failed: ${_friendlyError(e)}', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Streaming Allowances (COA)')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 28),
        children: [
          PremiumHero(
            margin: EdgeInsets.zero,
            badge: 'Cloudflare Stream governance',
            title: 'Per-church streaming minutes',
            subtitle:
                'Allowances are enforced server-side. Top up a church in seconds — every grant is ledgered.',
            leading: Container(
              width: 46,
              height: 46,
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(14),
              ),
              child: const Icon(
                LucideIcons.timer,
                color: Color(0xFF1F1B00),
                size: 22,
              ),
            ),
          ),
          const SizedBox(height: 18),
          _buildPlatformUsage(theme),
          const SizedBox(height: 14),
          TextField(
            controller: _searchCtrl,
            onChanged: _onSearch,
            decoration: const InputDecoration(
              hintText: 'Search church, person, email or phone…',
              prefixIcon: Icon(LucideIcons.search, size: 18),
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 14),
          if (_selectedChurch != null) _buildDetail(theme),
          if (_memberMatches.isNotEmpty) ...[
            const PremiumSectionHeader(
              title: 'People',
              padding: EdgeInsets.only(bottom: 12, top: 6),
            ),
            ..._memberMatches.map(
              (m) => PremiumCard(
                radius: 14,
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                onTap: () => _openMember(m),
                child: Row(
                  children: [
                    Icon(
                      LucideIcons.user,
                      size: 18,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            m['full_name']?.toString().isNotEmpty == true
                                ? m['full_name'].toString()
                                : (m['email']?.toString() ?? 'Member'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                              color: theme.colorScheme.onSurface,
                            ),
                          ),
                          Text(
                            [
                              if (m['role'] != null) m['role'].toString(),
                              if (m['email'] != null) m['email'].toString(),
                            ].join(' · '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
          const PremiumSectionHeader(
            title: 'Churches',
            padding: EdgeInsets.only(bottom: 12, top: 6),
          ),
          if (_loading)
            const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: CircularProgressIndicator(),
              ),
            )
          else if (_churches.isEmpty)
            const PremiumCard(
              padding: EdgeInsets.zero,
              child: PremiumEmpty(
                dense: true,
                icon: LucideIcons.church,
                title: 'No churches found',
                subtitle: 'Try a different search.',
              ),
            )
          else
            ..._churches.map(
              (c) => PremiumCard(
                radius: 14,
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                onTap: () => _selectChurch(c),
                child: Row(
                  children: [
                    Icon(
                      LucideIcons.church,
                      size: 18,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        c['name']?.toString() ?? 'Church',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                          color: theme.colorScheme.onSurface,
                        ),
                      ),
                    ),
                    if (_selectedChurch?['id']?.toString() ==
                        c['id']?.toString())
                      PremiumPill(
                        label: 'SELECTED',
                        dense: true,
                        color: theme.colorScheme.primary,
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildPlatformUsage(ThemeData theme) {
    final u = _platformUsage;
    if (u == null) return const SizedBox.shrink();
    final plans = (u['plan_counts'] is Map)
        ? Map<String, dynamic>.from(u['plan_counts'] as Map)
        : <String, dynamic>{};
    final top = (u['top_churches'] is List)
        ? (u['top_churches'] as List)
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList()
        : <Map<String, dynamic>>[];
    String n(dynamic v) => v is num ? v.round().toString() : '$v';
    return PremiumCard(
      radius: 18,
      margin: EdgeInsets.zero,
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Platform streaming usage (${u['window_days'] ?? 30}d)',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w900,
                    color: theme.colorScheme.onSurface,
                  ),
                ),
              ),
              PremiumPill(
                label: 'SHARED CF STREAM ACCOUNT',
                dense: true,
                color: theme.colorScheme.primary,
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: _stat(theme, 'Churches',
                    '${u['churches'] ?? 0} (${u['paid_churches'] ?? 0} paid / ${u['trial_churches'] ?? 0} trial)'),
              ),
              Expanded(
                child: _stat(theme, 'Plans', plans.isEmpty
                    ? '—'
                    : plans.entries.map((e) => '${e.key} ${e.value}').join(' · ')),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: _stat(
                    theme,
                    'This week (used / capacity)',
                    '${n(u['weekly_used_minutes'])} / ${n(u['weekly_capacity_minutes'])} min'),
              ),
              Expanded(
                child: _stat(theme, 'Window minutes',
                    '${n(u['window_used_minutes'])} min'),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: _stat(
                    theme,
                    'Streams / recordings',
                    '${u['window_streams'] ?? 0} · ${u['window_recordings'] ?? 0} archived to R2'),
              ),
              Expanded(
                child: _stat(
                    theme,
                    'Est. delivery',
                    'USD ${u['estimated_delivery_usd'] ?? 0} / K${u['estimated_delivery_zmw'] ?? 0}'),
              ),
            ],
          ),
          if (top.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text(
              'Top churches by minutes',
              style: theme.textTheme.labelSmall?.copyWith(
                fontWeight: FontWeight.w800,
                letterSpacing: 0.8,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 6),
            ...top.take(6).map(
                  (t) => Padding(
                    padding: const EdgeInsets.only(bottom: 2),
                    child: Text(
                      '${t['church'] ?? 'Church'} · ${t['plan'] ?? 'silver'} · ${t['minutes'] ?? 0} min',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
          ],
        ],
      ),
    );
  }

  Widget _buildDetail(ThemeData theme) {
    final church = _selectedChurch!;
    final cfg = _config;
    final ent = _entitlement;
    if (_busy && cfg == null && ent == null) {
      return const PremiumCard(
        padding: EdgeInsets.all(24),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    final isPaid = ent?.isPaid ?? (cfg?['is_paid'] == true);
    final totalEffective = ent?.trialTotalEffective ??
        ((cfg?['trial_minutes_total'] as num?)?.toInt() ?? 0) +
            ((cfg?['bonus_minutes'] as num?)?.toInt() ?? 0);
    final used =
        ent?.trialUsed ?? (cfg?['trial_minutes_used'] as num?)?.toInt() ?? 0;
    final bonus =
        ent?.bonusMinutes ?? (cfg?['bonus_minutes'] as num?)?.toInt() ?? 0;
    final weeklyMax =
        ent?.weeklyMax ?? (cfg?['max_minutes_per_week'] as num?)?.toInt() ?? 0;
    final planLabel = ent == null
        ? (isPaid ? 'PAID' : 'TRIAL')
        : '${ent.planLabel.toUpperCase()}'
            '${ent.planManaged ? '' : ' · OVERRIDE'}';
    final planSource = ent == null
        ? ''
        : ' · ${ent.allowanceSource == 'config' ? 'pinned override' : 'plan allowance'}'
            '${ent.planActive ? '' : ' (billed plan lapsed → ${ent.billedPlan ?? 'silver'})'}';
    final weeklyText = ent?.unlimitedWeekly == true
        ? '${ent?.weeklyUsed ?? 0} / unlimited min'
        : '${ent?.weeklyUsed ?? 0} / $weeklyMax min';
    return PremiumCard(
      radius: 18,
      margin: const EdgeInsets.only(bottom: 18),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  church['name']?.toString() ?? 'Church',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w900,
                    color: theme.colorScheme.onSurface,
                  ),
                ),
              ),
              PremiumPill(
                label: planLabel,
                dense: true,
                color: isPaid
                    ? const Color(0xFF059669)
                    : const Color(0xFFD97706),
                icon: isPaid ? LucideIcons.crown : LucideIcons.timer,
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            cfg == null
                ? 'No allowance row yet for ${church['name']} — granting minutes or saving a plan creates one.'
                : 'Streaming ID ${_resolvedId(church)}$planSource',
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          if (ent != null) ...[
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                PremiumPill(
                  label: '${ent.maxViewers} viewers',
                  dense: true,
                  color: theme.colorScheme.primary,
                ),
                PremiumPill(
                  label: '${ent.retentionDays}d retention',
                  dense: true,
                  color: theme.colorScheme.primary,
                ),
                PremiumPill(
                  label: '${ent.maxQuality}p max',
                  dense: true,
                  color: theme.colorScheme.primary,
                ),
                PremiumPill(
                  label: ent.canHd ? 'HD enabled' : '360p only',
                  dense: true,
                  color: ent.canHd
                      ? const Color(0xFF059669)
                      : theme.colorScheme.onSurfaceVariant,
                ),
              ],
            ),
          ],
          const SizedBox(height: 14),
          Row(
            children: [
              Expanded(
                child: _stat(
                  theme,
                  'Trial used',
                  '$used / $totalEffective min',
                ),
              ),
              Expanded(
                child: _stat(theme, 'COA bonus', '+$bonus min'),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: _stat(theme, 'This week', weeklyText),
              ),
              Expanded(
                child: _stat(
                  theme,
                  'Can stream now',
                  (ent?.canStream ?? isPaid) ? 'YES' : 'EXHAUSTED',
                ),
              ),
            ],
          ),
          if (_delivery != null) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: _stat(theme, 'Delivered 30d',
                      '${_delivery!['delivered_minutes'] ?? 0} min'),
                ),
                Expanded(
                  child: _stat(theme, 'Unique viewers',
                      '${_delivery!['unique_viewers'] ?? 0}'),
                ),
                Expanded(
                  child: _stat(theme, 'Est. delivery',
                      '\$${_delivery!['estimated_delivery_cost_usd'] ?? 0}'),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                'Delivered minutes = viewers × minutes watched (the real cost). '
                'Fair use for this plan: ${_delivery!['fair_use_viewers'] ?? 0} viewers.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
          const SizedBox(height: 16),
          Text(
            'GRANT MINUTES (ledgered)',
            style: theme.textTheme.labelSmall?.copyWith(
              fontWeight: FontWeight.w800,
              letterSpacing: 0.8,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              for (final m in [60, 240, 1000]) ...[
                Expanded(
                  child: OutlinedButton(
                    onPressed: _busy ? null : () => _grant(m),
                    child: Text('+$m'),
                  ),
                ),
                const SizedBox(width: 8),
              ],
            ],
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: _busy ? null : _customGrant,
              icon: const Icon(LucideIcons.pencil, size: 16),
              label: const Text('Custom amount / revoke minutes'),
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: _busy ? null : _editPlan,
              icon: const Icon(LucideIcons.slidersHorizontal, size: 16),
              label: const Text('PIN CUSTOM ALLOWANCE'),
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            child: OutlinedButton.icon(
              onPressed: _busy
                  ? null
                  : () => _setPlanManaged(ent?.planManaged == false),
              icon: Icon(
                ent?.planManaged == false
                    ? LucideIcons.refreshCw
                    : LucideIcons.lock,
                size: 16,
              ),
              label: Text(
                ent?.planManaged == false
                    ? 'FOLLOW CHURCH PLAN AGAIN'
                    : 'PIN OVERRIDE (CURRENTLY PLAN-MANAGED)',
              ),
            ),
          ),
          if (_grants.isNotEmpty) ...[
            const SizedBox(height: 16),
            Text(
              'Recent grants',
              style: theme.textTheme.labelSmall?.copyWith(
                fontWeight: FontWeight.w800,
                letterSpacing: 0.8,
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            ..._grants.map(
              (g) => Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  '${g['minutes']} min · ${g['note'] ?? ''} · ${g['created_at'] ?? ''}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _stat(ThemeData theme, String label, String value) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          value,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w900,
            color: theme.colorScheme.onSurface,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          label.toUpperCase(),
          style: theme.textTheme.labelSmall?.copyWith(
            fontSize: 9.5,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.6,
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }
}
