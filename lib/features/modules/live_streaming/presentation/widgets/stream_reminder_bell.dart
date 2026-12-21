import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';

import 'package:church_on_app/features/modules/live_streaming/data/stream_follow_service.dart';

/// Bell that asks for a push reminder before a scheduled service starts.
///
/// The reminder is stored per member and the push is sent by the
/// `stream-reminder-push` cron ~15 minutes before `scheduled_at`, so a member
/// who taps this can close the app and still be reminded.
class StreamReminderBell extends ConsumerWidget {
  const StreamReminderBell({super.key, required this.streamId});

  final String streamId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (streamId.isEmpty) return const SizedBox.shrink();
    final on = ref.watch(streamReminderProvider(streamId)).value ?? false;

    return IconButton(
      tooltip: on ? 'Reminder on' : 'Remind me',
      icon: Icon(
        LucideIcons.bell,
        size: 18,
        color: on ? const Color(0xFFD32F2F) : null,
      ),
      onPressed: () async {
        try {
          await ref
              .read(streamFollowServiceProvider)
              .setReminder(streamId, !on);
          if (!context.mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(on
                  ? 'Reminder removed.'
                  : 'We will notify you 15 minutes before it starts.'),
              duration: const Duration(seconds: 2),
            ),
          );
        } catch (_) {
          if (!context.mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Could not set the reminder for this service.'),
            ),
          );
        }
      },
    );
  }
}
