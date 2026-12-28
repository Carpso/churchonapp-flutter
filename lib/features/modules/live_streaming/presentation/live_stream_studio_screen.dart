import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as webrtc;
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:path_provider/path_provider.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:universal_io/io.dart' show File;
import 'package:qr_flutter/qr_flutter.dart';
import 'package:church_on_app/core/providers/profile_provider.dart';
import 'package:church_on_app/core/services/r2_service.dart';
import 'package:church_on_app/core/services/deep_links.dart';
import 'package:church_on_app/core/services/unified_stream_service.dart';
import 'package:church_on_app/core/widgets/app_image.dart';
import 'package:church_on_app/features/home/data/live_streaming_service.dart';
import 'package:church_on_app/features/modules/live_streaming/data/live_stream_overlay_service.dart';
import 'package:church_on_app/features/modules/live_streaming/data/live_stream_service.dart';
import 'package:church_on_app/features/modules/live_streaming/data/service_recording_upload.dart';
import 'package:church_on_app/features/modules/live_streaming/data/stream_analytics_service.dart';
import 'package:church_on_app/features/modules/logistics/data/map_live_models.dart';
import 'package:church_on_app/features/modules/logistics/data/map_live_service.dart';
import 'package:church_on_app/features/modules/live_streaming/presentation/stream_projector_screen.dart';
import 'package:church_on_app/features/modules/live_streaming/presentation/widgets/existing_stream_dialog.dart';

const kKjvBooks = [
  'Genesis','Exodus','Leviticus','Numbers','Deuteronomy','Joshua','Judges',
  'Ruth','1 Samuel','2 Samuel','1 Kings','2 Kings','1 Chronicles','2 Chronicles',
  'Ezra','Nehemiah','Esther','Job','Psalms','Proverbs','Ecclesiastes',
  'Song of Solomon','Isaiah','Jeremiah','Lamentations','Ezekiel','Daniel','Hosea',
  'Joel','Amos','Obadiah','Jonah','Micah','Nahum','Habakkuk','Zephaniah','Haggai',
  'Zechariah','Malachi','Matthew','Mark','Luke','John','Acts','Romans',
  '1 Corinthians','2 Corinthians','Galatians','Ephesians','Philippians',
  'Colossians','1 Thessalonians','2 Thessalonians','1 Timothy','2 Timothy',
  'Titus','Philemon','Hebrews','James','1 Peter','2 Peter','1 John','2 John',
  '3 John','Jude','Revelation',
];

class LiveStreamStudioScreen extends ConsumerStatefulWidget {
  final String? tenantId;
  const LiveStreamStudioScreen({super.key, this.tenantId});

  @override
  ConsumerState<LiveStreamStudioScreen> createState() => _LiveStreamStudioScreenState();
}

class _LiveStreamStudioScreenState extends ConsumerState<LiveStreamStudioScreen> {
  webrtc.MediaStream? _localStream;
  webrtc.RTCPeerConnection? _pc;
  webrtc.RTCVideoRenderer? _renderer;
  Timer? _heartbeatTimer;
  bool _isLive = false;
  bool _isLoading = false;
  bool _permissionDenied = false;
  bool _fillPreview = false;
  bool _audioOnly = false;
  String _streamStatus = "OFFLINE";
  String _streamTitle = "Sunday Celebration Live";
  String _streamDescription = '';
  String? _streamId;
  String? _rtmpUrl;
  String? _streamKey;
  String? _hlsUrl;
  String? _whipUrl;

  /// Cloudflare live-input UID, used to ask Cloudflare whether media has
  /// actually started arriving (the true "we are on air" signal for OBS).
  String? _inputId;

  /// The tenancy being broadcast, resolved once in _startStream so the
  /// heartbeat can mark the church live without re-resolving it.
  String? _activeTenantId;

  /// True once `broadcast_started_at` has been stamped, so the start is
  /// announced exactly once per broadcast.
  bool _broadcastStarted = false;

  /// When true the in-app camera broadcasts over WHIP instead of waiting for an
  /// RTMP encoder.
  ///
  /// Defaults to FALSE. WHIP is never recorded by Cloudflare and produces no
  /// HLS, so leading with it produced streams that no viewer could watch and no
  /// one could replay - while looking completely successful to the leader.
  /// It remains available as an explicit choice for a small, informal
  /// broadcast, and the UI now says plainly that it is not recorded.
  bool _useQuickCamera = false;

  // ── Local service recording (quick-camera path) ───────────────────────────
  // Cloudflare never records a WHIP broadcast, so while the phone camera is
  // publishing live we simultaneously write the SAME tracks to a local MP4
  // (flutter_webrtc's MediaRecorder piggybacks on the WebRTC pipeline - no
  // second camera open, no contention). After the service it is uploaded to R2
  // and becomes the sermon replay. Best-effort: a recorder failure must never
  // kill the live broadcast.
  webrtc.MediaRecorder? _localRecorder;
  String? _localRecordingPath;
  bool _localRecording = false;

  // ── Plan entitlement + capture options ──────────────────────────────────
  // Every church gets a grant of trial streaming minutes (migration 20261260);
  // an unpaid church that burns through it must subscribe to stream, upload
  // replays, or capture in HD. Record-only capture stays free for everyone.
  StreamingEntitlement? _entitlement;
  bool _hd = false;
  bool _recordOnlyMode = false;
  bool _recordOnlyActive = false;
  String? _verseText;
  String? _verseRef;
  String? _logoUrl;
  String? _posterUrl;
  bool _uploadingPoster = false;
  int _viewerCount = 0;
  int _peakViewers = 0;
  StreamAudience _audience = StreamAudience.empty;
  String? _tickerMessage;
  int _tickerSpeed = 40;
  bool _tickerEnabled = true;
  String? _speakerName;
  String? _speakerTitle;
  String? _speakerChurch;
  String? _caption;
  bool _publishingOverlay = false;
  late final StreamAnalyticsService _analytics;
  late final LiveStreamOverlayService _overlays;
  int _cameraFacing = 1; // 0 = front (user), 1 = back (environment)

  /// Every video input the device exposes, not just the built-in front/back
  /// pair.
  ///
  /// `facingMode` can only ever reach the phone's own cameras, so it silently
  /// made a connected camera impossible: a USB/OTG webcam, a capture card, or a
  /// second phone acting as a camera all appear as ADDITIONAL devices that
  /// `facingMode` cannot address. Churches streaming a Sunday service from a
  /// tripod-mounted phone with a better camera plugged into it had no way to pick
  /// it. Enumerating devices and selecting by `deviceId` fixes that, and costs
  /// nothing on a phone that only has two cameras.
  List<dynamic> _videoDevices = const [];

  /// `deviceId` of the chosen camera, or null to follow `_cameraFacing`.
  String? _selectedDeviceId;

  /// Label for the camera currently in use, shown in the picker.
  String get _activeCameraLabel {
    if (_audioOnly) return 'Microphone only';
    final id = _selectedDeviceId;
    if (id != null && id.isNotEmpty) {
      for (final d in _videoDevices) {
        if (_deviceId(d) == id) return _deviceLabel(d);
      }
      return 'Connected camera';
    }
    return _cameraFacing == 0 ? 'Front camera' : 'Rear camera';
  }

  /// Must be called AFTER permission is granted: browsers (and Android) hide
  /// device labels until then, so enumerating earlier returns an empty or
  /// label-less list.
  Future<void> _enumerateCameras() async {
    try {
      // `webrtc.Helper.cameras` is the package's own filtered accessor for
      // 'videoinput'. Using it avoids depending on a MediaDeviceKind enum this
      // version of the package does not export.
      final cams = await webrtc.Helper.cameras;
      if (cams.isEmpty || !mounted) return;

      final activeId = _localStream == null
          ? null
          : (_localStream!.getVideoTracks().isEmpty
              ? null
              : _localStream!.getVideoTracks().first.getSettings()['deviceId']);

      setState(() {
        _videoDevices = cams;
        final id = activeId?.toString() ?? '';
        if (id.isNotEmpty) _selectedDeviceId = id;
      });
    } catch (e) {
      debugPrint('enumerateCameras failed: $e');
    }
  }

  String _deviceId(dynamic device) => device.deviceId?.toString() ?? '';
  String _deviceLabel(dynamic device) {
    final l = device.label?.toString().trim() ?? '';
    return l.isEmpty ? 'Camera' : l;
  }

  /// Switches to a specific camera by deviceId (used by the picker).
  Future<void> _selectCamera(dynamic device) async {
    final id = _deviceId(device);
    if (id.isEmpty) return;
    setState(() {
      _selectedDeviceId = id;
      _cameraFacing = 1; // deviceId takes precedence over facingMode
    });
    await _initPreview();
  }

  Future<void> _showCameraPicker() async {
    if (_audioOnly) return;
    if (_videoDevices.isEmpty) await _enumerateCameras();
    if (!mounted) return;

    await showModalBottomSheet(
      context: context,
      backgroundColor: Theme.of(context).cardColor,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetCtx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 18, 20, 6),
              child: Text('Choose a camera',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
            ),
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 10),
              child: Text(
                'A USB or OTG camera, capture card, or a second phone plugged in '
                'as a camera will appear here.',
                style: TextStyle(fontSize: 12),
              ),
            ),
            if (_videoDevices.isEmpty)
              const Padding(
                padding: EdgeInsets.all(24),
                child: Text('No cameras were reported by this device.'),
              ),
            for (final d in _videoDevices)
              ListTile(
                leading: Icon(
                  _deviceId(d) == _selectedDeviceId
                      ? LucideIcons.checkCircle
                      : LucideIcons.video,
                  color: _deviceId(d) == _selectedDeviceId
                      ? const Color(0xFFFFDA03)
                      : null,
                ),
                title: Text(
                  _deviceId(d) == _selectedDeviceId
                      ? '${_deviceLabel(d)}  (in use)'
                      : _deviceLabel(d),
                  style: const TextStyle(fontSize: 14),
                ),
                onTap: () async {
                  Navigator.pop(sheetCtx);
                  await _selectCamera(d);
                },
              ),
            ],
          ),
        ),
      ),
    );
  }
  Map<String, dynamic> _iceServers = {
    'iceServers': [
      {'urls': 'stun:stun.l.google.com:19302'},
      {'urls': 'stun:stun1.l.google.com:19302'},
    ],
  };

  /// Best-effort STUN/TURN fetch (mirrors audio_call_screen). WHIP needs usable
  /// ICE candidates to reach Cloudflare's publish endpoint; a bare empty
  /// iceServers list leaves most phone networks unable to connect and the
  /// stream never actually goes live.
  Future<void> _loadTurnCredentials() async {
    try {
      final res = await Supabase.instance.client.functions
          .invoke('turn-credentials')
          .timeout(const Duration(seconds: 6));
      final data = res.data as Map<String, dynamic>?;
      if (data != null && data['iceServers'] != null) {
        _iceServers = Map<String, dynamic>.from(data);
      }
    } catch (e) {
      debugPrint('TURN credentials fetch failed, using STUN-only: $e');
    }
  }
  final _titleController = TextEditingController();

  /// Pick + upload a stream poster/thumbnail to R2. Bytes-based so it works on
  /// web as well as mobile (no temp-file dance).
  Future<void> _pickPoster({VoidCallback? onChanged}) async {
    try {
      final picked = await ImagePicker().pickImage(
        source: ImageSource.gallery,
        imageQuality: 80,
        maxWidth: 1280,
        maxHeight: 720,
      );
      if (picked == null) return;
      final bytes = await picked.readAsBytes();
      if (bytes.length > 5 * 1024 * 1024) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Poster must be under 5 MB')),
          );
        }
        return;
      }
      setState(() => _uploadingPoster = true);
      final url = await R2Service(Supabase.instance.client).uploadBytes(
        bytes,
        'stream-posters/poster_${DateTime.now().millisecondsSinceEpoch}.jpg',
        contentType: 'image/jpeg',
      );
      if (!mounted) return;
      setState(() {
        _uploadingPoster = false;
        if (url != null) _posterUrl = url;
      });
      onChanged?.call();
      if (url == null && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not upload the poster — try again.')),
        );
      }
    } catch (e) {
      debugPrint('Poster pick error: $e');
      if (mounted) setState(() => _uploadingPoster = false);
      onChanged?.call();
    }
  }

  /// Ask the server to recompute presence for this broadcast. The RPC expires
  /// silent viewers, republishes `live_streams.viewer_count` and returns the
  /// current count + all-time peak — so the streamer's badge finally moves.
  Future<void> _refreshViewerCount() async {
    final id = _streamId;
    if (id == null || !mounted) return;
    final res = await _analytics.refreshViewerCount(id);
    if (!mounted) return;
    // Also pull WHO is watching, not just how many.
    final audience = await ref
        .read(mapLiveServiceProvider)
        .getStreamAudience(id);
    if (!mounted) return;
    setState(() {
      if (res != null) {
        _viewerCount = res.count;
        if (res.peak > _peakViewers) _peakViewers = res.peak;
      } else {
        _viewerCount = audience.viewersNow;
      }
      _audience = audience;
    });
  }

  /// The live audience panel: everyone currently watching, newest first.
  Future<void> _showAudience() async {
    final id = _streamId;
    if (id == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Start the stream first, then viewers appear here.')));
      }
      return;
    }
    final messenger = ScaffoldMessenger.of(context);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => Consumer(builder: (context, ref, _) {
        final audience = ref.watch(streamAudienceProvider(id));
        return DraggableScrollableSheet(
          expand: false,
          initialChildSize: 0.6,
          maxChildSize: 0.9,
          builder: (context, controller) => Column(
            children: [
              const SizedBox(height: 10),
              Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.grey.withValues(alpha: 0.3),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 12),
              audience.when(
                loading: () => const Padding(
                  padding: EdgeInsets.all(24),
                  child: CircularProgressIndicator(),
                ),
                error: (e, _) => Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text('Could not load the audience: $e'),
                ),
                data: (a) => Column(
                  children: [
                    Text('${a.viewersNow} watching now',
                        style: const TextStyle(
                            fontSize: 17, fontWeight: FontWeight.bold)),
                    if (a.streamedMinutes != null && a.streamedMinutes! > 0)
                      Text('Streaming for ${a.streamedMinutes} min',
                          style: const TextStyle(
                              fontSize: 12, color: Colors.grey)),
                    const SizedBox(height: 10),
                    Expanded(
                      child: a.watchers.isEmpty
                          ? const Padding(
                              padding: EdgeInsets.all(24),
                              child: Text(
                                'Nobody is watching yet. The list updates live.',
                                textAlign: TextAlign.center,
                              ),
                            )
                          : ListView.builder(
                              controller: controller,
                              padding:
                                  const EdgeInsets.fromLTRB(12, 0, 12, 24),
                              itemCount: a.watchers.length,
                              itemBuilder: (context, i) {
                                final w = a.watchers[i];
                                return ListTile(
                                  dense: true,
                                  leading: ClipOval(
                                    child: (w.avatarUrl != null &&
                                            w.avatarUrl!.isNotEmpty)
                                        ? AppImage(w.avatarUrl!,
                                            width: 38, height: 38)
                                        : Container(
                                            width: 38,
                                            height: 38,
                                            color: Theme.of(context)
                                                .primaryColor
                                                .withValues(alpha: 0.15),
                                            child: Icon(
                                                LucideIcons.user,
                                                size: 18,
                                                color: Theme.of(context)
                                                    .primaryColor),
                                          ),
                                  ),
                                  title: Text(w.name,
                                      style: const TextStyle(
                                          fontWeight: FontWeight.bold,
                                          fontSize: 13)),
                                  subtitle: Text(
                                    [
                                      if (w.role != null) w.role!,
                                      if (w.joinedAt != null)
                                        'joined ${DateFormat.Hm().format(w.joinedAt!.toLocal())}',
                                    ].join(' · '),
                                    style: const TextStyle(
                                        fontSize: 11, color: Colors.grey),
                                  ),
                                  trailing: Text('watching ${w.watchedLabel}',
                                      style: const TextStyle(
                                          fontSize: 11,
                                          color: Colors.blueGrey)),
                                );
                              },
                            ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      }),
    );
    messenger.clearSnackBars();
  }

  @override
  void initState() {
    super.initState();
    _analytics = ref.read(streamAnalyticsServiceProvider);
    _overlays = ref.read(liveStreamOverlayServiceProvider);
    // Re-attach to a stream this church already has on air BEFORE touching the
    // camera, so returning to the studio shows the existing broadcast instead of
    // a blank slate that invites tapping Start again.
    unawaited(_restoreActiveStream());
    // Retry any service recordings that failed to upload last time (the
    // network dropped after the service). Silent: debugPrint-only on activity.
    unawaited(ServiceRecordingUpload.retryPending());
    unawaited(_loadEntitlement());
    _initPreview();
  }

  /// Re-attaches the studio to this church's existing live stream.
  ///
  /// WHY: the studio previously never looked for an existing broadcast on open.
  /// A leader who switched apps, took a call, or had the OS reclaim memory came
  /// back to a screen that looked OFFLINE while their service was still on air.
  /// Tapping Start then ran `confirmReplaceActiveStream`, which ended the
  /// running stream and minted a NEW one with new credentials — so the encoder
  /// they were already publishing to went nowhere and they had to reconfigure
  /// everything. That is the "starts a new stream instead of continuing my first
  /// one" complaint.
  ///
  /// Now the existing stream (and its OBS credentials) are restored, the
  /// heartbeat restarts, and the leader keeps full control including STOP.
  /// Server-side facts win: the real ingest mode and started state come from
  /// the row, not from local guesswork.
  Future<void> _restoreActiveStream() async {
    final tenantId = widget.tenantId ?? ref.read(profileProvider).value?.tenantId;
    if (tenantId == null || tenantId.isEmpty) return;

    try {
      final row = await ref
          .read(liveStreamServiceProvider)
          .getActiveStreamForChurch(tenantId);
      if (!mounted || row == null) return;

      final id = row['id']?.toString();
      if (id == null || id.isEmpty) return;

      // Ask Cloudflare what is actually happening on the input rather than
      // trusting the row alone — it distinguishes "encoder is publishing" from
      // "armed but nobody started OBS".
      bool connected = false;
      final cfId = row['cloudflare_stream_id']?.toString();
      if (cfId != null && cfId.isNotEmpty) {
        final input = await UnifiedStreamService(Supabase.instance.client)
            .getLiveInputState(cfId, streamId: id);
        connected = input?.connected ?? false;
      }

      if (!mounted) return;

      final ingest = row['ingest_mode']?.toString();

      // The ingest credentials are deliberately NOT SELECT-granted to clients
      // (migration 20261240) so no user can read another church's RTMP key.
      // The owner has to ask for their own through the SECURITY DEFINER RPC
      // from migration 20261144, which authorises leadership of the owning
      // church or COA. Without this the OBS box comes back EMPTY after the
      // studio is closed and reopened, which is the exact complaint this
      // re-attach path was written to fix.
      String? rtmpUrl;
      String? streamKey;
      try {
        final creds = await Supabase.instance.client.rpc(
          'get_my_stream_credentials',
          params: {'p_stream_id': id},
        );
        if (creds is Map) {
          final m = Map<String, dynamic>.from(creds);
          if (m['ok'] == true) {
            rtmpUrl = m['rtmp_url']?.toString();
            streamKey = m['stream_key']?.toString();
          } else {
            debugPrint(
                '[Studio] credential RPC declined: ${m['reason']} (re-attach continues without OBS details)');
          }
        }
      } catch (e) {
        // Non-fatal: the leader still re-attaches and can still STOP the
        // stream, they just have to re-copy the ingest details.
        debugPrint('[Studio] credential RPC failed (non-fatal): $e');
      }
      if (!mounted) return;

      setState(() {
        _streamId = id;
        _rtmpUrl = rtmpUrl;
        _streamKey = streamKey;
        _hlsUrl = row['hls_url']?.toString();
        // `whip_url` is intentionally not restored: a WHIP publisher peer
        // connection died with the previous app session and cannot be resumed,
        // so a phone feed re-attaches as paused and must be restarted by hand.
        _inputId = cfId;
        _activeTenantId = tenantId;
        _broadcastStarted =
            row['broadcast_started_at'] != null || connected;

        final title = row['title']?.toString();
        if (title != null && title.isNotEmpty) {
          _streamTitle = title;
          _titleController.text = title;
        }

        // Re-attaching to a service that is genuinely on air.
        _isLive = true;
        _streamStatus = connected
            ? 'LIVE (RE-ATTACHED)'
            : (ingest == 'whip'
                ? 'PHONE FEED PAUSED'
                : 'WAITING FOR OBS');
        _isLoading = false;
      });
      _setWakeLock(true);
      // Take control again: restart the heartbeat (viewer count + liveness) and
      // re-assert the church-visible live flag.
      _startHeartbeat();

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              connected
                  ? 'Re-attached to your live service. It kept streaming while you were away.'
                  : ingest == 'whip'
                      ? 'Your service is still set up. Tap Start to reconnect your phone camera, or press STOP to end it.'
                      : 'Your service is still set up. Start your encoder to go on air, or press STOP to end it.',
            ),
            duration: const Duration(seconds: 6),
          ),
        );
      }
    } catch (e) {
      // Never block the studio on a restore failure — a leader must always be
      // able to start a fresh stream.
      debugPrint('[Studio] restore active stream failed: $e');
    }
  }

  /// Video constraint for `getUserMedia`.
  ///
  /// A selected `deviceId` must WIN over `facingMode`. That ordering is the
  /// whole point: an external camera (USB/OTG webcam, capture card, second
  /// phone) has no meaningful facing mode, and passing both makes Android
  /// ignore the device and silently fall back to the phone's own lens - which is
  /// exactly the bug this picker exists to fix.
  bool _upgradePromptShown = false;

  /// Fetches the church's streaming entitlement (trial minutes / plan gates).
  /// Null on failure = fail-open in the UI; the DB triggers stay the hard gate.
  Future<void> _loadEntitlement() async {
    final tenantId = widget.tenantId ?? ref.read(profileProvider).value?.tenantId;
    if (tenantId == null || tenantId.isEmpty) return;
    final ent = await UnifiedStreamService(Supabase.instance.client)
        .fetchStreamingEntitlement(tenantId);
    if (!mounted) return;
    setState(() {
      _entitlement = ent;
      // Auto-select mode by entitlement (never override an active/re-attached session).
      if (_streamId == null && !_isLive) {
        if (ent != null && !ent.canStream) {
          _recordOnlyMode = true;
          _useQuickCamera = false;
        } else {
          _recordOnlyMode = false;
          _useQuickCamera = true;
        }
      }
    });
    if (ent != null && !ent.canStream && mounted) {
      _showUpgradePrompt();
    }
  }

  void _showUpgradePrompt() {
    if (_upgradePromptShown || !mounted) return;
    _upgradePromptShown = true;
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('No streaming minutes left'),
        content: const Text(
          'Your church has used the streaming minutes included in its plan. '
          'You can still capture this service: it will be RECORDED ON THIS PHONE '
          'and saved to your Sermons library after you stop. It will NOT be '
          'streamed live, so members cannot watch it now.\n\n'
          'Upgrade or renew your church plan to go live again.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('RECORD ONLY'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  /// Default capture height for every church unless HD is switched on.
  static const int _kDefaultQuality = 360;

  /// Capture height for this broadcast.
  ///
  /// 360p is the DEFAULT everywhere (mobile-first). Paid plans may opt into
  /// 480p. 720p/1080p are reserved for future expansion and hidden for now.
  /// Ceiling: Silver 360p, Gold 480p, Platinum 480p (for now).
  int get _captureHeight {
    if (!_hd) return _kDefaultQuality;
    final max = _entitlement?.maxQuality ?? _kDefaultQuality;
    // Future: 720p/1080p (Platinum+). Hidden for now; cap at 480p.
    if (max >= 480) return 480;
    return _kDefaultQuality;
  }

  Map<String, dynamic> _videoConstraint() {
    final base = switch (_captureHeight) {
      1080 => <String, dynamic>{'width': 1920, 'height': 1080, 'frameRate': 30},
      720 => <String, dynamic>{'width': 1280, 'height': 720, 'frameRate': 24},
      480 => <String, dynamic>{'width': 854, 'height': 480, 'frameRate': 24},
      _ => <String, dynamic>{'width': 640, 'height': 360, 'frameRate': 20},
    };
    final id = _selectedDeviceId;
    if (id != null && id.isNotEmpty) {
      return {...base, 'deviceId': id};
    }
    return {
      ...base,
      'facingMode': _cameraFacing == 0 ? 'user' : 'environment',
    };
  }

  Future<void> _initPreview() async {
    try {
      // Release the previous tracks before re-acquiring (e.g. when toggling
      // audio-only) so we don't leak a camera/mic.
      try {
        _localStream?.getTracks().forEach((t) => t.stop());
      } catch (_) {}
      webrtc.MediaStream stream;
      try {
        stream = await webrtc.navigator.mediaDevices.getUserMedia(
          _audioOnly
              ? {'audio': true, 'video': false}
              : {
                  'audio': true,
                  'video': _videoConstraint(),
                },
        );
      } catch (e) {
        // OverconstrainedError is NOT a permission denial — plenty of phone
        // cameras reject the exact width/height/facingMode bundle. Retry once
        // with relaxed constraints (any camera the device offers) before
        // telling the operator to grant permissions (2026-12-09).
        debugPrint('Camera init with constraints failed ($e); retrying relaxed');
        stream = await webrtc.navigator.mediaDevices.getUserMedia(
          _audioOnly
              ? {'audio': true, 'video': false}
              : {'audio': true, 'video': true},
        );
      }
      if (!mounted) {
        stream.getTracks().forEach((t) => t.stop());
        return;
      }
      final renderer = webrtc.RTCVideoRenderer();
      await renderer.initialize();
      renderer.srcObject = stream;
      setState(() {
        _localStream = stream;
        _renderer = renderer;
        _permissionDenied = false;
      });
      _enumerateCameras();
      _loadChurchLogo();
    } catch (e) {
      debugPrint('Camera init error: $e');
      if (mounted) setState(() => _permissionDenied = true);
    }
  }

  Future<void> _loadChurchLogo() async {
    try {
      final tenantId = widget.tenantId ?? ref.read(profileProvider).value?.tenantId;
      if (tenantId == null) return;
      final church = await Supabase.instance.client
          .from('churches')
          .select('logo_url')
          .eq('id', tenantId)
          .maybeSingle();
      final logo = church?['logo_url'] as String?;
      if (logo != null && logo.isNotEmpty && mounted) {
        setState(() => _logoUrl = logo);
      }
    } catch (e) {
      debugPrint('Logo load error: $e');
    }
  }

  // Retained: flipping front/back is still useful, but the camera picker now
  // covers every case, so the quick Flip shortcut routes through it.
  Future<void> _switchCamera() async {
    if (_audioOnly) return; // no video track to switch
    setState(() => _cameraFacing = _cameraFacing == 0 ? 1 : 0);
    final tracks = _localStream?.getVideoTracks() ?? const [];
    for (final t in tracks) {
      try {
        await webrtc.Helper.switchCamera(t);
      } catch (e) {
        debugPrint('switchCamera error: $e');
      }
    }
    if (tracks.isEmpty) {
      _localStream?.getTracks().forEach((t) => t.stop());
      _localStream = null;
      await _initPreview();
    }
    if (mounted) setState(() {});
  }

  Future<void> _pickVerse() async {
    String book = 'Psalms';
    int chapter = 23;
    int verse = 1;

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          Future<void> loadVerse() async {
            try {
              final row = await Supabase.instance.client
                  .from('bible_verses')
                  .select('text')
                  .eq('translation', 'kjv')
                  .eq('book', book)
                  .eq('chapter', chapter)
                  .eq('verse', verse)
                  .maybeSingle();
              if (row == null || !ctx.mounted) return;
              setSheetState(() {
                _verseText = row['text'] as String?;
                _verseRef = '$book $chapter:$verse';
              });
            } catch (e) {
              debugPrint('Verse load error: $e');
            }
          }

          return SafeArea(
            child: Padding(
              padding: EdgeInsets.only(
                left: 20, right: 20, top: 20,
                bottom: MediaQuery.of(ctx).viewInsets.bottom + 20,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text('Select Scripture Verse', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 16),
                  DropdownButtonFormField<String>(
                    initialValue: book,
                    decoration: const InputDecoration(labelText: 'Book', border: OutlineInputBorder()),
                    items: kKjvBooks.map((b) => DropdownMenuItem(value: b, child: Text(b, overflow: TextOverflow.ellipsis))).toList(),
                    onChanged: (v) { setSheetState(() => book = v ?? 'Psalms'); loadVerse(); },
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: 'Chapter', border: OutlineInputBorder()),
                          onChanged: (v) { chapter = int.tryParse(v) ?? chapter; loadVerse(); },
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: TextField(
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(labelText: 'Verse', border: OutlineInputBorder()),
                          onChanged: (v) { verse = int.tryParse(v) ?? verse; loadVerse(); },
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  if (_verseText != null)
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: Theme.of(ctx).colorScheme.primaryContainer.withValues(alpha: 0.4),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        '"$_verseText" — $_verseRef',
                        style: const TextStyle(fontStyle: FontStyle.italic),
                      ),
                    ),
                  const SizedBox(height: 16),
                  FilledButton.icon(
                    onPressed: () {
                      Navigator.pop(ctx);
                      if (mounted) setState(() {});
                    },
                    icon: const Icon(LucideIcons.check),
                    label: const Text('USE THIS VERSE'),
                  ),
                  if (_verseText == null)
                    TextButton(onPressed: loadVerse, child: const Text('Load verse preview')),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _showSetupSheet() async {
    final descriptionCtrl = TextEditingController(text: _streamDescription);
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => SafeArea(
        child: Padding(
          padding: EdgeInsets.only(
            left: 20, right: 20, top: 20,
            bottom: MediaQuery.of(ctx).viewInsets.bottom + 20,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Center(child: Text('Broadcast Settings', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold))),
              const SizedBox(height: 16),
              TextField(
                controller: _titleController,
                decoration: const InputDecoration(labelText: 'Broadcast title', border: OutlineInputBorder()),
                onChanged: (v) => _streamTitle = v,
              ),
              const SizedBox(height: 12),
              TextField(
                controller: descriptionCtrl,
                maxLines: 2,
                decoration: const InputDecoration(labelText: 'Description (optional)', border: OutlineInputBorder()),
                onChanged: (v) => _streamDescription = v,
              ),
              const SizedBox(height: 12),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                secondary: Icon(_audioOnly ? LucideIcons.mic : LucideIcons.video),
                title: const Text('Audio-only broadcast'),
                subtitle: const Text(
                    'On = stream sound only (no camera). Off = video + audio.'),
                value: _audioOnly,
                onChanged: (v) async {
                  setState(() => _audioOnly = v);
                  // Re-acquire the local media with the new track set so the WHIP
                  // offer is genuinely audio-only / audio+video.
                  await _initPreview();
                },
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Fill screen preview (crop)'),
                subtitle: const Text('Off = fit whole frame, On = fill the screen'),
                value: _fillPreview,
                onChanged: (v) => setState(() => _fillPreview = v),
              ),
              const SizedBox(height: 8),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(LucideIcons.bookOpen),
                title: const Text('Overlay verse'),
                subtitle: Text(_verseRef ?? 'No verse selected'),
                trailing: TextButton(onPressed: _pickVerse, child: const Text('Choose')),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(LucideIcons.image),
                title: const Text('Tenant logo'),
                subtitle: Text(_logoUrl == null ? 'No church logo found' : 'Using church logo'),
              ),
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: (_posterUrl != null && _posterUrl!.isNotEmpty)
                    ? ClipRRect(
                        borderRadius: BorderRadius.circular(6),
                        child: AppImage(_posterUrl!, width: 40, height: 40, fit: BoxFit.cover),
                      )
                    : const Icon(LucideIcons.imagePlus),
                title: const Text('Stream poster'),
                subtitle: Text(
                  _uploadingPoster
                      ? 'Uploading…'
                      : (_posterUrl == null
                          ? 'Optional thumbnail shown to viewers'
                          : 'Poster set'),
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_posterUrl != null)
                      IconButton(
                        tooltip: 'Remove poster',
                        icon: const Icon(LucideIcons.x, size: 18),
                        onPressed: () {
                          setState(() => _posterUrl = null);
                          setSheetState(() {});
                        },
                      ),
                    TextButton(
                      onPressed: _uploadingPoster
                          ? null
                          : () => _pickPoster(onChanged: () => setSheetState(() {})),
                      child: Text(_posterUrl == null ? 'Choose' : 'Change'),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () {
                        final tid = widget.tenantId ?? ref.read(profileProvider).value?.tenantId;
                        Navigator.pop(ctx);
                        if (tid != null) context.push('/streaming-config/$tid');
                      },
                      icon: const Icon(LucideIcons.slidersHorizontal, size: 16),
                      label: const Text('Stream Config'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () {
                        final tid = widget.tenantId ?? ref.read(profileProvider).value?.tenantId;
                        Navigator.pop(ctx);
                        if (tid != null) context.push('/stream-admin/$tid');
                      },
                      icon: const Icon(LucideIcons.shield, size: 16),
                      label: const Text('Admin'),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: () => Navigator.pop(ctx),
                icon: const Icon(LucideIcons.check),
                label: const Text('SAVE SETTINGS'),
              ),
            ],
          ),
          ),
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  /// RECORD ONLY: captures the service to this phone without going live.
  ///
  /// Works for EVERY church on every plan (owner decision: recording is free),
  /// needs no Cloudflare Stream at all (the row is born 'ended' — nothing is
  /// ever on air, so the creation gate for live/scheduled rows doesn't apply),
  /// and therefore keeps working even while the Stream subscription is lapsed.
  /// The replay uploads only when the plan allows it (trial minutes remaining
  /// or is_paid) — until then the MP4 waits on the phone and uploads
  /// automatically once the church subscribes.
  Future<void> _startRecordOnly() async {
    final profile = ref.read(profileProvider).value;
    final tenantId = widget.tenantId ?? profile?.tenantId;
    if (tenantId == null || tenantId.isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text("Select a church first")));
      }
      return;
    }
    if (_localStream == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text("Camera not ready")));
      }
      return;
    }

    setState(() {
      _isLoading = true;
      _streamStatus = "CONNECTING";
    });

    try {
      final client = Supabase.instance.client;
      final inserted = await client.from('live_streams').insert({
        'church_id': tenantId,
        'title': _streamTitle.trim().isNotEmpty
            ? _streamTitle.trim()
            : 'Recorded Service — ${DateFormat('d MMM yyyy').format(DateTime.now())}',
        if (_streamDescription.trim().isNotEmpty)
          'description': _streamDescription.trim(),
        'status': 'ended',
        'ingest_mode': 'local',
        'started_at': DateTime.now().toIso8601String(),
      }).select('id').single();
      _streamId = inserted['id'] as String;
      _activeTenantId = tenantId;

      await _startLocalRecording();

      if (mounted) {
        setState(() {
          _isLive = true;
          _recordOnlyActive = true;
          _streamStatus = "RECORDING";
          _isLoading = false;
        });
        _setWakeLock(true);
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text(
              'Recording only - this service is NOT being streamed live. It will be saved to your Sermons library.'),
          backgroundColor: Color(0xFFFFB020),
          duration: Duration(seconds: 6),
        ));
      }
    } catch (e) {
      debugPrint("Record-only start error: $e");
      if (mounted) {
        setState(() {
          _isLoading = false;
          _streamStatus = "OFFLINE";
        });
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text("Could not start recording: ${_friendlyEndError(e)}"),
        ));
      }
    }
  }

  Future<void> _startStream() async {
    final profile = ref.read(profileProvider).value;
    final tenantId = widget.tenantId ?? profile?.tenantId;
    if (tenantId == null || tenantId.isEmpty) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Select a church first")));
      return;
    }
    if (_localStream == null) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Camera not ready")));
      return;
    }

    // Enforce plan/minutes: no streaming minutes => record only (free), prompt upgrade.
    final ent = _entitlement ?? await UnifiedStreamService(Supabase.instance.client).fetchStreamingEntitlement(tenantId);
    if (!mounted) return;
    if (ent != null && !ent.canStream) {
      setState(() { _recordOnlyMode = true; _useQuickCamera = false; _entitlement = ent; });
      _showUpgradePrompt();
      await _startRecordOnly();
      return;
    }

    // ONE active stream per church: if another broadcast is already live for
    // this church, offer to stop it (ends the row + stops its CF input) first.
    final proceed = await confirmReplaceActiveStream(context, ref, tenantId);
    if (!proceed || !mounted) return;

    setState(() {
      _isLoading = true;
      _streamStatus = "CONNECTING";
    });

    try {
      final client = Supabase.instance.client;
      final unifiedService = UnifiedStreamService(client);
      final result = await unifiedService.createLiveStream(
        tenantId: tenantId,
        title: _streamTitle,
        description: _streamDescription,
        audioOnly: _audioOnly,
        thumbnailUrl: _posterUrl,
      );

      _streamId = result.streamId;

      if (_verseText != null || _verseRef != null || _logoUrl != null ||
          _tickerMessage != null || _speakerName != null ||
          _speakerTitle != null || _speakerChurch != null ||
          _caption != null) {
        await client.from('live_streams').update({
          if (_verseText != null) 'overlay_verse': _verseText,
          if (_verseRef != null) 'overlay_verse_ref': _verseRef,
          if (_logoUrl != null) 'overlay_logo_url': _logoUrl,
          'ticker_message': _tickerMessage,
          'ticker_speed': _tickerSpeed,
          'ticker_enabled': _tickerEnabled,
        }).eq('id', result.streamId);
        await _publishOverlay(tenantId: tenantId, silent: true);
      }

      _startHeartbeat();
      _rtmpUrl = result.rtmpUrl;
      _streamKey = result.streamKey;
      _hlsUrl = result.hlsUrl;
      _whipUrl = result.whipUrl;
      _inputId = result.cloudflareInputId;
      _activeTenantId = tenantId;
      _broadcastStarted = false;

      // Repair a missing HLS URL immediately. A freshly-created Cloudflare live
      // input can take a few seconds to expose its manifest, so the row may be
      // stored with an empty hls_url — the viewer's automatic refresh path uses
      // this. Credentials stay valid throughout, so the streamer is never
      // blocked by "playback not ready".
      if ((_hlsUrl == null || _hlsUrl!.isEmpty) && result.streamId.isNotEmpty) {
        try {
          final info = await ref
              .read(liveStreamServiceProvider)
              .refreshPlayback(result.streamId);
          final repaired = info?.hlsUrl;
          if (repaired != null && repaired.isNotEmpty) _hlsUrl = repaired;
        } catch (e) {
          debugPrint('HLS repair after create failed: $e');
        }
      }

    // ── Ingest path selection ─────────────────────────────────────────────
    // RTMPS is the DEFAULT and the only path Cloudflare records and serves as
    // HLS. It works from a phone just as well as a desktop: any RTMP app (OBS
    // Mobile, Wirecast, a drone controller, a hardware encoder) can push the
    // credentials this screen already displays.
    //
    // WHIP (the in-app camera) used to be attempted FIRST and, because it
    // succeeds, the app silently locked onto it. But Cloudflare documents that
    // WHIP is never recorded and emits no HLS - so every broadcast started this
    // way left viewers with nothing to watch and no replay afterwards. The live
    // database shows the result: 40 streams, 40 on WHIP, 0 recordings, and only
    // 3 that ever had a viewer.
    //
    // The camera is still fully supported, it is just an explicit opt-in that
    // says out loud that it will not be recorded.
    final broadcastStarted =
        _useQuickCamera && _whipUrl != null && await _startWhipIngest(_whipUrl!);

      // Record which ingest path actually won. This is load-bearing: a WHIP
      // (WebRTC) broadcast produces NO HLS and is NEVER recorded by Cloudflare,
      // so the DB uses this to stop chasing a recording that can never exist
      // and the studio can tell the leader why there is no replay.
      await _markIngestMode(broadcastStarted ? 'whip' : 'rtmps');

      if (broadcastStarted) {
        // A connected WebRTC peer IS real media, so the service is on air now.
        // (For OBS the heartbeat stamps this instead, once Cloudflare reports
        // the input is actually receiving frames.)
        // Start the local recording FIRST so the opening moments of the
        // service are captured - Cloudflare never records a WHIP session, so
        // this file is the only replay that will exist.
        await _startLocalRecording();
        _broadcastStarted = true;
        await UnifiedStreamService(Supabase.instance.client)
            .markBroadcastStarted(result.streamId);
      }

      // Mark the church LIVE so viewers can discover it from the home screen
      // LIVE indicator (church_live_status), not just by opening the studio.
      //
      // This is deliberately AFTER the ingest attempt. It used to run BEFORE
      // the WHIP publish, so `is_live` flipped to true even when nothing was
      // ever published — announcing a live service that could not be watched.
      // Only a genuinely connected feed (WHIP) or an armed OBS row that the
      // leader is about to publish from marks the church live.
      if (broadcastStarted) {
        try {
          await LiveStreamingService(client).setLiveStatus(
            tenantId,
            true,
            // A WHIP broadcast has no HLS — surface the WHEP playback URL so
            // the home LIVE indicator hands the viewer a playable link.
            streamUrl: (result.previewUrl != null && result.previewUrl!.isNotEmpty)
                ? result.previewUrl
                : ((_hlsUrl != null && _hlsUrl!.isNotEmpty) ? _hlsUrl : null),
            title: _streamTitle,
          );
        } catch (e) {
          debugPrint('Failed to set live status: $e');
        }
      }


      if (broadcastStarted) {
        if (mounted) {
          setState(() {
            _isLive = true;
            _streamStatus = "LIVE";
            _isLoading = false;
          });
        }
        _setWakeLock(true);
      } else {
        // WHIP unavailable / failed — the row is armed for OBS but NOTHING is
        // publishing yet. Never claim "LIVE": the streamer must see at a glance
        // that the feed has not connected (otherwise a failed publish looks
        // successful and viewers wait on "Stream is starting" forever).
        if (mounted) {
          setState(() {
            _isLive = true;
            _streamStatus = _whipError != null
                ? "PHONE FEED FAILED"
                : "WAITING FOR BROADCAST";
            _isLoading = false;
          });
          _setWakeLock(true);
          // Only pop OBS credentials when the leader is on the RTMP path or when
          // WHIP failed (so they can fall back to an encoder).
          if (!_useQuickCamera || _whipError != null) {
            _showStreamCredentials();
          }
        }
      }
    } catch (e) {
      debugPrint("Stream start error: $e");
      if (mounted) {
        setState(() {
          _isLoading = false;
          _streamStatus = "OFFLINE";
        });
        final raw = e.toString();
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text("Failed to start stream: ${_friendlyStreamError(raw)}")));
      }
    }
  }

  String _friendlyStreamError(String raw) {
    final status = RegExp(r'status: (\d+)').firstMatch(raw)?.group(1);
    if (raw.contains('Another stream is already live') ||
        raw.contains('ux_live_streams_one_live_per_church')) {
      return 'Another stream is already live for this church. Stop it first, then start yours.';
    }
    if (raw.contains('Insufficient role')) {
      return 'Only church leadership (pastor, bishop, admin, COA team) can go live.';
    }
    if (raw.contains('meta.church_id is required')) {
      return 'Select your church first, then retry.';
    }
    if (raw.contains('Missing authorization header') || raw.contains('"error": "Unauthorized"') || raw.contains('{error: Unauthorized}')) {
      return 'Your session expired — sign out and sign in again, then retry.';
    }
    if (raw.contains('Live input does not expose a WebRTC')) {
      return 'This stream is not WebRTC-ready — use the OBS/RTMP credentials instead.';
    }
    if (raw.contains('WHIP offer failed')) {
      final m = RegExp(r'WHIP offer failed: (.+)').firstMatch(raw);
      final detail = m?.group(1)?.trim();
      return detail != null && detail.isNotEmpty && detail != 'null'
          ? 'Stream did not accept the phone feed ($detail).'
          : 'Stream did not accept the phone feed.';
    }
    final detailsMatch = RegExp(r'details: \{(.+)\}, reasonPhrase').firstMatch(raw);
    if (detailsMatch != null) {
      final body = detailsMatch.group(1)!;
      final em = RegExp(r'error: (.+)').firstMatch(body);
      if (em != null) {
        final msg = em.group(1)!.trim();
        if (msg.isNotEmpty && msg != 'null') {
          return 'Streaming service error${status != null ? ' ($status)' : ''}: $msg';
        }
      }
    }
    final cleanedRaw = raw.replaceAll('Exception: ', '');
    if (cleanedRaw.isNotEmpty && cleanedRaw != 'null') {
      return cleanedRaw;
    }
    return 'Streaming service error${status != null ? ' ($status)' : ''}.';
  }

  /// Ping the live row every 30s so expire_stale_live_streams() (called by
  /// checkStreamGate on every start attempt) never mistakes an active broadcast
  /// for an abandoned one. Abandoned rows are auto-ended on the next attempt.
  void _startHeartbeat() {
    _stopHeartbeat();
    final client = Supabase.instance.client;
    final unifiedService = UnifiedStreamService(client);
    void ping() {
      final id = _streamId;
      if (id == null) return;
      unawaited(unifiedService.sendHeartbeat(id));
      unawaited(_refreshViewerCount());
      // RTMPS/OBS: nothing tells us the encoder started publishing except
      // Cloudflare's live-input status, so poll it and stamp the start the
      // first time media is genuinely arriving.
      if (!_broadcastStarted && _inputId != null && _pc == null) {
        unawaited(_detectRtmpsBroadcast(id));
      }
    }

    ping();
    // 15 s so the live viewer badge tracks the audience closely.
    _heartbeatTimer = Timer.periodic(const Duration(seconds: 15), (_) => ping());
  }

  /// Polls Cloudflare once until the RTMPS input reports connected media, then
  /// records the true "service started" moment exactly once.
  Future<void> _detectRtmpsBroadcast(String streamId) async {
    if (_broadcastStarted || _inputId == null) return;
    final state = await UnifiedStreamService(Supabase.instance.client)
        .getLiveInputState(_inputId!, streamId: streamId);
    if (!mounted || state == null) return;

    if (state.connected) {
      _broadcastStarted = true;
      await UnifiedStreamService(Supabase.instance.client)
          .markBroadcastStarted(streamId);

      // Keep the viewer count honest from the first second of the broadcast.
      unawaited(_refreshViewerCount());

      if (mounted) {
        setState(() {
          _isLive = true;
          _streamStatus = "LIVE";
        });
        _setWakeLock(true);
        // Now that real media is flowing, tell members the church is live.
        final tid = _activeTenantId;
        if (tid == null || tid.isEmpty) return;
        try {
          await LiveStreamingService(Supabase.instance.client).setLiveStatus(
            tid,
            true,
            streamUrl: (state.hlsUrl?.isNotEmpty ?? false)
                ? state.hlsUrl
                : (_hlsUrl ?? ''),
            title: _streamTitle,
          );
        } catch (e) {
          debugPrint('setLiveStatus after RTMPS connect failed: $e');
        }
      }
    } else if (mounted && _streamStatus == 'OFFLINE') {
      setState(() => _streamStatus = 'WAITING FOR OBS');
    }
  }

  void _stopHeartbeat() {
    _heartbeatTimer?.cancel();
    _heartbeatTimer = null;
  }

  String? _whipError;

  /// Keeps the phone awake while it is actually capturing/publishing.
  ///
  /// A phone broadcast dies politely: the screen sleeps, Android suspends the
  /// app, and the WebRTC capture stops mid-service with no error shown. Best
  /// effort - a device that refuses the wake lock must not break streaming.
  Future<void> _setWakeLock(bool on) async {
    try {
      if (on) {
        await WakelockPlus.enable();
      } else {
        await WakelockPlus.disable();
      }
    } catch (e) {
      debugPrint('wakelock($on) failed (non-fatal): $e');
    }
  }

  Future<bool> _startWhipIngest(String whipUrl) async {
    _whipError = null;
    // Null-check crash guard (2026-12-09 log): if camera init failed or was
    // torn down, there are no tracks to publish — fail soft to OBS/RTMP
    // instead of throwing on `_localStream!`.
    final localStream = _localStream;
    if (localStream == null) {
      debugPrint('WHIP ingest aborted: no local camera stream');
      _whipError = 'Camera is not ready — allow camera access, then retry.';
      return false;
    }
    try {
      await _loadTurnCredentials();

      // Validate the ICE servers — a malformed `turn-credentials` reply must
      // not break phone streaming. Fall back to plain STUN.
      var servers = <Map<String, dynamic>>[
        {'urls': 'stun:stun.l.google.com:19302'},
        {'urls': 'stun:stun1.l.google.com:19302'},
      ];
      try {
        final raw = _iceServers['iceServers'];
        if (raw is List &&
            raw.isNotEmpty &&
            raw.every((e) => e is Map && e['urls'] != null)) {
          servers = raw.map((e) => Map<String, dynamic>.from(e as Map)).toList();
        }
      } catch (_) {}

      final iceConfig = <String, dynamic>{
        'iceServers': servers,
        'sdpSemantics': 'unified-plan',
      };

      _pc = await webrtc.createPeerConnection(
        iceConfig,
        {'trickle': false},
      );

      final pc = _pc!;
      for (final track in localStream.getTracks()) {
        pc.addTrack(track, localStream);
      }

      var candidates = 0;
      _pc!.onIceCandidate = (c) {
        if ((c.candidate ?? '').isNotEmpty) candidates++;
      };

      _pc!.onConnectionState = (webrtc.RTCPeerConnectionState state) {
        debugPrint('WHIP connection state: $state');
        if (mounted && _streamId != null) {
          setState(() {
            _isLive = state == webrtc.RTCPeerConnectionState.RTCPeerConnectionStateConnected;
            _streamStatus = state == webrtc.RTCPeerConnectionState.RTCPeerConnectionStateConnected
                ? "LIVE"
                : "CONNECTING";
            if (state == webrtc.RTCPeerConnectionState.RTCPeerConnectionStateFailed ||
                state == webrtc.RTCPeerConnectionState.RTCPeerConnectionStateDisconnected) {
              _streamStatus = "RECONNECTING";
            }
          });
        }
      };

      final offer = await _pc!.createOffer({
        'offerToReceiveAudio': false,
        'offerToReceiveVideo': false,
      });
      await _pc!.setLocalDescription(offer);

      // WHIP requires a full (non-trickle) offer. Prefer "complete", but accept
      // a settled candidate set — several phones never report `complete` and
      // previously produced a candidate-less offer, which Cloudflare rejects.
      var waited = 0;
      while (waited < 12000) {
        if (_pc!.iceGatheringState ==
            webrtc.RTCIceGatheringState.RTCIceGatheringStateComplete) {
          break;
        }
        if (candidates > 0 && waited >= 2000) break;
        await Future.delayed(const Duration(milliseconds: 200));
        waited += 200;
      }

      final ld = await _pc!.getLocalDescription();
      final sdp = ld?.sdp;
      if (sdp == null) {
        debugPrint('WHIP: no local SDP after gathering');
        _whipError = 'Could not build a media offer from this phone.';
        return false;
      }

      // Retry once — the first WHIP POST occasionally races ICE on mobile.
      http.Response? res;
      for (var attempt = 0; attempt < 2; attempt++) {
        res = await http.post(
          Uri.parse(whipUrl),
          headers: {'Content-Type': 'application/sdp'},
          body: sdp,
        );
        if (res.statusCode >= 200 && res.statusCode < 300) break;
        debugPrint(
            'WHIP offer rejected (attempt ${attempt + 1}): ${res.statusCode} ${res.body}');
        if (attempt == 0) {
          await Future.delayed(const Duration(milliseconds: 800));
        }
      }

      if (res == null || res.statusCode < 200 || res.statusCode >= 300) {
        final body = (res?.body ?? '');
        _whipError =
            'Phone streaming was not accepted (${res?.statusCode ?? 'no response'})'
            '${body.isEmpty ? '' : ': ${body.substring(0, body.length.clamp(0, 160))}'}';
        return false;
      }

      // The answer body MUST be a valid SDP. A JSON/HTML error body must never
      // be handed to setRemoteDescription (it throws inside the platform
      // channel, e.g. `No enum constant …Type.V=0`). Normalise line endings,
      // guarantee the mandatory leading `v=0`, and pass the SDP TYPE explicitly
      // ('answer') — the type must never be inferred from the body.
      final answerSdp = _normaliseSdpAnswer(res);
      if (answerSdp == null) {
        final body = res.body.trim();
        _whipError = 'Phone streaming failed: the service sent an invalid response'
            '${body.isEmpty ? '.' : ' — ${body.substring(0, body.length.clamp(0, 140))}'}';
        return false;
      }

      await _pc!.setRemoteDescription(
        webrtc.RTCSessionDescription(answerSdp, 'answer'),
      );
      return true;
    } catch (e) {
      debugPrint('WHIP ingest error: $e');
      _whipError = e.toString();
      // AUDIT M2: release the half-built peer connection. `_pc` is the
      // heartbeat's RTMPS liveness gate (`_detectRtmpsBroadcast` requires
      // `_pc == null`), so leaving a dead peer here after a failed quick-camera
      // attempt silently disabled RTMPS detection for the rest of the studio
      // session: the leader switches to OBS and the studio stays "WAITING FOR
      // OBS" forever.
      try {
        await _pc?.close();
      } catch (_) {}
      _pc = null;
      return false;
    }
  }

  /// Turn a WHIP POST response into a valid SDP answer, or `null` if the body
  /// is not SDP (e.g. a JSON error envelope).
  ///
  /// Rules:
  ///  - never strip/replace the first line — only *ensure* it starts with `v=`;
  ///  - prepend `v=0\r\n` when the mandatory version line is missing;
  ///  - normalise every line ending to `\r\n` and ensure a trailing newline.
  String? _normaliseSdpAnswer(http.Response res) {
    final contentType = (res.headers['content-type'] ?? '').toLowerCase();
    final raw = res.body.trim();
    if (raw.isEmpty) return null;
    if (contentType.contains('json') || contentType.contains('html')) return null;
    if (raw.startsWith('{') || raw.startsWith('<') || raw.startsWith('[')) return null;

    var sdp = raw.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    sdp = sdp.split('\n').map((l) => l.trimRight()).join('\r\n');
    if (!sdp.startsWith('v=')) sdp = 'v=0\r\n$sdp';
    if (!sdp.endsWith('\r\n')) sdp = '$sdp\r\n';
    return sdp;
  }

  Widget _credRow(BuildContext ctx, String label, String value) {
    final hasValue = value.trim().isNotEmpty;
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Theme.of(ctx).colorScheme.onSurface.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label,
                    style: TextStyle(
                        fontSize: 10,
                        color: Theme.of(ctx)
                            .colorScheme
                            .onSurface
                            .withValues(alpha: 0.6))),
                SelectableText(
                  hasValue ? value : 'Creating…',
                  style: const TextStyle(fontSize: 12.5, fontFamily: 'monospace'),
                ),
              ],
            ),
          ),
          IconButton(
            icon: const Icon(LucideIcons.copy, size: 18),
            onPressed: hasValue
                ? () {
                    Clipboard.setData(ClipboardData(text: value));
                    ScaffoldMessenger.of(ctx).showSnackBar(
                      SnackBar(content: Text('$label copied')),
                    );
                  }
                : null,
          ),
        ],
      ),
    );
  }

  /// Persists which ingest path this broadcast is using.
  ///
  /// 'rtmps' = OBS/encoder -> Cloudflare emits adaptive HLS and auto-records,
  ///           so the service gets a replay and becomes a sermon.
  /// 'whip'  = phone camera over WebRTC -> WebRTC only. Cloudflare never emits
  ///           HLS and never records a WebRTC broadcast, so there is no replay.
  /// The server reads this to stop retrying a recording that can never exist,
  /// and the studio uses it to explain the absence of a replay honestly rather
  /// than letting the leader think the feature is broken.
  Future<void> _markIngestMode(String mode) async {
    final id = _streamId;
    if (id == null) return;
    try {
      await Supabase.instance.client
          .from('live_streams')
          .update({'ingest_mode': mode})
          .eq('id', id);
    } catch (e) {
      debugPrint('Could not persist ingest_mode: $e');
    }
  }

  void _showStreamCredentials() {
    if (!mounted) return;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text("Connect an encoder or drone"),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _whipError == null
                    ? "Phone streaming is unavailable right now. Any RTMP source works — OBS, Wirecast, vMix, a drone controller or a hardware encoder. Paste these credentials and start streaming:"
                    : "Phone streaming failed: $_whipError\n\nAny RTMP source works — OBS, Wirecast, vMix, a drone or a hardware encoder:",
                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
              ),
              const SizedBox(height: 14),
              _credRow(ctx, 'RTMP / RTMPS server', _rtmpUrl ?? ''),
              const SizedBox(height: 8),
              _credRow(ctx, 'Stream key', _streamKey ?? ''),
              const SizedBox(height: 8),
              _credRow(ctx, 'Viewer playback (HLS)', _hlsUrl ?? ''),
              const SizedBox(height: 12),
              const Text(
                'Recommended: 1920×1080 · 6000 Kbps CBR · 2 s keyframe. '
                'Your stream is converted to adaptive quality automatically.',
                style: TextStyle(fontSize: 11, color: Colors.grey),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              _openProjector();
            },
            child: const Text("PROJECTOR"),
          ),
          TextButton(
            onPressed: () {
              Navigator.pop(ctx);
              _showShareQr();
            },
            child: const Text("SHARE / QR"),
          ),
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text("DISMISS")),
        ],
      ),
    );
  }

  Future<void> _stopStream() async {
    setState(() => _isLoading = true);
    _stopHeartbeat();

    // Stop the local recording FIRST, while the camera tracks are still alive
    // - the MP4 is the only replay a quick-camera broadcast will have. The
    // stream id is captured now because the cleanup below nulls it.
    final recordedPath = await _stopLocalRecording();
    final streamId = _streamId;
    final wasRecordOnly = _recordOnlyActive;
    final peak = _peakViewers;
    Object? serverError;

    try {
      // Tear down WebRTC ingest first so the input stops receiving media.
      if (_pc != null) {
        try {
          await _pc!.close();
        } catch (e) {
          debugPrint('Peer close error: $e');
        }
        _pc = null;
      }

      final tenantId = widget.tenantId ?? ref.read(profileProvider).value?.tenantId;

      if (!wasRecordOnly && _streamId != null) {
        final client = Supabase.instance.client;
        final unifiedService = UnifiedStreamService(client);
        try {
          await unifiedService.endStream(_streamId!);
        } catch (e) {
          serverError = e;
          debugPrint('Server endStream failed (local teardown continues): $e');
        }
      }

      if (wasRecordOnly) {
        // Record-only session: stamp the real end time on the row. The
        // archive_url update below fires the recorded-service trigger; no
        // live-status or CF teardown ever applied to this session.
        if (streamId != null && streamId.isNotEmpty) {
          try {
            await Supabase.instance.client.from('live_streams').update({
              'ended_at': DateTime.now().toIso8601String(),
            }).eq('id', streamId);
          } catch (e) {
            debugPrint('Record-only end stamp failed (non-fatal): $e');
          }
        }
      } else if (tenantId != null) {
        // Isolate the live-status write: it is a best-effort "viewers can stop
        // seeing the LIVE pill" cleanup and must never block the local teardown.
        try {
          final streamingService = ref.read(liveStreamingServiceProvider);
          await streamingService.setLiveStatus(tenantId, false);
        } catch (e) {
          debugPrint('Failed to clear live status (non-fatal): $e');
        }
      }

      // Archive the local recording in the background: a full service at 360p
      // is hundreds of MB and can take many minutes to upload. The leader gets
      // a snackbar, not a spinner; failures are queued and retried the next
      // time the studio opens.
      if (recordedPath != null && streamId != null && streamId.isNotEmpty) {
        try {
          await _beginRecordingUpload(streamId, recordedPath);
        } catch (e) {
          debugPrint('Recording upload queue failed (non-fatal): $e');
        }
      }
    } catch (e) {
      debugPrint("Stream stop error: $e");
      serverError ??= e;
    } finally {
      // Always tear down local studio state so the leader is never stuck "live".
      if (mounted) {
        setState(() {
          _isLive = false;
          _recordOnlyActive = false;
          _streamStatus = "OFFLINE";
          _streamId = null;
          _rtmpUrl = null;
          _streamKey = null;
          _whipUrl = null;
          _viewerCount = 0;
          _peakViewers = 0;
          _isLoading = false;
        });
        _setWakeLock(false);
        if (serverError != null) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                  "Stream ended locally. Server update failed: ${_friendlyEndError(serverError)}"),
              backgroundColor: Colors.orange,
            ),
          );
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(peak > 0
                  ? "Stream Ended - Peak $peak viewers"
                  : "Stream Ended."),
              backgroundColor: Colors.green,
            ),
          );
        }
      }
    }
  }

  /// Human-readable message for an end-stream failure — never surface a raw
  /// PostgrestException to the operator.
  String _friendlyEndError(Object e) {
    final raw = e.toString();
    if (raw.contains('23505') || raw.contains('duplicate key')) {
      return 'the stream was already marked as ended. Pull to refresh and try again.';
    }
    if (raw.contains('Unauthorized') || raw.contains('401') || raw.contains('session')) {
      return 'your session expired. Sign out and sign in again, then retry.';
    }
    if (raw.contains('SocketException') || raw.contains('Failed host lookup')) {
      return 'you appear to be offline. Check your connection and try again.';
    }
    return 'something went wrong. Please try again.';
  }

  /// Starts writing the WHIP broadcast's own tracks to a local MP4.
  ///
  /// flutter_webrtc's MediaRecorder consumes the SAME video track that is
  /// published to Cloudflare (audio piggybacks on the WebRTC capture path), so
  /// there is no second camera open and no contention with the live. This is
  /// the only replay a quick-camera broadcast will ever have, because
  /// Cloudflare does not record WHIP sessions.
  Future<void> _startLocalRecording() async {
    // The platform-channel recorder does not exist on web.
    if (kIsWeb) return;
    try {
      webrtc.MediaStreamTrack? videoTrack;
      for (final t in _localStream?.getVideoTracks() ?? const []) {
        if (t.enabled) {
          videoTrack = t;
          break;
        }
      }
      if (videoTrack == null) {
        debugPrint('Local recording skipped: no live video track');
        return;
      }
      final dir = await getTemporaryDirectory();
      _localRecordingPath =
          '${dir.path}/coa_service_${DateTime.now().millisecondsSinceEpoch}.mp4';
      final recorder = webrtc.MediaRecorder();
      await recorder.start(
        _localRecordingPath!,
        videoTrack: videoTrack,
        audioChannel: webrtc.RecorderAudioChannel.INPUT,
      );
      _localRecorder = recorder;
      if (mounted) setState(() => _localRecording = true);
      debugPrint('Local service recording started: $_localRecordingPath');
    } catch (e) {
      // Best-effort: a recorder failure must never kill the live broadcast.
      debugPrint('Local recording failed to start (non-fatal): $e');
      _localRecorder = null;
      _localRecordingPath = null;
    }
  }

  /// Stops the local recording and returns the MP4 path, or null if nothing
  /// usable was recorded. Safe to call from dispose (no setState when unmounted).
  Future<String?> _stopLocalRecording({bool notify = true}) async {
    final recorder = _localRecorder;
    final path = _localRecordingPath;
    _localRecorder = null;
    _localRecordingPath = null;
    if (notify && mounted) setState(() => _localRecording = false);
    if (recorder == null) return null;
    try {
      final stopped = await recorder.stop();
      final p = (stopped is String && stopped.isNotEmpty) ? stopped : path;
      if (p == null || p.isEmpty) return null;
      final f = File(p);
      if (await f.exists() && await f.length() > 0) return p;
      debugPrint('Local recording file missing/empty: $p');
      return null;
    } catch (e) {
      debugPrint('Local recording stop failed: $e');
      return null;
    }
  }

  /// Kicks off the background upload of a finished service recording and keeps
  /// the leader informed without blocking them on a spinner.
  ///
  /// PLAN GATE: uploading a replay requires an active plan or trial minutes
  /// remaining (owner decision). Without one, the recording stays on the phone
  /// and the pending queue uploads it automatically once the church
  /// subscribes — nothing is ever lost.
  Future<void> _beginRecordingUpload(String streamId, String recordedPath) async {
    // Re-check at decision time: a long service may have crossed the trial
    // boundary since the studio opened. A stream that actually broadcast is
    // never gated (it already consumed its minutes) — see
    // ServiceRecordingUpload.isUploadGated, which mirrors the DB trigger.
    if (await ServiceRecordingUpload.isUploadGated(streamId)) {
      await ServiceRecordingUpload.enqueuePending(streamId, recordedPath);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text(
              'Recording saved on this phone. Uploading replays needs an active plan — it will upload automatically once your church subscribes.'),
          backgroundColor: Colors.orange,
          duration: Duration(seconds: 6),
        ));
      }
      return;
    }

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Saving the service recording for replay…'),
        duration: Duration(seconds: 4),
      ));
    }
    unawaited(() async {
      final url = await ServiceRecordingUpload.uploadAndArchive(
          streamId: streamId, filePath: recordedPath);
      if (url != null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text(
                'Service recording saved — the replay will appear in Sermons.'),
            backgroundColor: Colors.green,
          ));
        }
      } else {
        await ServiceRecordingUpload.enqueuePending(streamId, recordedPath);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text(
                'Recording kept on this phone — it will upload automatically next time you open the studio.'),
            backgroundColor: Colors.orange,
          ));
        }
      }
    }());
  }

  /// Push the verse / speaker / caption / ticker to every viewer in realtime.
  Future<void> _publishOverlay({
    String? tenantId,
    bool silent = false,
    bool clearVerse = false,
    bool clearSpeaker = false,
    bool clearCaption = false,
  }) async {
    final streamId = _streamId;
    if (streamId == null) return;
    final tid = tenantId ??
        widget.tenantId ??
        ref.read(profileProvider).value?.tenantId;

    if (clearVerse) {
      _verseText = null;
      _verseRef = null;
    }
    if (clearSpeaker) {
      _speakerName = null;
      _speakerTitle = null;
      _speakerChurch = null;
    }
    if (clearCaption) {
      _caption = null;
    }

    if (mounted) setState(() => _publishingOverlay = true);
    try {
      await _overlays.publishOverlay(
        streamId: streamId,
        tenantId: tid,
        clearVerse: clearVerse,
        verseText: _verseText,
        verseRef: _verseRef,
        tickerMessage: _tickerMessage,
        tickerSpeed: _tickerSpeed,
        tickerEnabled: _tickerEnabled,
        logoUrl: _logoUrl,
        clearSpeaker: clearSpeaker,
        speakerName: _speakerName,
        speakerTitle: _speakerTitle,
        speakerChurch: _speakerChurch,
        clearCaption: clearCaption,
        caption: _caption,
      );
      if (!silent && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text('On-air overlay updated'),
              backgroundColor: Colors.green),
        );
      }
    } catch (e) {
      debugPrint('publish overlay failed: $e');
      if (!silent && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not update overlay: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _publishingOverlay = false);
    }
  }

  /// Live control of the verse of the moment + scrolling ticker.
  Future<void> _showOverlayControls() async {
    final tickerCtrl = TextEditingController(text: _tickerMessage ?? '');
    final speakerNameCtrl = TextEditingController(text: _speakerName ?? '');
    final speakerTitleCtrl = TextEditingController(text: _speakerTitle ?? '');
    final speakerChurchCtrl = TextEditingController(text: _speakerChurch ?? '');
    final captionCtrl = TextEditingController(text: _caption ?? '');
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).colorScheme.surface,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) => SafeArea(
          child: Padding(
            padding: EdgeInsets.only(
              left: 20,
              right: 20,
              top: 20,
              bottom: MediaQuery.of(ctx).viewInsets.bottom + 20,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Center(
                    child: Text('On-air Overlay & Ticker',
                        style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                  ),
                  const SizedBox(height: 16),
                  // ---- Speaker details (lower-third) ----
                  Row(
                    children: [
                      const Icon(LucideIcons.mic, size: 18),
                      const SizedBox(width: 8),
                      const Text('Speaker details',
                          style: TextStyle(fontWeight: FontWeight.bold)),
                      const Spacer(),
                      if (_speakerName != null ||
                          _speakerTitle != null ||
                          _speakerChurch != null)
                        IconButton(
                          tooltip: 'Clear speaker',
                          icon: const Icon(LucideIcons.x, size: 18),
                          onPressed: () async {
                            speakerNameCtrl.clear();
                            speakerTitleCtrl.clear();
                            speakerChurchCtrl.clear();
                            await _publishOverlay(clearSpeaker: true);
                            setSheet(() {});
                          },
                        ),
                    ],
                  ),
                  TextField(
                    controller: speakerNameCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Speaker name',
                      hintText: 'e.g. Pastor John Phiri',
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (v) => _speakerName = v.trim().isEmpty ? null : v.trim(),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: speakerTitleCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Role / title',
                      hintText: 'e.g. Senior Pastor',
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (v) => _speakerTitle = v.trim().isEmpty ? null : v.trim(),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: speakerChurchCtrl,
                    decoration: const InputDecoration(
                      labelText: 'Church',
                      hintText: 'e.g. Rock of Ages, Kabulonga',
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (v) => _speakerChurch = v.trim().isEmpty ? null : v.trim(),
                  ),
                  const SizedBox(height: 12),
                  // ---- Caption / title ----
                  TextField(
                    controller: captionCtrl,
                    maxLines: 2,
                    decoration: const InputDecoration(
                      labelText: 'On-air caption / title',
                      hintText: 'e.g. Sunday Celebration — Faith That Moves',
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (v) => _caption = v.trim().isEmpty ? null : v.trim(),
                  ),
                  const SizedBox(height: 12),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(LucideIcons.bookOpen),
                    title: const Text('Verse of the moment'),
                    subtitle: Text(_verseRef ?? 'No verse on screen'),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_verseRef != null)
                          IconButton(
                            tooltip: 'Clear verse',
                            icon: const Icon(LucideIcons.x, size: 18),
                            onPressed: () async {
                              await _publishOverlay(clearVerse: true);
                              setSheet(() {});
                            },
                          ),
                        TextButton(
                          onPressed: () async {
                            await _pickVerse();
                            if (_streamId != null) {
                              await _publishOverlay();
                            }
                            setSheet(() {});
                          },
                          child: Text(_verseRef == null ? 'Choose' : 'Change'),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: tickerCtrl,
                    maxLines: 2,
                    decoration: const InputDecoration(
                      labelText: 'Scrolling message (theme / announcement)',
                      border: OutlineInputBorder(),
                    ),
                    onChanged: (v) => _tickerMessage = v,
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Show ticker'),
                    value: _tickerEnabled,
                    onChanged: (v) => setSheet(() => _tickerEnabled = v),
                  ),
                  Row(
                    children: [
                      const Icon(LucideIcons.gauge, size: 18),
                      const SizedBox(width: 8),
                      const Text('Speed'),
                      Expanded(
                        child: Slider(
                          min: 10,
                          max: 120,
                          divisions: 11,
                          value: _tickerSpeed.toDouble(),
                          label: '$_tickerSpeed',
                          onChanged: (v) =>
                              setSheet(() => _tickerSpeed = v.round()),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  FilledButton.icon(
                    onPressed: _publishingOverlay
                        ? null
                        : () async {
                            await _publishOverlay();
                            if (ctx.mounted) Navigator.pop(ctx);
                          },
                    icon: const Icon(LucideIcons.send),
                    label: const Text('PUBLISH TO VIEWERS'),
                  ),
                  if (_speakerName != null || _speakerTitle != null || _caption != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Text(
                        [
                          if (_speakerName != null) _speakerName!,
                          if (_speakerTitle != null) _speakerTitle!,
                          if (_speakerChurch != null) _speakerChurch!,
                        ].join(' · '),
                        style: TextStyle(
                          fontSize: 12,
                          color: Theme.of(ctx).colorScheme.onSurface.withValues(alpha: 0.6),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _openProjector() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => StreamProjectorScreen(
          title: _streamTitle,
          hlsUrl: _hlsUrl,
          streamId: _streamId,
          logoUrl: _logoUrl,
        ),
      ),
    );
  }

  /// Shareable link for the broadcast currently on air.
  ///
  /// This MUST be stream-specific. It used to be the hardcoded
  /// `churchonapp.carpsosolutions.store/live-streaming` hub link, so a leader pasting it into
  /// WhatsApp sent the congregation to a platform-wide list where their own
  /// service was just one row among every other church's — or to nothing at all
  /// when that list was empty. It now points straight at THIS stream, falling
  /// back to the church so the link still resolves if the stream row is later
  /// cleared.
  String get _shareLink {
    final id = _streamId;
    final tenant = _activeTenantId;
    if (id != null && id.isNotEmpty) return DeepLinks.streamById(id);
    if (tenant != null && tenant.isNotEmpty) {
      return DeepLinks.tenantLiveStream(tenant);
    }
    return 'https://churchonapp.carpsosolutions.store/live-streaming';
  }

  void _showShareQr() {
    final link = _shareLink;
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Share the live link',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                  color: Colors.white, borderRadius: BorderRadius.circular(12)),
              child: QrImageView(
                data: link,
                version: QrVersions.auto,
                size: 180,
                backgroundColor: Colors.white,
              ),
            ),
            const SizedBox(height: 12),
            Text(link,
                style: const TextStyle(fontSize: 12, fontFamily: 'monospace')),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: link));
                if (ctx.mounted) Navigator.pop(ctx);
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Live link copied')),
                  );
                }
              },
              icon: const Icon(LucideIcons.copy, size: 16),
              label: const Text('COPY LINK'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _shareStream() async {
    // Share an APP link (opens the streaming hub in-app / on web) rather than
    // the raw HLS manifest, and actually copy it — the old code showed
    // "copied" without copying anything and pointed at the non-existent /live.
    final link = _shareLink;
    await Clipboard.setData(ClipboardData(text: link));
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text("Live link copied — share it so members can watch."),
        duration: Duration(seconds: 3),
      ),
    );
  }

  @override
  void dispose() {
    _stopHeartbeat();
    // Release the wake lock on every exit path (back, route pop, OS kill).
    unawaited(_setWakeLock(false));

    // DELIBERATELY does NOT end the stream here.
    //
    // This used to force `status='ended'` whenever the studio widget was
    // disposed, which is wrong twice over:
    //
    //  * A route pop, a back-swipe or an OS kill is not the same as the leader
    //    pressing STOP. With OBS/RTMPS the encoder is the source of truth and
    //    keeps publishing, so the service really was still live — but the row
    //    said "ended". Viewers saw the stream die while the congregation was
    //    still watching, and the leader lost the stream id and its credentials.
    //    That is precisely the reported symptom: "it keeps streaming and gets
    //    lost, making the streamer lose state of streaming".
    //
    //  * For a phone-camera (WHIP) broadcast, closing the app really does stop
    //    the media - but Cloudflare itself reports the input as disconnected,
    //    and `expire_stale_live_streams` / the archive sweep already end rows
    //    that stopped heartbeating. Guessing here only raced that logic.
    //
    // So the row now simply stops heartbeating, and the server decides based on
    // real encoder state. The leader can re-attach (see _restoreActiveStream)
    // and stop it whenever they come back.
    // Stop + archive the local recording BEFORE the tracks are torn down.
    // Calling _stopLocalRecording() queues the recorder's stop() platform
    // message synchronously (method-channel calls preserve invocation order),
    // so it lands before the track stops two lines below. The upload chain
    // runs detached: it touches no widget state, only the static uploader.
    final pendingRecording = _localRecorder != null
        ? _stopLocalRecording(notify: false)
        : Future<String?>.value();
    final pendingStreamId = _streamId;
    unawaited(pendingRecording.then((path) async {
      if (path == null || pendingStreamId == null || pendingStreamId.isEmpty) {
        return;
      }
      final url = await ServiceRecordingUpload.uploadAndArchive(
          streamId: pendingStreamId, filePath: path);
      if (url == null) {
        await ServiceRecordingUpload.enqueuePending(pendingStreamId, path);
      }
    }));
    _titleController.dispose();
    _pc?.dispose();
    _renderer?.dispose();
    _localStream?.getTracks().forEach((t) => t.stop());
    _localStream?.dispose();
    super.dispose();
  }

  /// Lets the leader choose HOW they are broadcasting, in plain language, before
  /// pressing record.
  ///
  /// This exists because the app used to pick silently and picked wrong. It
  /// defaulted to the in-app camera (WHIP), which Cloudflare neither records nor
  /// serves as HLS, so the service "worked" for the leader and delivered nothing
  /// to the congregation. Silently choosing is the bug; choosing out loud with
  /// the consequence stated is the fix.
  Widget _buildIngestChooser(BuildContext context) {
    final canStream = _entitlement?.canStream ?? true; // fail-open until loaded
    // ONE combined control: the three ways to capture a service are segments of
    // a single choice, not three separate buttons. The default segment is
    // chosen automatically from the church's plan (LIVE when the plan has
    // minutes left, RECORD when it does not), so a leader can just press the
    // big button - the Facebook-Live shape - and still switch explicitly.
    final mode = _recordOnlyMode
        ? 2
        : (_useQuickCamera ? 0 : 1);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!canStream)
            Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFFFFB020).withValues(alpha: 0.16),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                    color: const Color(0xFFFFB020).withValues(alpha: 0.6)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(LucideIcons.alertTriangle,
                          size: 16, color: Color(0xFFFFB020)),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'NO STREAMING MINUTES LEFT ON THIS PLAN',
                          style: TextStyle(
                            color: const Color(0xFFFFB020),
                            fontSize: 11.5,
                            fontWeight: FontWeight.w900,
                            letterSpacing: 0.4,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'This service will be RECORDED ON THIS PHONE ONLY. It will NOT be '
                    'streamed live, so members cannot watch it now. The recording is '
                    'saved to your Sermons library automatically after you stop.',
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.85),
                      fontSize: 11,
                      height: 1.35,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Upgrade or renew your church plan to go live again.',
                    style: TextStyle(
                      color: Colors.white.withValues(alpha: 0.55),
                      fontSize: 10.5,
                    ),
                  ),
                ],
              ),
            ),
          Row(
            children: [
              Expanded(
                child: _ingestChip(
                  icon: LucideIcons.camera,
                  label: 'LIVE',
                  selected: mode == 0,
                  locked: !canStream,
                  onTap: () {
                    if (!canStream) {
                      _showUpgradePrompt();
                      return;
                    }
                    setState(() {
                      _useQuickCamera = true;
                      _recordOnlyMode = false;
                    });
                  },
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: _ingestChip(
                  icon: LucideIcons.radio,
                  label: 'ENCODER',
                  selected: mode == 1,
                  locked: !canStream,
                  onTap: () {
                    if (!canStream) {
                      _showUpgradePrompt();
                      return;
                    }
                    setState(() {
                      _useQuickCamera = false;
                      _recordOnlyMode = false;
                    });
                  },
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: _ingestChip(
                  icon: LucideIcons.disc,
                  label: 'RECORD',
                  selected: mode == 2,
                  onTap: () => setState(() {
                    _recordOnlyMode = true;
                    _useQuickCamera = false;
                  }),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            mode == 0
                ? 'Phone / USB camera: streams live and records a replay on this phone.'
                : mode == 1
                    ? 'OBS or an external camera encoder: streams live and keeps a replay.'
                    : 'Records this phone only - works with no signal and no plan.',
            style: TextStyle(
              color: Colors.white.withValues(alpha: 0.6),
              fontSize: 10.5,
            ),
          ),
          const SizedBox(height: 10),
          // Capture quality: 360p is the default for everyone (battery + data
          // over a long service); HD is a paid-only option.
          Row(
            children: [
              Text(
                'QUALITY',
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.7),
                  fontSize: 11,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 1.2,
                ),
              ),
              const SizedBox(width: 10),
              _qualityChip(context, label: 'SD 360p', hd: false),
              const SizedBox(width: 6),
              _qualityChip(context, label: _hdLabel, hd: true),
            ],
          ),
        ],
      ),
    );
  }

  /// One segment of the combined broadcast-mode control. A locked segment
  /// (no streaming minutes on the plan) still explains itself when tapped.
  Widget _ingestChip({
    required IconData icon,
    required String label,
    required bool selected,
    required VoidCallback onTap,
    bool locked = false,
  }) {
    const accent = Color(0xFFFFDA03);
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          color: selected ? accent.withValues(alpha: 0.16) : Colors.black26,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: selected ? accent : Colors.white24,
            width: selected ? 1.6 : 1,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              locked ? LucideIcons.lock : icon,
              size: 16,
              color: selected ? accent : Colors.white70,
            ),
            const SizedBox(height: 4),
            Text(
              label,
              style: TextStyle(
                color: selected ? accent : Colors.white70,
                fontSize: 10.5,
                fontWeight: FontWeight.w900,
                letterSpacing: 0.5,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Label for the HD chip. 720p/1080p hidden for now (future Platinum+).
  /// Currently paid plans are capped to 480p.
  String get _hdLabel {
    final max = _entitlement?.maxQuality ?? 360;
    if (max >= 480) return 'HD 480p';
    return 'HD 480p';
  }

  /// One capture-quality pill. HD is locked for non-paid plans.
  /// 360p default everywhere; 480p available for paid plans now.
  Widget _qualityChip(
    BuildContext context, {
    required String label,
    required bool hd,
  }) {
    final hdAllowed =
        (_entitlement?.canHd ?? false) && (_entitlement?.maxQuality ?? 0) > 360;
    final selected = hd ? (_hd && hdAllowed) : !_hd;
    final locked = hd && !hdAllowed;
    const accent = Color(0xFFFFDA03);
    return GestureDetector(
      onTap: locked ? null : () => setState(() => _hd = hd),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: selected ? accent.withValues(alpha: 0.18) : Colors.black26,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: selected ? accent : Colors.white24,
            width: selected ? 1.5 : 1,
          ),
        ),
        child: Text(
          locked ? '$label (plan)' : label,
          style: TextStyle(
            color: locked ? Colors.white38 : (selected ? accent : Colors.white70),
            fontSize: 11,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),
    );
  }

  Widget _bottomAction(
    IconData icon,
    String label,
    VoidCallback onTap, {
    Color color = Colors.white,
  }) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(icon: Icon(icon, color: color, size: 26), onPressed: onTap),
        Text(label, style: const TextStyle(color: Colors.white, fontSize: 10)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_permissionDenied) {
      return Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(backgroundColor: Colors.black, foregroundColor: Colors.white),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(LucideIcons.cameraOff, color: Colors.white54, size: 64),
                const SizedBox(height: 16),
                const Text("Camera & Microphone Access Required",
                    style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold), textAlign: TextAlign.center),
                const SizedBox(height: 8),
                const Text("Grant permissions to go live.", style: TextStyle(color: Colors.white70), textAlign: TextAlign.center),
                const SizedBox(height: 24),
                FilledButton.icon(
                  onPressed: () {
                    setState(() => _permissionDenied = false);
                    _initPreview();
                  },
                  icon: const Icon(LucideIcons.refreshCw),
                  label: const Text("GRANT ACCESS"),
                ),
              ],
            ),
          ),
        ),
      );
    }
    if (_localStream == null) {
      return const Scaffold(backgroundColor: Colors.black, body: Center(child: CircularProgressIndicator(color: Color(0xFFFFD700))));
    }

    final statusColor = _streamStatus == "LIVE" || _streamStatus == "RECORDING"
        ? Colors.red
        : _streamStatus == "CONNECTING" ||
                _streamStatus == "RECONNECTING" ||
                _streamStatus == "WAITING FOR OBS" ||
                _streamStatus == "WAITING FOR BROADCAST"
            ? Colors.amber
            : _streamStatus == "PHONE FEED FAILED"
                ? Colors.redAccent
                : Colors.black54;

    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          Positioned.fill(
            child: _audioOnly
                ? const ColoredBox(
                    color: Colors.black,
                    child: Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(LucideIcons.mic,
                              color: Color(0xFFFFD700), size: 56),
                          SizedBox(height: 12),
                          Text('AUDIO-ONLY BROADCAST',
                              style: TextStyle(
                                  color: Colors.white70,
                                  fontWeight: FontWeight.w900,
                                  fontSize: 12,
                                  letterSpacing: 1.5)),
                        ],
                      ),
                    ),
                  )
                : _renderer == null
                    ? const ColoredBox(color: Colors.black)
                    : webrtc.RTCVideoView(
                        _renderer!,
                        mirror: _cameraFacing == 0,
                        objectFit: _fillPreview
                            ? webrtc.RTCVideoViewObjectFit.RTCVideoViewObjectFitCover
                            : webrtc.RTCVideoViewObjectFit.RTCVideoViewObjectFitContain,
                      ),
          ),
          if (_isLoading)
            Container(color: Colors.black54, child: const Center(child: CircularProgressIndicator(color: Color(0xFFFFD700)))),
          // Live preview of the on-air overlays (speaker lower-third + caption)
          // so the streamer sees exactly what viewers see.
          if (_isLive && (_speakerName != null || _speakerTitle != null || _speakerChurch != null || _caption != null))
            Positioned(
              left: 16,
              right: 16,
              bottom: 150,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_caption != null && _caption!.trim().isNotEmpty)
                    Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.6),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        _caption!,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          shadows: [Shadow(color: Colors.black87, blurRadius: 6)],
                        ),
                      ),
                    ),
                  if (_speakerName != null || _speakerTitle != null || _speakerChurch != null)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.62),
                        borderRadius: BorderRadius.circular(12),
                        border: Border(
                          left: BorderSide(color: const Color(0xFFFFD700), width: 3),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (_speakerName != null)
                            Text(
                              _speakerName!,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 15,
                                fontWeight: FontWeight.w900,
                                shadows: [Shadow(color: Colors.black87, blurRadius: 6)],
                              ),
                            ),
                          if (_speakerTitle != null || _speakerChurch != null)
                            Text(
                              [_speakerTitle, _speakerChurch]
                                  .whereType<String>()
                                  .join(' · '),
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
              ),
            ),
          SafeArea(
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      CircleAvatar(
                        backgroundColor: Colors.black54,
                        child: IconButton(
                          icon: const Icon(LucideIcons.arrowLeft, color: Colors.white),
                          onPressed: () => Navigator.pop(context),
                        ),
                      ),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 8),
                            decoration: BoxDecoration(
                              color: statusColor,
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  (_streamStatus == "LIVE" || _streamStatus == "RECORDING")
                                      ? LucideIcons.radioReceiver
                                      : LucideIcons.videoOff,
                                  color: Colors.white, size: 16,
                                ),
                                const SizedBox(width: 5),
                                Text(_streamStatus, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12)),
                              ],
                            ),
                          ),
                          // The local recording is running: this MP4 is the
                          // only replay a quick-camera broadcast will have.
                          if (_localRecording) ...[
                            const SizedBox(width: 8),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 8),
                              decoration: BoxDecoration(
                                color: Colors.red.withValues(alpha: 0.85),
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: const Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(LucideIcons.video,
                                      color: Colors.white, size: 14),
                                  SizedBox(width: 5),
                                  Text('REC',
                                      style: TextStyle(
                                          color: Colors.white,
                                          fontWeight: FontWeight.bold,
                                          fontSize: 12)),
                                ],
                              ),
                            ),
                          ],
                          if (_isLive) ...[
                            const SizedBox(width: 8),
                            // Live audience: tap to see WHO is watching, not
                            // just how many.
                            GestureDetector(
                              onTap: _showAudience,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 8),
                                decoration: BoxDecoration(
                                  color: Colors.black.withValues(alpha: 0.55),
                                  borderRadius: BorderRadius.circular(20),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(LucideIcons.eye,
                                        color: Colors.white, size: 14),
                                    const SizedBox(width: 5),
                                    Text(
                                      '$_viewerCount',
                                      style: const TextStyle(
                                          color: Colors.white,
                                          fontWeight: FontWeight.bold,
                                          fontSize: 12),
                                    ),
                                    if (_audience.watchers.isNotEmpty) ...[
                                      const SizedBox(width: 4),
                                      SizedBox(
                                        width: 54,
                                        height: 18,
                                        child: Stack(
                                          children: [
                                            for (var i = 0;
                                                i <
                                                    _audience.watchers.length
                                                        .clamp(0, 3);
                                                i++)
                                              Positioned(
                                                left: i * 8.0,
                                                child: Container(
                                                  decoration:
                                                      BoxDecoration(
                                                    shape: BoxShape.circle,
                                                    border: Border.all(
                                                        color: Colors.black,
                                                        width: 1),
                                                  ),
                                                  child: ClipOval(
                                                    child: Image.network(
                                                      _audience
                                                              .watchers[i]
                                                              .avatarUrl ??
                                                          '',
                                                      width: 18,
                                                      height: 18,
                                                      fit: BoxFit.cover,
                                                      errorBuilder: (_, __,
                                                              ___) =>
                                                          CircleAvatar(
                                                        radius: 9,
                                                        backgroundColor:
                                                            Colors.white
                                                                .withValues(
                                                                    alpha:
                                                                        0.2),
                                                        child: Text(
                                                          _audience
                                                                      .watchers[
                                                                          i]
                                                                      .name
                                                                      .isNotEmpty
                                                                  ? _audience
                                                                          .watchers[
                                                                              i]
                                                                          .name[0]
                                                                      .toUpperCase()
                                                                  : '?',
                                                          style:
                                                              const TextStyle(
                                                                  fontSize: 9,
                                                                  color: Colors
                                                                      .white),
                                                        ),
                                                      ),
                                                    ),
                                                  ),
                                                ),
                                              ),
                                          ],
                                        ),
                                      ),
                                    ],
                                    const SizedBox(width: 4),
                                    const Text('TAP',
                                        style: TextStyle(
                                            color: Colors.white70,
                                            fontSize: 9)),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      IconButton(
                        icon: const Icon(LucideIcons.settings, color: Colors.white),
                        onPressed: (_streamStatus == 'LIVE' ||
                                _streamStatus == 'LIVE (RE-ATTACHED)' ||
                                _streamStatus == 'RECORDING' ||
                                _streamStatus == 'CONNECTING' ||
                                _streamStatus == 'RECONNECTING')
                            ? null
                            : _showSetupSheet,
                        tooltip: 'Broadcast settings',
                      ),
                    ],
                  ),
                ),
                if (!_isLive)
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 10),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.35),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: TextField(
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                          shadows: [Shadow(color: Colors.black87, blurRadius: 6)],
                        ),
                        textAlign: TextAlign.center,
                        decoration: const InputDecoration(
                          hintText: "Enter Broadcast Title",
                          hintStyle: TextStyle(color: Colors.white70),
                          border: InputBorder.none,
                        ),
                        onChanged: (v) => _streamTitle = v,
                        controller: _titleController,
                      ),
                    ),
                  ),
                if (!_isLive && (_verseRef != null || _logoUrl != null || _posterUrl != null))
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: Wrap(
                      spacing: 8,
                      alignment: WrapAlignment.center,
                      children: [
                        if (_verseRef != null)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                            decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(12)),
                            child: Text('📖 $_verseRef', style: const TextStyle(color: Colors.white, fontSize: 12)),
                          ),
                        if (_logoUrl != null)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                            decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(12)),
                            child: const Text('🏛 Church logo', style: TextStyle(color: Colors.white, fontSize: 12)),
                          ),
                        if (_posterUrl != null)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                            decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(12)),
                            child: const Text('🖼 Poster set', style: TextStyle(color: Colors.white, fontSize: 12)),
                          ),
                      ],
                    ),
                  ),
                  const Spacer(),
                  if (!_isLive) _buildIngestChooser(context),
                  Container(
                  padding: const EdgeInsets.only(bottom: 30, top: 20),
                  decoration: const BoxDecoration(
                    gradient: LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [Colors.transparent, Colors.black87]),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                        if (!_isLive)
                          _bottomAction(
                            LucideIcons.camera,
                            _videoDevices.length > 2
                                ? 'Camera'
                                : (_activeCameraLabel == 'Front camera'
                                    ? 'Rear'
                                    : 'Front'),
                            // One control that does the right thing either way:
                            // open the full picker when there is a choice to
                            // make, otherwise just flip front/back.
                            () => _videoDevices.length > 2
                                ? _showCameraPicker()
                                : _switchCamera(),
                            // Turn yellow when a USB/OTG camera or a second phone
                            // is attached, so it is obvious there is more to pick.
                            color: _videoDevices.length > 2
                                ? const Color(0xFFFFDA03)
                                : Colors.white,
                          )
                      else if (_fillPreview)
                        _bottomAction(
                          LucideIcons.maximize,
                          "Fit",
                          () => setState(() => _fillPreview = false),
                        )
                      else
                        _bottomAction(LucideIcons.maximize,
                            "Fill",
                            () => setState(() => _fillPreview = true)),
                      if (_isLive)
                        _bottomAction(LucideIcons.columns, "Overlay", _showOverlayControls,
                            color: Colors.amber),
                      if (_isLive)
                        _bottomAction(LucideIcons.monitor, "Projector", _openProjector),
                      GestureDetector(
                        onTap: _isLoading
              ? null
              : (_isLive
                  ? _stopStream
                  : (_recordOnlyMode ? _startRecordOnly : _startStream)),
                        child: Container(
                          width: 80,
                          height: 80,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(color: Colors.white, width: 4),
                          ),
                          child: Center(
                            child: Container(
                              width: _isLive ? 30 : 65,
                              height: _isLive ? 30 : 65,
                              decoration: BoxDecoration(
                                color: Colors.red,
                                borderRadius: BorderRadius.circular(_isLive ? 5 : 40),
                              ),
                            ),
                          ),
                        ),
                      ),
                      if (_isLive)
                        _bottomAction(LucideIcons.share2, "Share / QR", _showShareQr,
                            color: Colors.amber)
                      else
                        _bottomAction(LucideIcons.share, "Share", _shareStream,
                            color: Colors.amber),
                      ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
