import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Product analytics for the COA team: how the app is actually used.
///
/// Everything here comes from the app's own `app_events` (batched by
/// `AnalyticsService`, one row per event with screen, platform, version and
/// session), aggregated server-side by staff-only RPCs. No third-party SDK
/// owns this data.
class ProductAnalyticsScreen extends ConsumerStatefulWidget {
  const ProductAnalyticsScreen({super.key});

  @override
  ConsumerState<ProductAnalyticsScreen> createState() =>
      _ProductAnalyticsScreenState();
}

class _ProductAnalyticsScreenState extends ConsumerState<ProductAnalyticsScreen> {
  int _days = 30;
  Map<String, dynamic>? _data;
  List<Map<String, dynamic>> _cohorts = const [];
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
      final client = Supabase.instance.client;
      final data = await client.rpc('get_product_analytics', params: {'p_days': _days});
      final cohorts = await client.rpc('get_user_retention_cohorts', params: {'p_weeks': 8});
      if (!mounted) return;
      setState(() {
        _data = data is Map ? Map<String, dynamic>.from(data) : null;
        _cohorts = (cohorts is List)
            ? cohorts.map((e) => Map<String, dynamic>.from(e as Map)).toList()
            : const [];
      });
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not load analytics: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  int _n(Object? v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Product analytics'),
        actions: [
          PopupMenuButton<int>(
            tooltip: 'Period',
            icon: const Icon(LucideIcons.calendarRange),
            initialValue: _days,
            onSelected: (v) {
              setState(() => _days = v);
              _load();
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 7, child: Text('Last 7 days')),
              PopupMenuItem(value: 30, child: Text('Last 30 days')),
              PopupMenuItem(value: 90, child: Text('Last 90 days')),
            ],
          ),
          IconButton(
            tooltip: 'Refresh',
            icon: const Icon(LucideIcons.refreshCw, size: 18),
            onPressed: _load,
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _load,
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text(_error!,
                          style: TextStyle(color: theme.colorScheme.error)),
                    ),
                  if (_data != null) ...[
                    _kpis(theme, _data!),
                    const SizedBox(height: 20),
                    _sectionTitle(theme, 'Daily active people'),
                    _dailyBars(theme, (_data!['daily'] as List?) ?? const []),
                    const SizedBox(height: 20),
                    _sectionTitle(theme, 'Most used screens'),
                    _ranked(theme, (_data!['top_screens'] as List?) ?? const [],
                        labelKey: 'screen', secondary: (m) =>
                            '${_n(m['users'])} people · ${m['avg_seconds'] ?? 0}s avg'),
                    const SizedBox(height: 20),
                    _sectionTitle(theme, 'Top events'),
                    _ranked(theme, (_data!['top_events'] as List?) ?? const [],
                        labelKey: 'event',
                        secondary: (m) => '${_n(m['users'])} people'),
                    const SizedBox(height: 20),
                    _sectionTitle(theme, 'Platforms'),
                    Wrap(
                      spacing: 8,
                      children: [
                        for (final p in ((_data!['platforms'] as List?) ?? const []))
                          Chip(
                            label: Text(
                                '${(p as Map)['platform'] ?? 'unknown'} · ${_n(p['count'])}'),
                          ),
                      ],
                    ),
                    const SizedBox(height: 24),
                    _sectionTitle(theme, 'Weekly retention cohorts'),
                    Text(
                      'Of the people who first appeared in a week, the share that came back in later weeks.',
                      style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurface.withValues(alpha: 0.6)),
                    ),
                    const SizedBox(height: 8),
                    _cohortTable(theme),
                  ],
                  const SizedBox(height: 40),
                ],
              ),
            ),
    );
  }

  Widget _sectionTitle(ThemeData theme, String title) => Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Text(title.toUpperCase(),
            style: theme.textTheme.titleSmall
                ?.copyWith(fontWeight: FontWeight.w800, letterSpacing: 1)),
      );

  Widget _kpis(ThemeData theme, Map<String, dynamic> d) {
    final items = <String, String>{
      'MAU': _n(d['mau']).toString(),
      'WAU': _n(d['wau']).toString(),
      'DAU': _n(d['dau']).toString(),
      'Active in period': _n(d['active_users']).toString(),
      'New people': _n(d['new_users']).toString(),
      'Sessions': _n(d['sessions']).toString(),
      'Events': _n(d['total_events']).toString(),
    };
    return Wrap(
      spacing: 10,
      runSpacing: 10,
      children: [
        for (final e in items.entries)
          Container(
            width: 150,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: theme.colorScheme.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: theme.colorScheme.outlineVariant),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(e.value,
                    style: theme.textTheme.titleLarge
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

  Widget _dailyBars(ThemeData theme, List<dynamic> daily) {
    if (daily.isEmpty) {
      return Text('No events in this period yet.',
          style: theme.textTheme.bodySmall);
    }
    final users = daily
        .map((e) => _n((e as Map)['users']))
        .fold<int>(1, (a, b) => a > b ? a : b);
    return SizedBox(
      height: 90,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (final d in daily)
            Expanded(
              child: Tooltip(
                message: '${(d as Map)['day']} · ${_n(d['users'])} people',
                child: Container(
                  margin: const EdgeInsets.symmetric(horizontal: 1),
                  height: 90 * (_n(d['users']) / users).clamp(0.02, 1.0),
                  decoration: BoxDecoration(
                    color: theme.primaryColor.withValues(alpha: 0.7),
                    borderRadius:
                        const BorderRadius.vertical(top: Radius.circular(2)),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _ranked(
    ThemeData theme,
    List<dynamic> rows, {
    required String labelKey,
    required String Function(Map<String, dynamic>) secondary,
  }) {
    if (rows.isEmpty) {
      return Text('Nothing yet.', style: theme.textTheme.bodySmall);
    }
    final max = rows
        .map((e) => _n((e as Map)['count']))
        .fold<int>(1, (a, b) => a > b ? a : b);
    return Column(
      children: [
        for (final raw in rows.take(12))
          Builder(builder: (context) {
            final m = Map<String, dynamic>.from(raw as Map);
            final count = _n(m['count']);
            return Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  SizedBox(
                    width: 140,
                    child: Text(
                      m[labelKey]?.toString() ?? '-',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall
                          ?.copyWith(fontWeight: FontWeight.w600),
                    ),
                  ),
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: count / max,
                        minHeight: 10,
                        backgroundColor:
                            theme.colorScheme.surfaceContainerHighest,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 96,
                    child: Text(
                      '$count · ${secondary(m)}',
                      textAlign: TextAlign.right,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall,
                    ),
                  ),
                ],
              ),
            );
          }),
      ],
    );
  }

  Widget _cohortTable(ThemeData theme) {
    if (_cohorts.isEmpty) {
      return Text('Not enough history yet.', style: theme.textTheme.bodySmall);
    }
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: DataTable(
        headingRowHeight: 32,
        dataRowMinHeight: 30,
        dataRowMaxHeight: 34,
        columnSpacing: 18,
        columns: const [
          DataColumn(label: Text('Cohort', style: TextStyle(fontSize: 11))),
          DataColumn(label: Text('People', style: TextStyle(fontSize: 11))),
          DataColumn(label: Text('W0', style: TextStyle(fontSize: 11))),
          DataColumn(label: Text('W1', style: TextStyle(fontSize: 11))),
          DataColumn(label: Text('W2', style: TextStyle(fontSize: 11))),
          DataColumn(label: Text('W3', style: TextStyle(fontSize: 11))),
          DataColumn(label: Text('W4', style: TextStyle(fontSize: 11))),
        ],
        rows: [
          for (final c in _cohorts)
            DataRow(cells: [
              DataCell(Text('${c['cohort']}'.split(' ').first,
                  style: const TextStyle(fontSize: 11))),
              DataCell(Text('${_n(c['size'])}',
                  style: const TextStyle(fontSize: 11))),
              for (var w = 0; w < 5; w++)
                DataCell(Builder(builder: (context) {
                  final weeks = (c['weeks'] as Map?) ?? const {};
                  final v = weeks['$w'];
                  final size = _n(c['size']);
                  if (v == null || size == 0) return const Text('-', style: TextStyle(fontSize: 11));
                  final pct = (_n(v) / size * 100).round();
                  return Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: theme.primaryColor.withValues(alpha: (pct / 100).clamp(0.05, 0.5)),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text('$pct%', style: const TextStyle(fontSize: 11)),
                  );
                })),
            ]),
        ],
      ),
    );
  }
}
