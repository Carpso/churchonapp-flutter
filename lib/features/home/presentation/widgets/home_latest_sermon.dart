import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:church_on_app/core/widgets/branded_stream_poster.dart';
import 'package:church_on_app/core/widgets/shimmer_loader.dart';
import 'package:church_on_app/core/widgets/premium_ui.dart';
import 'package:church_on_app/core/config/app_constants.dart';
import 'home_section_title.dart';
import 'package:church_on_app/features/home/data/sermon_service.dart';
import 'package:church_on_app/features/home/presentation/sermon_player_screen.dart';

class HomeLatestSermon extends ConsumerWidget {
  const HomeLatestSermon({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sermonsAsync = ref.watch(latestSermonsProvider);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const HomeSectionTitle(title: "Latest Sermon"),
        sermonsAsync.when(
          skipLoadingOnRefresh: true,
          data: (sermons) {
            if (sermons.isEmpty) {
              return PremiumCard(
                padding: EdgeInsets.zero,
                child: const PremiumEmpty(
                  dense: true,
                  icon: LucideIcons.mic2,
                  title: 'No sermons yet',
                  subtitle:
                      'New messages appear here after your next service.',
                ),
              );
            }
            return _LatestSermonCard(sermon: sermons.first);
          },
          loading: () => const _LatestSermonSkeleton(),
          error: (err, stack) => PremiumCard(
            padding: EdgeInsets.zero,
            child: PremiumEmpty(
              dense: true,
              icon: LucideIcons.wifiOff,
              title: 'Failed to load sermons',
              subtitle: 'Check your connection and try again.',
              actionLabel: 'RETRY',
              onAction: () => ref.invalidate(latestSermonsProvider),
            ),
          ),
        ),
      ],
    );
  }
}

class _LatestSermonCard extends StatelessWidget {
  const _LatestSermonCard({required this.sermon});

  final Sermon sermon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    return PremiumCard(
      padding: EdgeInsets.zero,
      radius: 22,
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => SermonPlayerScreen(sermon: sermon),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ClipRRect(
            borderRadius: const BorderRadius.vertical(top: Radius.circular(21)),
            child: SizedBox(
              height: 172,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  SmartStreamPoster(
                    url: sermon.thumbnailUrl,
                    seed: sermon.id,
                    fit: BoxFit.cover,
                  ),
                  const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Colors.transparent, Color(0x66000000)],
                        stops: [0.4, 1.0],
                      ),
                    ),
                  ),
                  if (sermon.isLive)
                    Positioned(
                      top: 12,
                      left: 12,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFFDC2626),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: const Text(
                          'LIVE NOW',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 9.5,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 0.6,
                          ),
                        ),
                      ),
                    )
                  else
                    const Positioned(
                      top: 12,
                      left: 12,
                      child: PremiumPill(
                        label: 'LATEST',
                        color: AppConstants.sunflowerYellow,
                        filled: true,
                        dense: true,
                      ),
                    ),
                  Center(
                    child: Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: AppConstants.sunflowerYellow,
                        shape: BoxShape.circle,
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.35),
                            blurRadius: 16,
                          ),
                        ],
                      ),
                      child: const Icon(
                        LucideIcons.play,
                        color: Colors.black,
                        size: 22,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  sermon.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    height: 1.3,
                    color: theme.colorScheme.onSurface,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  '${sermon.preacher} · ${_timeAgo(sermon.createdAt)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: muted,
                    fontSize: 12,
                  ),
                ),
                if (sermon.category.isNotEmpty ||
                    sermon.durationMinutes != null) ...[
                  const SizedBox(height: 9),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (sermon.category.isNotEmpty &&
                          sermon.category != 'General')
                        PremiumPill(
                          label: sermon.category,
                          color: theme.colorScheme.primary,
                          dense: true,
                        ),
                      if (sermon.durationMinutes != null)
                        PremiumPill(
                          label: '${sermon.durationMinutes} min',
                          icon: LucideIcons.clock,
                          color: muted,
                          dense: true,
                        ),
                      if (sermon.amenCount > 0)
                        PremiumPill(
                          label: '${sermon.amenCount}',
                          icon: LucideIcons.heart,
                          color: const Color(0xFFE11D48),
                          dense: true,
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _LatestSermonSkeleton extends StatelessWidget {
  const _LatestSermonSkeleton();

  @override
  Widget build(BuildContext context) {
    return const PremiumCard(
      padding: EdgeInsets.zero,
      radius: 22,
      child: Column(
        children: [
          ShimmerLoader.rectangular(height: 172),
          Padding(
            padding: EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ShimmerLoader.rectangular(height: 14),
                SizedBox(height: 8),
                ShimmerLoader.rectangular(width: 150, height: 12),
                SizedBox(height: 10),
                ShimmerLoader.rectangular(width: 90, height: 20),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

String _timeAgo(DateTime dateTime) {
  final diff = DateTime.now().difference(dateTime);
  if (diff.inDays > 0) return '${diff.inDays}d ago';
  if (diff.inHours > 0) return '${diff.inHours}h ago';
  if (diff.inMinutes > 0) return '${diff.inMinutes}m ago';
  return 'just now';
}
