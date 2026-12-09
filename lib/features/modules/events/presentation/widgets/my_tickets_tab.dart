import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:intl/intl.dart';

import 'package:church_on_app/core/config/app_constants.dart';
import 'package:church_on_app/core/widgets/app_image.dart';
import 'package:church_on_app/core/widgets/shimmer_loader.dart';
import 'package:church_on_app/core/widgets/premium_ui.dart';
import 'package:church_on_app/features/events/data/event_ticketing_service.dart';
import 'package:church_on_app/features/modules/events/presentation/event_eticket_screen.dart';

class MyTicketsTab extends ConsumerWidget {
  final VoidCallback onBrowseEvents;
  const MyTicketsTab({super.key, required this.onBrowseEvents});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final myTicketsAsync = ref.watch(myEventTicketsProvider);

    return myTicketsAsync.when(
      skipLoadingOnRefresh: true,
      data: (tickets) {
        if (tickets.isEmpty) {
          return ListView(
            padding: const EdgeInsets.fromLTRB(20, 30, 20, 20),
            children: [
              PremiumCard(
                padding: EdgeInsets.zero,
                child: PremiumEmpty(
                  icon: LucideIcons.ticket,
                  title: 'No tickets yet',
                  subtitle:
                      'Your e-tickets appear here the moment a ticket order is confirmed — with a QR code ready for check-in.',
                  actionLabel: 'BROWSE EVENTS',
                  onAction: onBrowseEvents,
                ),
              ),
            ],
          );
        }

        // Valid tickets first (you need those at the door), then used, then the
        // rest — never bury an actionable ticket under a spent one.
        final ordered = [...tickets]..sort((a, b) {
            final rank = _statusRank(a.status).compareTo(_statusRank(b.status));
            if (rank != 0) return rank;
            final ad = a.eventDate ?? DateTime.fromMillisecondsSinceEpoch(0);
            final bd = b.eventDate ?? DateTime.fromMillisecondsSinceEpoch(0);
            return bd.compareTo(ad);
          });

        return RefreshIndicator(
          onRefresh: () async => ref.invalidate(myEventTicketsProvider),
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
            children: [
              _buildSummaryStrip(context, tickets),
              const SizedBox(height: 18),
              ...ordered.map((t) => _buildTicketCard(context, t)),
            ],
          ),
        );
      },
      loading: () => const _TicketSkeleton(),
      error: (err, stack) => ListView(
        padding: const EdgeInsets.fromLTRB(20, 30, 20, 20),
        children: [
          PremiumCard(
            padding: EdgeInsets.zero,
            child: PremiumEmpty(
              icon: LucideIcons.wifiOff,
              title: 'Could not load your tickets',
              subtitle: 'Check your connection and try again.',
              actionLabel: 'RETRY',
              onAction: () => ref.invalidate(myEventTicketsProvider),
            ),
          ),
        ],
      ),
    );
  }

  int _statusRank(String status) {
    switch (status) {
      case 'valid':
        return 0;
      case 'pending':
        return 1;
      case 'used':
        return 2;
      default:
        return 3;
    }
  }

  Color _statusColor(String status) {
    switch (status) {
      case 'valid':
        return const Color(0xFF059669);
      case 'used':
        return const Color(0xFF2563EB);
      case 'pending':
        return const Color(0xFFD97706);
      case 'refunded':
      case 'cancelled':
        return const Color(0xFFDC2626);
      case 'transferred':
        return const Color(0xFF7C3AED);
      default:
        return const Color(0xFF64748B);
    }
  }

  IconData _statusIcon(String status) {
    switch (status) {
      case 'valid':
        return LucideIcons.checkCircle;
      case 'used':
        return LucideIcons.checkCheck;
      case 'pending':
        return LucideIcons.clock;
      case 'refunded':
        return LucideIcons.rotateCcw;
      case 'cancelled':
        return LucideIcons.xCircle;
      case 'transferred':
        return LucideIcons.arrowRightLeft;
      default:
        return LucideIcons.ticket;
    }
  }

  Widget _buildSummaryStrip(BuildContext context, List<EventTicket> tickets) {
    final theme = Theme.of(context);
    final valid = tickets.where((t) => t.status == 'valid').length;
    final used = tickets.where((t) => t.status == 'used').length;

    Widget chip(String label, String value, Color tint, IconData icon) {
      return Expanded(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 10),
          decoration: BoxDecoration(
            color: tint.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(
            children: [
              Icon(icon, size: 15, color: tint),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      value,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontSize: 16,
                        fontWeight: FontWeight.w900,
                        color: tint,
                        height: 1.05,
                      ),
                    ),
                    const SizedBox(height: 1),
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        fontSize: 9.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.4,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Row(
      children: [
        chip('TOTAL', '${tickets.length}', theme.colorScheme.primary,
            LucideIcons.ticket),
        const SizedBox(width: 9),
        chip('VALID', '$valid', const Color(0xFF059669),
            LucideIcons.checkCircle),
        const SizedBox(width: 9),
        chip('CHECKED IN', '$used', const Color(0xFF2563EB),
            LucideIcons.checkCheck),
      ],
    );
  }

  Widget _buildTicketCard(BuildContext context, EventTicket ticket) {
    final theme = Theme.of(context);
    final color = _statusColor(ticket.status);
    final hasImage = (ticket.eventImageUrl ?? '').trim().isNotEmpty;
    final dateLabel = ticket.eventDate != null
        ? DateFormat('EEE, d MMM · h:mm a').format(ticket.eventDate!.toLocal())
        : null;

    return PremiumCard(
      radius: 18,
      padding: EdgeInsets.zero,
      margin: const EdgeInsets.only(bottom: 13),
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => EventEticketScreen(ticketId: ticket.id)),
      ),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Ticket stub — status rail down the left edge.
            Container(width: 4, color: color),
            Padding(
              padding: const EdgeInsets.all(12),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: SizedBox(
                  width: 62,
                  height: 62,
                  child: hasImage
                      ? AppImage(
                          ticket.eventImageUrl!,
                          width: 62,
                          height: 62,
                          fit: BoxFit.cover,
                          placeholder: _thumbPlaceholder(theme),
                          errorWidget: (c, u) => _thumbPlaceholder(theme),
                        )
                      : _thumbPlaceholder(theme),
                ),
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(0, 14, 10, 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            ticket.eventTitle ?? 'Event',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w800,
                              height: 1.25,
                              letterSpacing: -0.1,
                              color: theme.colorScheme.onSurface,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        PremiumPill(
                          label: ticket.status.toUpperCase(),
                          icon: _statusIcon(ticket.status),
                          color: color,
                          dense: true,
                        ),
                      ],
                    ),
                    if (dateLabel != null) ...[
                      const SizedBox(height: 6),
                      Row(
                        children: [
                          Icon(
                            LucideIcons.calendarClock,
                            size: 12,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 5),
                          Expanded(
                            child: Text(
                              dateLabel,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                fontSize: 11.5,
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                    const SizedBox(height: 7),
                    Row(
                      children: [
                        if ((ticket.tierName ?? '').isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(right: 8),
                            child: PremiumPill(
                              label: ticket.tierName!.toUpperCase(),
                              icon: LucideIcons.tag,
                              color: AppConstants.sunflowerYellow,
                              dense: true,
                            ),
                          ),
                        if (ticket.unitPrice != null)
                          Text(
                            'K${ticket.unitPrice!.toStringAsFixed(0)}',
                            style: theme.textTheme.labelSmall?.copyWith(
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                              color: theme.colorScheme.onSurface,
                            ),
                          ),
                        const Spacer(),
                        Text(
                          'VIEW TICKET',
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontSize: 9,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 0.6,
                            color: theme.colorScheme.primary,
                          ),
                        ),
                        const SizedBox(width: 3),
                        Icon(
                          LucideIcons.chevronRight,
                          size: 13,
                          color: theme.colorScheme.primary,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _thumbPlaceholder(ThemeData theme) {
    return Container(
      color: AppConstants.sunflowerYellow.withValues(alpha: 0.14),
      alignment: Alignment.center,
      child: Icon(
        LucideIcons.calendar,
        size: 24,
        color: theme.colorScheme.primary.withValues(alpha: 0.6),
      ),
    );
  }
}

class _TicketSkeleton extends StatelessWidget {
  const _TicketSkeleton();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
      itemCount: 4,
      itemBuilder: (context, index) {
        return Container(
          margin: const EdgeInsets.only(bottom: 13),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: theme.colorScheme.surface,
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              color: theme.colorScheme.outlineVariant.withValues(alpha: 0.55),
            ),
          ),
          child: Row(
            children: [
              const ClipRRect(
                borderRadius: BorderRadius.all(Radius.circular(12)),
                child: ShimmerLoader.rectangular(width: 62, height: 62),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const ShimmerLoader.rectangular(width: 180, height: 14),
                    const SizedBox(height: 9),
                    const ShimmerLoader.rectangular(width: 120, height: 11),
                    const SizedBox(height: 9),
                    ShimmerLoader.rectangular(
                      width: MediaQuery.of(context).size.width * 0.22,
                      height: 10,
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
