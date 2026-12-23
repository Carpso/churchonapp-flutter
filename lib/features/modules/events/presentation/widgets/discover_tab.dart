import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:intl/intl.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter/services.dart';
import 'package:church_on_app/core/config/app_constants.dart';
import 'package:church_on_app/core/widgets/app_image.dart';
import 'package:church_on_app/features/events/data/event_service.dart';
import 'package:church_on_app/core/widgets/shimmer_loader.dart';
import 'package:church_on_app/core/widgets/premium_ui.dart';
import 'package:church_on_app/core/providers/profile_provider.dart';
import 'package:church_on_app/core/services/deep_links.dart';
import 'package:church_on_app/features/modules/events/presentation/event_details_screen.dart';

enum _DiscoverFilter { all, mine, interchurch, free }

class DiscoverTab extends ConsumerStatefulWidget {
  const DiscoverTab({super.key});

  @override
  ConsumerState<DiscoverTab> createState() => _DiscoverTabState();
}

class _DiscoverTabState extends ConsumerState<DiscoverTab> {
  _DiscoverFilter _filter = _DiscoverFilter.all;

  @override
  Widget build(BuildContext context) {
    final eventsAsync = ref.watch(eventsStreamProvider);

    return eventsAsync.when(
      skipLoadingOnRefresh: true,
      data: (events) {
        if (events.isEmpty) {
          return ListView(
            padding: const EdgeInsets.fromLTRB(20, 30, 20, 20),
            children: const [
              PremiumCard(
                padding: EdgeInsets.zero,
                child: PremiumEmpty(
                  icon: LucideIcons.calendarOff,
                  title: 'No events yet',
                  subtitle:
                      'Concerts, conferences and church gatherings posted by your church will appear here.',
                ),
              ),
            ],
          );
        }

        // Scope filter: All / My church / Interchurch / Free. The events
        // stream is platform-wide (RLS-global), so "my church" is resolved
        // against the viewer's own tenant — never a hardcoded tenant.
        final myTenantId = ref.read(profileProvider).value?.tenantId;
        final visible = events.where((e) => _matchesFilter(e, myTenantId));

        // Order: upcoming (soonest first), then the most recent past events so
        // the hub is never an empty "No upcoming events" wall when a church has
        // no future event scheduled.
        final now = DateTime.now();
        final upcoming = visible.where((e) => e.date.isAfter(now)).toList()
          ..sort((a, b) => a.date.compareTo(b.date));
        final past = visible.where((e) => !e.date.isAfter(now)).toList()
          ..sort((a, b) => b.date.compareTo(a.date));

        return RefreshIndicator(
          onRefresh: () async {
            ref.invalidate(eventsStreamProvider);
          },
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
            children: [
              _buildFilterRow(context, events, myTenantId),
              const SizedBox(height: 14),
              if (visible.isEmpty)
                PremiumCard(
                  padding: EdgeInsets.zero,
                  child: PremiumEmpty(
                    dense: true,
                    icon: LucideIcons.calendarX,
                    title: 'Nothing in this view',
                    subtitle: _filter == _DiscoverFilter.interchurch
                        ? 'No interchurch events are posted right now. Events other churches open to the whole COA family will appear here.'
                        : _filter == _DiscoverFilter.mine
                            ? 'Your church has not posted events in this view yet.'
                            : 'No events match this filter yet.',
                    actionLabel: 'SHOW ALL',
                    onAction: () => setState(() => _filter = _DiscoverFilter.all),
                  ),
                ),
              if (upcoming.isNotEmpty)
                _sectionHeader(
                  context,
                  upcoming.length == 1
                      ? 'UPCOMING EVENT'
                      : 'UPCOMING EVENTS',
                  count: upcoming.length,
                ),
              ...upcoming.map((e) => _buildPremiumEventCard(context, ref, e)),
              if (past.isNotEmpty)
                _sectionHeader(
                  context,
                  upcoming.isEmpty ? 'RECENT EVENTS' : 'PAST EVENTS',
                  count: past.length,
                  muted: true,
                ),
              ...past.take(10).map((e) => _buildPremiumEventCard(context, ref, e)),
            ],
          ),
        );
      },
      loading: () => ListView.builder(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
        itemCount: 3,
        itemBuilder: (context, index) => _buildEventSkeleton(context),
      ),
      error: (err, stack) => ListView(
        padding: const EdgeInsets.fromLTRB(20, 30, 20, 20),
        children: [
          PremiumCard(
            padding: EdgeInsets.zero,
            child: PremiumEmpty(
              icon: LucideIcons.calendarX,
              title: 'Could not load events',
              subtitle: 'Check your connection and try again.',
              actionLabel: 'RETRY',
              onAction: () => ref.invalidate(eventsStreamProvider),
            ),
          ),
        ],
      ),
    );
  }

  bool _matchesFilter(ChurchEvent e, String? myTenantId) {
    switch (_filter) {
      case _DiscoverFilter.all:
        return true;
      case _DiscoverFilter.mine:
        return myTenantId != null &&
            myTenantId.isNotEmpty &&
            e.tenantId == myTenantId;
      case _DiscoverFilter.interchurch:
        return e.interchurch;
      case _DiscoverFilter.free:
        return e.ticketPrice == 0;
    }
  }

  Widget _buildFilterRow(
    BuildContext context,
    List<ChurchEvent> events,
    String? myTenantId,
  ) {
    final theme = Theme.of(context);
    final counts = <_DiscoverFilter, int>{
      _DiscoverFilter.all: events.length,
      _DiscoverFilter.mine: myTenantId == null
          ? 0
          : events.where((e) => e.tenantId == myTenantId).length,
      _DiscoverFilter.interchurch:
          events.where((e) => e.interchurch).length,
      _DiscoverFilter.free: events.where((e) => e.ticketPrice == 0).length,
    };

    Widget chip(_DiscoverFilter f, String label, IconData icon) {
      final selected = _filter == f;
      return Padding(
        padding: const EdgeInsets.only(right: 8),
        child: ChoiceChip(
          selected: selected,
          showCheckmark: false,
          onSelected: (_) => setState(() => _filter = f),
          avatar: Icon(
            icon,
            size: 13,
            color: selected
                ? theme.colorScheme.onPrimary
                : theme.colorScheme.onSurfaceVariant,
          ),
          label: Text('${counts[f]} · $label'),
          labelStyle: theme.textTheme.labelSmall?.copyWith(
            fontSize: 11,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.3,
            color: selected
                ? theme.colorScheme.onPrimary
                : theme.colorScheme.onSurface,
          ),
          selectedColor: theme.colorScheme.primary,
          backgroundColor:
              theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.55),
          side: BorderSide(
            color: selected
                ? Colors.transparent
                : theme.colorScheme.outlineVariant,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        ),
      );
    }

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          chip(_DiscoverFilter.all, 'ALL', LucideIcons.calendar),
          chip(_DiscoverFilter.mine, 'MY CHURCH', LucideIcons.church),
          chip(
            _DiscoverFilter.interchurch,
            'INTERCHURCH',
            LucideIcons.globe,
          ),
          chip(_DiscoverFilter.free, 'FREE', LucideIcons.ticket),
        ],
      ),
    );
  }

  Widget _sectionHeader(
    BuildContext context,
    String title, {
    int? count,
    bool muted = false,
  }) {
    final theme = Theme.of(context);
    final tint = muted ? theme.colorScheme.onSurfaceVariant : theme.colorScheme.primary;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12, top: 6),
      child: Row(
        children: [
          Container(
            width: 4,
            height: 16,
            decoration: BoxDecoration(
              color: tint,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              title,
              style: theme.textTheme.labelMedium?.copyWith(
                fontSize: 11.5,
                fontWeight: FontWeight.w800,
                letterSpacing: 1.0,
                color: theme.colorScheme.onSurface,
              ),
            ),
          ),
          if (count != null)
            PremiumPill(label: '$count', color: tint, dense: true),
        ],
      ),
    );
  }

  Map<String, dynamic> _eventMap(ChurchEvent event) => {
        'id': event.id,
        'title': event.title,
        'description': event.description,
        'date': DateFormat.yMMMd().format(event.date),
        'location': event.location,
        'cover': event.imageUrl,
        'price': event.ticketPrice.toInt(),
        'isLiveStream': false,
        'interchurch': event.interchurch,
        'tenant_id': event.tenantId,
        'speakers': event.speakers,
        'end_date': event.endDate != null
            ? DateFormat.yMMMd().format(event.endDate!)
            : '',
        'organizer_momo_phone': event.organizerMomoPhone,
        'organizer_momo_name': event.organizerMomoName,
      };

  void _openEvent(BuildContext context, ChurchEvent event) {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => EventDetailsScreen(event: _eventMap(event))),
    );
  }

  Future<void> _register(
    BuildContext context,
    WidgetRef ref,
    ChurchEvent event,
  ) async {
    try {
      await ref.read(eventServiceProvider).registerForEvent(event.id);
      ref.invalidate(eventsStreamProvider);
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('You are registered for ${event.title}'),
          backgroundColor: Colors.green.shade700,
        ),
      );
    } catch (e) {
      if (!context.mounted) return;
      if (e is AuthRequiredException) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(e.message),
            action: SnackBarAction(
              label: 'SIGN IN',
              onPressed: () => context.push('/login?redirect=/events'),
            ),
          ),
        );
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('$e'.replaceFirst('Exception: ', '')),
          backgroundColor: Colors.red.shade700,
        ),
      );
    }
  }

  Widget _buildPremiumEventCard(
    BuildContext context,
    WidgetRef ref,
    ChurchEvent event,
  ) {
    final theme = Theme.of(context);
    final isFree = event.ticketPrice == 0;
    final isPast = event.date.isBefore(DateTime.now());
    final hasImage = event.imageUrl.trim().isNotEmpty;

    return Semantics(
      button: true,
      label: 'Event: ${event.title} on ${DateFormat.yMMMd().format(event.date)}',
      child: PremiumCard(
        radius: 20,
        padding: EdgeInsets.zero,
        margin: const EdgeInsets.only(bottom: 16),
        onTap: () => _openEvent(context, event),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ClipRRect(
              borderRadius: const BorderRadius.vertical(top: Radius.circular(19)),
              child: SizedBox(
                height: 168,
                width: double.infinity,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    if (hasImage)
                      AppImage(
                        event.imageUrl,
                        height: 168,
                        width: double.infinity,
                        fit: BoxFit.cover,
                        placeholder: _imagePlaceholder(theme),
                        errorWidget: (c, u) => _imagePlaceholder(theme),
                      )
                    else
                      _imagePlaceholder(theme),
                    // Scrim keeps the date overlay readable on light posters.
                    Positioned(
                      left: 0,
                      right: 0,
                      bottom: 0,
                      height: 84,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              Colors.black.withValues(alpha: 0),
                              Colors.black.withValues(alpha: 0.55),
                            ],
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      left: 12,
                      top: 12,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          _overlayChip(
                            label: event.category.toUpperCase(),
                            icon: _categoryIcon(event.category),
                          ),
                          if (event.interchurch) ...[
                            const SizedBox(width: 7),
                            _overlayChip(
                              label: 'INTERCHURCH',
                              icon: LucideIcons.globe,
                            ),
                          ],
                        ],
                      ),
                    ),
                    Positioned(
                      right: 12,
                      top: 12,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 11,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: isFree
                              ? AppConstants.sunflowerYellow
                              : theme.colorScheme.surface,
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          isFree ? 'FREE' : 'K${event.ticketPrice.toStringAsFixed(0)}',
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontWeight: FontWeight.w900,
                            fontSize: 11,
                            letterSpacing: 0.4,
                            color: isFree
                                ? Colors.black87
                                : theme.colorScheme.primary,
                          ),
                        ),
                      ),
                    ),
                    Positioned(
                      left: 14,
                      bottom: 12,
                      right: 14,
                      child: Row(
                        children: [
                          Icon(
                            LucideIcons.clock,
                            size: 13,
                            color: Colors.white.withValues(alpha: 0.9),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              _dateLine(event),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 12,
                                fontWeight: FontWeight.w700,
                                shadows: [
                                  Shadow(color: Colors.black54, blurRadius: 4),
                                ],
                              ),
                            ),
                          ),
                          if (isPast)
                            _overlayChip(label: 'PAST'),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 13, 14, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    event.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      height: 1.25,
                      letterSpacing: -0.2,
                      color: theme.colorScheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 9),
                  Row(
                    children: [
                      Icon(
                        LucideIcons.mapPin,
                        size: 13,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 5),
                      Expanded(
                        child: Text(
                          event.location,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontSize: 11.5,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                      if (event.attendeeCount > 0) ...[
                        const SizedBox(width: 8),
                        Icon(
                          LucideIcons.users,
                          size: 13,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          '${event.attendeeCount}',
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (event.interchurch) ...[
                    const SizedBox(height: 9),
                    PremiumPill(
                      label: 'INTERCHURCH',
                      icon: LucideIcons.globe,
                      dense: true,
                      color: theme.colorScheme.primary,
                    ),
                  ],
                  const SizedBox(height: 13),
                  Row(
                    children: [
                      Expanded(
                        child: SizedBox(
                          height: 44,
                          child: FilledButton(
                            onPressed: () {
                              if (isFree) {
                                _register(context, ref, event);
                              } else {
                                _openEvent(context, event);
                              }
                            },
                            style: FilledButton.styleFrom(
                              backgroundColor: theme.colorScheme.primary,
                              foregroundColor: theme.colorScheme.onPrimary,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(13),
                              ),
                              textStyle: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w800,
                                letterSpacing: 0.5,
                              ),
                            ),
                            child: Text(isFree ? 'RSVP NOW' : 'BUY TICKET'),
                          ),
                        ),
                      ),
                      const SizedBox(width: 9),
                      SizedBox(
                        width: 44,
                        height: 44,
                        child: OutlinedButton(
                          onPressed: () async {
                            await Clipboard.setData(
                              ClipboardData(text: DeepLinks.event(event.id)),
                            );
                            if (!context.mounted) return;
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('Event link copied'),
                                backgroundColor: Colors.green,
                              ),
                            );
                          },
                          style: OutlinedButton.styleFrom(
                            padding: EdgeInsets.zero,
                            side: BorderSide(
                              color: theme.colorScheme.outlineVariant,
                            ),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(13),
                            ),
                          ),
                          child: Icon(
                            LucideIcons.share2,
                            size: 17,
                            color: theme.colorScheme.onSurface,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _dateLine(ChurchEvent event) {
    final start = DateFormat('EEE, d MMM').format(event.date);
    final time = DateFormat('h:mm a').format(event.date);
    return '$start · $time';
  }

  /// White-on-scrim chip for text that sits ON TOP of the event poster.
  /// [PremiumPill] always paints dark text, which is unreadable over a photo.
  Widget _overlayChip({required String label, IconData? icon}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3.5),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 11, color: Colors.white),
            const SizedBox(width: 4),
          ],
          Text(
            label,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 9.5,
              fontWeight: FontWeight.w800,
              letterSpacing: 0.4,
            ),
          ),
        ],
      ),
    );
  }

  IconData _categoryIcon(String category) {
    switch (category.toLowerCase()) {
      case 'concert':
      case 'worship night':
        return LucideIcons.music;
      case 'bible study':
      case 'seminar':
      case 'leadership training':
        return LucideIcons.bookOpen;
      case 'youth camp':
      case 'youth rally':
        return LucideIcons.users;
      case 'prayer meeting':
        return LucideIcons.hand;
      default:
        return LucideIcons.calendar;
    }
  }

  Widget _imagePlaceholder(ThemeData theme) {
    return Container(
      color: AppConstants.sunflowerYellow.withValues(alpha: 0.14),
      alignment: Alignment.center,
      child: Icon(
        LucideIcons.calendar,
        size: 44,
        color: theme.colorScheme.primary.withValues(alpha: 0.6),
      ),
    );
  }

  Widget _buildEventSkeleton(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: theme.colorScheme.outlineVariant.withValues(alpha: 0.55),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const ClipRRect(
            borderRadius: BorderRadius.vertical(top: Radius.circular(19)),
            child: ShimmerLoader.rectangular(height: 168),
          ),
          Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: const [
                ShimmerLoader.rectangular(width: 210, height: 15),
                SizedBox(height: 10),
                ShimmerLoader.rectangular(width: 130, height: 11),
                SizedBox(height: 16),
                Row(
                  children: [
                    Expanded(child: ShimmerLoader.rectangular(height: 44)),
                    SizedBox(width: 9),
                    ShimmerLoader.rectangular(width: 44, height: 44),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
