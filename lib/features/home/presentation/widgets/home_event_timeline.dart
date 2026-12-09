import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:church_on_app/core/config/app_constants.dart';
import 'package:church_on_app/core/widgets/premium_ui.dart';
import 'package:church_on_app/features/events/data/event_service.dart';
import 'package:church_on_app/core/widgets/app_image.dart';
import 'home_section_title.dart';

class HomeEventTimeline extends ConsumerWidget {
  const HomeEventTimeline({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final eventsAsync = ref.watch(eventsStreamProvider);
    final theme = Theme.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        eventsAsync.maybeWhen(
          data: (events) {
            final upcoming =
                events.where((e) => e.date.isAfter(DateTime.now())).toList();
            return HomeSectionTitle(
              title: upcoming.isEmpty ? "Recent Events" : "Upcoming Events",
              trailing: "VIEW ALL",
              onTrailingTap: () => context.push('/events'),
            );
          },
          orElse: () => HomeSectionTitle(
            title: "Upcoming Events",
            trailing: "VIEW ALL",
            onTrailingTap: () => context.push('/events'),
          ),
        ),
        eventsAsync.when(
          skipLoadingOnRefresh: true,
          data: (events) {
            final now = DateTime.now();
            final upcoming = events.where((e) => e.date.isAfter(now)).toList()
              ..sort((a, b) => a.date.compareTo(b.date));
            // Fall back to the most recent events so the section is never
            // empty when a church has no scheduled future events yet.
            final past = events.where((e) => !e.date.isAfter(now)).toList()
              ..sort((a, b) => b.date.compareTo(a.date));
            final isPast = upcoming.isEmpty;
            final display = (isPast ? past : upcoming).take(3).toList();
            if (display.isEmpty) {
              return PremiumCard(
                padding: EdgeInsets.zero,
                child: PremiumEmpty(
                  dense: true,
                  icon: LucideIcons.calendar,
                  title: 'No events scheduled yet',
                  subtitle: upcoming.isEmpty
                      ? 'Recent services and gatherings will appear here.'
                      : 'Upcoming gatherings will appear here.',
                  actionLabel: 'BROWSE EVENTS',
                  onAction: () => context.push('/events'),
                ),
              );
            }
            return Column(
              children: display
                  .map(
                    (e) => _buildEventItem(
                      context,
                      id: e.id,
                      title: e.title,
                      time: isPast
                          ? _formatPastTime(e.date)
                          : _formatEventTime(e.date),
                      icon: _getEventIcon(e.category),
                      imageUrl: e.imageUrl,
                    ),
                  )
                  .toList(),
            );
          },
          loading: () => Column(
            children: List.generate(
              2,
              (_) => Container(
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surface,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: theme.colorScheme.outlineVariant.withValues(
                      alpha: 0.55,
                    ),
                  ),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 56,
                      height: 56,
                      decoration: BoxDecoration(
                        color: theme.colorScheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            width: 120,
                            height: 13,
                            decoration: BoxDecoration(
                              color: theme.colorScheme.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(4),
                            ),
                          ),
                          const SizedBox(height: 7),
                          Container(
                            width: 80,
                            height: 10,
                            decoration: BoxDecoration(
                              color: theme.colorScheme.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(4),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          error: (_, __) => PremiumCard(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            child: Row(
              children: [
                Icon(
                  LucideIcons.calendarX,
                  size: 18,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Could not load events',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                TextButton(
                  onPressed: () => ref.invalidate(eventsStreamProvider),
                  style: TextButton.styleFrom(
                    foregroundColor: theme.colorScheme.primary,
                    minimumSize: const Size(0, 32),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    textStyle: const TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  child: const Text('RETRY'),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  String _formatEventTime(DateTime date) {
    final now = DateTime.now();
    final diff = date.difference(now);
    if (diff.inDays > 7) return "${(diff.inDays / 7).floor()}w away";
    if (diff.inDays > 0) return "${diff.inDays}d away";
    if (diff.inHours > 0) return "${diff.inHours}h away";
    return "Today";
  }

  String _formatPastTime(DateTime date) {
    final now = DateTime.now();
    final diff = now.difference(date);
    if (diff.inDays > 7) return "${(diff.inDays / 7).floor()}w ago";
    if (diff.inDays > 0) return "${diff.inDays}d ago";
    if (diff.inHours > 0) return "${diff.inHours}h ago";
    return "Today";
  }

  IconData _getEventIcon(String? category) {
    switch (category?.toLowerCase()) {
      case 'worship':
        return LucideIcons.music;
      case 'study':
        return LucideIcons.book;
      case 'youth':
        return LucideIcons.users;
      case 'prayer':
        return LucideIcons.hand;
      default:
        return LucideIcons.calendar;
    }
  }

  Widget _buildEventItem(
    BuildContext context, {
    required String id,
    required String title,
    required String time,
    required IconData icon,
    String? imageUrl,
  }) {
    final theme = Theme.of(context);
    final hasImage = imageUrl != null && imageUrl.trim().isNotEmpty;

    return Semantics(
      label: 'Event: $title. $time',
      button: true,
      child: PremiumCard(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(10),
        radius: 18,
        onTap: id.isEmpty ? null : () => context.push('/events/$id'),
        child: Row(
          children: [
            // Event banner image when available, else the category icon tile.
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: SizedBox(
                width: 56,
                height: 56,
                child: hasImage
                    ? AppImage(
                        imageUrl,
                        width: 56,
                        height: 56,
                        fit: BoxFit.cover,
                        errorWidget: (c, _) => _iconTile(theme, icon),
                      )
                    : _iconTile(theme, icon),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      fontSize: 13.5,
                      height: 1.28,
                      color: theme.colorScheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      PremiumPill(
                        label: time,
                        icon: LucideIcons.clock,
                        color: theme.colorScheme.onSurfaceVariant,
                        dense: true,
                      ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            Icon(
              LucideIcons.chevronRight,
              size: 16,
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }

  Widget _iconTile(ThemeData theme, IconData icon) {
    return Container(
      color: AppConstants.sunflowerYellow.withValues(alpha: 0.16),
      alignment: Alignment.center,
      child: Icon(icon, color: theme.colorScheme.primary, size: 20),
    );
  }
}
