import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// One aligned verse window inside a recorded chapter audio file.
///
/// Produced by the `verse-align` Edge Function (Whisper transcription ->
/// fuzzy verse matching) and cached in `public.verse_timestamps`.
class VerseTimestamp {
  final int verse;
  final int startMs;
  final int endMs;

  /// `whisper` = matched against the transcript; `interpolated` = produced by
  /// proportional interpolation between two anchored neighbours (the
  /// transcriber could not anchor this verse), so the UI can be honest that
  /// its time is an estimate.
  final String method;

  const VerseTimestamp({
    required this.verse,
    required this.startMs,
    required this.endMs,
    this.method = 'whisper',
  });

  bool get isInterpolated => method == 'interpolated';

  int get durationMs {
    final d = endMs - startMs;
    return d < 0 ? 0 : d;
  }

  Duration get start => Duration(milliseconds: startMs);
  Duration get end => Duration(milliseconds: endMs);

  factory VerseTimestamp.fromMap(Map<String, dynamic> map) {
    final start = (map['start_ms'] as num?)?.toInt() ?? 0;
    final rawEnd = (map['end_ms'] as num?)?.toInt() ?? start;
    return VerseTimestamp(
      verse: (map['verse'] as num?)?.toInt() ?? 0,
      startMs: start,
      endMs: rawEnd < start ? start : rawEnd,
      method: (map['method'] as String?) ?? 'whisper',
    );
  }
}

/// The ordered timestamp map of ONE chapter of recorded audio.
///
/// A single R2 file can contain many chapters (see `bible_audio_r2.dart`), so
/// read-along playback is bounded by [chapterStartMs] and [chapterEndMs]: the
/// player seeks to the chapter start and pauses when the chapter ends, never
/// rolling into the next chapter.
class VerseTimeline {
  /// Sorted by [VerseTimestamp.startMs].
  final List<VerseTimestamp> entries;

  const VerseTimeline(this.entries);

  static const VerseTimeline empty = VerseTimeline([]);

  bool get isEmpty => entries.isEmpty;
  bool get isNotEmpty => entries.isNotEmpty;

  /// True when at least one verse time is an interpolation estimate.
  bool get hasInterpolated => entries.any((e) => e.isInterpolated);

  int get chapterStartMs => entries.isEmpty ? 0 : entries.first.startMs;
  int get chapterEndMs => entries.isEmpty ? 0 : entries.last.endMs;

  /// Timestamp entry for [verse] (chapter-local verse number), or null.
  VerseTimestamp? startOf(int verse) {
    for (final e in entries) {
      if (e.verse == verse) return e;
    }
    return null;
  }

  /// The verse sounding at [positionMs] in the audio file, or null before
  /// the first verse / after the chapter's last verse.
  VerseTimestamp? at(int positionMs) {
    if (entries.isEmpty) return null;
    if (positionMs < entries.first.startMs) return null;
    if (positionMs >= entries.last.endMs) return null;
    var lo = 0;
    var hi = entries.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (entries[mid].startMs <= positionMs) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    final e = entries[lo];
    return (positionMs >= e.startMs && positionMs < e.endMs) ? e : null;
  }

  int? verseAt(int positionMs) => at(positionMs)?.verse;
}

/// Value-equal Dart record key (Riverpod family keys must never be a Map/List).
typedef VerseTimelineKey = ({String translation, String book, int chapter});

/// Loads the recorded-audio verse timeline for one chapter from the server
/// (`get_verse_timestamps` RPC -> `public.verse_timestamps`).
///
/// Retries are disabled — a failure is surfaced to the player, which offers a
/// manual RETRY (avoids Riverpod 3's 10x retry hammering PostgREST).
final verseTimelineProvider =
    FutureProvider.family<VerseTimeline, VerseTimelineKey>(
  (ref, key) async {
    final rows = await Supabase.instance.client.rpc(
      'get_verse_timestamps',
      params: {
        'p_translation_code': key.translation,
        'p_book_name': key.book,
        'p_chapter': key.chapter,
      },
    );
    final list = <VerseTimestamp>[];
    if (rows is List) {
      for (final row in rows) {
        if (row is Map) {
          list.add(
            VerseTimestamp.fromMap(Map<String, dynamic>.from(row)),
          );
        }
      }
    }
    list.sort((a, b) => a.startMs.compareTo(b.startMs));
    return VerseTimeline(List.unmodifiable(list));
  },
  retry: (_, __) => null,
);
