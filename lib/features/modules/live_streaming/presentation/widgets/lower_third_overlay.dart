import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:church_on_app/features/modules/live_streaming/data/lower_third_service.dart';

/// Renders the lower third that is currently on air for a stream.
///
/// Used by the projector / big screen. It shows exactly what the broadcaster
/// put live in the queue (`stream_lower_thirds.status = 'live'`), so the
/// congregation and the operator can never disagree about what is displayed.
class LowerThirdOverlay extends ConsumerWidget {
  const LowerThirdOverlay({super.key, required this.streamId});

  final String streamId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final row = ref.watch(activeLowerThirdProvider(streamId));
    if (row == null) return const SizedBox.shrink();

    final title = row['title']?.toString().trim() ?? '';
    final subtitle = row['subtitle']?.toString().trim() ?? '';
    final body = row['body']?.toString().trim() ?? '';
    final fullScreen = row['style'] == 'full_screen';

    final text = body.isNotEmpty ? body : title;
    if (text.isEmpty && subtitle.isEmpty) return const SizedBox.shrink();

    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 250),
      child: Container(
        key: ValueKey(row['id']),
        width: double.infinity,
        margin: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
        decoration: BoxDecoration(
          color: fullScreen
              ? Colors.black.withValues(alpha: 0.82)
              : Colors.black.withValues(alpha: 0.68),
          borderRadius: BorderRadius.circular(12),
          border: const Border(
            left: BorderSide(color: Color(0xFFFFD700), width: 4),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (text.isNotEmpty)
              Text(
                text,
                textAlign: fullScreen ? TextAlign.center : TextAlign.start,
                style: TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w800,
                  fontSize: fullScreen ? 24 : 18,
                  height: 1.25,
                ),
              ),
            if (subtitle.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                subtitle,
                style: const TextStyle(
                  color: Color(0xFFFFD700),
                  fontWeight: FontWeight.w700,
                  fontSize: 14,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
