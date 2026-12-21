import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:chewie/chewie.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:video_player/video_player.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:intl/intl.dart';

import 'package:church_on_app/core/services/deep_links.dart';
import 'package:church_on_app/core/services/media_player_config.dart';
import 'package:church_on_app/core/services/tenant_service.dart';
import 'package:church_on_app/core/widgets/app_image.dart';
import 'package:church_on_app/core/widgets/branded_stream_poster.dart';
import 'package:church_on_app/core/widgets/marquee_ticker.dart';
import '../../finance/presentation/giving_screen.dart';
import 'package:church_on_app/features/media/data/transcript_service.dart';
import 'package:church_on_app/features/media/presentation/transcribe_action.dart';
import 'package:church_on_app/features/media/presentation/widgets/captions_overlay.dart';
import 'package:church_on_app/features/admin/data/reporting_service.dart';
import 'package:church_on_app/features/modules/live_streaming/data/stream_analytics_service.dart';
import 'package:church_on_app/features/modules/live_streaming/data/live_stream_overlay_service.dart';
import 'package:church_on_app/features/modules/live_streaming/data/live_stream_service.dart';
import 'package:church_on_app/features/modules/live_streaming/data/whep_playback.dart';
import 'package:church_on_app/features/modules/live_streaming/presentation/stream_projector_screen.dart';
import '../data/live_chat_service.dart';
import 'package:church_on_app/features/modules/live_streaming/data/stream_engagement_service.dart';
import 'package:church_on_app/features/modules/live_streaming/presentation/widgets/stream_reaction_bar.dart';
import '../../../core/providers/profile_provider.dart';

/// Why the player has (or has not) reached playback. A single explicit state
/// removes the "spinner forever" class of bug: the UI can only show the spinner
/// while `loading`, and every exit path (initialized, invalid URL, thrown error,
/// live-but-not-publishing, or watchdog timeout) moves to `waiting`, `ready` or
/// `error` — never an infinite "starting".
enum _PlayerPhase { loading, waiting, ready, error }

class LiveStreamScreen extends ConsumerStatefulWidget {
  final String streamUrl;
  final String title;

  /// `live_streams.id` — used for viewer counting, overlays and analytics.
  final String? streamId;

  /// Tenant id — lets the viewer resolve the live row when the caller only had
  /// a (possibly stale/empty) `church_live_status.stream_url`.
  final String? churchId;

  /// Audio-only broadcast (no camera on the publisher side).
  final bool isAudioOnly;

  /// Poster/thumbnail shown before playback starts.
  final String? thumbnailUrl;

  const LiveStreamScreen({
    super.key,
    required this.streamUrl,
    required this.title,
    this.streamId,
    this.churchId,
    this.isAudioOnly = false,
    this.thumbnailUrl,
  });

  @override
  ConsumerState<LiveStreamScreen> createState() => _LiveStreamScreenState();
}

class _LiveStreamScreenState extends ConsumerState<LiveStreamScreen> {
  static const _initTimeout = Duration(seconds: 20);

  VideoPlayerController? _videoPlayerController;
  ChewieController? _chewieController;

  /// WebRTC (WHEP) playback. A WHIP-published broadcast is never emitted as
  /// HLS/DASH by Cloudflare, so its only playable transport is WHEP.
  WhepPlayback? _whep;

  /// The row's WHEP endpoint (`preview_url`), when the broadcast is WebRTC.
  String? _whepUrl;

  _PlayerPhase _phase = _PlayerPhase.loading;

  /// Set when the server says this viewer may not watch (members-only or a
  /// ticketed service). Direct links (notifications, shares) never pass through
  /// the hub's gate, so the viewer must ask too.
  bool _accessDenied = false;
  String _accessReason = '';
  String? _accessEventId;
  Timer? _initWatchdog;
  Timer? _retryTimer;

  /// Slow poll that reconciles the row while we are in the `waiting` state
  /// (live row whose Cloudflare input is not connected yet).
  Timer? _waitingTimer;
  bool _isReplay = false;
  bool _reconnecting = false;
  String? _resolvedPlaybackUrl;

  /// Mutable ids — resolved from `churchId` when the caller had no streamId.
  String? _effectiveStreamId;

  /// The church that is BROADCASTING this stream (`live_streams.church_id`).
  ///
  /// Learned from the row as soon as it loads, so the viewer can brand the
  /// broadcast with *that* church instead of the viewer's own church.
  String? _rowChurchId;

  /// Real server-side state, used to distinguish "starting" from "offline".
  String? _rowStatus;
  DateTime? _scheduledAt;
  Timer? _countdownTimer;

  /// `null` = not yet known (refresh not run/failed), `true`/`false` = the
  /// Cloudflare live input's real connection state.
  bool? _inputConnected;

  /// Auto-retry bookkeeping.
  int _autoRetries = 0;
  int _totalFailures = 0;
  String? _statusNote;

  int _viewerCount = 0;
  int _peakViewers = 0;
  Timer? _viewerTimer;

  /// Viewer-side toggle: hide all on-screen overlays (verse/speaker/caption).
  bool _overlaysHidden = false;

  /// Guards the archive fallback so it is attempted at most once per stream.
  String? _archiveTriedFor;

  final _chatCtrl = TextEditingController();
  final _scrollCtrl = ScrollController();

  // Viewing-session analytics.
  late final StreamAnalyticsService _analytics;
  String? _sessionId;
  DateTime? _joinedAt;
  Timer? _heartbeat;
  bool _sessionEnded = false;

  @override
  void initState() {
    super.initState();
    _analytics = ref.read(streamAnalyticsServiceProvider);
    _resolveAndInitialize();
  }

  bool _isValidUrl(String url) {
    final u = url.trim();
    if (u.isEmpty) return false;
    if (u.toLowerCase() == 'null') return false;
    if (u.contains('/null/')) return false;
    return u.startsWith('http://') || u.startsWith('https://');
  }

  /// A WHEP endpoint (Cloudflare `…/<input_uid>/webRTC/play`). Played through
  /// the WebRTC renderer, never through `video_player`.
  bool _isWhepUrl(String url) =>
      url.trim().toLowerCase().contains('/webrtc/play');

  /// Derive the WHEP (WebRTC playback) endpoint from a Cloudflare live-input
  /// HLS manifest URL. WHIP phone-camera broadcasts never emit HLS (the manifest
  /// returns 204) but ARE playable over WHEP at the same input base:
  ///   `https://<customer>.cloudflarestream.com/<uid>/manifest/video.m3u8`
  /// -> `https://<customer>.cloudflarestream.com/<uid>/webRTC/play`
  String? _deriveWhepUrl(String url) {
    final u = url.trim();
    if (u.isEmpty) return null;
    final lower = u.toLowerCase();
    if (lower.contains('/webrtc/play')) return u;
    final m = RegExp(
      r'^(https://[^/]+\.cloudflarestream\.com/[^/]+)/manifest/video\.m3u8',
      caseSensitive: false,
    ).firstMatch(u);
    if (m != null) return '/webRTC/play';
    if (lower.contains('cloudflarestream.com') &&
        lower.contains('/manifest/')) {
      final m2 = RegExp(
        r'^(https://[^/]+\.cloudflarestream\.com/[^/]+)/',
        caseSensitive: false,
      ).firstMatch(u);
      if (m2 != null) return '/webRTC/play';
    }
    return null;
  }

  /// Best WHEP candidate: explicit row/refresh value, else derived from the HLS
  /// manifest URL (covers WHIP broadcasts opened by URL before the row resolves).
  String? _bestWhepCandidate(String? hlsOrManifestUrl) {
    final explicit = _whepUrl;
    if (_isValidUrl(explicit ?? '') && _isWhepUrl(explicit!)) return explicit;
    final derived = _deriveWhepUrl(hlsOrManifestUrl ?? '');
    if (derived != null && _isValidUrl(derived)) return derived;
    final fromResolved = _deriveWhepUrl(_resolvedPlaybackUrl ?? '');
    if (fromResolved != null && _isValidUrl(fromResolved)) return fromResolved;
    final fromWidget = _deriveWhepUrl(widget.streamUrl);
    if (fromWidget != null && _isValidUrl(fromWidget)) return fromWidget;
    return null;
  }

  /// The viewer may be opened with a stale/empty URL (e.g. a push notification
  /// or a home card carrying only the tenant). Resolve the real playback URL
  /// from the row before handing it to the player.
  Future<void> _resolveAndInitialize() async {
    _effectiveStreamId ??=
        (widget.streamId != null && widget.streamId!.isNotEmpty)
        ? widget.streamId
        : null;

    var url = widget.streamUrl.trim();
    // Always reconcile on open (not only after a failure): this repairs a
    // stale/empty `hls_url` AND learns whether Cloudflare reports the live
    // input as connected — the fact that lets us tell "not publishing yet"
    // apart from a genuine playback problem.
    await _loadRow(allowHttpRefresh: true);

    // Members-only / ticket gate for DIRECT links. The hub checks before it
    // opens the player, but `/live-player?id=...` (a push, a shared link) does
    // not come from the hub. The server also refuses the viewer session; this
    // makes the refusal visible instead of a black player.
    final gateId = _effectiveStreamId;
    if (gateId != null && gateId.isNotEmpty) {
      try {
        final access = await Supabase.instance.client
            .rpc('stream_watch_access', params: {'p_stream_id': gateId});
        if (access is Map && access['allowed'] != true) {
          if (!mounted) return;
          setState(() {
            _accessDenied = true;
            _accessReason = access['reason']?.toString() ?? '';
            _accessEventId = access['event_id']?.toString();
          });
          return;
        }
      } catch (e) {
        // Fail open on a network error only: the DB still gates the session.
        debugPrint('[Stream] viewer access check failed (fail-open): $e');
      }
    }

    url = _resolvedPlaybackUrl ?? url;
    if (!mounted) return;
    _startSession();
    _startViewerCount();
    await _initializePlayer(overrideUrl: url);
  }

  /// Loads/refreshes the `live_streams` row for this stream, updating the row
  /// status + resolved playback URL. When [allowHttpRefresh] is set it also
  /// asks the Edge Function to repair a stale/empty `hls_url` from Cloudflare
  /// and reports whether the live input is actually connected.
  Future<void> _loadRow({required bool allowHttpRefresh}) async {
    final service = ref.read(liveStreamServiceProvider);
    try {
      if ((_effectiveStreamId == null || _effectiveStreamId!.isEmpty) &&
          widget.churchId != null &&
          widget.churchId!.isNotEmpty) {
        final row = await service.getActiveStreamForChurch(widget.churchId!);
        final id = row?['id']?.toString();
        if (id != null && id.isNotEmpty && id != _effectiveStreamId) {
          // A genuinely NEW broadcast: allow one WHEP escalation again.
          _whepAttempted = false;
        }
        if (id != null && id.isNotEmpty) _effectiveStreamId = id;
        _applyRow(row);
      } else if (_effectiveStreamId != null && _effectiveStreamId!.isNotEmpty) {
        _applyRow(await service.getStream(_effectiveStreamId!));
      }

      if (allowHttpRefresh &&
          _effectiveStreamId != null &&
          _effectiveStreamId!.isNotEmpty) {
        final info = await service.refreshPlayback(_effectiveStreamId!);
        if (info != null && info.success) {
          _inputConnected = info.connected;
          final hls = info.hlsUrl;
          final whep = info.whepUrl;
          final recording = info.recordingHlsUrl;
          final isEnded = _rowStatus == 'ended' || _rowStatus == 'archived';
          final isWhipIngest = (info.mode ?? '').toLowerCase() == 'webrtc';
          if (whep != null && _isValidUrl(whep)) _whepUrl = whep;
          _whepUrl ??= _deriveWhepUrl(hls ?? '');
          final whepBest = _bestWhepCandidate(hls);
          if (isEnded && recording != null && _isValidUrl(recording)) {
            // Live manifest is gone for a finished service: play the recording.
            _resolvedPlaybackUrl = recording;
            _isReplay = true;
          } else if (isWhipIngest && whepBest != null) {
            // WHIP broadcast: no HLS/DASH is ever produced - play WHEP.
            _resolvedPlaybackUrl = whepBest;
          } else if (hls != null && _isValidUrl(hls)) {
            _resolvedPlaybackUrl = hls;
          } else if (whepBest != null) {
            _resolvedPlaybackUrl = whepBest;
          } else if (recording != null && _isValidUrl(recording)) {
            _resolvedPlaybackUrl = recording;
            _isReplay = true;
          }
        }
      }
    } catch (e) {
      debugPrint('LiveStream: could not resolve stream row: $e');
    }
  }

  void _applyRow(Map<String, dynamic>? row) {
    if (row == null) return;
    final rowChurch = row['church_id']?.toString() ?? '';
    if (rowChurch.isNotEmpty) _rowChurchId = rowChurch;
    _rowStatus = row['status']?.toString();
    final schedRaw = row['scheduled_at']?.toString();
    if (schedRaw != null && schedRaw.isNotEmpty) {
      _scheduledAt = DateTime.tryParse(schedRaw)?.toLocal();
    }
    _ensureCountdownTimer();
    final hls = row['hls_url']?.toString() ?? '';
    final recording = row['recording_hls_url']?.toString() ?? '';
    final archive = row['archive_url']?.toString() ?? '';
    // The WHEP endpoint is what a WHIP (phone-camera) broadcast plays from.
    final preview = row['preview_url']?.toString() ?? '';
    if (_isValidUrl(preview)) _whepUrl = preview;
    // Derive WHEP from the manifest when the row lacks an explicit preview_url
    // (common for WHIP phone streams opened before refresh resolves).
    _whepUrl ??= _deriveWhepUrl(hls);
    final ingestMode = row['ingest_mode']?.toString().toLowerCase() ?? '';
    final isWhipIngest = ingestMode == 'whip' || ingestMode == 'webrtc';
    final isEnded = _rowStatus == 'ended' || _rowStatus == 'archived';
    final whep = _bestWhepCandidate(hls);
    // An ended/archived stream's live-input manifest (`hls_url`) returns 204,
    // so its OWN recording manifest must win. For a live WHIP broadcast HLS is
    // never produced (manifest 204) — WHEP is the only playable transport.
    if (isEnded && _isValidUrl(recording)) {
      _resolvedPlaybackUrl = recording;
      _isReplay = true;
    } else if (isWhipIngest && whep != null) {
      _resolvedPlaybackUrl = whep;
    } else if (_isValidUrl(hls)) {
      _resolvedPlaybackUrl = hls;
    } else if (whep != null) {
      _resolvedPlaybackUrl = whep;
    } else if (_isValidUrl(recording)) {
      _resolvedPlaybackUrl = recording;
      _isReplay = true;
    } else if (_isValidUrl(archive)) {
      _resolvedPlaybackUrl = archive;
      _isReplay = true;
    }
  }

  bool get _isLiveRow => _rowStatus == 'live';

  /// Chat is read-only once the broadcast is over (or we are replaying a
  /// recording) — an ended stream must never keep accepting/merging messages.
  bool get _chatClosed =>
      _rowStatus == 'ended' || _rowStatus == 'archived' || _isReplay;

  /// The stream whose chat we show: the resolved row id, else the caller's id.
  String? get _chatStreamId {
    final id = _effectiveStreamId ?? widget.streamId;
    return (id == null || id.isEmpty) ? null : id;
  }

  /// The church BROADCASTING this stream — never the viewer's own church.
  String? get _streamChurchId {
    final fromRow = _rowChurchId;
    if (fromRow != null && fromRow.isNotEmpty) return fromRow;
    final fromCaller = widget.churchId;
    if (fromCaller != null && fromCaller.isNotEmpty) return fromCaller;
    return null;
  }

  /// Chat and announcements are per-church by policy (`live_chat_select_stream`
  /// / `live_chat_insert_stream` only admit members of the broadcasting church,
  /// and `service_reports_tenant_read` only admits the owning tenant), so a
  /// cross-church viewer must be told that rather than shown a dead input.
  bool _isOwnChurch(String? viewerTenantId) {
    final broadcasting = _streamChurchId;
    if (broadcasting == null) return true; // unknown -> let RLS decide
    if (viewerTenantId == null || viewerTenantId.isEmpty) {
      return true; // profile not loaded / no tenant -> let RLS decide
    }
    return broadcasting == viewerTenantId;
  }

  /// Share link — a specific broadcast when we know it, else that church's
  /// live page. A generic list link (the old hardcoded constant) dropped the
  /// recipient on every church's stream instead of this service.
  String get _shareLink {
    final id = _effectiveStreamId ?? widget.streamId;
    if (id != null && id.isNotEmpty) return DeepLinks.streamById(id);
    final church = _streamChurchId;
    if (church != null && church.isNotEmpty) {
      return DeepLinks.tenantLiveStream(church);
    }
    final fallback = ref.read(currentTenantProvider)?.id;
    if (fallback != null && fallback.isNotEmpty) {
      return DeepLinks.tenantLiveStream(fallback);
    }
    return '${DeepLinks.base}/live-streaming';
  }

  @override
  void didUpdateWidget(covariant LiveStreamScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.streamId != widget.streamId) {
      // Switching broadcasts clears chat state immediately.
      _effectiveStreamId = widget.streamId;
      _chatCtrl.clear();
      if (_scrollCtrl.hasClients) _scrollCtrl.jumpTo(0);
    }
  }

  Future<void> _initializePlayer({String? overrideUrl}) async {
    final url = (overrideUrl ?? _resolvedPlaybackUrl ?? widget.streamUrl)
        .trim();

    // A WHIP (phone-camera) broadcast is played over WHEP — Cloudflare never
    // emits HLS/DASH for it. Prefer the row's WHEP endpoint when the candidate
    // URL is a WHEP endpoint or when we have no playable HLS at all.
    final whepCandidate = _isWhepUrl(url)
        ? url
        : (_isValidUrl(_whepUrl ?? '') ? _whepUrl! : null);
    if (whepCandidate != null && (_isWhepUrl(url) || !_isValidUrl(url))) {
      await _startWhep(whepCandidate);
      return;
    }

    if (!_isValidUrl(url)) {
      debugPrint('LiveStream: refusing invalid stream URL: "$url"');
      await _handlePlaybackFailure();
      return;
    }

    _initWatchdog?.cancel();
    _waitingTimer?.cancel();
    if (mounted) {
      setState(() {
        _phase = _PlayerPhase.loading;
        _reconnecting = false;
      });
    }

    // Tear down any previous attempt before starting a new one.
    final oldChewie = _chewieController;
    final oldVideo = _videoPlayerController;
    final oldWhep = _whep;
    _chewieController = null;
    _videoPlayerController = null;
    _whep = null;
    _retryTimer?.cancel();
    try {
      oldChewie?.dispose();
    } catch (_) {}
    try {
      oldVideo?.removeListener(_onPlayerChanged);
      oldVideo?.dispose();
    } catch (_) {}
    if (oldWhep != null) unawaited(oldWhep.dispose());

    try {
      final controller = buildMediaController(url);
      _videoPlayerController = controller;
      _resolvedPlaybackUrl = url;
      controller.addListener(_onPlayerChanged);

      _startWatchdog();

      await controller.initialize();
      _initWatchdog?.cancel();
      if (!mounted) return;

      // Some platforms resolve `initialize()` without throwing but never reach
      // `isInitialized` (404/empty HLS/manifest). This was the silent spinner.
      if (!controller.value.isInitialized) {
        debugPrint(
          'LiveStream: initialize() completed but isInitialized=false',
        );
        await _handlePlaybackFailure();
        return;
      }

      _buildChewie(controller, url);
    } catch (e) {
      _initWatchdog?.cancel();
      debugPrint('LiveStream init error: $e');
      await _handlePlaybackFailure();
    }
  }

  /// Starts WebRTC (WHEP) playback for a WHIP-published broadcast. This is the
  /// ONLY playable path for a phone-camera stream — its HLS manifest never
  /// exists, so it must not be routed through `video_player`.
  Future<void> _startWhep(String whepUrl) async {
    _initWatchdog?.cancel();
    _waitingTimer?.cancel();
    _retryTimer?.cancel();

    final oldChewie = _chewieController;
    final oldVideo = _videoPlayerController;
    final oldWhep = _whep;
    _chewieController = null;
    _videoPlayerController = null;
    _whep = null;
    try {
      oldChewie?.dispose();
    } catch (_) {}
    try {
      oldVideo?.removeListener(_onPlayerChanged);
      oldVideo?.dispose();
    } catch (_) {}
    if (oldWhep != null) unawaited(oldWhep.dispose());

    if (mounted) {
      setState(() {
        _phase = _PlayerPhase.loading;
        _reconnecting = false;
      });
    }
    _startWatchdog();

    final whep = WhepPlayback();
    _whep = whep;
    _resolvedPlaybackUrl = whepUrl;
    whep.onTrackAttached = () {
      if (!mounted) return;
      setState(() {});
    };
    try {
      await whep.connect(whepUrl);
      _initWatchdog?.cancel();
      if (!mounted) return;
      setState(() {
        _phase = _PlayerPhase.ready;
        _isReplay = false;
        _reconnecting = false;
        _autoRetries = 0;
        _totalFailures = 0;
        _statusNote = null;
      });
    } catch (e) {
      _initWatchdog?.cancel();
      debugPrint('WHEP playback error: $e');
      await whep.dispose();
      if (_whep == whep) _whep = null;
      await _handlePlaybackFailure();
    }
  }

  /// WHEP is tried at most once per playback cycle — see [_handlePlaybackFailure].
  bool _whepAttempted = false;

  /// Called whenever playback cannot start. Re-resolves the row + asks
  /// Cloudflare for the real state, retries silently a couple of times with
  /// backoff, and only then surfaces the RETRY state — with copy that matches
  /// the actual server-side state (scheduled / starting / genuinely offline).
  Future<void> _handlePlaybackFailure() async {
    if (!mounted || _phase == _PlayerPhase.ready) return;
    _totalFailures++;

    // 0) A phone-camera (WHIP) broadcast produces NO HLS/DASH — Cloudflare
    //    answers the manifest with HTTP 204, which surfaces here as
    //    MEDIA_ERR_NETWORK / manifestParsingError. The ONLY playable transport
    //    for that mode is WHEP, so try it before anything else.
    //
    //    GUARD: only once per cycle. Without this, a WHEP failure re-entered
    //    this method and escalated straight back to WHEP, producing an
    //    unbounded HLS→WHEP→HLS loop that hammered Cloudflare with a 409
    //    every few hundred milliseconds.
    final whepOnFailure = _bestWhepCandidate(
      _resolvedPlaybackUrl ?? widget.streamUrl,
    );
    if (whepOnFailure != null &&
        !_whepAttempted &&
        !_isWhepUrl(_resolvedPlaybackUrl ?? '')) {
      _whepAttempted = true;
      debugPrint('LiveStream: HLS unavailable - escalating to WHEP playback');
      _autoRetries = 0;
      await _startWhep(whepOnFailure);
      return;
    }

    // 1) Reconcile with the server (repairs a stale/empty hls_url + real state).
    final previousUrl = _resolvedPlaybackUrl;
    await _loadRow(allowHttpRefresh: true);
    if (!mounted) return;

    final fresh = _resolvedPlaybackUrl;
    if (fresh != null && _isValidUrl(fresh) && fresh != previousUrl) {
      _autoRetries = 0;
      await _initializePlayer(overrideUrl: fresh);
      return;
    }

    // 2) Archive fallback for finished services.
    if (await _tryArchiveFallback()) return;
    if (!mounted) return;

    // 3) Live, but Cloudflare says the live input is NOT connected. This signal
    //    can lag or misreport (especially for WHIP/mobile ingest), so don't hard-
    //    block playback - try playing anyway. If repeated attempts fail, the
    //    waiting poll will keep retrying (and it also attempts playback).
    if (_isLiveRow && _inputConnected == false && _totalFailures > 4) {
      _enterWaiting();
      return;
    }

    // 3b) Live + the input IS connected (WHIP/RTMPS publishing) but Cloudflare
    //     has not published the HLS manifest yet — this is normal for the first
    //     few seconds and must NOT be reported as a failure. Keep polling (the
    //     waiting timer re-tries the moment the manifest appears).
    if (_isLiveRow && _inputConnected == true && _totalFailures <= 12) {
      _enterWaiting();
      return;
    }

    // 4) Auto-retry with backoff. For live/unknown streams keep trying longer
    //    and schedule background reconnects so "we reconnect automatically" is true.
    final canAutoReconnect =
        _isLiveRow ||
        (_rowStatus == null &&
            _isValidUrl(_resolvedPlaybackUrl ?? widget.streamUrl));
    final maxAttempts = canAutoReconnect ? 12 : 4;
    if (_autoRetries < maxAttempts) {
      _autoRetries++;
      final secs = (3 * _autoRetries).clamp(3, 15);
      if (mounted) {
        setState(() {
          _phase = _PlayerPhase.loading;
          _statusNote = _isLiveRow
              ? 'Stream is starting - reconnecting...'
              : 'Reconnecting...';
        });
      }
      _retryTimer?.cancel();
      _retryTimer = Timer(Duration(seconds: secs), () {
        if (!mounted) return;
        // Reset WHEP attempt so a late-derived endpoint can be tried again.
        _whepAttempted = false;
        _initializePlayer(
          overrideUrl: _resolvedPlaybackUrl ?? widget.streamUrl,
        );
      });
      return;
    }

    // 5) Give up -> state-specific error copy, but keep auto-reconnecting for
    //    live/unknown streams (user can also tap Retry).
    if (mounted) setState(() => _phase = _PlayerPhase.error);
    if (canAutoReconnect) {
      _retryTimer?.cancel();
      _retryTimer = Timer(const Duration(seconds: 15), () {
        if (!mounted || _phase != _PlayerPhase.error) return;
        _autoRetries = 0;
        _whepAttempted = false;
        setState(() {
          _phase = _PlayerPhase.loading;
          _statusNote = 'Reconnecting...';
        });
        _initializePlayer(
          overrideUrl: _resolvedPlaybackUrl ?? widget.streamUrl,
        );
      });
    }
  }

  /// The row says `live` but Cloudflare reports the live input is not connected
  /// (the streamer's camera/OBS hasn't published). This is a MEANINGFUL state,
  /// not "starting": show actionable copy and poll `refresh_live_input` until
  /// the input connects, then retry playback immediately.
  void _ensureCountdownTimer() {
    final target = _scheduledAt;
    final shouldTick =
        target != null &&
        target.isAfter(DateTime.now()) &&
        (_rowStatus == 'scheduled' || (_isLiveRow && _inputConnected == false));
    if (!shouldTick) {
      _countdownTimer?.cancel();
      _countdownTimer = null;
      return;
    }
    if (_countdownTimer != null) return;
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (_scheduledAt == null || !_scheduledAt!.isAfter(DateTime.now())) {
        _countdownTimer?.cancel();
        _countdownTimer = null;
      }
      setState(() {});
    });
  }

  Duration? get _timeUntilStart {
    final t = _scheduledAt;
    if (t == null) return null;
    final d = t.difference(DateTime.now());
    return d.isNegative ? Duration.zero : d;
  }

  String _formatCountdown(Duration d) {
    if (d.inDays > 0) {
      final h = d.inHours % 24;
      return '${d.inDays}d ${h}h';
    }
    final h = d.inHours;
    final m = d.inMinutes % 60;
    final s = d.inSeconds % 60;
    if (h > 0) return '${h}h ${m.toString().padLeft(2, '0')}m';
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }

  Widget _buildCountdownPill({Color color = const Color(0xFFFFD700)}) {
    final d = _timeUntilStart;
    if (d == null) return const SizedBox.shrink();
    final label = d == Duration.zero
        ? 'Starting soon'
        : 'Starts in ${_formatCountdown(d)}';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.6)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(LucideIcons.timer, size: 14, color: color),
          const SizedBox(width: 8),
          Text(
            label,
            style: TextStyle(
              color: color,
              fontWeight: FontWeight.w800,
              fontSize: 12,
              letterSpacing: 0.3,
            ),
          ),
        ],
      ),
    );
  }

  void _enterWaiting() {
    if (!mounted) return;
    setState(() {
      _phase = _PlayerPhase.waiting;
      _statusNote = "Waiting for the broadcast to start - connecting...";
    });
    _waitingTimer?.cancel();
    var polls = 0;
    _waitingTimer = Timer.periodic(const Duration(seconds: 8), (_) async {
      if (!mounted || _phase != _PlayerPhase.waiting) return;
      polls++;
      await _loadRow(allowHttpRefresh: true);
      if (!mounted || _phase != _PlayerPhase.waiting) return;
      // Try playback when Cloudflare reports connected, OR periodically anyway
      // (Cloudflare's connected flag can lag/misreport for WHIP; WHEP/HLS may
      // already be playable).
      final shouldTry = _inputConnected == true || polls % 2 == 0;
      if (shouldTry) {
        _waitingTimer?.cancel();
        _autoRetries = 0;
        _totalFailures = 0;
        _whepAttempted = false;
        await _initializePlayer(
          overrideUrl: _resolvedPlaybackUrl ?? widget.streamUrl,
        );
      }
    });
  }

  void _buildChewie(VideoPlayerController controller, String url) {
    _resolvedPlaybackUrl = url;
    // `value.aspectRatio` is `size.width / size.height`, which is NaN (0/0) —
    // NOT 0 — before the first frame decodes. Passing NaN to AspectRatio lays
    // out the subtree with non-finite constraints, which then throws deep in
    // the framework (`Result of truncating division is NaN: NaN ~/ …`) on every
    // frame. Guard it.
    final ar = controller.value.aspectRatio;
    // DVR: a live HLS playlist keeps a sliding window, and when the player
    // reports it (duration > 0) we expose the normal scrubber so a viewer can
    // rewind within it, plus a GO LIVE action to jump back to the edge. When
    // the window is not exposed (duration == 0) this stays a pure live view -
    // exactly the old behaviour, never a fake scrubber.
    final canSeekWindow = controller.value.duration > Duration.zero;
    _chewieController = ChewieController(
      videoPlayerController: controller,
      autoPlay: true,
      looping: false,
      isLive: !_isReplay && !canSeekWindow,
      additionalOptions: (!_isReplay && canSeekWindow)
          ? (_) => [
              OptionItem(
                iconData: LucideIcons.radio,
                title: 'Go live',
                subtitle: 'Jump back to the live edge',
                onTap: (_) {
                  final d = controller.value.duration;
                  controller.seekTo(d > const Duration(seconds: 2)
                      ? d - const Duration(seconds: 2)
                      : Duration.zero);
                },
              ),
            ]
          : null,
      aspectRatio: (ar.isFinite && ar > 0) ? ar : 16 / 9,
      placeholder: SmartStreamPoster(
        url: widget.thumbnailUrl,
        seed: widget.streamId ?? widget.title,
        fit: BoxFit.cover,
      ),
      materialProgressColors: ChewieProgressColors(
        playedColor: const Color(0xFFFFD700),
        handleColor: const Color(0xFFFFD700),
        backgroundColor: Colors.grey,
        bufferedColor: Colors.white.withValues(alpha: 0.3),
      ),
    );
    if (mounted) {
      setState(() {
        _phase = _PlayerPhase.ready;
        _reconnecting = false;
        _autoRetries = 0;
        _totalFailures = 0;
        _statusNote = null;
      });
    }
  }

  /// Watchdog: guarantees the loading spinner can never spin forever. If the
  /// controller is actually initialized we promote to ready; otherwise we
  /// reconcile with the server + retry, and finally surface the error state.
  void _startWatchdog() {
    _initWatchdog?.cancel();
    _initWatchdog = Timer(_initTimeout, () async {
      if (!mounted || _phase != _PlayerPhase.loading) return;
      final controller = _videoPlayerController;
      if (controller != null && controller.value.isInitialized) {
        _buildChewie(controller, _resolvedPlaybackUrl ?? '');
        return;
      }
      debugPrint(
        'LiveStream: init watchdog fired after ${_initTimeout.inSeconds}s',
      );
      await _handlePlaybackFailure();
    });
  }

  void _onPlayerChanged() {
    final controller = _videoPlayerController;
    if (controller == null || !mounted || _phase != _PlayerPhase.ready) return;
    final value = controller.value;
    if (value.hasError) {
      if (!_reconnecting) setState(() => _reconnecting = true);
    } else if (_reconnecting && value.isInitialized) {
      setState(() => _reconnecting = false);
    }
  }

  /// Resolves and plays the R2 master archive for this stream. Returns true if
  /// an archive was found and playback restarted from it.
  Future<bool> _tryArchiveFallback() async {
    final id = _effectiveStreamId;
    if (id == null || id.isEmpty || _archiveTriedFor == id) return false;
    _archiveTriedFor = id;
    try {
      final archive = await ref
          .read(liveStreamServiceProvider)
          .getArchiveUrl(id);
      if (archive == null || archive.isEmpty) return false;
      if (!mounted) return false;
      setState(() {
        _isReplay = true;
        _phase = _PlayerPhase.loading;
      });
      await _initializePlayer(overrideUrl: archive);
      return true;
    } catch (e) {
      debugPrint('LiveStream archive fallback failed: $e');
      return false;
    }
  }

  Future<void> _startSession() async {
    final streamId = _effectiveStreamId;
    if (streamId == null || streamId.isEmpty || _sessionId != null) return;
    _joinedAt = DateTime.now();
    _sessionId = await _analytics.startSession(streamId);
    if (_sessionId == null) return;
    // Heartbeat so a killed/backgrounded app still records partial watch time
    // and is not mistaken for a stale viewer.
    _heartbeat = Timer.periodic(const Duration(seconds: 45), (_) async {
      final id = _sessionId;
      if (id == null) return;
      await _analytics.heartbeatSession(id);
    });
  }

  int get _watchedSeconds =>
      _joinedAt == null ? 0 : DateTime.now().difference(_joinedAt!).inSeconds;

  Future<void> _flushSession() async {
    final id = _sessionId;
    if (id == null || _sessionEnded) return;
    _sessionEnded = true;
    await _analytics.endSession(id, _watchedSeconds);
  }

  /// Live viewer count — the RPC recomputes presence server-side and returns
  /// both the current audience and the peak.
  void _startViewerCount() {
    final id = _effectiveStreamId;
    if (id == null || id.isEmpty) return;
    _viewerTimer?.cancel();

    Future<void> poll() async {
      // Read-only: the streamer + each session open/close republish the count.
      final res = await _analytics.getViewerCount(id);
      if (res == null || !mounted) return;
      setState(() {
        _viewerCount = res.count;
        if (res.peak > _peakViewers) _peakViewers = res.peak;
      });
    }

    poll();
    _viewerTimer = Timer.periodic(const Duration(seconds: 15), (_) => poll());
  }

  @override
  void dispose() {
    _heartbeat?.cancel();
    _viewerTimer?.cancel();
    _initWatchdog?.cancel();
    _retryTimer?.cancel();
    _waitingTimer?.cancel();
    _countdownTimer?.cancel();
    unawaited(_flushSession());
    _videoPlayerController?.removeListener(_onPlayerChanged);
    _videoPlayerController?.dispose();
    _chewieController?.dispose();
    final whep = _whep;
    _whep = null;
    if (whep != null) unawaited(whep.dispose());
    _chatCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // The viewer's own church — used ONLY for comparison (own vs other church),
    // never for branding the broadcast.
    final viewerTenant = ref.watch(currentTenantProvider);
    final isOwnChurch = _isOwnChurch(viewerTenant?.id);

    // Branding + announcements come from the BROADCASTING church. When that is
    // the viewer's own church we already have it (zero extra queries); when it
    // is another church we resolve its identity by `church_id`.
    final broadcastingChurchId = _streamChurchId;
    final otherChurchAsync = (!isOwnChurch && broadcastingChurchId != null)
        ? ref.watch(streamChurchTenantProvider(broadcastingChurchId))
        : null;
    final Tenant? infoTenant = isOwnChurch
        ? viewerTenant
        : otherChurchAsync?.value;

    // Announcements are read from the broadcasting church's id directly, so
    // they appear even while that church's name/logo is still loading.
    final announcementTenantId =
        broadcastingChurchId ?? (isOwnChurch ? viewerTenant?.id : null);
    final overlay = _watchOverlay();
    final reports =
        (announcementTenantId == null
                ? const <ServiceReport>[]
                : (ref
                          .watch(reportsStreamProvider(announcementTenantId))
                          .value ??
                      const <ServiceReport>[]))
            .where((r) => r.type == 'announcement')
            .toList();
    final tickerItems = _tickerItems(overlay, reports);

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(LucideIcons.chevronLeft, color: Colors.white),
          onPressed: () => Navigator.pop(context),
        ),
        title: Text(
          widget.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 16,
            shadows: [Shadow(color: Colors.black87, blurRadius: 6)],
          ),
        ),
        actions: [
          if (_phase != _PlayerPhase.error) ...[
            if (_viewerCount > 0 && !_isReplay)
              _pill(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(LucideIcons.eye, color: Colors.white, size: 12),
                    const SizedBox(width: 4),
                    Text(
                      '$_viewerCount',
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
            _pill(
              color: _isReplay ? Colors.black54 : Colors.red,
              child: Text(
                _isReplay ? "REPLAY" : "LIVE",
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                  fontSize: 11,
                ),
              ),
            ),
            IconButton(
              tooltip: _overlaysHidden ? 'Show overlays' : 'Hide overlays',
              icon: Icon(
                _overlaysHidden ? LucideIcons.eyeOff : LucideIcons.eye,
                color: Colors.white,
              ),
              onPressed: () =>
                  setState(() => _overlaysHidden = !_overlaysHidden),
            ),
            IconButton(
              tooltip: 'Projector / Big screen',
              icon: const Icon(LucideIcons.monitor, color: Colors.white),
              onPressed: () => _openProjector(infoTenant),
            ),
          ],
        ],
      ),
      body: Column(
        children: [
          AspectRatio(
            aspectRatio: 16 / 9,
            child: _buildVideoArea(overlay, tickerItems),
          ),
          Expanded(
            child: _buildInfoPanel(
              theme,
              infoTenant,
              overlay,
              reports,
              isOwnChurch: isOwnChurch,
            ),
          ),
        ],
      ),
    );
  }

  Widget _pill({required Widget child, Color color = const Color(0x8C000000)}) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 10),
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: color,
        borderRadius: BorderRadius.circular(5),
      ),
      child: Center(child: child),
    );
  }

  Widget _buildVideoArea(LiveStreamOverlay? overlay, List<String> tickerItems) {
    final ready = _phase == _PlayerPhase.ready;
    final showOverlays = ready && !_overlaysHidden;
    final showTicker = tickerItems.isNotEmpty && ready && !_overlaysHidden;
    final showSpeaker =
        showOverlays &&
        overlay != null &&
        (overlay.hasSpeaker || overlay.hasCaption);
    final showVerse = showOverlays && overlay != null && overlay.hasVerse;
    final streamId = _effectiveStreamId;
    final transcript = (streamId != null && streamId.isNotEmpty)
        ? ref.watch(liveStreamTranscriptProvider(streamId)).value
        : null;
    final captionsOn = ref.watch(captionsEnabledProvider);
    final position = _videoPlayerController?.value.position ?? Duration.zero;
    return Stack(
      fit: StackFit.expand,
      children: [
        _buildVideoStage(),
        if (ready) Positioned(top: 8, left: 8, child: _healthChip()),
        // Auto-captions from the Whisper transcript (CC toggle persisted).
        CaptionsOverlay(
          transcript: transcript,
          position: position,
          enabled: captionsOn,
          bottomInset: showTicker ? 44 : 10,
        ),
        if (showOverlays)
          Positioned(
            bottom: showTicker ? 52 : 6,
            right: 6,
            child: Row(
              children: [
                const CcToggleButton(),
                if (streamId != null && streamId.isNotEmpty) ...[
                  const SizedBox(width: 6),
                  TranscribeAction(liveStreamId: streamId),
                ],
              ],
            ),
          ),
        if (showVerse)
          Positioned(
            left: 10,
            right: 10,
            bottom: showTicker ? 34 : 10,
            child: _verseOverlayCard(overlay),
          ),
        if (showSpeaker)
          Positioned(
            left: 10,
            right: 10,
            top: 40,
            child: _speakerOverlayCard(overlay),
          ),
        if (showTicker)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: MarqueeTicker(
              items: tickerItems,
              pixelsPerSecond: (overlay?.tickerSpeed ?? 40).toDouble(),
            ),
          ),
      ],
    );
  }

  /// Speaker lower-third + editable caption. Always rendered over a dark,
  /// shadowed backdrop so it is legible on any video (never white-on-white).
  Widget _speakerOverlayCard(LiveStreamOverlay overlay) {
    final name = overlay.speakerName?.trim() ?? '';
    final title = overlay.speakerTitle?.trim() ?? '';
    final church = overlay.speakerChurch?.trim() ?? '';
    final caption = overlay.caption?.trim() ?? '';
    final subtitle = [title, church].where((e) => e.isNotEmpty).join(' · ');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (caption.isNotEmpty)
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.62),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              caption,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 14,
                fontWeight: FontWeight.w800,
                shadows: [Shadow(color: Colors.black87, blurRadius: 6)],
              ),
            ),
          ),
        if (name.isNotEmpty || subtitle.isNotEmpty)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.62),
              borderRadius: BorderRadius.circular(12),
              border: const Border(
                left: BorderSide(color: Color(0xFFFFD700), width: 3),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (name.isNotEmpty)
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.w900,
                      shadows: [Shadow(color: Colors.black87, blurRadius: 6)],
                    ),
                  ),
                if (subtitle.isNotEmpty)
                  Text(
                    subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Color(0xFFFFD700),
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildVideoStage() {
    if (_accessDenied) return _buildAccessDenied();
    switch (_phase) {
      case _PlayerPhase.error:
        return _buildErrorState();
      case _PlayerPhase.ready:
        final whep = _whep;
        final chewie = _chewieController;
        final hasWhep = whep != null;
        final hasChewie =
            chewie != null && chewie.videoPlayerController.value.isInitialized;
        if (widget.isAudioOnly) {
          // Keep the actual player mounted so audio plays; overlay the visual.
          return Stack(
            fit: StackFit.expand,
            children: [
              if (hasWhep)
                Opacity(
                  opacity: 0.0,
                  child: RTCVideoView(
                    whep.renderer,
                    objectFit:
                        RTCVideoViewObjectFit.RTCVideoViewObjectFitContain,
                  ),
                )
              else if (hasChewie)
                Opacity(opacity: 0.0, child: Chewie(controller: chewie)),
              _buildAudioOnlyStage(),
            ],
          );
        }
        if (hasWhep) {
          return RTCVideoView(
            whep.renderer,
            objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitContain,
          );
        }
        if (hasChewie) {
          return Chewie(controller: chewie);
        }
        return _buildErrorState();
      case _PlayerPhase.waiting:
        final d = _timeUntilStart;
        final scheduled = _rowStatus == 'scheduled';
        return Center(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFFD700).withValues(alpha: 0.08),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: const Color(0xFFFFD700).withValues(alpha: 0.25),
                    ),
                  ),
                  child: const Icon(
                    LucideIcons.radio,
                    color: Color(0xFFFFD700),
                    size: 34,
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  scheduled ? 'Next live service' : 'Going live shortly',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  _statusNote ??
                      (scheduled
                          ? "This service is scheduled. We'll connect you automatically when it starts."
                          : "Waiting for the broadcast to start. We'll connect automatically."),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.75),
                    fontSize: 12.5,
                    height: 1.45,
                  ),
                ),
                if (d != null) ...[
                  const SizedBox(height: 18),
                  _buildCountdownPill(),
                ],
                const SizedBox(height: 18),
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Color(0xFFFFD700),
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'Checking for live signal...',
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.45),
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
        );
      case _PlayerPhase.loading:
        return Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(color: Color(0xFFFFD700)),
              if (_statusNote != null) ...[
                const SizedBox(height: 14),
                Text(
                  _statusNote!,
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.75),
                    fontSize: 12,
                  ),
                ),
              ],
            ],
          ),
        );
    }
  }

  Widget _healthChip() {
    if (_reconnecting) {
      return _chip('RECONNECTING', Colors.orangeAccent);
    }
    if (_whep != null) {
      return _chip('LIVE', Colors.white70);
    }
    final value = _videoPlayerController?.value;
    if (value == null) return _chip('CONNECTING', Colors.white70);
    final w = value.size.width;
    final hRaw = value.size.height;
    final h = (hRaw.isFinite && hRaw > 0) ? hRaw.round() : 0;
    final res = (h > 0 && w.isFinite) ? '${w.round()}x$h' : 'AUTO';
    return _chip(
      value.isBuffering ? 'BUFFERING $res' : 'LIVE $res',
      Colors.white70,
    );
  }

  Widget _chip(String text, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: color,
          fontSize: 10,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  Widget _verseOverlayCard(LiveStreamOverlay overlay) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.62),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: const Color(0xFFFFD700).withValues(alpha: 0.7),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              const Icon(
                LucideIcons.bookOpen,
                color: Color(0xFFFFD700),
                size: 13,
              ),
              const SizedBox(width: 6),
              if ((overlay.verseRef ?? '').trim().isNotEmpty)
                Expanded(
                  child: Text(
                    overlay.verseRef!.toUpperCase(),
                    style: const TextStyle(
                      color: Color(0xFFFFD700),
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      letterSpacing: 1,
                    ),
                  ),
                ),
            ],
          ),
          if ((overlay.verseText ?? '').trim().isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(
              '"${overlay.verseText}"',
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 13,
                height: 1.35,
                fontStyle: FontStyle.italic,
                shadows: [Shadow(color: Colors.black87, blurRadius: 6)],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildAudioOnlyStage() {
    return Container(
      color: const Color(0xFF0F172A),
      alignment: Alignment.center,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 96,
            height: 96,
            decoration: BoxDecoration(
              color: const Color(0xFFFFD700).withValues(alpha: 0.15),
              shape: BoxShape.circle,
              border: Border.all(color: const Color(0xFFFFD700), width: 2),
            ),
            child: const Icon(
              LucideIcons.radio,
              color: Color(0xFFFFD700),
              size: 44,
            ),
          ),
          const SizedBox(height: 16),
          const Text(
            'AUDIO LIVE',
            style: TextStyle(
              color: Color(0xFFFFD700),
              fontWeight: FontWeight.w900,
              letterSpacing: 1.5,
              fontSize: 14,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            widget.title,
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white70, fontSize: 13),
          ),
        ],
      ),
    );
  }

  /// Explains a refusal from the server's access rule (members-only or a
  /// ticketed service) and offers the ticket flow when that is the reason.
  Widget _buildAccessDenied() {
    final theme = Theme.of(context);
    final isTicket = _accessReason == 'ticket_required';
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              isTicket ? LucideIcons.ticket : LucideIcons.lock,
              size: 40,
              color: const Color(0xFFFFD700),
            ),
            const SizedBox(height: 12),
            Text(
              isTicket
                  ? 'Ticket required'
                  : _accessReason == 'members_only'
                      ? 'Members only'
                      : 'Not available',
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            Text(
              isTicket
                  ? 'This service is sold as an event ticket.'
                  : _accessReason == 'members_only'
                      ? 'This broadcast is open to members of its church only.'
                      : _accessReason == 'not_authenticated'
                          ? 'Please sign in to watch this service.'
                          : 'You cannot watch this service right now.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
              ),
            ),
            if (isTicket && _accessEventId != null) ...[
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: () =>
                    context.push('/events/$_accessEventId/tickets'),
                icon: const Icon(LucideIcons.ticket),
                label: const Text('GET A TICKET'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildErrorState() {
    // Copy must reflect the REAL server-side state — never claim "offline"
    // while the stream row is actually live.
    final scheduled = _rowStatus == 'scheduled';
    final live = _isLiveRow;
    final starting = live && _inputConnected == false;

    final IconData icon;
    final String title;
    final String message;
    if (scheduled) {
      icon = LucideIcons.calendarClock;
      title = "Stream hasn't started";
      message =
          'This service is scheduled and has not gone live yet. '
          'Please check back when the broadcast begins.';
    } else if (starting) {
      icon = LucideIcons.radioReceiver;
      title = 'Waiting for the broadcast';
      message =
          "Waiting for the broadcast to start — the streamer's camera "
          "hasn't connected yet. We'll connect automatically when it does.";
    } else if (live) {
      icon = LucideIcons.wifiOff;
      title = 'Playback problem';
      message =
          'This service is live, but the video could not load on your '
          'connection. Tap retry.';
    } else if (_rowStatus == null && _resolvedPlaybackUrl != null) {
      // We have a playback URL but the row state could not be read — this is a
      // transient playback problem, never an "invalid link".
      icon = LucideIcons.wifiOff;
      title = 'Playback problem';
      message =
          'The video could not load yet. Check your connection and tap '
          'retry — we reconnect automatically.';
    } else {
      icon = LucideIcons.videoOff;
      title = 'Stream has ended';
      message =
          'This broadcast is over. Check the recordings or join the next '
          'live service.';
    }

    return Container(
      color: Colors.black87,
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, color: Colors.redAccent, size: 36),
          const SizedBox(height: 12),
          Text(
            title,
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.bold,
              fontSize: 15,
            ),
          ),
          const SizedBox(height: 6),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Text(
              message,
              style: TextStyle(
                color: Colors.white.withValues(alpha: 0.6),
                fontSize: 12,
              ),
              textAlign: TextAlign.center,
            ),
          ),
          const SizedBox(height: 14),
          OutlinedButton(
            onPressed: () {
              _waitingTimer?.cancel();
              _initWatchdog?.cancel();
              _retryTimer?.cancel();
              setState(() {
                _phase = _PlayerPhase.loading;
                _archiveTriedFor = null;
                _reconnecting = false;
                _autoRetries = 0;
                _totalFailures = 0;
                _statusNote = null;
              });
              _whepAttempted = false;
              _resolveAndInitialize();
            },
            style: OutlinedButton.styleFrom(
              foregroundColor: Colors.white,
              side: const BorderSide(color: Color(0xFFFFD700)),
            ),
            child: const Text('RETRY'),
          ),
        ],
      ),
    );
  }

  Widget _buildInfoPanel(
    ThemeData theme,
    Tenant? tenant,
    LiveStreamOverlay? overlay,
    List<ServiceReport> announcements, {
    required bool isOwnChurch,
  }) {
    final scheme = theme.colorScheme;
    final onSurface = scheme.onSurface;

    return Container(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(30)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              ClipOval(
                child: AppImage(
                  tenant?.logoUrl ?? '',
                  width: 40,
                  height: 40,
                  fit: BoxFit.cover,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      tenant?.name ?? "Church",
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: onSurface,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    Text(
                      _isReplay
                          ? "Recorded service"
                          : (_viewerCount > 0
                                ? '$_viewerCount watching · Join the community'
                                : "Join the community"),
                      style: TextStyle(
                        color: onSurface.withValues(alpha: 0.6),
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Cast to a TV',
                icon: Icon(
                  LucideIcons.cast,
                  color: onSurface.withValues(alpha: 0.8),
                ),
                onPressed: () => _showCastPanel(context),
              ),
              IconButton(
                tooltip: 'Share',
                icon: Icon(
                  LucideIcons.share2,
                  color: onSurface.withValues(alpha: 0.8),
                ),
                onPressed: _showShareSheet,
              ),
              const SizedBox(width: 4),
              ElevatedButton(
                onPressed: () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (context) => const GivingScreen(),
                    ),
                  );
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFFFFD700),
                  padding: const EdgeInsets.symmetric(horizontal: 18),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(20),
                  ),
                ),
                child: const Text(
                  "GIVE",
                  style: TextStyle(
                    color: Colors.black,
                    fontWeight: FontWeight.bold,
                    fontSize: 11,
                  ),
                ),
              ),
            ],
          ),
          if (announcements.isNotEmpty) ...[
            const SizedBox(height: 14),
            _announcementStrip(theme, announcements.first),
          ],
          const SizedBox(height: 14),
          Text(
            isOwnChurch
                ? "LIVE CHAT"
                : "CHAT · ${(tenant?.name ?? 'this church').toUpperCase()} MEMBERS",
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: onSurface,
              fontWeight: FontWeight.bold,
              letterSpacing: 1.2,
              fontSize: 12,
            ),
          ),
          const SizedBox(height: 10),
          Expanded(
            child: _buildChatMessages(
              theme,
              locked: !isOwnChurch,
              churchName: tenant?.name,
            ),
          ),
          if (isOwnChurch && _chatStreamId != null) ...[
            const SizedBox(height: 6),
            StreamReactionBar(streamId: _chatStreamId!),
          ],
          _buildChatInput(
            theme,
            locked: !isOwnChurch,
            churchName: tenant?.name,
          ),
        ],
      ),
    );
  }

  Widget _announcementStrip(ThemeData theme, ServiceReport latest) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFFFD700).withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(15),
        border: Border.all(
          color: const Color(0xFFFFD700).withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        children: [
          const Icon(LucideIcons.megaphone, color: Color(0xFFB8860B), size: 16),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  "LATEST ANNOUNCEMENT",
                  style: TextStyle(
                    color: theme.brightness == Brightness.dark
                        ? const Color(0xFFFFD700)
                        : const Color(0xFF7A5C00),
                    fontSize: 11,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                Text(
                  latest.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: theme.colorScheme.onSurface,
                    fontSize: 13,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Chat — theme-aware palette (readable in light AND dark themes)
  // ---------------------------------------------------------------------------

  Widget _buildChatMessages(
    ThemeData theme, {
    bool locked = false,
    String? churchName,
  }) {
    final streamId = _chatStreamId;
    if (streamId == null) {
      return Center(
        child: Text(
          "Chat will appear when the broadcast starts",
          style: TextStyle(
            color: theme.colorScheme.onSurface.withValues(alpha: 0.5),
            fontSize: 12,
          ),
        ),
      );
    }

    // Chat is per-church by policy: only members of the broadcasting church can
    // read or post (see `live_chat_select_stream` / `live_chat_insert_stream`).
    // Say so plainly instead of showing a permanently empty room.
    if (locked) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                LucideIcons.users,
                size: 22,
                color: theme.colorScheme.onSurface.withValues(alpha: 0.4),
              ),
              const SizedBox(height: 8),
              Text(
                churchName == null || churchName.isEmpty
                    ? "Chat is open to members of the host church."
                    : "Chat is open to $churchName members.",
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.55),
                  fontSize: 12,
                ),
              ),
            ],
          ),
        ),
      );
    }

    final chatAsync = ref.watch(liveChatStreamProvider(streamId));

    return chatAsync.when(
      data: (messages) {
        if (messages.isEmpty) {
          return Center(
            child: Text(
              "No messages yet. Be the first to chat!",
              style: TextStyle(
                color: theme.colorScheme.onSurface.withValues(alpha: 0.45),
                fontSize: 12,
              ),
            ),
          );
        }

        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_scrollCtrl.hasClients) {
            _scrollCtrl.animateTo(
              _scrollCtrl.position.maxScrollExtent,
              duration: const Duration(milliseconds: 300),
              curve: Curves.easeOut,
            );
          }
        });

        final pinned =
            messages.where((m) => m.isPinned && !m.isDeleted).toList();
        return Column(
          children: [
            if (pinned.isNotEmpty) _pinnedBanner(theme, pinned.last),
            Expanded(
              child: ListView.builder(
                controller: _scrollCtrl,
                itemCount: messages.length,
                itemBuilder: (context, index) {
                  final msg = messages[index];
                  final tile = _buildChatMessage(theme, msg);
                  // Long-press: leaders moderate, everyone else can report.
                  return GestureDetector(
                    onLongPress: () => _canModerate
                        ? _openModeration(msg)
                        : _openReport(msg),
                    child: tile,
                  );
                },
              ),
            ),
          ],
        );
      },
      loading: () => const Center(
        child: CircularProgressIndicator(color: Color(0xFFFFD700)),
      ),
      error: (e, _) => Center(
        child: Text(
          "Chat unavailable",
          style: TextStyle(color: theme.colorScheme.error, fontSize: 11),
        ),
      ),
    );
  }

  Widget _buildChatMessage(ThemeData theme, LiveChatMessage msg) {
    // A moderated message stays in the realtime stream (so the row can flip
    // live for everyone) but its content is never rendered again.
    if (msg.isDeleted) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 10.0),
        child: Row(
          children: [
            Icon(
              LucideIcons.shieldOff,
              size: 12,
              color: theme.colorScheme.onSurface.withValues(alpha: 0.35),
            ),
            const SizedBox(width: 6),
            Text(
              'Message removed by a moderator',
              style: TextStyle(
                fontStyle: FontStyle.italic,
                fontSize: 11,
                color: theme.colorScheme.onSurface.withValues(alpha: 0.4),
              ),
            ),
          ],
        ),
      );
    }
    // Explicit, high-contrast palette (independent of a mis-tuned ColorScheme)
    // so chat text can never render white-on-white in either theme.
    final isDark = theme.brightness == Brightness.dark;
    final bubble = isDark ? const Color(0xFF1E293B) : const Color(0xFFF1F5F9);
    final border = isDark ? const Color(0xFF334155) : const Color(0xFFE2E8F0);
    final textColor = isDark
        ? const Color(0xFFF8FAFC)
        : const Color(0xFF0F172A);
    final senderColor = isDark
        ? const Color(0xFFFFD700)
        : const Color(0xFF7A5C00);
    final timeColor = isDark
        ? const Color(0xFF94A3B8)
        : const Color(0xFF64748B);
    final time = DateFormat('HH:mm').format(msg.createdAt.toLocal());

    return Padding(
      padding: const EdgeInsets.only(bottom: 10.0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: border),
            ),
            child: ClipOval(
              child: AppImage(
                msg.senderPhoto ?? '',
                width: 22,
                height: 22,
                fit: BoxFit.cover,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
              decoration: BoxDecoration(
                color: bubble,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          msg.senderName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: senderColor,
                            fontWeight: FontWeight.w900,
                            fontSize: 12,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Text(
                        time,
                        style: TextStyle(
                          color: timeColor,
                          fontSize: 10,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    msg.text,
                    style: TextStyle(
                      color: textColor,
                      fontSize: 13,
                      height: 1.35,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Leaders of the broadcasting church may moderate its chat. The RPC
  /// (`moderate_stream_chat`) re-checks this server-side, so this only decides
  /// whether to show the gesture.
  bool get _canModerate {
    if (_chatStreamId == null) return false;
    final profile = ref.read(profileProvider).value;
    if (profile == null) return false;
    final viewerTenant = ref.read(currentTenantProvider);
    if (!_isOwnChurch(viewerTenant?.id)) return false;
    return profile.isLeadershipTeam || profile.isEmployee;
  }

  Widget _pinnedBanner(ThemeData theme, LiveChatMessage msg) {
    const gold = Color(0xFFFFD700);
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: gold.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: gold.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          Icon(
            LucideIcons.pin,
            size: 12,
            color: theme.colorScheme.onSurface.withValues(alpha: 0.6),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              '${msg.senderName}: ${msg.text}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall
                  ?.copyWith(fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  void _openModeration(LiveChatMessage msg) {
    final streamId = _chatStreamId;
    if (streamId == null) return;
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (sheetCtx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: Text(msg.senderName,
                  style: const TextStyle(fontWeight: FontWeight.bold)),
              subtitle: Text(msg.text,
                  maxLines: 2, overflow: TextOverflow.ellipsis),
            ),
            const Divider(height: 1),
            ListTile(
              leading: const Icon(LucideIcons.trash2),
              title: const Text('Delete message'),
              onTap: () {
                Navigator.pop(sheetCtx);
                _moderate('delete', msg: msg);
              },
            ),
            ListTile(
              leading: Icon(msg.isPinned ? LucideIcons.pinOff : LucideIcons.pin),
              title: Text(msg.isPinned ? 'Unpin message' : 'Pin message'),
              onTap: () {
                Navigator.pop(sheetCtx);
                _moderate('pin', msg: msg);
              },
            ),
            ListTile(
              leading: const Icon(LucideIcons.micOff),
              title: const Text('Mute 10 minutes'),
              onTap: () {
                Navigator.pop(sheetCtx);
                _moderate('mute', msg: msg, minutes: 10);
              },
            ),
            ListTile(
              leading: const Icon(LucideIcons.userX),
              title: const Text('Block from chat'),
              onTap: () {
                Navigator.pop(sheetCtx);
                _moderate('ban', msg: msg);
              },
            ),
            ListTile(
              leading: const Icon(LucideIcons.timer),
              title: const Text('Slow mode · 30 s'),
              onTap: () {
                Navigator.pop(sheetCtx);
                _moderate('slow', minutes: 30);
              },
            ),
          ],
        ),
      ),
    );
  }

  /// Member-facing flagging. The report lands in `stream_chat_reports`, which
  /// the broadcasting church's leaders review (no auto-deletion: a human
  /// decides, and the reporter is deduped server-side).
  Future<void> _openReport(LiveChatMessage msg) async {
    const reasons = [
      'Harassment',
      'Hate speech',
      'Spam or scam',
      'Sexual content',
      'False teaching',
      'Other',
    ];
    var reason = reasons.first;
    final details = TextEditingController();
    final send = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) => AlertDialog(
          title: const Text('Report this message'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(msg.text,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(ctx).textTheme.bodySmall),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final r in reasons)
                      ChoiceChip(
                        label: Text(r),
                        selected: reason == r,
                        onSelected: (_) => setDialog(() => reason = r),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: details,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText: 'Details (optional)',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Report'),
            ),
          ],
        ),
      ),
    );

    final detailText = details.text.trim();
    details.dispose();
    if (send != true) return;

    try {
      final res = await ref.read(streamEngagementServiceProvider).reportMessage(
            messageId: msg.id,
            reason: reason,
            details: detailText.isEmpty ? null : detailText,
          );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(res['duplicate'] == true
            ? 'You already reported this message.'
            : 'Thanks - the church leaders will review it.'),
      ));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(e.toString().contains('cannot_report_own_message')
            ? 'You cannot report your own message.'
            : 'Could not send the report right now.'),
      ));
    }
  }

  Future<void> _moderate(
    String action, {
    LiveChatMessage? msg,
    int? minutes,
  }) async {
    final streamId = _chatStreamId;
    if (streamId == null) return;
    try {
      await ref.read(streamEngagementServiceProvider).moderate(
            streamId: streamId,
            action: action,
            userId: msg?.senderId,
            messageId: msg?.id,
            minutes: minutes,
          );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Done'), duration: Duration(seconds: 1)),
      );
    } catch (e) {
      if (!mounted) return;
      final raw = e.toString();
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(
          raw.contains('moderation_requires_plan')
              ? 'This moderation tool is not included in your plan.'
              : raw.contains('not_authorized')
                  ? 'Only leaders of this church can moderate chat.'
                  : 'Could not moderate: $e',
        ),
      ));
    }
  }

  Widget _buildChatInput(
    ThemeData theme, {
    bool locked = false,
    String? churchName,
  }) {
    final isDark = theme.brightness == Brightness.dark;
    final fieldBg = isDark ? const Color(0xFF1E293B) : const Color(0xFFF1F5F9);
    final border = isDark ? const Color(0xFF334155) : const Color(0xFFE2E8F0);
    final textColor = isDark
        ? const Color(0xFFF8FAFC)
        : const Color(0xFF0F172A);
    final hintColor = isDark
        ? const Color(0xFF94A3B8)
        : const Color(0xFF64748B);

    if (locked) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: fieldBg,
          borderRadius: BorderRadius.circular(25),
          border: Border.all(color: border),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(LucideIcons.lock, size: 16, color: hintColor),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                churchName == null || churchName.isEmpty
                    ? "Members of the host church only"
                    : "Members of $churchName only",
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: hintColor, fontSize: 12),
              ),
            ),
          ],
        ),
      );
    }

    if (_chatClosed) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: fieldBg,
          borderRadius: BorderRadius.circular(25),
          border: Border.all(color: border),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(LucideIcons.videoOff, size: 16, color: hintColor),
            const SizedBox(width: 8),
            Text(
              "This stream has ended",
              style: TextStyle(color: hintColor, fontSize: 12),
            ),
          ],
        ),
      );
    }

    // Mute / ban state for THIS member on THIS stream (server-enforced by the
    // chat trigger; shown here so the composer explains itself).
    final chatStreamId = _chatStreamId;
    final moderation = chatStreamId == null
        ? null
        : ref.watch(myStreamModerationProvider(chatStreamId)).value;
    final mutedUntil =
        DateTime.tryParse(moderation?['muted_until']?.toString() ?? '')?.toLocal();
    final isMuted = mutedUntil != null && mutedUntil.isAfter(DateTime.now());
    if (moderation?['banned'] == true || isMuted) {
      final label = moderation?['banned'] == true
          ? 'You are blocked from chat in this stream'
          : 'Muted until ${DateFormat('HH:mm').format(mutedUntil!)}';
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: fieldBg,
          borderRadius: BorderRadius.circular(25),
          border: Border.all(color: border),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(LucideIcons.micOff, size: 16, color: hintColor),
            const SizedBox(width: 8),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: hintColor, fontSize: 12),
              ),
            ),
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: fieldBg,
        borderRadius: BorderRadius.circular(25),
        border: Border.all(color: border),
      ),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: _chatCtrl,
              cursorColor: const Color(0xFFFFD700),
              style: TextStyle(
                color: textColor,
                fontSize: 13,
                fontWeight: FontWeight.w500,
              ),
              decoration: InputDecoration(
                hintText: "Say something...",
                hintStyle: TextStyle(color: hintColor),
                border: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(horizontal: 20),
              ),
              onSubmitted: (_) => _handleSendMessage(),
            ),
          ),
          IconButton(
            icon: const Icon(
              LucideIcons.send,
              color: Color(0xFFFFD700),
              size: 20,
            ),
            onPressed: _handleSendMessage,
          ),
        ],
      ),
    );
  }

  Future<void> _handleSendMessage() async {
    final streamId = _chatStreamId;
    // Chat is the broadcasting church's room — a cross-church viewer is shown
    // a locked composer instead of a failing one, and RLS would reject this
    // write anyway. Resolve the viewer's tenant here (not from the info panel,
    // which now carries the BROADCASTING church).
    final viewerTenant = ref.read(currentTenantProvider);
    if (!_isOwnChurch(viewerTenant?.id)) return;
    final tenant = viewerTenant;
    if (tenant == null ||
        streamId == null ||
        _chatClosed ||
        _chatCtrl.text.trim().isEmpty) {
      return;
    }

    final profile = ref.read(profileProvider).value;
    if (profile == null) return;
    final message = _chatCtrl.text.trim();
    _chatCtrl.clear();

    try {
      await ref
          .read(liveChatServiceProvider)
          .sendLiveMessage(
            streamId: streamId,
            tenantId: tenant.id,
            content: message,
            userName: profile.name,
            userPhoto: profile.avatarUrl ?? '',
          );
    } catch (e) {
      if (!mounted) return;
      // Never lose what the member typed: the composer was cleared before the
      // request, so put it back when the server refuses.
      if (_chatCtrl.text.isEmpty) _chatCtrl.text = message;
      final raw = e.toString();
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            raw.contains('chat_banned')
                ? 'You are blocked from chat in this stream.'
                : raw.contains('chat_muted')
                    ? 'You are muted in this chat right now.'
                    : raw.contains('chat_slow_mode')
                        ? 'Slow mode is on — wait a moment before sending again.'
                        : "Failed to send message",
          ),
        ),
      );
    }
  }

  // ---------------------------------------------------------------------------
  // Overlays / ticker
  // ---------------------------------------------------------------------------

  LiveStreamOverlay? _watchOverlay() {
    final id = _effectiveStreamId;
    if (id == null || id.isEmpty) return null;
    return ref.watch(liveStreamOverlayProvider(id)).value;
  }

  List<String> _tickerItems(
    LiveStreamOverlay? overlay,
    List<ServiceReport> announcements,
  ) {
    final items = <String>[];
    if (overlay != null &&
        overlay.tickerEnabled &&
        (overlay.tickerMessage ?? '').trim().isNotEmpty) {
      items.add(overlay.tickerMessage!.trim());
    }
    if (overlay != null && overlay.hasVerse) {
      final verse = [overlay.verseRef, overlay.verseText]
          .whereType<String>()
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .join(' — ');
      if (verse.isNotEmpty) items.add('📖 $verse');
    }
    if (overlay != null && overlay.hasSpeaker) {
      final speaker =
          [overlay.speakerName, overlay.speakerTitle, overlay.speakerChurch]
              .whereType<String>()
              .map((e) => e.trim())
              .where((e) => e.isNotEmpty)
              .join(' · ');
      if (speaker.isNotEmpty) items.add('🎤 $speaker');
    }
    for (final a in announcements.take(3)) {
      if (a.title.trim().isNotEmpty) items.add('📣 ${a.title.trim()}');
    }
    return items;
  }

  // ---------------------------------------------------------------------------
  // Streaming extras (provider-neutral)
  // ---------------------------------------------------------------------------

  void _openProjector(Tenant? tenant) {
    final id = _effectiveStreamId;
    // `ref.read` (not watch) — this runs from a callback, outside build.
    final overlay = (id == null || id.isEmpty)
        ? null
        : ref.read(liveStreamOverlayProvider(id)).value;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => StreamProjectorScreen(
          title: widget.title,
          hlsUrl: _resolvedPlaybackUrl,
          streamId: _effectiveStreamId,
          tenantName: tenant?.name,
          logoUrl: overlay?.logoUrl ?? tenant?.logoUrl,
        ),
      ),
    );
  }

  /// Chromecast/AirPlay: no cast package is bundled, so we surface the public
  /// HLS link + clear OS/browser cast guidance (never vendor-locked).
  void _showCastPanel(BuildContext context) {
    final url = _resolvedPlaybackUrl ?? widget.streamUrl;
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Cast to your TV',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            const Text(
              'Open the playback link below in Chrome (Cast), Safari (AirPlay) or '
              'your phone/OS screen-mirror, then pick your TV or projector. Any HLS '
              'player works — no account or app lock-in.',
              style: TextStyle(fontSize: 12.5, height: 1.4),
            ),
            const SizedBox(height: 16),
            _copyRow(ctx, 'Playback (HLS) link', url),
            const SizedBox(height: 12),
            _copyRow(ctx, 'Share link', _shareLink),
          ],
        ),
      ),
    );
  }

  void _showShareSheet() {
    // Resolve once so the QR, the printed link and the copy button can never
    // disagree (and so the link points at THIS service, not a generic list).
    final shareLink = _shareLink;
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'Share this service',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(12),
              ),
              child: QrImageView(
                data: shareLink,
                version: QrVersions.auto,
                size: 180,
                backgroundColor: Colors.white,
              ),
            ),
            const SizedBox(height: 16),
            Text(
              shareLink,
              style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: shareLink));
                if (ctx.mounted) Navigator.pop(ctx);
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Share link copied')),
                  );
                }
              },
              icon: const Icon(LucideIcons.copy, size: 16),
              label: const Text('COPY SHARE LINK'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _copyRow(BuildContext context, String label, String value) {
    final hasValue = value.trim().isNotEmpty;
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 10,
                    color: Theme.of(
                      context,
                    ).colorScheme.onSurface.withValues(alpha: 0.6),
                  ),
                ),
                SelectableText(
                  hasValue ? value : 'Wait for the stream to go live…',
                  maxLines: 2,
                  style: const TextStyle(fontSize: 12, fontFamily: 'monospace'),
                ),
              ],
            ),
          ),
          IconButton(
            icon: const Icon(LucideIcons.copy, size: 18),
            onPressed: hasValue
                ? () {
                    Clipboard.setData(ClipboardData(text: value));
                    ScaffoldMessenger.of(
                      context,
                    ).showSnackBar(SnackBar(content: Text('$label copied')));
                  }
                : null,
          ),
        ],
      ),
    );
  }
}
