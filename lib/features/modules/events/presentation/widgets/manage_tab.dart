import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:intl/intl.dart';
import 'package:church_on_app/core/config/app_constants.dart';
import 'package:church_on_app/core/services/tenant_service.dart';
import 'package:church_on_app/core/widgets/premium_ui.dart';
import 'package:church_on_app/core/widgets/shimmer_loader.dart';

class ManageTab extends ConsumerStatefulWidget {
  final VoidCallback onCreateEvent;
  const ManageTab({super.key, required this.onCreateEvent});

  @override
  ConsumerState<ManageTab> createState() => _ManageTabState();
}

class _EventStats {
  int tickets = 0;
  int checkedIn = 0;
  double revenue = 0;
}

class _ManageTabState extends ConsumerState<ManageTab> {
  bool _loading = true;
  String? _error;
  int _eventCount = 0;
  int _upcomingCount = 0;
  int _ticketsSold = 0;
  int _checkedIn = 0;
  double _revenue = 0;
  final Map<String, _EventStats> _byEvent = {};
  List<Map<String, dynamic>> _events = [];

  @override
  void initState() {
    super.initState();
    _loadStats();
  }

  Future<void> _loadStats() async {
    final tenant = ref.read(currentTenantProvider);
    if (tenant == null) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = 'No church selected for this account.';
        });
      }
      return;
    }
    if (mounted && _error != null) setState(() => _error = null);
    try {
      final client = Supabase.instance.client;
      final eventsRes = await client
          .from('events')
          .select('id, title, date, ticket_price, max_capacity')
          .eq('tenant_id', tenant.id);
      final events = List<Map<String, dynamic>>.from(eventsRes);
      final now = DateTime.now();

      final regsRes = await client
          .from('event_registrations')
          .select(
              'event_id, ticket_quantity, rsvp_status, check_in_status, events!inner (ticket_price)')
          .eq('events.tenant_id', tenant.id);

      var tickets = 0;
      var checkedIn = 0;
      var revenue = 0.0;
      final byEvent = <String, _EventStats>{};
      for (final reg in List<Map<String, dynamic>>.from(regsRes)) {
        final status = (reg['rsvp_status'] ?? '').toString().toLowerCase();
        if (status.contains('cancel') || status.contains('decline')) continue;
        final qty = (reg['ticket_quantity'] as num?)?.toInt() ?? 1;
        final eventId = (reg['event_id'] ?? '').toString();
        final stats = byEvent.putIfAbsent(eventId, _EventStats.new);
        tickets += qty;
        stats.tickets += qty;
        if (reg['check_in_status'] == true) {
          checkedIn += qty;
          stats.checkedIn += qty;
        }
        final ev = reg['events'];
        if (ev is Map) {
          final price = (ev['ticket_price'] as num?)?.toDouble() ??
              (ev['price'] as num?)?.toDouble() ??
              0;
          revenue += price * qty;
          stats.revenue += price * qty;
        }
      }

      if (!mounted) return;
      setState(() {
        _eventCount = events.length;
        _upcomingCount = events.where((e) {
          final d = DateTime.tryParse((e['date'] ?? '').toString());
          return d != null && d.isAfter(now);
        }).length;
        _ticketsSold = tickets;
        _checkedIn = checkedIn;
        _revenue = revenue;
        _byEvent
          ..clear()
          ..addAll(byEvent);
        // Upcoming first (soonest), then most recent past — the event you are
        // about to run should never be buried under an old one.
        _events = [...events]..sort((a, b) {
            final ad = DateTime.tryParse((a['date'] ?? '').toString());
            final bd = DateTime.tryParse((b['date'] ?? '').toString());
            final aFuture = ad != null && ad.isAfter(now);
            final bFuture = bd != null && bd.isAfter(now);
            if (aFuture != bFuture) return aFuture ? -1 : 1;
            if (ad == null || bd == null) return 0;
            return aFuture ? ad.compareTo(bd) : bd.compareTo(ad);
          });
        _loading = false;
        _error = null;
      });
    } catch (e) {
      debugPrint('ManageTab stats failed: $e');
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load your event performance.';
      });
    }
  }

  double get _attendanceRate =>
      _ticketsSold == 0 ? 0 : (_checkedIn / _ticketsSold) * 100;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return RefreshIndicator(
      onRefresh: _loadStats,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 26),
        children: [
          GestureDetector(
            onTap: widget.onCreateEvent,
            child: PremiumHero(
              margin: EdgeInsets.zero,
              badge: 'Your console',
              title: 'Host an event',
              subtitle: 'Tickets, live streams, check-in & payouts in one place.',
              leading: Container(
                width: 46,
                height: 46,
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: const Icon(
                  LucideIcons.plus,
                  color: Color(0xFF1F1B00),
                  size: 22,
                ),
              ),
              actions: [
                Container(
                  padding: const EdgeInsets.all(9),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(
                    LucideIcons.arrowRight,
                    size: 16,
                    color: Color(0xFF1F1B00),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 22),
          const PremiumSectionHeader(
            title: 'Event performance',
            icon: LucideIcons.barChart3,
            padding: EdgeInsets.only(bottom: 12),
          ),
          if (_loading) ...[
            Row(
              children: const [
                Expanded(child: _MetricCardSkeleton()),
                SizedBox(width: 12),
                Expanded(child: _MetricCardSkeleton()),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: const [
                Expanded(child: _MetricCardSkeleton()),
                SizedBox(width: 12),
                Expanded(child: _MetricCardSkeleton()),
              ],
            ),
            const SizedBox(height: 12),
            const _WideCardSkeleton(),
          ] else if (_error != null)
            PremiumCard(
              padding: EdgeInsets.zero,
              child: PremiumEmpty(
                dense: true,
                icon: LucideIcons.wifiOff,
                title: 'Performance unavailable',
                subtitle: _error!,
                actionLabel: 'RETRY',
                onAction: _loadStats,
              ),
            )
          else ...[
            Row(
              children: [
                Expanded(
                  child: PremiumStatCard(
                    label: 'Tickets sold',
                    value: '$_ticketsSold',
                    icon: LucideIcons.ticket,
                    caption: _upcomingCount == 0
                        ? 'no upcoming events'
                        : '$_upcomingCount upcoming',
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: PremiumStatCard(
                    label: 'Revenue',
                    value: 'K${_revenue.toStringAsFixed(0)}',
                    icon: LucideIcons.wallet,
                    color: const Color(0xFF059669),
                    caption: 'confirmed tickets',
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: PremiumStatCard(
                    label: 'Checked in',
                    value: '$_checkedIn',
                    icon: LucideIcons.userCheck,
                    color: const Color(0xFF2563EB),
                    caption: 'scan at the door',
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: PremiumStatCard(
                    label: 'Attendance',
                    value: '${_attendanceRate.toStringAsFixed(0)}%',
                    icon: LucideIcons.clipboardCheck,
                    color: const Color(0xFFD97706),
                    caption: 'of tickets sold',
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            PremiumCard(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
              child: Row(
                children: [
                  Icon(
                    LucideIcons.calendarDays,
                    size: 17,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      '$_eventCount events hosted · $_upcomingCount still upcoming',
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: theme.colorScheme.onSurface,
                      ),
                    ),
                  ),
                  TextButton(
                    onPressed: widget.onCreateEvent,
                    style: TextButton.styleFrom(
                      foregroundColor: theme.colorScheme.primary,
                      textStyle: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.4,
                      ),
                    ),
                    child: const Text('NEW EVENT'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 22),
            PremiumSectionHeader(
              title: 'Event breakdown',
              subtitle: _events.isEmpty
                  ? null
                  : '${_events.length} event${_events.length == 1 ? '' : 's'}',
              icon: LucideIcons.listChecks,
              padding: const EdgeInsets.only(bottom: 12),
            ),
            if (_events.isEmpty)
              PremiumCard(
                padding: EdgeInsets.zero,
                child: PremiumEmpty(
                  dense: true,
                  icon: LucideIcons.calendarPlus,
                  title: 'No events yet',
                  subtitle:
                      'Publish your first event to start selling tickets and tracking attendance.',
                  actionLabel: 'CREATE EVENT',
                  onAction: widget.onCreateEvent,
                ),
              )
            else
              ..._events.map((e) => _buildEventRow(e)),
          ],
        ],
      ),
    );
  }

  Widget _buildEventRow(Map<String, dynamic> event) {
    final theme = Theme.of(context);
    final id = (event['id'] ?? '').toString();
    final stats = _byEvent[id] ?? _EventStats();
    final date = DateTime.tryParse((event['date'] ?? '').toString());
    final price = (event['ticket_price'] as num?)?.toDouble() ?? 0;
    final capacity = (event['max_capacity'] as num?)?.toInt();
    final isUpcoming = date != null && date.isAfter(DateTime.now());
    final dateLabel = date == null
        ? 'Date not set'
        : DateFormat('EEE, d MMM yyyy · h:mm a').format(date.toLocal());

    return PremiumCard(
      radius: 18,
      margin: const EdgeInsets.only(bottom: 11),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 38,
                height: 38,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: (isUpcoming
                          ? AppConstants.sunflowerYellow
                          : theme.colorScheme.onSurfaceVariant)
                      .withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  isUpcoming ? LucideIcons.calendarClock : LucideIcons.history,
                  size: 17,
                  color: isUpcoming
                      ? theme.colorScheme.primary
                      : theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      event['title']?.toString() ?? 'Untitled event',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        color: theme.colorScheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      dateLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontSize: 11,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              PremiumPill(
                label: isUpcoming ? 'UPCOMING' : 'PAST',
                color: isUpcoming
                    ? const Color(0xFF059669)
                    : theme.colorScheme.onSurfaceVariant,
                dense: true,
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _miniStat(
                '${stats.tickets} tickets',
                LucideIcons.ticket,
                theme.colorScheme.primary,
              ),
              _miniStat(
                '${stats.checkedIn} in',
                LucideIcons.userCheck,
                const Color(0xFF2563EB),
              ),
              _miniStat(
                'K${stats.revenue.toStringAsFixed(0)}',
                LucideIcons.wallet,
                const Color(0xFF059669),
              ),
              if (capacity != null)
                _miniStat(
                  '$capacity cap',
                  LucideIcons.users,
                  theme.colorScheme.onSurfaceVariant,
                ),
              if (price > 0)
                _miniStat(
                  'K${price.toStringAsFixed(0)}/ticket',
                  LucideIcons.tag,
                  theme.colorScheme.onSurfaceVariant,
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _miniStat(String text, IconData icon, Color color) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 5),
          Text(
            text,
            style: theme.textTheme.labelSmall?.copyWith(
              fontSize: 10.5,
              fontWeight: FontWeight.w800,
              color: theme.colorScheme.onSurface,
            ),
          ),
        ],
      ),
    );
  }
}

class _MetricCardSkeleton extends StatelessWidget {
  const _MetricCardSkeleton();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      height: 112,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: theme.colorScheme.outlineVariant.withValues(alpha: 0.55),
        ),
      ),
      child: const Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ShimmerLoader.rectangular(width: 28, height: 28),
          SizedBox(height: 12),
          ShimmerLoader.rectangular(width: 74, height: 20),
          SizedBox(height: 8),
          ShimmerLoader.rectangular(width: 96, height: 11),
        ],
      ),
    );
  }
}

class _WideCardSkeleton extends StatelessWidget {
  const _WideCardSkeleton();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      height: 62,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: theme.colorScheme.outlineVariant.withValues(alpha: 0.55),
        ),
      ),
      child: const Center(
        child: ShimmerLoader.rectangular(height: 14),
      ),
    );
  }
}
