import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';

import 'package:church_on_app/core/providers/audio_provider.dart';
import 'package:church_on_app/core/services/audio_handler.dart';
import 'package:church_on_app/features/bible/data/audio_bible_service.dart';
import 'package:church_on_app/features/bible/data/bible_audio_r2.dart';
import 'package:church_on_app/features/bible/data/bible_service.dart';
import 'package:church_on_app/features/bible/data/verse_timeline.dart';

enum _AudioMode { deviceVoice, recorded }

/// Bible chapter audio player — two engines:
///
///  * **Device voice (TTS)** — reads the chapter aloud with on-device Flutter
///    TTS in ANY translation. The engine reports verse changes, so the reader
///    highlights the verse being spoken.
///  * **Recorded read-along (KJV only)** — plays the dramatized KJV recording
///    from R2 and follows the Whisper-aligned verse timeline
///    (`verse_timestamps` via `verse-align`), highlighting each verse as the
///    narrator reaches it. A recording file can span a range of chapters, so
///    playback is bounded to this chapter (`chapterStartMs`..`chapterEndMs`).
class BibleAudioPlayer extends ConsumerStatefulWidget {
  final String bookName;
  final String bookAbbrev;
  final int chapter;
  final int totalChapters;
  final String translationCode;
  final List<BibleVerse>? verses;
  final void Function(int newChapter)? onChapterChange;

  /// Fires as the narrator (TTS or recorded) moves to a new verse, so the
  /// reader can highlight and scroll to it (read-along).
  final void Function(int verse)? onVerseChange;

  /// Optional request channel: when set to a verse number the player switches
  /// to the recorded read-along (when available) and seeks to that verse.
  /// The player clears it once consumed.
  final ValueNotifier<int?>? seekVerse;

  const BibleAudioPlayer({
    super.key,
    required this.bookName,
    required this.bookAbbrev,
    required this.chapter,
    required this.totalChapters,
    this.translationCode = 'kjv',
    this.verses,
    this.onChapterChange,
    this.onVerseChange,
    this.seekVerse,
  });

  @override
  ConsumerState<BibleAudioPlayer> createState() => _BibleAudioPlayerState();
}

class _BibleAudioPlayerState extends ConsumerState<BibleAudioPlayer> {
  bool _isPlaying = false;
  bool _isLoading = true;
  bool _wasPlaying = false;
  String? _error;
  double _speed = 1.0;
  StreamSubscription<bool>? _ttsSub;
  _AudioMode _mode = _AudioMode.deviceVoice;

  AudioBibleService get _tts => ref.read(audioBibleServiceProvider);

  bool get _ttsAvailable =>
      widget.verses != null && widget.verses!.isNotEmpty;

  /// Recorded audio only exists for the KJV dramatized set, and only for
  /// chapters mapped in `bible_audio_r2.dart`.
  bool get _recordedAvailable =>
      widget.translationCode.toLowerCase() == 'kjv' &&
      kjvR2AudioUrlFor(widget.bookName, widget.chapter) != null;

  @override
  void initState() {
    super.initState();
    _subscribe();
    widget.seekVerse?.addListener(_onSeekRequested);
    if (_recordedAvailable && widget.seekVerse?.value != null) {
      _mode = _AudioMode.recorded;
      _isLoading = false;
    }
    if (_mode == _AudioMode.deviceVoice) {
      _load();
    }
  }

  @override
  void didUpdateWidget(BibleAudioPlayer old) {
    super.didUpdateWidget(old);
    if (old.seekVerse != widget.seekVerse) {
      old.seekVerse?.removeListener(_onSeekRequested);
      widget.seekVerse?.addListener(_onSeekRequested);
    }
    final chapterChanged = old.chapter != widget.chapter;
    final translationChanged = old.translationCode != widget.translationCode;
    final versesChanged = old.verses != widget.verses;
    if (chapterChanged || translationChanged) {
      // A "Play from here" request is always for the chapter it was opened in;
      // never let a stale request seek a different chapter later.
      if (widget.seekVerse?.value != null) {
        widget.seekVerse?.value = null;
      }
    }
    if (chapterChanged || translationChanged || versesChanged) {
      if (_mode == _AudioMode.recorded) {
        if (!_recordedAvailable) {
          // No recording for the new chapter/translation — fall back to TTS.
          _mode = _AudioMode.deviceVoice;
          _load();
        }
        // Otherwise the recorded child is keyed by book/chapter/translation
        // and re-initialises itself for the new chapter.
      } else {
        _load();
      }
    }
  }

  void _subscribe() {
    _ttsSub?.cancel();
    _ttsSub = _tts.speechStateStream.listen((playing) {
      if (!mounted) return;
      if (_mode != _AudioMode.deviceVoice) return;
      setState(() {
        _isPlaying = playing;
        if (playing) _wasPlaying = true;
      });
      // Chapter finished naturally (not paused, not stopped manually) →
      // advance to the next chapter.
      if (!playing && _wasPlaying && !_tts.isPausedSpeech) {
        _wasPlaying = false;
        _nextChapter();
      }
    });
  }

  Future<void> _load() async {
    setState(() {
      _isLoading = true;
      _error = null;
      _isPlaying = false;
      _wasPlaying = false;
    });
    if (!_ttsAvailable) {
      setState(() {
        _isLoading = false;
        _error = 'Audio unavailable — chapter text not loaded.';
      });
      return;
    }
    await _tts.initialize();
    if (!mounted) return;
    setState(() {
      _isLoading = false;
      _error = null;
    });
  }

  @override
  void dispose() {
    widget.seekVerse?.removeListener(_onSeekRequested);
    _ttsSub?.cancel();
    _tts.stopSpeech();
    super.dispose();
  }

  /// A "Play from here" request arrived. The recorded child handles seeks once
  /// it is already in recorded mode; here we only switch engines when needed.
  void _onSeekRequested() {
    final verse = widget.seekVerse?.value;
    if (verse == null || !mounted) return;
    if (!_recordedAvailable) return;
    if (_mode == _AudioMode.recorded) return;
    unawaited(_activateRecordedMode());
  }

  Future<void> _activateRecordedMode() async {
    // Stop TTS BEFORE flipping state: clear the flags first so the TTS
    // listener never mistakes this stop for "chapter finished" and advances.
    _wasPlaying = false;
    _isPlaying = false;
    try {
      await _tts.stopSpeech();
    } catch (e) {
      debugPrint('TTS stop failed while switching to recorded audio: $e');
    }
    if (!mounted) return;
    setState(() {
      _mode = _AudioMode.recorded;
      _error = null;
      _isLoading = false;
    });
  }

  Future<void> _setMode(_AudioMode mode) async {
    if (mode == _mode) return;
    if (mode == _AudioMode.recorded) {
      if (!_recordedAvailable) return;
      await _activateRecordedMode();
      return;
    }
    _wasPlaying = false;
    setState(() {
      _mode = _AudioMode.deviceVoice;
      _error = null;
      _isLoading = true;
    });
    await _load();
  }

  Future<void> _playPause() async {
    final service = _tts;
    if (_isPlaying) {
      _wasPlaying = false;
      await service.pauseSpeech();
      return;
    }
    if (service.isPausedSpeech) {
      _wasPlaying = true;
      await service.resumeSpeech();
      return;
    }
    setState(() => _isLoading = true);
    await service.speakChapterText(
      widget.bookName,
      widget.chapter,
      widget.verses!,
      onVerseChange: widget.onVerseChange,
    );
    if (mounted) setState(() => _isLoading = false);
  }

  void _prevChapter() {
    if (widget.chapter > 1) widget.onChapterChange?.call(widget.chapter - 1);
  }

  void _nextChapter() {
    if (widget.chapter < widget.totalChapters) {
      widget.onChapterChange?.call(widget.chapter + 1);
    }
  }

  Future<void> _setSpeed(double s) async {
    setState(() => _speed = s);
    await _tts.setSpeechRate(s);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bookCh = '${widget.bookName} ${widget.chapter}';
    final canRecorded = _recordedAvailable;
    final recordedMode = _mode == _AudioMode.recorded && canRecorded;
    final modeLabel = recordedMode
        ? 'KJV recorded read-along'
        : '${widget.translationCode.toUpperCase()} on-device voice';

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Title + current engine
            Row(children: [
              Expanded(
                child: Text(
                  bookCh,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 14,
                  ),
                ),
              ),
              Text(
                modeLabel,
                style: const TextStyle(fontSize: 10, color: Colors.grey),
              ),
            ]),
            if (canRecorded) ...[
              const SizedBox(height: 10),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _modeChip(
                    theme,
                    'DEVICE VOICE',
                    !recordedMode,
                    () => unawaited(_setMode(_AudioMode.deviceVoice)),
                  ),
                  const SizedBox(width: 8),
                  _modeChip(
                    theme,
                    'RECORDED READ-ALONG',
                    recordedMode,
                    () => unawaited(_setMode(_AudioMode.recorded)),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 12),
            if (recordedMode)
              _RecordedReadAlong(
                key: ValueKey(
                  'recorded|${widget.bookName}|${widget.chapter}|${widget.translationCode}',
                ),
                bookName: widget.bookName,
                chapter: widget.chapter,
                totalChapters: widget.totalChapters,
                audioUrl: kjvR2AudioUrlFor(widget.bookName, widget.chapter)!,
                seekVerse: widget.seekVerse,
                onVerseChange: widget.onVerseChange,
                onChapterChange: widget.onChapterChange,
                onUseDeviceVoice: () =>
                    unawaited(_setMode(_AudioMode.deviceVoice)),
              )
            else
              _buildTtsBody(theme),
          ],
        ),
      ),
    );
  }

  Widget _modeChip(
    ThemeData theme,
    String label,
    bool active,
    VoidCallback onTap,
  ) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: active
              ? theme.primaryColor
              : theme.primaryColor.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: theme.primaryColor.withValues(alpha: 0.35)),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 10,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.4,
            color: active ? Colors.white : theme.primaryColor,
          ),
        ),
      ),
    );
  }

  Widget _buildTtsBody(ThemeData theme) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_isLoading)
          const Center(
            child: SizedBox(
              height: 40,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(
              '🎧 $_error',
              style: const TextStyle(fontSize: 12, color: Colors.grey),
              textAlign: TextAlign.center,
            ),
          ),
        if (!_isLoading && _error == null) ...[
          // Controls
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            IconButton(
              icon: const Icon(LucideIcons.skipBack),
              onPressed: _prevChapter,
              iconSize: 20,
              tooltip: 'Previous chapter',
            ),
            const SizedBox(width: 8),
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: theme.primaryColor,
              ),
              child: IconButton(
                icon: Icon(
                  _isPlaying ? LucideIcons.pause : LucideIcons.play,
                  color: Colors.white,
                  size: 24,
                ),
                onPressed: _playPause,
              ),
            ),
            const SizedBox(width: 8),
            IconButton(
              icon: const Icon(LucideIcons.skipForward),
              onPressed: _nextChapter,
              iconSize: 20,
              tooltip: 'Next chapter',
            ),
          ]),
          // Speed
          const SizedBox(height: 4),
          Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            Text(
              'Speed:',
              style: TextStyle(fontSize: 10, color: Colors.grey.shade500),
            ),
            ...[0.75, 1.0, 1.25, 1.5].map(
              (s) => Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: GestureDetector(
                  onTap: () => _setSpeed(s),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: _speed == s
                          ? theme.primaryColor.withValues(alpha: 0.15)
                          : Colors.transparent,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      '${s}x',
                      style: TextStyle(
                        fontSize: 11,
                        color: _speed == s ? theme.primaryColor : Colors.grey,
                        fontWeight:
                            _speed == s ? FontWeight.bold : FontWeight.normal,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ]),
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              'Read aloud from the ${widget.translationCode.toUpperCase()} text — works offline for every translation.',
              style: const TextStyle(fontSize: 10, color: Colors.grey),
              textAlign: TextAlign.center,
            ),
          ),
        ],
      ],
    );
  }
}

/// Recorded-audio read-along for one KJV chapter.
///
/// Plays the R2 dramatized recording through the app-wide background audio
/// handler and follows the server-side `verse_timestamps` map: highlights the
/// verse being narrated, seeks to the chapter start (or a requested verse) and
/// pauses when the chapter's last verse ends — so a multi-chapter recording
/// file never rolls into the next chapter.
class _RecordedReadAlong extends ConsumerStatefulWidget {
  final String bookName;
  final int chapter;
  final int totalChapters;
  final String audioUrl;
  final ValueNotifier<int?>? seekVerse;
  final void Function(int newChapter)? onChapterChange;
  final void Function(int verse)? onVerseChange;
  final VoidCallback onUseDeviceVoice;

  const _RecordedReadAlong({
    super.key,
    required this.bookName,
    required this.chapter,
    required this.totalChapters,
    required this.audioUrl,
    this.seekVerse,
    this.onChapterChange,
    this.onVerseChange,
    required this.onUseDeviceVoice,
  });

  @override
  ConsumerState<_RecordedReadAlong> createState() => _RecordedReadAlongState();
}

class _RecordedReadAlongState extends ConsumerState<_RecordedReadAlong> {
  /// Identifies which instance owns the shared audio handler's current source,
  /// so a replaced sibling (chapter change within the same recording file)
  /// does not pause playback the new instance just started.
  static int _ownerSeq = 0;
  static int? _activeOwner;
  int _owner = 0;

  MyAudioHandler? _handler;
  VerseTimeline? _timeline;
  bool _loading = true;
  bool _playing = false;
  bool _ended = false;
  bool _seeking = false;
  bool _timelineFailed = false;
  bool _timelineEmpty = false;
  String? _error;
  int _positionMs = 0;
  int? _activeVerse;
  double _speed = 1.0;
  double? _dragMs;
  final List<StreamSubscription<dynamic>> _subs = [];

  VerseTimelineKey get _timelineKey => (
        translation: 'kjv',
        book: widget.bookName,
        chapter: widget.chapter,
      );

  bool get _isOwnSource =>
      _handler?.mediaItem.valueOrNull?.id == widget.audioUrl;

  Map<String, dynamic> get _mediaExtras => {
        'title': '${widget.bookName} ${widget.chapter} — KJV',
        'artist': 'Recorded read-along',
        'album': 'Bible read-along',
        'route': '/bible',
      };

  @override
  void initState() {
    super.initState();
    widget.seekVerse?.addListener(_onSeekRequested);
    unawaited(_boot());
  }

  @override
  void didUpdateWidget(_RecordedReadAlong old) {
    super.didUpdateWidget(old);
    if (old.seekVerse != widget.seekVerse) {
      old.seekVerse?.removeListener(_onSeekRequested);
      widget.seekVerse?.addListener(_onSeekRequested);
    }
  }

  @override
  void dispose() {
    widget.seekVerse?.removeListener(_onSeekRequested);
    for (final s in _subs) {
      s.cancel();
    }
    _subs.clear();
    final h = _handler;
    if (h != null &&
        _activeOwner == _owner &&
        h.mediaItem.valueOrNull?.id == widget.audioUrl) {
      // We are still the loaded source: pause so recorded audio never plays
      // underneath TTS or after the reader closes. Never touch a source the
      // user switched to (radio, a sermon, ...).
      try {
        unawaited(h.pause());
      } catch (_) {}
    }
    super.dispose();
  }

  Future<void> _boot() async {
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    if (!mounted) return;
    setState(() {
      _loading = true;
      _error = null;
      _timelineFailed = false;
      _timelineEmpty = false;
      _ended = false;
      _seeking = false;
      _playing = false;
    });

    final handler = ref.read(audioHandlerProvider);
    if (handler == null) {
      setState(() {
        _loading = false;
        _error = 'Background audio is unavailable on this device.';
      });
      return;
    }
    _handler = handler;

    // 1) Verse timestamp map for this chapter.
    VerseTimeline timeline;
    try {
      timeline = await ref.read(verseTimelineProvider(_timelineKey).future);
    } catch (e) {
      debugPrint('Recorded read-along: timeline load failed: $e');
      if (!mounted) return;
      setState(() {
        _loading = false;
        _timelineFailed = true;
        _error =
            'Verse sync could not be loaded for ${widget.bookName} ${widget.chapter}.';
      });
      return;
    }
    if (!mounted) return;
    _timeline = timeline;
    if (timeline.isEmpty) {
      setState(() {
        _loading = false;
        _timelineEmpty = true;
      });
      return;
    }

    // 2) Start the recording at the requested verse (or the chapter start).
    final pendingVerse = widget.seekVerse?.value;
    final pendingTs =
        pendingVerse == null ? null : timeline.startOf(pendingVerse);
    final targetMs = pendingTs?.startMs ?? timeline.chapterStartMs;

    _owner = ++_ownerSeq;
    _activeOwner = _owner;
    _subs.add(handler.positionStream.listen(_onPosition));
    _subs.add(handler.playingStream.listen((playing) {
      if (!mounted) return;
      // Only reflect playback of OUR recording — another source (radio, a
      // sermon, a different chapter) must not flip this button to "pause".
      setState(() => _playing = playing && _isOwnSource);
    }));
    try {
      await _startOwnSourceAt(handler, targetMs);
      if (!mounted) return;
      final v = timeline.verseAt(targetMs);
      if (v != null) {
        _activeVerse = v;
        widget.onVerseChange?.call(v);
      }
      // The pending verse has been consumed; clear it so a later chapter
      // change cannot re-apply the same verse number to a different chapter.
      if (pendingVerse != null && widget.seekVerse?.value == pendingVerse) {
        widget.seekVerse?.value = null;
      }
    } catch (e) {
      debugPrint(
        'Recorded read-along: playback init failed for ${widget.audioUrl}: $e',
      );
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error =
            'The recorded chapter could not be loaded. Check your connection and try again.';
      });
    }
  }

  /// Loads this chapter's recording into the shared handler, seeks to [ms] and
  /// applies the chosen speed. Returns once the player is ready at [ms].
  Future<void> _startOwnSourceAt(MyAudioHandler handler, int ms) async {
    _owner = ++_ownerSeq;
    _activeOwner = _owner;
    await handler.playFromUri(Uri.parse(widget.audioUrl), _mediaExtras);
    _seeking = true;
    try {
      await handler.seek(Duration(milliseconds: ms));
    } finally {
      _seeking = false;
    }
    try {
      await handler.player.setSpeed(_speed);
    } catch (e) {
      debugPrint('Recorded read-along: setSpeed failed: $e');
    }
    _ended = false;
    if (mounted) {
      setState(() {
        _loading = false;
        _error = null;
        _positionMs = ms;
      });
    }
  }

  void _onPosition(Duration p) {
    if (!mounted || _seeking || _ended) return;
    // Another source replaced our recording — its positions are not ours.
    if (!_isOwnSource) return;
    final tl = _timeline;
    if (tl == null || tl.isEmpty) return;
    final ms = p.inMilliseconds;
    if (ms >= tl.chapterEndMs) {
      // Chapter finished inside a possibly multi-chapter file — stop here,
      // never roll into the next chapter.
      _ended = true;
      _positionMs = tl.chapterEndMs;
      final h = _handler;
      if (h != null && _isOwnSource) {
        try {
          unawaited(h.pause());
        } catch (_) {}
      }
      setState(() => _playing = false);
      return;
    }
    final verse = tl.verseAt(ms);
    setState(() => _positionMs = ms);
    if (verse != null && verse != _activeVerse) {
      _activeVerse = verse;
      widget.onVerseChange?.call(verse);
    }
  }

  void _onSeekRequested() {
    final verse = widget.seekVerse?.value;
    if (verse == null || !mounted) return;
    final tl = _timeline;
    if (tl == null || tl.isEmpty || _loading || _error != null) return;
    final ts = tl.startOf(verse);
    if (ts == null) return;
    _ended = false;
    final requested = verse;
    unawaited(_seekAndPlay(ts.startMs));
    if (widget.seekVerse?.value == requested) {
      widget.seekVerse?.value = null;
    }
  }

  Future<void> _seekAndPlay(int ms) async {
    final h = _handler;
    if (h == null) return;
    if (!_isOwnSource) {
      // The recording was replaced by another source since this panel loaded
      // (radio/sermon); load ours again at the requested verse and play it.
      try {
        await _startOwnSourceAt(h, ms);
      } catch (e) {
        debugPrint('Recorded read-along: reload for seek failed: $e');
        if (mounted) {
          setState(() {
            _error =
                'The recorded chapter could not be loaded. Check your connection and try again.';
          });
        }
      }
      return;
    }
    await _seekTo(ms);
    try {
      await h.play();
    } catch (e) {
      debugPrint('Recorded read-along: play failed: $e');
    }
  }

  Future<void> _seekTo(int ms) async {
    final h = _handler;
    if (h == null) return;
    if (mounted) setState(() => _positionMs = ms);
    _seeking = true;
    try {
      await h.seek(Duration(milliseconds: ms));
    } catch (e) {
      debugPrint('Recorded read-along: seek failed: $e');
    } finally {
      _seeking = false;
    }
  }

  Future<void> _togglePlay() async {
    final h = _handler;
    final tl = _timeline;
    if (h == null || tl == null) return;
    if (_playing) {
      try {
        await h.pause();
      } catch (e) {
        debugPrint('Recorded read-along: pause failed: $e');
      }
      return;
    }
    if (!_isOwnSource) {
      // The shared handler now holds a different source (radio, a sermon, or
      // another chapter's file). Load OUR recording back at the current spot.
      final ms = _ended
          ? tl.chapterStartMs
          : _positionMs.clamp(tl.chapterStartMs, tl.chapterEndMs);
      try {
        await _startOwnSourceAt(h, ms);
      } catch (e) {
        debugPrint('Recorded read-along: reload failed: $e');
        if (mounted) {
          setState(() {
            _error =
                'The recorded chapter could not be loaded. Check your connection and try again.';
          });
        }
      }
      return;
    }
    if (_ended) {
      _ended = false;
      await _seekTo(tl.chapterStartMs);
    }
    try {
      await h.play();
    } catch (e) {
      debugPrint('Recorded read-along: play failed: $e');
    }
  }

  Future<void> _setSpeed(double s) async {
    setState(() => _speed = s);
    final h = _handler;
    if (h == null) return;
    try {
      await h.player.setSpeed(s);
    } catch (e) {
      debugPrint('Recorded read-along: speed change failed: $e');
    }
  }

  Future<void> _onSliderEnd(double v) async {
    _ended = false;
    setState(() => _dragMs = null);
    await _seekTo(v.round());
  }

  void _retryTimeline() {
    ref.invalidate(verseTimelineProvider(_timelineKey));
    unawaited(_boot());
  }

  void _retryPlayback() {
    unawaited(_boot());
  }

  String _fmt(int ms) {
    final total = ms < 0 ? 0 : ms ~/ 1000;
    final m = total ~/ 60;
    final s = total % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    if (_loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: 32,
              width: 32,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            SizedBox(height: 10),
            Text(
              'Loading recorded read-along…',
              style: TextStyle(fontSize: 11, color: Colors.grey),
            ),
          ],
        ),
      );
    }

    if (_error != null || _timelineEmpty) {
      final message = _timelineEmpty
          ? 'Verse sync for ${widget.bookName} ${widget.chapter} is not ready yet. '
              'The recorded read-along highlights each verse only where the recording has been aligned.'
          : _error!;
      final retrySync = _timelineEmpty || _timelineFailed;
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(LucideIcons.headphones, size: 26, color: Colors.grey),
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 12, color: Colors.grey, height: 1.35),
            ),
            const SizedBox(height: 10),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: retrySync ? _retryTimeline : _retryPlayback,
                  icon: const Icon(LucideIcons.refreshCw, size: 14),
                  label: Text(retrySync ? 'RETRY SYNC' : 'RETRY'),
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    textStyle: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                TextButton.icon(
                  onPressed: widget.onUseDeviceVoice,
                  icon: const Icon(LucideIcons.headphones, size: 14),
                  label: const Text('USE DEVICE VOICE'),
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    textStyle: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      );
    }

    final tl = _timeline!;
    final startMs = tl.chapterStartMs;
    final endMs = tl.chapterEndMs > startMs ? tl.chapterEndMs : startMs + 1;
    final shownMs = (_dragMs ?? _positionMs.toDouble())
        .clamp(startMs.toDouble(), endMs.toDouble());
    final listenedMs =
        (shownMs - startMs).clamp(0, endMs - startMs).round();
    final chapterLenMs = endMs - startMs;
    final active = _activeVerse;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Verse + time readout
        Row(
          children: [
            if (active != null)
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: theme.primaryColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  'VERSE $active',
                  style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 0.6,
                    color: theme.primaryColor,
                  ),
                ),
              ),
            const Spacer(),
            Text(
              '${_fmt(listenedMs)} / ${_fmt(chapterLenMs)}',
              style: const TextStyle(fontSize: 10, color: Colors.grey),
            ),
          ],
        ),
        if (endMs > startMs)
          Slider(
            value: shownMs,
            min: startMs.toDouble(),
            max: endMs.toDouble(),
            onChanged: (v) => setState(() => _dragMs = v),
            onChangeEnd: (v) => unawaited(_onSliderEnd(v)),
          ),
        // Controls
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          IconButton(
            icon: const Icon(LucideIcons.skipBack),
            onPressed: widget.chapter > 1
                ? () => widget.onChapterChange?.call(widget.chapter - 1)
                : null,
            iconSize: 20,
            tooltip: 'Previous chapter',
          ),
          const SizedBox(width: 8),
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: theme.primaryColor,
            ),
            child: IconButton(
              icon: Icon(
                _playing ? LucideIcons.pause : LucideIcons.play,
                color: Colors.white,
                size: 24,
              ),
              onPressed: () => unawaited(_togglePlay()),
            ),
          ),
          const SizedBox(width: 8),
          IconButton(
            icon: const Icon(LucideIcons.skipForward),
            onPressed: widget.chapter < widget.totalChapters
                ? () => widget.onChapterChange?.call(widget.chapter + 1)
                : null,
            iconSize: 20,
            tooltip: 'Next chapter',
          ),
        ]),
        // Speed
        const SizedBox(height: 4),
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          Text(
            'Speed:',
            style: TextStyle(fontSize: 10, color: Colors.grey.shade500),
          ),
          ...[0.75, 1.0, 1.25, 1.5].map(
            (s) => Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: GestureDetector(
                onTap: () => unawaited(_setSpeed(s)),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: _speed == s
                        ? theme.primaryColor.withValues(alpha: 0.15)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '${s}x',
                    style: TextStyle(
                      fontSize: 11,
                      color: _speed == s ? theme.primaryColor : Colors.grey,
                      fontWeight:
                          _speed == s ? FontWeight.bold : FontWeight.normal,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ]),
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            tl.hasInterpolated
                ? 'KJV recorded read-along — verse highlight is estimated where the recording could not be transcribed word-for-word.'
                : 'KJV recorded read-along — the highlighted verse follows the recorded narration.',
            style: const TextStyle(fontSize: 10, color: Colors.grey),
            textAlign: TextAlign.center,
          ),
        ),
      ],
    );
  }
}

/// Maps Bible book names to their LibriVox abbreviation for URL construction.
const Map<String, String> kjvBookAbbrevs = {
  'Genesis': 'genesis', 'Exodus': 'exodus', 'Leviticus': 'leviticus',
  'Numbers': 'numbers', 'Deuteronomy': 'deuteronomy', 'Joshua': 'joshua',
  'Judges': 'judges', 'Ruth': 'ruth', '1 Samuel': '1_samuel', '2 Samuel': '2_samuel',
  '1 Kings': '1_kings', '2 Kings': '2_kings', '1 Chronicles': '1_chronicles',
  '2 Chronicles': '2_chronicles', 'Ezra': 'ezra', 'Nehemiah': 'nehemiah',
  'Esther': 'esther', 'Job': 'job', 'Psalm': 'psalms', 'Proverbs': 'proverbs',
  'Ecclesiastes': 'ecclesiastes', 'Song of Solomon': 'song_of_solomon',
  'Isaiah': 'isaiah', 'Jeremiah': 'jeremiah', 'Lamentations': 'lamentations',
  'Ezekiel': 'ezekiel', 'Daniel': 'daniel', 'Hosea': 'hosea', 'Joel': 'joel',
  'Amos': 'amos', 'Obadiah': 'obadiah', 'Jonah': 'jonah', 'Micah': 'micah',
  'Nahum': 'nahum', 'Habakkuk': 'habakkuk', 'Zephaniah': 'zephaniah',
  'Haggai': 'haggai', 'Zechariah': 'zechariah', 'Malachi': 'malachi',
  'Matthew': 'matthew', 'Mark': 'mark', 'Luke': 'luke', 'John': 'john',
  'Acts': 'acts', 'Romans': 'romans', '1 Corinthians': '1_corinthians',
  '2 Corinthians': '2_corinthians', 'Galatians': 'galatians', 'Ephesians': 'ephesians',
  'Philippians': 'philippians', 'Colossians': 'colossians',
  '1 Thessalonians': '1_thessalonians', '2 Thessalonians': '2_thessalonians',
  '1 Timothy': '1_timothy', '2 Timothy': '2_timothy', 'Titus': 'titus',
  'Philemon': 'philemon', 'Hebrews': 'hebrews', 'James': 'james',
  '1 Peter': '1_peter', '2 Peter': '2_peter', '1 John': '1_john',
  '2 John': '2_john', '3 John': '3_john', 'Jude': 'jude', 'Revelation': 'revelation',
};

/// Chapter counts per book (KJV standard).
const Map<String, int> kjvChapterCounts = {
  'Genesis': 50, 'Exodus': 40, 'Leviticus': 27, 'Numbers': 36, 'Deuteronomy': 34,
  'Joshua': 24, 'Judges': 21, 'Ruth': 4, '1 Samuel': 31, '2 Samuel': 24,
  '1 Kings': 22, '2 Kings': 25, '1 Chronicles': 29, '2 Chronicles': 36,
  'Ezra': 10, 'Nehemiah': 13, 'Esther': 10, 'Job': 42, 'Psalm': 150, 'Proverbs': 31,
  'Ecclesiastes': 12, 'Song of Solomon': 8, 'Isaiah': 66, 'Jeremiah': 52,
  'Lamentations': 5, 'Ezekiel': 48, 'Daniel': 12, 'Hosea': 14, 'Joel': 3,
  'Amos': 9, 'Obadiah': 1, 'Jonah': 4, 'Micah': 7, 'Nahum': 3, 'Habakkuk': 3,
  'Zephaniah': 3, 'Haggai': 2, 'Zechariah': 14, 'Malachi': 4,
  'Matthew': 28, 'Mark': 16, 'Luke': 24, 'John': 21, 'Acts': 28, 'Romans': 16,
  '1 Corinthians': 16, '2 Corinthians': 13, 'Galatians': 6, 'Ephesians': 6,
  'Philippians': 4, 'Colossians': 4, '1 Thessalonians': 5, '2 Thessalonians': 3,
  '1 Timothy': 6, '2 Timothy': 4, 'Titus': 3, 'Philemon': 1, 'Hebrews': 13,
  'James': 5, '1 Peter': 5, '2 Peter': 3, '1 John': 5, '2 John': 1, '3 John': 1,
  'Jude': 1, 'Revelation': 22,
};
