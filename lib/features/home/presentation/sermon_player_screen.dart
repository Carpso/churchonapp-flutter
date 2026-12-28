import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:video_player/video_player.dart';
import 'package:just_audio/just_audio.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:shimmer/shimmer.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:http/http.dart' as http;
import 'package:youtube_player_iframe/youtube_player_iframe.dart';
import 'package:church_on_app/core/services/supabase_service.dart';
import 'package:church_on_app/core/providers/audio_provider.dart';
import 'package:church_on_app/core/services/media_player_config.dart';
import 'package:church_on_app/core/services/r2_service.dart';
import 'package:church_on_app/core/widgets/shimmer_loader.dart';
import 'package:church_on_app/core/widgets/premium_ui.dart';
import 'package:church_on_app/core/config/app_constants.dart';
import 'package:church_on_app/core/widgets/app_image.dart';
import 'package:church_on_app/core/widgets/kael_explain_sheet.dart';
import 'package:church_on_app/features/media/data/transcript_service.dart';
import 'package:church_on_app/features/media/presentation/transcribe_action.dart';
import 'package:church_on_app/features/media/presentation/transcript_sheet.dart';
import 'package:church_on_app/features/media/presentation/widgets/captions_overlay.dart';
import '../data/sermon_service.dart';
import 'sermon_notes_screen.dart';

/// Extracts the 11-char YouTube video id from any common YouTube URL shape
/// (watch?v=, youtu.be/, /embed/, /shorts/, /live/). Returns null for
/// non-YouTube URLs (direct mp4/hls/audio files).
String? youTubeVideoIdFromUrl(String url) {
  if (url.trim().isEmpty) return null;
  const idPattern = r'([A-Za-z0-9_-]{11})';
  final patterns = <RegExp>[
    RegExp('(?:youtube\\.com|youtube-nocookie\\.com)/watch\\?[^#]*v=$idPattern'),
    RegExp('youtu\\.be/$idPattern'),
    RegExp('(?:youtube\\.com|youtube-nocookie\\.com)/embed/$idPattern'),
    RegExp('(?:youtube\\.com|youtube-nocookie\\.com)/shorts/$idPattern'),
    RegExp('(?:youtube\\.com|youtube-nocookie\\.com)/live/$idPattern'),
  ];
  for (final p in patterns) {
    final m = p.firstMatch(url);
    if (m != null && m.group(1) != null) return m.group(1);
  }
  return null;
}

class SermonPlayerScreen extends ConsumerStatefulWidget {
  final Sermon sermon;

  /// Optional start position — used by transcript search to jump to a timestamp.
  final Duration? initialPosition;

  const SermonPlayerScreen({
    super.key,
    required this.sermon,
    this.initialPosition,
  });

  @override
  ConsumerState<SermonPlayerScreen> createState() => _SermonPlayerScreenState();
}

class _SermonPlayerScreenState extends ConsumerState<SermonPlayerScreen> {
  late VideoPlayerController _videoController;
  bool _hasInitialized = false;
  bool _isLoading = true;
  bool _hasError = false;
  bool _isLiked = false;
  int _amenCount = 0;
  final TextEditingController _commentCtrl = TextEditingController();
  String _resolvedVideoUrl = '';

  /// HLS rendition list parsed from the master playlist. Empty = let ABR decide.
  List<Map<String, String>> _hlsVariants = [];
  String? _activeVariantUrl;
  YoutubePlayerController? _ytController;
  /// The YouTube video id currently loaded (used for the "watch on YouTube"
  /// fallback when the owner has disabled embedded playback — errors 101/150).
  String? _ytId;

  // Audio-only sermons (mp3 / m4a / wav / aac) play through just_audio.
  AudioPlayer? _audioPlayer;
  bool _isAudioOnly = false;
  bool _audioPlaying = false;
  Duration _audioPosition = Duration.zero;
  Duration _audioDuration = Duration.zero;
  final List<StreamSubscription<dynamic>> _audioSubs = [];

  /// The viewer's persisted "audio only" choice for THIS sermon. A sermon that
  /// has a playable video source renders video by default; the toggle lets the
  /// viewer drop to audio and switch back.
  bool _preferAudioOnly = false;

  /// True once we know the sermon actually has a playable video source.
  bool _hasVideoSource = false;

  /// True once we know the sermon has a source `just_audio` can actually load
  /// (a direct audio/progressive file — NOT an HLS manifest or a YouTube page).
  bool _hasAudioSource = false;

  String get _audioOnlyPrefKey => 'sermon_audio_only_${widget.sermon.id}';

  static bool _looksLikeAudio(String url) {
    final clean = url.split('?').first.toLowerCase();
    return clean.endsWith('.mp3') ||
        clean.endsWith('.m4a') ||
        clean.endsWith('.aac') ||
        clean.endsWith('.wav') ||
        clean.endsWith('.ogg') ||
        clean.endsWith('.opus') ||
        clean.endsWith('.flac');
  }

  /// True only for URLs a media element can actually fetch. Rejects empty,
  /// literal `null`, legacy `…/null/…` placeholders, and non-http(s) values.
  static bool _isUsableUrl(String url) {
    final u = url.trim();
    if (u.isEmpty) return false;
    final lower = u.toLowerCase();
    if (lower == 'null') return false;
    if (lower.contains('/null/') || lower.contains('/null.')) return false;
    return lower.startsWith('http://') || lower.startsWith('https://');
  }

  /// Normalises a possibly-null/placeholder URL to `''` when unusable, so an
  /// empty/null/`…/null/…` value is treated as "no source" and never attempted.
  static String _cleanUrl(String? url) {
    final u = (url ?? '').trim();
    return _isUsableUrl(u) ? u : '';
  }

  /// An HLS manifest (`.m3u8`) — playable by `video_player` (hls.js on web) but
  /// NOT by `just_audio`: an HTML `<audio>` element cannot load an HLS manifest,
  /// which is the `(4) Failed to load URL` (MEDIA_ERR_SRC_NOT_SUPPORTED) error.
  static bool _isHlsUrl(String url) =>
      url.split('?').first.toLowerCase().endsWith('.m3u8');

  /// True for direct media files an `<audio>` element can play: audio files plus
  /// progressive video containers (mp4/webm/mov/mkv) whose audio track just_audio
  /// can render. Excludes HLS manifests and YouTube page URLs.
  static bool _isDirectMediaFile(String url) {
    if (!_isUsableUrl(url)) return false;
    if (youTubeVideoIdFromUrl(url) != null) return false;
    if (_isHlsUrl(url)) return false;
    final clean = url.split('?').first.toLowerCase();
    return _looksLikeAudio(url) ||
        clean.endsWith('.mp4') ||
        clean.endsWith('.m4v') ||
        clean.endsWith('.webm') ||
        clean.endsWith('.mov') ||
        clean.endsWith('.mkv');
  }

  /// Rewrites a Cloudflare Stream URL so it points at the RECORDING's *video*
  /// uid instead of the live-input uid (`…/<input_uid>/manifest/video.m3u8` ->
  /// `…/<video_uid>/manifest/video.m3u8`). A live-input manifest returns HTTP
  /// 204 once the broadcast ends, which is the `manifestParsingError` users hit
  /// on recorded services; the recording's own manifest keeps working. Returns
  /// null when the URL is not a Cloudflare manifest or no video id is known.
  static String? _cfVideoManifest(String url, String? videoId) {
    final id = (videoId ?? '').trim();
    if (id.isEmpty) return null;
    final u = _cleanUrl(url);
    if (u.isEmpty) return null;
    final m = RegExp(r'^(https?://[^/]+)/[^/]+/(manifest/video\.m3u8.*)$')
        .firstMatch(u);
    if (m == null) return null;
    return '${m.group(1)}/$id/${m.group(2)}';
  }

  /// Ordered list of playable video sources to try, most-preferred first:
  /// the stored URL (still valid for a genuinely live input), the recording's
  /// own Cloudflare manifest, then the R2 master archive. Duplicates removed.
  List<String> _videoSourceCandidates(String videoUrl, String archiveUrl) {
    final out = <String>[];
    void add(String raw) {
      final c = _cleanUrl(raw);
      if (c.isEmpty || _looksLikeAudio(c) || out.contains(c)) return;
      out.add(c);
    }

    add(videoUrl);
    final derived = _cfVideoManifest(videoUrl, widget.sermon.cloudflareVideoId);
    if (derived != null) add(derived);
    add(archiveUrl);
    return out;
  }

  /// Initialises the video stage, falling back through [candidates] when a
  /// source fails to load (dead live manifest, 403/404, network error). Only
  /// shows the error state when EVERY candidate failed, and logs each failure.
  Future<void> _initVideoWithFallback(
    List<String> candidates,
    R2Service r2,
  ) async {
    Object? lastError;
    for (final source in candidates) {
      if (!mounted) return;
      String resolved;
      try {
        resolved = await r2.getSignedUrl(source) ?? source;
      } catch (_) {
        resolved = source;
      }
      _resolvedVideoUrl = resolved;
      VideoPlayerController? controller;
      try {
        controller = buildMediaController(resolved);
        controller.addListener(() {
          if (mounted) setState(() {});
        });
        await controller.initialize();
        if (!mounted) {
          await controller.dispose();
          return;
        }
        _videoController = controller;
        _hasInitialized = true;
        _loadHlsVariants(resolved);
        await controller.play();
        final startAt = widget.initialPosition;
        if (startAt != null && startAt > Duration.zero) {
          await controller.seekTo(startAt);
        }
        if (mounted) setState(() { _isLoading = false; _hasError = false; });
        return;
      } catch (e) {
        lastError = e;
        debugPrint('Sermon video source failed: "$resolved" ($e)');
        try {
          await controller?.dispose();
        } catch (_) {}
        _hasInitialized = false;
      }
    }
    debugPrint('All sermon video sources failed. Last error: $lastError');
    if (mounted) {
      setState(() {
        _isLoading = false;
        _hasError = true;
      });
    }
  }

  @override
  void initState() {
    super.initState();
    _amenCount = widget.sermon.amenCount;
    _bootstrapPlayer();
    _loadUserReaction();
    _recordView();
  }

  /// Loads the persisted audio-only preference, then starts playback.
  Future<void> _bootstrapPlayer() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _preferAudioOnly = prefs.getBool('sermon_audio_only_pref_${widget.sermon.id}') ?? false;
    } catch (e) {
      debugPrint('Audio-only preference load failed (non-fatal): $e');
    }
    if (!mounted) return;
    await _initializePlayer();
  }

  /// Counts this sermon as viewed (server dedupes to 1 per user per 6h).
  Future<void> _recordView() async {
    try {
      await ref.read(sermonServiceProvider).recordView(widget.sermon.id);
    } catch (e) {
      debugPrint('Sermon view record error (non-fatal): $e');
    }
  }

  Future<void> _loadUserReaction() async {
    try {
      final service = ref.read(sermonServiceProvider);
      final liked = await service.hasUserReacted(widget.sermon.id, 'amen');
      if (mounted && liked) setState(() => _isLiked = true);
    } catch (e) {
      debugPrint("Amen state load error: $e");
    }
  }

  bool get _hasValidMedia {
    return _cleanUrl(widget.sermon.videoUrl).isNotEmpty ||
        _cleanUrl(widget.sermon.audioUrl).isNotEmpty ||
        _cleanUrl(widget.sermon.archiveUrl).isNotEmpty;
  }

  /// Tears down whatever is currently playing so the stage can be re-selected
  /// (used by the audio-only toggle and by RETRY).
  Future<void> _resetPlayers() async {
    try {
      final handler = ref.read(audioHandlerProvider);
      if (_audioPlayer == null && handler != null) {
        await handler.stop();
      }
    } catch (e) {
      debugPrint('Audio stop on reset failed (non-fatal): $e');
    }
    for (final s in _audioSubs) {
      await s.cancel();
    }
    _audioSubs.clear();
    if (_hasInitialized) {
      await _videoController.dispose();
      _hasInitialized = false;
    }
    try {
      await _audioPlayer?.dispose();
    } catch (e) {
      debugPrint('Audio player dispose failed (non-fatal): $e');
    }
    _audioPlayer = null;
    _ytController?.close();
    _ytController = null;
    _ytId = null;
    _isAudioOnly = false;
    _resolvedVideoUrl = '';
    _hlsVariants = [];
    _activeVariantUrl = null;
    if (mounted) {
      setState(() {
        _isLoading = true;
        _hasError = false;
      });
    }
  }

  /// Flips the persisted audio-only preference and re-selects the stage.
  Future<void> _toggleAudioOnly() async {
    _preferAudioOnly = !_preferAudioOnly;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('sermon_audio_only_pref_${widget.sermon.id}', _preferAudioOnly);
    } catch (e) {
      debugPrint('Audio-only preference save failed (non-fatal): $e');
    }
    await _resetPlayers();
    if (!mounted) return;
    await _initializePlayer();
  }

  Future<void> _initializePlayer() async {
    if (!_hasValidMedia) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _hasError = false;
        });
      }
      return;
    }

    if (mounted) setState(() { _isLoading = true; _hasError = false; });

    final videoUrl = _cleanUrl(widget.sermon.videoUrl);
    final audioUrl = _cleanUrl(widget.sermon.audioUrl);
    final archiveUrl = _cleanUrl(widget.sermon.archiveUrl);

    // A playable VIDEO source is any non-empty URL that is not an audio file:
    // a YouTube link, a Cloudflare Stream HLS manifest, or an R2/direct MP4.
    // When video_url is missing we fall back to the R2 master archive. A
    // recording/stream is video-first - never demote it to audio just because
    // an audio_url field is also present.
    String videoSource = '';
    if (videoUrl.isNotEmpty && !_looksLikeAudio(videoUrl)) {
      videoSource = videoUrl;
    } else if (archiveUrl.isNotEmpty && !_looksLikeAudio(archiveUrl)) {
      videoSource = archiveUrl;
    }
    _hasVideoSource = videoSource.isNotEmpty;

    // The audio stage may ONLY be handed a source `just_audio` can load. The
    // previous logic fell back to `videoUrl` unconditionally, so choosing
    // "AUDIO" on a Cloudflare Stream sermon fed just_audio an `.m3u8` manifest
    // (and on a YouTube sermon, a youtube.com page URL) — both fail with
    // "(4) Failed to load URL" (MEDIA_ERR_SRC_NOT_SUPPORTED).
    String audioSource = '';
    if (_isDirectMediaFile(audioUrl)) {
      audioSource = audioUrl;
    } else if (_isDirectMediaFile(videoUrl)) {
      audioSource = videoUrl;
    } else if (_isDirectMediaFile(archiveUrl)) {
      audioSource = archiveUrl;
    }
    _hasAudioSource = audioSource.isNotEmpty;

    final genuinelyAudio = videoSource.isEmpty && audioSource.isNotEmpty;
    final useAudio =
        genuinelyAudio || (_preferAudioOnly && audioSource.isNotEmpty);

    try {
      final client = ref.read(supabaseServiceProvider).client;
      final r2 = R2Service(client);

      if (!useAudio) {
        // Build the ordered source list so a dead Cloudflare live manifest can
        // fall through to the recording's own manifest / the R2 master.
        final candidates = _videoSourceCandidates(videoUrl, archiveUrl);
        _hasVideoSource = candidates.isNotEmpty;
        if (candidates.isEmpty) {
          if (mounted) {
            setState(() {
              _isLoading = false;
              _hasError = true;
            });
          }
          return;
        }

        // YouTube sources are played through an embedded YouTube player — the
        // raw `video_player` (ExoPlayer/AVPlayer) cannot play a YouTube page URL.
        final ytId = youTubeVideoIdFromUrl(candidates.first);
        if (ytId != null) {
          _ytId = ytId;
          _ytController = YoutubePlayerController.fromVideoId(
            videoId: ytId,
            autoPlay: true,
            params: const YoutubePlayerParams(
              showFullscreenButton: true,
              showControls: true,
              playsInline: true,
              strictRelatedVideos: true,
              showVideoAnnotations: false,
            ),
          );
          if (mounted) {
            setState(() {
              _isLoading = false;
              _hasError = false;
            });
          }
          return;
        }

        await _initVideoWithFallback(candidates, r2);
        return;
      }

      // Audio-only stage — genuine audio, or the viewer's audio-only choice.
      final resolved = await r2.getSignedUrl(audioSource) ?? audioSource;
      await _initAudioPlayer(resolved);
    } catch (e) {
      debugPrint("Sermon player init error: $e");
      if (mounted) {
        setState(() {
          _isLoading = false;
          _hasError = true;
        });
      }
    }
  }

  /// Audio sermons play through the SHARED background audio service so they
  /// keep playing with lock-screen / notification controls (previously a private
  /// `AudioPlayer` died as soon as the screen was closed).
  Future<void> _initAudioPlayer(String url) async {
    // Guard: never hand just_audio an empty/`null`/HLS/YouTube URL. An HTML
    // audio element cannot load them, which produced the console error
    // "(4) Failed to load URL". Log the exact refused value so the offending
    // source is identifiable.
    if (!_isDirectMediaFile(url)) {
      debugPrint('Sermon audio init refused unusable source: "$url"');
      if (mounted) {
        setState(() {
          _isLoading = false;
          _hasError = true;
        });
      }
      return;
    }
    try {
      _isAudioOnly = true;
      final handler = ref.read(audioHandlerProvider);
      final song = widget.sermon;
      final art = song.thumbnailUrl;

      if (handler != null) {
        _audioSubs.add(handler.positionStream.listen((p) {
          if (mounted) setState(() => _audioPosition = p);
        }));
        _audioSubs.add(handler.durationStream.listen((d) {
          if (d != null && mounted) setState(() => _audioDuration = d);
        }));
        _audioSubs.add(handler.playingStream.listen((playing) {
          if (mounted) setState(() => _audioPlaying = playing);
        }));
        await handler.playFromUri(Uri.parse(url), {
          'title': song.title,
          'artist': song.preacher,
          'album': 'Sermon',
          'route': '/sermon/${song.id}',
          if (art.isNotEmpty) 'artUri': art,
        });
        final startAt = widget.initialPosition;
        if (startAt != null && startAt > Duration.zero) {
          await handler.seek(startAt);
        }
        if (mounted) setState(() { _isLoading = false; _hasError = false; });
        return;
      }

      // Fallback: no background service available — private player.
      final player = AudioPlayer();
      _audioPlayer = player;
      _audioSubs.add(player.positionStream.listen((p) {
        if (mounted) setState(() => _audioPosition = p);
      }));
      _audioSubs.add(player.durationStream.listen((d) {
        if (d != null && mounted) setState(() => _audioDuration = d);
      }));
      _audioSubs.add(player.playerStateStream.listen((s) {
        if (mounted) setState(() => _audioPlaying = s.playing);
      }));
      await player.setUrl(url);
      player.play();
      final startAt = widget.initialPosition;
      if (startAt != null && startAt > Duration.zero) {
        await player.seek(startAt);
      }
      if (mounted) setState(() { _isLoading = false; _hasError = false; });
    } catch (e) {
      debugPrint('Sermon audio init error for "$url": $e');
      if (mounted) {
        setState(() {
          _isLoading = false;
          _hasError = true;
        });
      }
    }
  }

  /// Seek helper — routes to the shared handler when it is in use so the
  /// on-screen controls stay in sync with the lock-screen ones.
  void _seekAudio(Duration position) {
    final handler = ref.read(audioHandlerProvider);
    if (handler != null && _isAudioOnly && _audioPlayer == null) {
      handler.seek(position);
    } else {
      _audioPlayer?.seek(position);
    }
  }

  void _toggleAudioPlayPause() {
    final handler = ref.read(audioHandlerProvider);
    if (handler != null && _isAudioOnly && _audioPlayer == null) {
      if (_audioPlaying) {
        handler.pause();
      } else {
        handler.play();
      }
    } else {
      final p = _audioPlayer;
      if (p == null) return;
      if (_audioPlaying) {
        p.pause();
      } else {
        p.play();
      }
    }
  }

  /// Current playback position (audio-only vs video), used by the captions
  /// overlay and transcript seek.
  Duration get _currentPosition {
    if (_isAudioOnly) return _audioPosition;
    if (_hasInitialized) return _videoController.value.position;
    return Duration.zero;
  }

  /// Seek to an absolute position from a transcript cue / verse marker.
  void _seekTo(Duration position) {
    if (position <= Duration.zero) return;
    if (_isAudioOnly) {
      _seekAudio(position);
    } else if (_hasInitialized) {
      _videoController.seekTo(position);
      _videoController.play();
    }
  }

  @override
  void dispose() {
    if (_hasInitialized) _videoController.dispose();
    _ytController?.close();
    for (final s in _audioSubs) {
      s.cancel();
    }
    _audioPlayer?.dispose();
    _commentCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final yt = _ytController;
    if (yt != null) {
      // YoutubePlayerScaffold gives the embedded player fullscreen support
      // (orientation switch + immersive UI) without replacing our Scaffold.
      return YoutubePlayerScaffold(
        controller: yt,
        aspectRatio: 16 / 9,
        builder: (context, player) => YoutubeValueBuilder(
          controller: yt,
          // YouTube error 101/150 (= "152-4" in the player UI) means the owner
          // disallowed embedding. Nothing can play it inline — give the viewer
          // a one-tap path to YouTube instead of a dead black box.
          builder: (context, value) => value.hasError
              ? _buildScaffold(context, _buildYouTubeFallback(context, value.error))
              : _buildScaffold(context, player),
        ),
      );
    }
    return _buildScaffold(context, null);
  }

  /// Shown in place of the YouTube embed when the video cannot be embedded.
  Widget _buildYouTubeFallback(BuildContext context, YoutubeError error) {
    final blocked = error == YoutubeError.notEmbeddable ||
        error == YoutubeError.sameAsNotEmbeddable;
    final gone = error == YoutubeError.videoNotFound ||
        error == YoutubeError.cannotFindVideo;
    final title = blocked
        ? 'Playback blocked by the video owner'
        : gone
            ? 'This video is no longer available'
            : 'Video unavailable';
    final subtitle = blocked
        ? 'This sermon can only be watched on YouTube. Tap below to open it there.'
        : 'The video could not be embedded here.';
    return AspectRatio(
      aspectRatio: 16 / 9,
      child: Container(
        color: Colors.black,
        padding: const EdgeInsets.symmetric(horizontal: 22),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              blocked ? LucideIcons.lock : LucideIcons.alertTriangle,
              color: Colors.white70,
              size: 32,
            ),
            const SizedBox(height: 10),
            Text(
              title,
              textAlign: TextAlign.center,
              style: const TextStyle(
                  color: Colors.white,
                  fontSize: 14,
                  fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 6),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white60, fontSize: 12),
            ),
            const SizedBox(height: 16),
            if (!gone && _ytId != null)
              ElevatedButton.icon(
                onPressed: () => _openOnYouTube(),
                icon: const Icon(LucideIcons.externalLink, size: 16),
                label: const Text('WATCH ON YOUTUBE',
                    style: TextStyle(fontWeight: FontWeight.w900, fontSize: 12)),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFFFDA03),
                  foregroundColor: Colors.black,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10)),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// Parse an HLS master playlist's renditions so the viewer can pin a quality
  /// (e.g. save data on a weak connection). Adaptive ABR stays the default when
  /// no manual choice is made.
  Future<void> _loadHlsVariants(String url) async {
    if (!url.contains('.m3u8')) return;
    try {
      String? body;
      try {
        final res =
            await http.get(Uri.parse(url)).timeout(const Duration(seconds: 8));
        if (res.statusCode == 200) body = res.body;
      } catch (e) {
        debugPrint('HLS manifest fetch failed: $e');
      }
      if (body == null || !body.contains('#EXT-X-STREAM-INF')) return;

      final lines = body.split('\n');
      final variants = <Map<String, String>>[];
      for (var i = 0; i < lines.length; i++) {
        final line = lines[i].trim();
        if (!line.startsWith('#EXT-X-STREAM-INF')) continue;
        final uri = (i + 1 < lines.length) ? lines[i + 1].trim() : '';
        if (uri.isEmpty || uri.startsWith('#')) continue;
        final resMatch = RegExp(r'RESOLUTION=(\d+)x(\d+)').firstMatch(line);
        final bwMatch = RegExp(r'BANDWIDTH=(\d+)').firstMatch(line);
        final label = resMatch != null
            ? '${resMatch.group(2)}p'
            : (bwMatch != null
                ? '${(int.tryParse(bwMatch.group(1) ?? '') ?? 0) ~/ 1000} kbps'
                : 'Variant');
        variants.add({
          'label': label,
          'url': uri.startsWith('http')
              ? uri
              : Uri.parse(url).resolve(uri).toString(),
        });
      }
      if (variants.length <= 1 || !mounted) return;
      setState(() => _hlsVariants = variants);
    } catch (e) {
      debugPrint('HLS variant parse failed: $e');
    }
  }

  /// Re-open the video at a specific rendition, keeping the playhead.
  Future<void> _switchQuality(String? url) async {
    final target = url ?? _resolvedVideoUrl;
    if (target.isEmpty) return;
    try {
      final pos = _hasInitialized ? _videoController.value.position : Duration.zero;
      final wasPlaying = _hasInitialized && _videoController.value.isPlaying;

      if (_hasInitialized) {
        await _videoController.pause();
        await _videoController.dispose();
        _hasInitialized = false;
      }
      if (!mounted) return;
      setState(() {
        _activeVariantUrl = url;
        _isLoading = true;
      });

      _videoController = buildMediaController(target);
      _videoController.addListener(() {
        if (mounted) setState(() {});
      });
      await _videoController.initialize();
      await _videoController.seekTo(pos);
      _hasInitialized = true;
      if (wasPlaying) _videoController.play();
      if (mounted) setState(() => _isLoading = false);
    } catch (e) {
      debugPrint('quality switch failed: $e');
      if (mounted) {
        setState(() {
          _isLoading = false;
          _hasError = true;
        });
      }
    }
  }

  void _showQualitySheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.black87,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.all(16),
              child: Text('Video quality',
                  style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                      fontSize: 14)),
            ),
            ListTile(
              leading: Icon(
                _activeVariantUrl == null
                    ? LucideIcons.checkCircle
                    : LucideIcons.circle,
                color: Colors.white70,
                size: 18,
              ),
              title: const Text('Auto (adaptive)',
                  style: TextStyle(color: Colors.white, fontSize: 13)),
              onTap: () {
                Navigator.of(ctx).pop();
                _switchQuality(null);
              },
            ),
            ..._hlsVariants.map((v) => ListTile(
                  leading: Icon(
                    _activeVariantUrl == v['url']
                        ? LucideIcons.checkCircle
                        : LucideIcons.circle,
                    color: Colors.white70,
                    size: 18,
                  ),
                  title: Text(v['label'] ?? '',
                      style: const TextStyle(color: Colors.white, fontSize: 13)),
                  onTap: () {
                    Navigator.of(ctx).pop();
                    _switchQuality(v['url']);
                  },
                )),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  Future<void> _openOnYouTube() async {
    final id = _ytId;
    if (id == null) return;
    final uri = Uri.parse('https://www.youtube.com/watch?v=$id');
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (e) {
      debugPrint('openOnYouTube failed: $e');
    }
  }

  /// Explicit, persisted audio-only switch for a sermon that HAS video.
  /// Tapping it drops to the audio track (and back) without leaving the screen.
  Widget _buildAudioOnlyToggle() {
    return Material(
      color: Colors.black45,
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        onTap: _toggleAudioOnly,
        borderRadius: BorderRadius.circular(20),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                _isAudioOnly ? LucideIcons.video : LucideIcons.headphones,
                color: Colors.white,
                size: 13,
              ),
              const SizedBox(width: 4),
              Text(
                _isAudioOnly ? 'VIDEO' : 'AUDIO',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 10,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildScaffold(BuildContext context, Widget? ytPlayer) {
    final transcript =
        ref.watch(sermonTranscriptProvider(widget.sermon.id)).value;
    final captionsOn = ref.watch(captionsEnabledProvider);
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      resizeToAvoidBottomInset: true,
      body: GestureDetector(
        onTap: () => FocusScope.of(context).unfocus(),
        behavior: HitTestBehavior.translucent,
        child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Stack(
            children: [
              ytPlayer ?? _buildPlayer(),
              if (_hlsVariants.length > 1)
                SafeArea(
                  bottom: false,
                  child: Align(
                    alignment: Alignment.topRight,
                    child: Padding(
                      padding: const EdgeInsets.all(8),
                      child: Material(
                        color: Colors.black45,
                        borderRadius: BorderRadius.circular(20),
                        child: InkWell(
                          onTap: _showQualitySheet,
                          borderRadius: BorderRadius.circular(20),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 6),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(LucideIcons.settings2,
                                    color: Colors.white, size: 14),
                                const SizedBox(width: 4),
                                Text(
                                  _activeVariantUrl == null
                                      ? 'AUTO'
                                      : (_hlsVariants.firstWhere(
                                              (v) => v['url'] == _activeVariantUrl,
                                              orElse: () =>
                                                  const {'label': 'AUTO'})['label'] ??
                                          'AUTO'),
                                  style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w900),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              SafeArea(
                bottom: false,
                child: Align(
                  alignment: Alignment.topLeft,
                  child: Padding(
                    padding: const EdgeInsets.all(8),
                    child: Material(
                      color: Colors.black45,
                      shape: const CircleBorder(),
                      child: IconButton(
                        icon: const Icon(LucideIcons.arrowLeft, color: Colors.white, size: 20),
                        onPressed: () => Navigator.of(context).maybePop(),
                        tooltip: 'Back',
                      ),
                    ),
                  ),
                ),
              ),
              SafeArea(
                bottom: false,
                child: Align(
                  alignment: Alignment.topRight,
                  child: Padding(
                    padding: const EdgeInsets.all(8),
                    child: Material(
                      color: Colors.black45,
                      shape: const CircleBorder(),
                      child: IconButton(
                        icon: const Icon(LucideIcons.sparkles, color: Colors.white, size: 20),
                        onPressed: () => context.push(
                          '/ai-sermon-notes/${widget.sermon.id}',
                          extra: {
                            'title': widget.sermon.title,
                            'content': widget.sermon.transcript ?? '',
                          },
                        ),
                        tooltip: 'AI Sermon Notes',
                      ),
                    ),
                  ),
                ),
              ),
              // Subtitles/captions synced to the playback position (toggle in
              // SharedPreferences). Only meaningful for video/audio, not YT.
              if (ytPlayer == null)
                CaptionsOverlay(
                  transcript: transcript,
                  position: _currentPosition,
                  enabled: captionsOn,
                  bottomInset: 56,
                ),
              Positioned(
                bottom: 6,
                right: 6,
                child: Row(
                  children: [
                    if (_hasVideoSource && _hasAudioSource) _buildAudioOnlyToggle(),
                    const SizedBox(width: 6),
                    if (ytPlayer == null) const CcToggleButton(),
                    const SizedBox(width: 6),
                    TranscribeAction(
                      sermonId: widget.sermon.id,
                      onSeek: _seekTo,
                    ),
                  ],
                ),
              ),
            ],
          ),
          Expanded(child: _buildContentPanel()),
        ],
      ),
      ),
    );
  }

  Widget _buildContentPanel() {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final sermon = widget.sermon;
    final description = (sermon.description ?? '').trim();
    final initial = sermon.preacher.isNotEmpty
        ? sermon.preacher[0].toUpperCase()
        : '?';

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        20,
        18,
        20,
        28 + MediaQuery.of(context).padding.bottom,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  sermon.title,
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontSize: 21,
                    fontWeight: FontWeight.w800,
                    height: 1.28,
                    color: theme.colorScheme.onSurface,
                  ),
                ),
              ),
              if (sermon.isLive) ...[
                const SizedBox(width: 10),
                Container(
                  margin: const EdgeInsets.only(top: 4),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFDC2626),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: const Text(
                    'LIVE',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 9.5,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.6,
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              CircleAvatar(
                radius: 16,
                backgroundColor:
                    AppConstants.sunflowerYellow.withValues(alpha: 0.26),
                child: Text(
                  initial,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w900,
                    color: theme.colorScheme.primary,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      sermon.preacher,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        color: theme.colorScheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _formatSermonDate(sermon.createdAt),
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontSize: 11.5,
                        color: muted,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (sermon.category.isNotEmpty && sermon.category != 'General')
                PremiumPill(
                  label: sermon.category,
                  color: theme.colorScheme.primary,
                  dense: true,
                ),
              if (sermon.durationMinutes != null &&
                  sermon.durationMinutes! > 0)
                PremiumPill(
                  label: '${sermon.durationMinutes} min',
                  icon: LucideIcons.clock,
                  color: muted,
                  dense: true,
                ),
              if (sermon.isLive && sermon.viewerCount > 0)
                PremiumPill(
                  label: '${sermon.viewerCount} watching',
                  icon: LucideIcons.eye,
                  color: const Color(0xFFDC2626),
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
          const SizedBox(height: 18),
          _buildActionRow(),
          const SizedBox(height: 16),
          _buildLikeCommentSection(),
          if (description.isNotEmpty) ...[
            const SizedBox(height: 22),
            const PremiumSectionHeader(
              title: 'About this message',
              icon: LucideIcons.fileText,
              padding: EdgeInsets.only(bottom: 10),
            ),
            PremiumCard(
              padding: const EdgeInsets.all(16),
              child: Text(
                description,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: muted,
                  height: 1.6,
                  fontSize: 13,
                ),
              ),
            ),
          ],
          const SizedBox(height: 22),
          _buildApostolicArchive(),
          const SizedBox(height: 22),
          _buildRecommendedSection(),
        ],
      ),
    );
  }

  String _formatSermonDate(DateTime date) {
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    final local = date.toLocal();
    return '${local.day} ${months[local.month - 1]} ${local.year}';
  }

  Widget _buildPlayer() {
    if (_isLoading) {
      return Container(
        width: double.infinity,
        height: 280,
        decoration: const BoxDecoration(color: Colors.black87),
        child: Shimmer.fromColors(
          baseColor: Colors.grey[800]!,
          highlightColor: Colors.grey[700]!,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 80,
                height: 80,
                decoration: const BoxDecoration(shape: BoxShape.circle, color: Colors.white24),
              ),
              const SizedBox(height: 20),
              Container(width: 160, height: 12, decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(6))),
              const SizedBox(height: 16),
              Container(width: 120, height: 8, decoration: BoxDecoration(color: Colors.white12, borderRadius: BorderRadius.circular(4))),
            ],
          ),
        ),
      );
    }

    if (_isAudioOnly) {
      return _buildAudioStage();
    }

    if (!_hasValidMedia) {
      return Container(
        width: double.infinity,
        height: 280,
        decoration: const BoxDecoration(color: Colors.black87),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            ResolvedR2Image(
              url: widget.sermon.thumbnailUrl,
              builder: (context, resolvedUrl) => CachedNetworkImage(
                imageUrl: resolvedUrl,
                width: 100,
                height: 100,
                memCacheWidth: 200,
                memCacheHeight: 200,
                fit: BoxFit.cover,
                imageBuilder: (context, imageProvider) => Container(
                  width: 100,
                  height: 100,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: Theme.of(context).primaryColor, width: 3),
                    image: DecorationImage(image: imageProvider, fit: BoxFit.cover),
                  ),
                ),
                placeholder: (context, url) => Container(
                  width: 100,
                  height: 100,
                  decoration: const BoxDecoration(shape: BoxShape.circle, color: Colors.white24),
                  child: const Icon(LucideIcons.music, color: Colors.amber, size: 30),
                ),
                errorWidget: (context, url, error) => Container(
                  width: 100,
                  height: 100,
                  decoration: const BoxDecoration(shape: BoxShape.circle, color: Colors.white24),
                  child: const Icon(LucideIcons.music, color: Colors.amber, size: 30),
                ),
              ),
            ),
            const SizedBox(height: 15),
            const Icon(LucideIcons.music, color: Colors.amber, size: 14),
            const SizedBox(height: 8),
            const Text(
              "AUDIO SERMON",
              style: TextStyle(color: Colors.amber, fontWeight: FontWeight.w900, fontSize: 11, letterSpacing: 2),
            ),
          ],
        ),
      );
    }

    if (_hasError) {
      // No source at all (a recorded service whose media was never archived)
      // is not a network problem - retrying cannot help, so say what it is.
      final noSource = !_hasVideoSource && widget.sermon.audioUrl.trim().isEmpty;
      return Container(
        width: double.infinity,
        height: 280,
        decoration: const BoxDecoration(color: Colors.black87),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(noSource ? LucideIcons.clock : LucideIcons.alertTriangle,
                color: noSource ? Colors.amber : Colors.redAccent, size: 36),
            const SizedBox(height: 12),
            Text(
              noSource ? "Recording Not Ready" : "Stream Unavailable",
              style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16),
            ),
            const SizedBox(height: 6),
            Text(
              noSource
                  ? "This service was recorded, but its media has not finished processing yet.\nIt will play as soon as the recording is available."
                  : "Unable to load media. Check your connection.",
              style: const TextStyle(color: Colors.white54, fontSize: 12),
              textAlign: TextAlign.center,
            ),
            if (!noSource) ...[
              const SizedBox(height: 16),
              GestureDetector(
                onTap: () async {
                  await _resetPlayers();
                  if (mounted) await _initializePlayer();
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 10),
                  decoration: BoxDecoration(
                    color: Theme.of(context).primaryColor,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: const Text(
                    "RETRY",
                    style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold, fontSize: 12, letterSpacing: 1),
                  ),
                ),
              ),
            ],
          ],
        ),
      );
    }

    final bool isPlaying = _videoController.value.isPlaying;
    final Duration position = _videoController.value.position;
    final Duration duration = _videoController.value.duration;

    return Container(
      width: double.infinity,
      height: 280,
      decoration: const BoxDecoration(color: Colors.black87),
      child: Stack(
        fit: StackFit.expand,
        children: [
          Center(
            child: AspectRatio(
              aspectRatio: _videoController.value.aspectRatio > 0
                  ? _videoController.value.aspectRatio
                  : 16 / 9,
              child: VideoPlayer(_videoController),
            ),
          ),
          // Rebuffering indicator. Without this the frame simply freezes and
          // the player looks broken; with it a stall on a slow connection
          // reads as an understood wait instead of a bug.
          if (isMediaBuffering(_videoController))
            const Center(
              child: SizedBox(
                width: 34,
                height: 34,
                child: CircularProgressIndicator(
                  strokeWidth: 2.5,
                  color: Colors.white70,
                ),
              ),
            ),
          // Transparent tap layer so play/pause works without obstructing the
          // native video surface.
          GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTap: () => setState(() {
              if (isPlaying) {
                _videoController.pause();
              } else {
                _videoController.play();
              }
            }),
          ),
          // Compact controls overlaid at the bottom of the video.
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: Container(
              padding: const EdgeInsets.fromLTRB(12, 24, 12, 6),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Colors.transparent, Colors.black.withValues(alpha: 0.7)],
                ),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 3,
                      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                      overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
                      activeTrackColor: Theme.of(context).primaryColor,
                      inactiveTrackColor: Colors.white24,
                      thumbColor: Theme.of(context).primaryColor,
                    ),
                    child: Slider(
                      value: position.inMilliseconds.toDouble(),
                      max: duration.inMilliseconds.toDouble() > 0
                          ? duration.inMilliseconds.toDouble()
                          : 1.0,
                      onChanged: (val) {
                        _videoController
                            .seekTo(Duration(milliseconds: val.toInt()));
                      },
                    ),
                  ),
                  Row(
                    children: [
                      Text(_formatDuration(position),
                          style: const TextStyle(color: Colors.white70, fontSize: 11)),
                      const Spacer(),
                      IconButton(
                        icon: const Icon(LucideIcons.skipBack, color: Colors.white, size: 20),
                        onPressed: () {
                          final target = position - const Duration(seconds: 10);
                          _videoController.seekTo(
                              target < Duration.zero ? Duration.zero : target);
                        },
                      ),
                      IconButton(
                        icon: Icon(isPlaying ? LucideIcons.pause : LucideIcons.play,
                            color: Colors.white, size: 22),
                        onPressed: () => setState(() {
                          if (isPlaying) {
                            _videoController.pause();
                          } else {
                            _videoController.play();
                          }
                        }),
                      ),
                      IconButton(
                        icon: const Icon(LucideIcons.skipForward, color: Colors.white, size: 20),
                        onPressed: () {
                          final target = position + const Duration(seconds: 10);
                          _videoController.seekTo(
                              target > duration ? duration : target);
                        },
                      ),
                      const Spacer(),
                      Text(_formatDuration(duration),
                          style: const TextStyle(color: Colors.white70, fontSize: 11)),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _audioFallbackIcon() => Container(
        color: Colors.white12,
        child: const Icon(LucideIcons.music, color: Colors.amber, size: 40),
      );

  Widget _buildAudioStage() {
    final maxMs = _audioDuration.inMilliseconds > 0 ? _audioDuration.inMilliseconds : 1;
    return Container(
      width: double.infinity,
      height: 280,
      decoration: const BoxDecoration(color: Colors.black87),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 96,
            height: 96,
            clipBehavior: Clip.antiAlias,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: Theme.of(context).primaryColor, width: 3),
            ),
            child: widget.sermon.thumbnailUrl.isNotEmpty
                ? ResolvedR2Image(
                    url: widget.sermon.thumbnailUrl,
                    builder: (context, resolvedUrl) => CachedNetworkImage(
                      imageUrl: resolvedUrl,
                      fit: BoxFit.cover,
                      memCacheWidth: 240,
                      memCacheHeight: 240,
                      errorWidget: (c, _, __) => _audioFallbackIcon(),
                    ),
                  )
                : _audioFallbackIcon(),
          ),
          const SizedBox(height: 12),
          const Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(LucideIcons.music, color: Colors.amber, size: 14),
              SizedBox(width: 8),
              Text(
                'AUDIO SERMON',
                style: TextStyle(
                  color: Colors.amber,
                  fontWeight: FontWeight.w900,
                  fontSize: 11,
                  letterSpacing: 2,
                ),
              ),
            ],
          ),
          if (_hasError)
            const Padding(
              padding: EdgeInsets.only(top: 10),
              child: Text('Unable to load audio',
                  style: TextStyle(color: Colors.redAccent, fontSize: 12)),
            )
          else ...[
            const SizedBox(height: 4),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 32),
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  trackHeight: 3,
                  thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                  overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
                  activeTrackColor: Theme.of(context).primaryColor,
                  inactiveTrackColor: Colors.white24,
                  thumbColor: Theme.of(context).primaryColor,
                ),
                child: Slider(
                  value: _audioPosition.inMilliseconds.clamp(0, maxMs).toDouble(),
                  max: maxMs.toDouble(),
                  onChanged: (v) =>
                      _seekAudio(Duration(milliseconds: v.toInt())),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 52),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(_formatDuration(_audioPosition),
                      style: const TextStyle(color: Colors.white70, fontSize: 11)),
                  Text(
                    _audioDuration > Duration.zero ? _formatDuration(_audioDuration) : '--:--',
                    style: const TextStyle(color: Colors.white70, fontSize: 11),
                  ),
                ],
              ),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                IconButton(
                  icon: const Icon(LucideIcons.skipBack, color: Colors.white, size: 22),
                  onPressed: () {
                    final t = _audioPosition - const Duration(seconds: 10);
                    _seekAudio(t < Duration.zero ? Duration.zero : t);
                  },
                ),
                const SizedBox(width: 15),
                GestureDetector(
                  onTap: _toggleAudioPlayPause,
                  child: Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Theme.of(context).primaryColor,
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      _audioPlaying ? LucideIcons.pause : LucideIcons.play,
                      color: Theme.of(context).colorScheme.secondary,
                      size: 24,
                    ),
                  ),
                ),
                const SizedBox(width: 15),
                IconButton(
                  icon: const Icon(LucideIcons.skipForward, color: Colors.white, size: 22),
                  onPressed: () {
                    final t = _audioPosition + const Duration(seconds: 10);
                    _seekAudio(t > _audioDuration ? _audioDuration : t);
                  },
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  String _formatDuration(Duration d) {
    String minutes = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    String seconds = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return "$minutes:$seconds";
  }

  Future<void> _toggleAmen() async {
    final wasLiked = _isLiked;
    setState(() {
      _isLiked = !wasLiked;
      _amenCount = _amenCount + (wasLiked ? -1 : 1);
    });
    try {
      await ref.read(sermonServiceProvider).reactToSermon(widget.sermon.id, 'amen');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(wasLiked ? "Amen removed." : "Amen! Seed of faith received."),
        ));
      }
    } catch (e) {
      debugPrint("Amen reaction error: $e");
      if (mounted) {
        setState(() {
          _isLiked = wasLiked;
          _amenCount = _amenCount + (wasLiked ? 1 : -1);
        });
      }
    }
  }

  Widget _buildActionRow() {
    return PremiumCard(
      padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
      child: Row(
        children: [
          _buildActionItem(
            LucideIcons.heart,
            _isLiked ? 'Amen' : 'Amen',
            onTap: _toggleAmen,
          ),
          _buildActionItem(
            LucideIcons.messageSquare,
            'Discuss',
            onTap: _showComments,
          ),
          _buildActionItem(
            LucideIcons.share2,
            'Forward',
            onTap: () async {
              try {
                // Include a real deep link so the recipient opens this sermon
                // in-app (https://churchonapp.carpsosolutions.store/sermon/<id>
                // -> /sermon/:sermonId).
                final link =
                    'https://churchonapp.carpsosolutions.store/sermon/${widget.sermon.id}';
                await SharePlus.instance.share(
                  ShareParams(
                    text:
                        'Check out this sermon: ${widget.sermon.title} by ${widget.sermon.preacher}\n$link',
                    title: widget.sermon.title,
                  ),
                );
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Sharing spiritual wisdom...'),
                    ),
                  );
                }
              } catch (e) {
                debugPrint('Share error: $e');
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text('Failed to share: $e'),
                      backgroundColor: Colors.red,
                    ),
                  );
                }
              }
            },
          ),
          _buildActionItem(
            LucideIcons.bookOpen,
            'Notes',
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (context) => SermonNotesScreen(sermon: widget.sermon),
                ),
              );
            },
          ),
          _buildActionItem(
            LucideIcons.sparkles,
            'Ask Kael',
            onTap: () {
              final description = (widget.sermon.description ?? '').trim();
              showKaelExplainSheet(
                context,
                action: 'summary',
                title: 'Kael summarizes',
                prompt:
                    'Summarize this sermon in 3 short, plain-language takeaways for a believer, then one question to reflect on. '
                    'Title: "${widget.sermon.title}" by ${widget.sermon.preacher}.'
                    '${description.isNotEmpty ? ' Description: $description' : ''}',
              );
            },
          ),
        ],
      ),
    );
  }

  void _showComments() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => Consumer(
        builder: (context, ref, child) {
          final theme = Theme.of(context);
          final muted = theme.colorScheme.onSurfaceVariant;
          final insightsAsync = ref.watch(
            sermonInsightsProvider(widget.sermon.id),
          );
          final commentCtrl = TextEditingController();
          // Single-send guard: Enter key AND the send icon share this flag so a
          // keyboard action + tap can never insert the same insight twice.
          var isSending = false;
          Future<void> sendInsight() async {
            final value = commentCtrl.text.trim();
            if (value.isEmpty || isSending) return;
            isSending = true;
            try {
              await ref
                  .read(sermonServiceProvider)
                  .reactToSermon(widget.sermon.id, 'discuss', content: value);
              commentCtrl.clear();
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('Insight shared successfully!'),
                    backgroundColor: Colors.green,
                  ),
                );
              }
            } catch (e) {
              debugPrint('Comment error: $e');
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text('Failed to send: $e'),
                    backgroundColor: Colors.red,
                  ),
                );
              }
            } finally {
              isSending = false;
            }
          }

          return Container(
            height: MediaQuery.of(context).size.height * 0.7,
            decoration: BoxDecoration(
              color: theme.colorScheme.surface,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(28),
              ),
            ),
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
            child: Column(
              children: [
                Container(
                  width: 40,
                  height: 5,
                  decoration: BoxDecoration(
                    color: theme.colorScheme.outlineVariant,
                    borderRadius: BorderRadius.circular(5),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Icon(
                      LucideIcons.messagesSquare,
                      size: 18,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(width: 10),
                    Text(
                      'Communal insights',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: theme.colorScheme.onSurface,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: insightsAsync.when(
                    skipLoadingOnRefresh: true,
                    data: (comments) => comments.isEmpty
                        ? const Center(
                            child: PremiumEmpty(
                              dense: true,
                              icon: LucideIcons.messageSquare,
                              title: 'No insights yet',
                              subtitle:
                                  'Be the first to share your spiritual insight.',
                            ),
                          )
                        : FutureBuilder<Map<String, Map<String, dynamic>>>(
                            future: ref
                                .read(sermonServiceProvider)
                                .fetchInsightAuthors(
                                  comments
                                      .map(
                                        (c) => c['user_id']?.toString() ?? '',
                                      )
                                      .toList(),
                                ),
                            builder: (context, authorsSnap) {
                              final authors = authorsSnap.data ?? const {};
                              return ListView.builder(
                                padding: const EdgeInsets.only(bottom: 8),
                                itemCount: comments.length,
                                itemBuilder: (context, i) {
                                  final author =
                                      authors[comments[i]['user_id']
                                              ?.toString() ??
                                          ''];
                                  final name =
                                      author?['full_name']?.toString() ??
                                      'Member';
                                  final avatar =
                                      author?['avatar_url']?.toString();
                                  return PremiumCard(
                                    padding: const EdgeInsets.all(12),
                                    radius: 16,
                                    margin: const EdgeInsets.only(bottom: 10),
                                    child: Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        CircleAvatar(
                                          radius: 16,
                                          backgroundColor: AppConstants
                                              .sunflowerYellow
                                              .withValues(alpha: 0.22),
                                          child: avatar != null &&
                                                  avatar.isNotEmpty
                                              ? ClipOval(
                                                  child: AppImage(
                                                    avatar,
                                                    width: 32,
                                                    height: 32,
                                                    fit: BoxFit.cover,
                                                  ),
                                                )
                                              : Text(
                                                  name.isNotEmpty ? name[0] : '?',
                                                  style: TextStyle(
                                                    fontSize: 12,
                                                    fontWeight: FontWeight.w800,
                                                    color: theme
                                                        .colorScheme.primary,
                                                  ),
                                                ),
                                        ),
                                        const SizedBox(width: 10),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                name,
                                                style: theme.textTheme
                                                    .labelSmall
                                                    ?.copyWith(
                                                      fontSize: 11.5,
                                                      fontWeight:
                                                          FontWeight.w800,
                                                      color: theme
                                                          .colorScheme.primary,
                                                    ),
                                              ),
                                              const SizedBox(height: 3),
                                              Text(
                                                comments[i]['content'] ?? '',
                                                style: theme.textTheme.bodySmall
                                                    ?.copyWith(
                                                      fontSize: 13,
                                                      height: 1.45,
                                                      color: muted,
                                                    ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                  );
                                },
                              );
                            },
                          ),
                    loading: () => const ListSkeleton(count: 3),
                    error: (e, _) => Center(
                      child: Text(
                        'Sync error: $e',
                        style: TextStyle(color: muted, fontSize: 12),
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: EdgeInsets.only(
                    bottom: MediaQuery.of(context).viewInsets.bottom,
                  ),
                  child: TextField(
                    controller: commentCtrl,
                    onSubmitted: (_) => sendInsight(),
                    style: TextStyle(
                      fontSize: 13,
                      color: theme.colorScheme.onSurface,
                    ),
                    decoration: InputDecoration(
                      hintText: 'Add your spiritual insight...',
                      hintStyle: TextStyle(fontSize: 13, color: muted),
                      suffixIcon: IconButton(
                        icon: Icon(
                          LucideIcons.send,
                          size: 18,
                          color: theme.colorScheme.primary,
                        ),
                        onPressed: sendInsight,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(18),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildActionItem(IconData icon, String label, {VoidCallback? onTap}) {
    final theme = Theme.of(context);
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            children: [
              Container(
                width: 42,
                height: 42,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: AppConstants.sunflowerYellow.withValues(alpha: 0.16),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: theme.colorScheme.outlineVariant.withValues(
                      alpha: 0.7,
                    ),
                  ),
                ),
                child: Icon(
                  icon,
                  color: theme.colorScheme.secondary,
                  size: 19,
                ),
              ),
              const SizedBox(height: 7),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: theme.colorScheme.onSurface,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLikeCommentSection() {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final insightsAsync = ref.watch(sermonInsightsProvider(widget.sermon.id));
    const likedColor = Color(0xFFE11D48);

    return PremiumCard(
      padding: const EdgeInsets.all(15),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              InkWell(
                onTap: _toggleAmen,
                borderRadius: BorderRadius.circular(20),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 2,
                    vertical: 4,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        LucideIcons.heart,
                        color: _isLiked ? likedColor : muted,
                        size: 17,
                        fill: _isLiked ? 1.0 : 0.0,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        _amenCount > 0
                            ? '${_isLiked ? 'Amen!' : 'Amen'} $_amenCount'
                            : (_isLiked ? 'Amen!' : 'Amen'),
                        style: theme.textTheme.labelLarge?.copyWith(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w800,
                          color: _isLiked ? likedColor : muted,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 16),
              Icon(LucideIcons.messageSquare, size: 15, color: muted),
              const SizedBox(width: 6),
              insightsAsync.when(
                skipLoadingOnRefresh: true,
                data: (comments) => Text(
                  '${comments.length} insight${comments.length == 1 ? '' : 's'}',
                  style: theme.textTheme.labelLarge?.copyWith(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                    color: muted,
                  ),
                ),
                loading: () => Text('…', style: TextStyle(color: muted)),
                error: (_, __) =>
                    Text('0 insights', style: TextStyle(color: muted)),
              ),
            ],
          ),
          insightsAsync.when(
            skipLoadingOnRefresh: true,
            data: (comments) {
              if (comments.isEmpty) return const SizedBox.shrink();
              final preview = comments.take(2).toList();
              return FutureBuilder<Map<String, Map<String, dynamic>>>(
                future: ref
                    .read(sermonServiceProvider)
                    .fetchInsightAuthors(
                      preview.map((c) => c['user_id']?.toString() ?? '').toList(),
                    ),
                builder: (context, authorsSnap) {
                  final authors = authorsSnap.data ?? const {};
                  return Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Column(
                      children: preview.map((c) {
                        final author = authors[c['user_id']?.toString() ?? ''];
                        final name =
                            author?['full_name']?.toString() ?? 'Member';
                        final avatar = author?['avatar_url']?.toString();
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              CircleAvatar(
                                radius: 12,
                                backgroundColor: AppConstants.sunflowerYellow
                                    .withValues(alpha: 0.22),
                                child: avatar != null && avatar.isNotEmpty
                                    ? ClipOval(
                                        child: AppImage(
                                          avatar,
                                          width: 24,
                                          height: 24,
                                          fit: BoxFit.cover,
                                        ),
                                      )
                                    : Text(
                                        name.isNotEmpty ? name[0] : '?',
                                        style: TextStyle(
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w800,
                                          color: theme.colorScheme.primary,
                                        ),
                                      ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      name,
                                      style: theme.textTheme.labelSmall
                                          ?.copyWith(
                                            fontSize: 11,
                                            fontWeight: FontWeight.w800,
                                            color: theme.colorScheme.primary,
                                          ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      c['content'] ?? '',
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.bodySmall
                                          ?.copyWith(
                                            fontSize: 12.5,
                                            color: muted,
                                            height: 1.4,
                                          ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        );
                      }).toList(),
                    ),
                  );
                },
              );
            },
            loading: () => const SizedBox.shrink(),
            error: (_, __) => const SizedBox.shrink(),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _commentCtrl,
                  style: TextStyle(
                    fontSize: 13,
                    color: theme.colorScheme.onSurface,
                  ),
                  onSubmitted: (value) async {
                    if (value.trim().isEmpty) return;
                    final text = value.trim();
                    _commentCtrl.clear();
                    try {
                      await ref
                          .read(sermonServiceProvider)
                          .reactToSermon(
                            widget.sermon.id,
                            'discuss',
                            content: text,
                          );
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Insight shared successfully!'),
                            backgroundColor: Colors.green,
                          ),
                        );
                      }
                    } catch (e) {
                      debugPrint('Comment error: $e');
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text('Failed to send: $e'),
                            backgroundColor: Colors.red,
                          ),
                        );
                      }
                    }
                  },
                  decoration: InputDecoration(
                    hintText: 'Share your insight...',
                    hintStyle: TextStyle(fontSize: 13, color: muted),
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 11,
                    ),
                    filled: true,
                    fillColor: theme.colorScheme.surface,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(22),
                      borderSide: BorderSide(
                        color: theme.colorScheme.outlineVariant.withValues(
                          alpha: 0.7,
                        ),
                      ),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(22),
                      borderSide: BorderSide(
                        color: theme.colorScheme.outlineVariant.withValues(
                          alpha: 0.7,
                        ),
                      ),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(22),
                      borderSide: BorderSide(
                        color: theme.colorScheme.primary,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              GestureDetector(
                onTap: () async {
                  if (_commentCtrl.text.trim().isEmpty) return;
                  final text = _commentCtrl.text.trim();
                  _commentCtrl.clear();
                  try {
                    await ref
                        .read(sermonServiceProvider)
                        .reactToSermon(
                          widget.sermon.id,
                          'discuss',
                          content: text,
                        );
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Insight shared successfully!'),
                          backgroundColor: Colors.green,
                        ),
                      );
                    }
                  } catch (e) {
                    debugPrint('Comment error: $e');
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text('Failed to send: $e'),
                          backgroundColor: Colors.red,
                        ),
                      );
                    }
                  }
                },
                child: Container(
                  width: 42,
                  height: 42,
                  alignment: Alignment.center,
                  decoration: const BoxDecoration(
                    color: AppConstants.sunflowerYellow,
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    LucideIcons.send,
                    size: 17,
                    color: Colors.black,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildRecommendedSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        PremiumSectionHeader(
          title: 'More from this series',
          subtitle: widget.sermon.category.isNotEmpty &&
                  widget.sermon.category != 'General'
              ? widget.sermon.category
              : null,
          icon: LucideIcons.layers,
          padding: EdgeInsets.zero,
        ),
        const SizedBox(height: 10),
        FutureBuilder<List<Sermon>>(
          future: ref
              .read(sermonServiceProvider)
              .fetchLatestSermons(limit: 6, category: widget.sermon.category),
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: ShimmerLoader.rectangular(height: 70),
              );
            }
            final sermons = (snapshot.data ?? const <Sermon>[])
                .where((s) => s.id != widget.sermon.id)
                .take(3)
                .toList();
            if (sermons.isEmpty) {
              return PremiumCard(
                padding: EdgeInsets.zero,
                child: PremiumEmpty(
                  dense: true,
                  icon: LucideIcons.mic2,
                  title: 'Nothing else here yet',
                  subtitle:
                      'More messages in this series will appear here.',
                  actionLabel: 'BROWSE SERMONS',
                  onAction: () => Navigator.of(context).maybePop(),
                ),
              );
            }
            return Column(
              children: sermons.map(_buildRecommendedItem).toList(),
            );
          },
        ),
      ],
    );
  }

  Widget _buildRecommendedItem(Sermon sermon) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final hasDuration =
        sermon.durationMinutes != null && sermon.durationMinutes! > 0;
    return PremiumCard(
      padding: const EdgeInsets.all(7),
      radius: 16,
      margin: const EdgeInsets.only(bottom: 10),
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => SermonPlayerScreen(sermon: sermon)),
      ),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(11),
            child: SizedBox(
              width: 84,
              height: 56,
              child: sermon.thumbnailUrl.isNotEmpty
                  ? ResolvedR2Image(
                      url: sermon.thumbnailUrl,
                      builder: (context, resolvedUrl) => CachedNetworkImage(
                        imageUrl: resolvedUrl,
                        fit: BoxFit.cover,
                        errorWidget: (_, __, ___) => _recommendedPosterFallback(
                          theme,
                        ),
                      ),
                    )
                  : _recommendedPosterFallback(theme),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  sermon.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    height: 1.28,
                    color: theme.colorScheme.onSurface,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  sermon.preacher,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontSize: 11.5,
                    color: muted,
                  ),
                ),
              ],
            ),
          ),
          if (hasDuration) ...[
            const SizedBox(width: 8),
            PremiumPill(
              label: '${sermon.durationMinutes} min',
              icon: LucideIcons.clock,
              color: muted,
              dense: true,
            ),
          ],
          const SizedBox(width: 6),
          Icon(LucideIcons.chevronRight, size: 16, color: muted),
        ],
      ),
    );
  }

  Widget _recommendedPosterFallback(ThemeData theme) {
    return Container(
      color: AppConstants.sunflowerYellow.withValues(alpha: 0.16),
      alignment: Alignment.center,
      child: Icon(LucideIcons.play, size: 18, color: theme.colorScheme.primary),
    );
  }

  Widget _buildApostolicArchive() {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final transcript =
        ref.watch(sermonTranscriptProvider(widget.sermon.id)).value?.transcript ??
        widget.sermon.transcript;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const PremiumSectionHeader(
          title: 'Apostolic archive',
          subtitle: 'AI summary and the full transcription',
          icon: LucideIcons.archive,
          padding: EdgeInsets.only(bottom: 10),
        ),
        PremiumCard(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(7),
                    decoration: BoxDecoration(
                      color: AppConstants.sunflowerYellow.withValues(
                        alpha: 0.18,
                      ),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(
                      LucideIcons.sparkles,
                      size: 15,
                      color: theme.colorScheme.primary,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'AI summary',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        color: theme.colorScheme.onSurface,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 9),
              Text(
                widget.sermon.aiSummary ??
                    'No AI summary available yet — tap Kael Notes to generate one.',
                style: theme.textTheme.bodySmall?.copyWith(
                  fontSize: 12.5,
                  color: muted,
                  height: 1.55,
                ),
              ),
              const Divider(height: 26),
              Row(
                children: [
                  Icon(
                    LucideIcons.fileText,
                    size: 15,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Full transcription',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        color: theme.colorScheme.onSurface,
                      ),
                    ),
                  ),
                  TranscribeAction(sermonId: widget.sermon.id, onSeek: _seekTo),
                  TextButton(
                    onPressed: _showFullTranscript,
                    style: TextButton.styleFrom(
                      foregroundColor: theme.colorScheme.primary,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: const Size(0, 32),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      textStyle: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    child: const Text('VIEW FULL'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                _transcriptExcerpt(transcript),
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontSize: 12,
                  color: muted,
                  fontStyle: FontStyle.italic,
                  height: 1.5,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  String _transcriptExcerpt(String? transcript) {
    if (transcript == null || transcript.trim().isEmpty) {
      return 'No transcription available yet.';
    }
    if (transcript.length <= 200) return transcript;
    return '${transcript.substring(0, 200)}…';
  }

  void _showFullTranscript() {
    // Prefer a real Whisper transcript (timestamped + seekable) when present.
    final live =
        ref.read(sermonTranscriptProvider(widget.sermon.id)).value;
    if (live != null && live.isReady) {
      showTranscriptSheet(context, transcript: live, onSeek: _seekTo);
      return;
    }
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => Container(
        height: MediaQuery.of(context).size.height * 0.8,
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(30)),
        ),
        padding: const EdgeInsets.fromLTRB(25, 40, 25, 25),
        child: Column(
          children: [
            Container(width: 40, height: 5, decoration: BoxDecoration(color: Colors.grey.shade300, borderRadius: BorderRadius.circular(5))),
            const SizedBox(height: 25),
            Row(
              children: [
                Icon(LucideIcons.fileText, color: Theme.of(context).primaryColor),
                const SizedBox(width: 15),
                const Text("Sermon Transcription", style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
              ],
            ),
            const SizedBox(height: 20),
            Expanded(
              child: SingleChildScrollView(
                child: Text(
                  widget.sermon.transcript ?? 'No transcription available yet.',
                  style: TextStyle(
                    height: 1.8,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class AudioVisualizerWidget extends StatefulWidget {
  final bool isPlaying;
  const AudioVisualizerWidget({super.key, required this.isPlaying});

  @override
  State<AudioVisualizerWidget> createState() => _AudioVisualizerWidgetState();
}

class _AudioVisualizerWidgetState extends State<AudioVisualizerWidget> with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  final List<double> _barHeights = [0.2, 0.5, 0.8, 0.3, 0.6, 0.9, 0.4, 0.7, 0.5, 0.3];
  
  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1000),
    );
    if (widget.isPlaying) {
      _controller.repeat(reverse: true);
    }
  }

  @override
  void didUpdateWidget(covariant AudioVisualizerWidget oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isPlaying) {
      _controller.repeat(reverse: true);
    } else {
      _controller.stop();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        return Row(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: List.generate(_barHeights.length, (index) {
            final double value = widget.isPlaying 
                ? (_controller.value + (index * 0.15)) % 1.0 
                : 0.05;
            final double currentHeight = 10.0 + (_barHeights[index] * 35.0 * (0.3 + 0.7 * (value - 0.5).abs() * 2));
            return Container(
              width: 3,
              height: currentHeight,
              margin: const EdgeInsets.symmetric(horizontal: 2.5),
              decoration: BoxDecoration(
                color: Theme.of(context).primaryColor,
                borderRadius: BorderRadius.circular(2),
                gradient: LinearGradient(
                  begin: Alignment.bottomCenter,
                  end: Alignment.topCenter,
                  colors: [
                    Theme.of(context).primaryColor,
                    Colors.amberAccent,
                  ],
                ),
              ),
            );
          }),
        );
      },
    );
  }
}

