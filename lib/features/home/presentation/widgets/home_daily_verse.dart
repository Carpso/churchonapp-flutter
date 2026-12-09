import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:church_on_app/core/config/app_constants.dart';
import 'package:church_on_app/core/services/deep_links.dart';
import 'package:church_on_app/core/widgets/shimmer_loader.dart';
import 'package:church_on_app/features/bible/data/bible_verse_service.dart';
import 'package:church_on_app/features/bible/data/bible_service.dart';
import 'package:church_on_app/features/bible/data/bible_translations.dart';
import 'package:church_on_app/features/bible/data/study_settings_provider.dart';
import 'package:church_on_app/features/bible/presentation/scripture_audio_button.dart';

class HomeDailyVerse extends ConsumerWidget {
  const HomeDailyVerse({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final verseAsync = ref.watch(dailyBibleVerseProvider);
    final translation = ref.watch(studySettingsProvider).preferredTranslation;

    return verseAsync.when(
      data: (verse) {
        final liveText = ref
            .watch(bibleReferenceTextProvider(verse.reference))
            .value;
        // Avoid double marking: if preferred translation yields same text as the auto KJV verse,
        // don't add a redundant translation label (was showing "KJV (KJV)" + "NKJV" duplicate).
        final hasLive =
            liveText != null &&
            liveText.isNotEmpty &&
            liveText.trim() != verse.text.trim() &&
            !liveText.toLowerCase().contains('kjv');
        final String displayText;
        if (hasLive) {
          displayText = liveText;
        } else {
          displayText = verse.text;
        }
        final displayLabel = hasLive ? getTranslationFullName(translation) : null;

        return Container(
          padding: const EdgeInsets.fromLTRB(20, 18, 16, 20),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [Color(0xFF2A2F45), Color(0xFF151A2E)],
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
            ),
            borderRadius: BorderRadius.circular(24),
            boxShadow: [
              BoxShadow(
                color: const Color(0xFF151A2E).withValues(alpha: 0.3),
                blurRadius: 16,
                offset: const Offset(0, 7),
              ),
            ],
            border: Border.all(color: Colors.white.withValues(alpha: 0.10)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(6),
                    decoration: BoxDecoration(
                      color: AppConstants.sunflowerYellow.withValues(alpha: 0.18),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Icon(
                      LucideIcons.bookOpen,
                      color: AppConstants.sunflowerYellow,
                      size: 15,
                    ),
                  ),
                  const SizedBox(width: 9),
                  const Expanded(
                    child: Text(
                      "VERSE OF THE DAY",
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 10.5,
                        fontWeight: FontWeight.w900,
                        color: AppConstants.sunflowerYellow,
                        letterSpacing: 1.2,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Share this verse',
                    icon: const Icon(
                      LucideIcons.share2,
                      color: Colors.white70,
                      size: 17,
                    ),
                    onPressed: () {
                      // Share the verse WITH a link to it. This used to only copy
                      // the text, so a member who shared it could not send anyone
                      // to the verse. The link is date-stamped, which means the
                      // recipient still sees THIS verse tomorrow.
                      DeepLinks.shareText(
                        '"$displayText" — ${verse.reference}',
                        DeepLinks.verseOfTheDay(verse.createdAt),
                        subject: 'Verse of the Day — ${verse.reference}',
                      );
                    },
                    constraints: const BoxConstraints(
                      minWidth: 40,
                      minHeight: 40,
                    ),
                    padding: EdgeInsets.zero,
                  ),
                  ScriptureAudioButton(
                    reference: verse.reference,
                    iconColor: AppConstants.sunflowerYellow,
                    iconSize: 18,
                  ),
                ],
              ),
              const SizedBox(height: 14),
              Text(
                '"$displayText"',
                style: TextStyle(
                  fontSize: 15.5,
                  color: Colors.white.withValues(alpha: 0.95),
                  height: 1.55,
                  fontStyle: FontStyle.italic,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Container(
                    width: 22,
                    height: 2,
                    decoration: BoxDecoration(
                      color: AppConstants.sunflowerYellow.withValues(alpha: 0.7),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(width: 9),
                  Expanded(
                    child: Text(
                      verse.reference,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w800,
                        color: Color(0xFFFFE58A),
                        letterSpacing: 0.2,
                      ),
                    ),
                  ),
                  if (displayLabel != null)
                    Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: Text(
                        displayLabel,
                        style: TextStyle(
                          fontSize: 9.5,
                          fontWeight: FontWeight.w800,
                          color: Colors.white.withValues(alpha: 0.55),
                          letterSpacing: 0.8,
                        ),
                      ),
                    ),
                ],
              ),
            ],
          ),
        );
      },
      loading: () => Container(
        height: 150,
        width: double.infinity,
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(24),
        ),
        alignment: Alignment.center,
        child: const ShimmerLoader.rectangular(height: 150),
      ),
      error: (err, stack) => const SizedBox.shrink(),
    );
  }
}
