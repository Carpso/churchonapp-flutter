import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:church_on_app/features/modules/live_streaming/data/stream_engagement_service.dart';

/// Six reaction buttons with live counts for one broadcast.
///
/// Counts come from a realtime aggregation of `stream_reactions`, so a tap by
/// anyone in the congregation lands for everyone. Members only: the RPC rejects
/// non-members and we show nothing when the stream id is empty.
class StreamReactionBar extends ConsumerWidget {
  const StreamReactionBar({
    super.key,
    required this.streamId,
    this.compact = false,
  });

  final String streamId;
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (streamId.isEmpty) return const SizedBox.shrink();
    final counts = ref.watch(streamReactionCountsProvider(streamId)).value ??
        const <String, int>{};
    final theme = Theme.of(context);

    return SizedBox(
      height: compact ? 34 : 40,
      child: ListView(
        scrollDirection: Axis.horizontal,
        children: [
          for (final entry in kStreamReactionEmojis.entries)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: _ReactionChip(
                emoji: entry.value,
                count: counts[entry.key] ?? 0,
                onTap: () async {
                  try {
                    await ref
                        .read(streamEngagementServiceProvider)
                        .sendReaction(streamId, entry.key);
                  } catch (e) {
                    final msg = e.toString();
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                      content: Text(
                        msg.contains('reaction_rate_limited')
                            ? 'Slow down a little 🙂'
                            : msg.contains('not_a_member')
                                ? 'Only members of this church can react.'
                                : 'Could not send reaction.',
                      ),
                      duration: const Duration(seconds: 2),
                    ));
                  }
                },
                theme: theme,
              ),
            ),
        ],
      ),
    );
  }
}

class _ReactionChip extends StatelessWidget {
  const _ReactionChip({
    required this.emoji,
    required this.count,
    required this.onTap,
    required this.theme,
  });

  final String emoji;
  final int count;
  final VoidCallback onTap;
  final ThemeData theme;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(18),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.7),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: theme.colorScheme.outlineVariant.withValues(alpha: 0.6),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(emoji, style: const TextStyle(fontSize: 14)),
            if (count > 0) ...[
              const SizedBox(width: 4),
              Text(
                '$count',
                style: theme.textTheme.labelSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
