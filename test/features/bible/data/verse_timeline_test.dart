import 'package:flutter_test/flutter_test.dart';

import 'package:church_on_app/features/bible/data/verse_timeline.dart';

void main() {
  group('VerseTimestamp', () {
    test('parses a server row', () {
      final ts = VerseTimestamp.fromMap({
        'verse': 3,
        'start_ms': 1200,
        'end_ms': 4600,
        'method': 'whisper',
      });
      expect(ts.verse, 3);
      expect(ts.startMs, 1200);
      expect(ts.endMs, 4600);
      expect(ts.method, 'whisper');
      expect(ts.isInterpolated, isFalse);
      expect(ts.durationMs, 3400);
      expect(ts.start, const Duration(milliseconds: 1200));
      expect(ts.end, const Duration(milliseconds: 4600));
    });

    test('clamps an end before the start and defaults the method', () {
      final ts = VerseTimestamp.fromMap({
        'verse': 1,
        'start_ms': 500,
        'end_ms': 100,
      });
      expect(ts.endMs, 500);
      expect(ts.durationMs, 0);
      expect(ts.method, 'whisper');
    });

    test('round-trips the recorded alignment values', () {
      final ts = VerseTimestamp.fromMap({
        'verse': 1,
        'start_ms': 18120,
        'end_ms': 279634,
        'method': 'whisper',
      });
      // Obadiah 1 (real aligned data) starts after the spoken intro.
      expect(ts.startMs, 18120);
      expect(ts.isInterpolated, isFalse);
    });

    test('flags interpolated estimates', () {
      final ts = VerseTimestamp.fromMap({
        'verse': 7,
        'start_ms': 9000,
        'end_ms': 12000,
        'method': 'interpolated',
      });
      expect(ts.isInterpolated, isTrue);
    });
  });

  group('VerseTimeline', () {
    final timeline = VerseTimeline(const [
      VerseTimestamp(verse: 1, startMs: 1000, endMs: 4000),
      VerseTimestamp(verse: 2, startMs: 4000, endMs: 9000),
      VerseTimestamp(verse: 3, startMs: 10000, endMs: 14000),
    ]);

    test('empty timeline is safe to query', () {
      expect(VerseTimeline.empty.isEmpty, isTrue);
      expect(VerseTimeline.empty.isNotEmpty, isFalse);
      expect(VerseTimeline.empty.hasInterpolated, isFalse);
      expect(VerseTimeline.empty.chapterStartMs, 0);
      expect(VerseTimeline.empty.chapterEndMs, 0);
      expect(VerseTimeline.empty.startOf(1), isNull);
      expect(VerseTimeline.empty.at(0), isNull);
      expect(VerseTimeline.empty.verseAt(5000), isNull);
    });

    test('exposes the chapter window', () {
      expect(timeline.isEmpty, isFalse);
      expect(timeline.chapterStartMs, 1000);
      expect(timeline.chapterEndMs, 14000);
      expect(timeline.hasInterpolated, isFalse);
    });

    test('startOf returns the verse timestamp or null', () {
      expect(timeline.startOf(2)?.startMs, 4000);
      expect(timeline.startOf(99), isNull);
    });

    test('at maps positions inside verse windows', () {
      expect(timeline.verseAt(0), isNull, reason: 'before first verse');
      expect(timeline.verseAt(999), isNull);
      expect(timeline.verseAt(1000), 1, reason: 'inclusive start');
      expect(timeline.verseAt(3999), 1);
      expect(timeline.verseAt(4000), 2, reason: 'contiguous boundary');
      expect(timeline.verseAt(8999), 2);
      expect(timeline.verseAt(9000), isNull, reason: 'gap between 2 and 3');
      expect(timeline.verseAt(9999), isNull);
      expect(timeline.verseAt(10000), 3);
      expect(timeline.verseAt(13999), 3);
      expect(timeline.verseAt(14000), isNull, reason: 'chapter end excluded');
    });

    test('at works across a long timeline (binary search)', () {
      final entries = List.generate(
        176,
        (i) => VerseTimestamp(
          verse: i + 1,
          startMs: i * 1000,
          endMs: (i + 1) * 1000,
        ),
      );
      final long = VerseTimeline(entries);
      for (var i = 0; i < 176; i++) {
        expect(long.verseAt(i * 1000), i + 1);
        expect(long.verseAt(i * 1000 + 999), i + 1);
      }
      expect(long.verseAt(176 * 1000), isNull);
    });

    test('detects interpolated timestamps', () {
      final mixed = VerseTimeline(const [
        VerseTimestamp(verse: 1, startMs: 0, endMs: 1000),
        VerseTimestamp(
          verse: 2,
          startMs: 1000,
          endMs: 2000,
          method: 'interpolated',
        ),
      ]);
      expect(mixed.hasInterpolated, isTrue);
    });
  });
}
