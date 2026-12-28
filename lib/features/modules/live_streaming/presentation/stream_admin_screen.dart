import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:shimmer/shimmer.dart';
import 'package:go_router/go_router.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:church_on_app/core/services/unified_stream_service.dart';
import 'package:church_on_app/core/widgets/premium_toast.dart';
import 'package:church_on_app/features/modules/live_streaming/presentation/stream_projector_screen.dart';
import 'package:church_on_app/features/modules/live_streaming/presentation/widgets/existing_stream_dialog.dart';

/// Church admin streaming dashboard with trial limits
/// Shows usage, stream key, go live, and upgrade prompt
class StreamAdminScreen extends ConsumerStatefulWidget {
  final String tenantId;

  const StreamAdminScreen({super.key, required this.tenantId});

  @override
  ConsumerState<StreamAdminScreen> createState() => _StreamAdminScreenState();
}

class _StreamAdminScreenState extends ConsumerState<StreamAdminScreen> {
  String? _streamKey;
  String? _rtmpUrl;
  String? _hlsUrl;
  bool _loading = true;
  StreamingUsage? _usage;
  bool _isTrial = true;
  List<Map<String, dynamic>> _recordings = [];
  String? _archivingId;

  /// The stream this church currently has on air, if any. Drives the
  /// orphan-control panel so a leader can end a broadcast that outlived the
  /// app session that started it.
  Map<String, dynamic>? _activeStream;

  /// Whether Cloudflare reports real media on the active input. Null until the
  /// first probe, so the panel can distinguish "unknown" from "not connected".
  bool? _inputConnected;

  /// Stream id currently being stopped, so only that button shows a spinner.
  String? _stoppingId;

  Timer? _pollTimer;

  @override
  void initState() {
    super.initState();
    _loadConfig();
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  /// Re-poll while any recording is still queued/processing so the archive
  /// state updates on its own (and stops once nothing is working).
  void _schedulePoll() {
    _pollTimer?.cancel();
    final working = _recordings.any((r) {
      final s = (r['archive_status'] ?? 'none').toString();
      return s == 'queued' || s == 'processing' || s == 'archiving';
    });
    if (!working) return;
    _pollTimer = Timer(const Duration(seconds: 15), () {
      if (mounted) _loadConfig();
    });
  }

  Future<void> _loadConfig() async {
    try {
      // Load streaming usage (same gate the stream creation enforces)
      final usage = await ref
          .read(unifiedStreamServiceProvider)
          .getStreamingUsage(widget.tenantId);

      // Check if church is on trial
      final church = await Supabase.instance.client
          .from('churches')
          .select('subscription_status')
          .eq('id', widget.tenantId)
          .maybeSingle();

      // Active stream (only rows with status='live' are genuinely on air)
      final activeStream = await Supabase.instance.client
          .from('live_streams')
          .select('id, title, status, hls_url, cloudflare_stream_id, viewer_count, ingest_mode')
          .eq('church_id', widget.tenantId)
          .eq('status', 'live')
          .order('started_at', ascending: false)
          .limit(1)
          .maybeSingle();

      // Show newest stream's creds so OBS users have something concrete to paste
      final latestStream = activeStream ?? await Supabase.instance.client
          .from('live_streams')
          .select('id, title, status, hls_url, cloudflare_stream_id, viewer_count, ingest_mode')
          .eq('church_id', widget.tenantId)
          .order('created_at', ascending: false)
          .limit(1)
          .maybeSingle();

      String? streamKey;
      String? rtmpUrl;
      final latestId = latestStream?['id']?.toString();
      if (latestId != null) {
        try {
          final creds = await Supabase.instance.client.rpc(
            'get_my_stream_credentials',
            params: {'p_stream_id': latestId},
          );
          final credMap = creds is Map
              ? Map<String, dynamic>.from(creds)
              : <String, dynamic>{};
          if (credMap['ok'] == true) {
            streamKey = credMap['stream_key']?.toString();
            rtmpUrl = credMap['rtmp_url']?.toString();
          }
        } catch (e) {
          debugPrint('stream credentials RPC failed (non-fatal): $e');
        }
      }

      // Finished streams that have a Cloudflare recording to archive into R2.
      List<Map<String, dynamic>> recordings = [];
      try {
        final rows = await Supabase.instance.client
            .from('live_streams')
            .select(
                'id, title, created_at, archive_url, archive_status, archive_error, cloudflare_stream_id')
            .eq('church_id', widget.tenantId)
            .not('cloudflare_stream_id', 'is', null)
            .inFilter('status', ['ended', 'archived'])
            .order('created_at', ascending: false)
            .limit(20);
        recordings = (rows as List)
            .map((r) => Map<String, dynamic>.from(r as Map))
            .toList();
      } catch (e) {
        debugPrint('recordings load failed (non-fatal): $e');
      }

      setState(() {
        _streamKey = streamKey;
        _rtmpUrl = rtmpUrl;
        _hlsUrl = latestStream?['hls_url']?.toString();
        _usage = usage;
        _isTrial = church?['subscription_status'] == 'trial';
        _recordings = recordings;
        _activeStream = activeStream == null
            ? null
            : Map<String, dynamic>.from(activeStream as Map);
        _loading = false;
      });
      // Probe the live input once so the panel can say whether an encoder is
      // really publishing, not just whether a row exists.
      if (activeStream != null) {
        unawaited(_refreshInputState(
          Map<String, dynamic>.from(activeStream as Map),
        ));
      }
      _schedulePoll();
    } catch (e) {
      debugPrint('Failed to load stream config: $e');
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _archive(Map<String, dynamic> stream) async {
    final id = stream['id']?.toString();
    if (id == null || _archivingId != null) return;
    setState(() => _archivingId = id);
    try {
      final res = await ref
          .read(unifiedStreamServiceProvider)
          .archiveRecording(id);
      if (!mounted) return;
      if (res['success'] == true) {
        PremiumToast.showSuccess(context, 'Recording archived to R2');
      } else {
        PremiumToast.showError(
            context, res['error']?.toString() ?? 'Archive failed');
      }
      await _loadConfig();
    } catch (e) {
      if (mounted) PremiumToast.showError(context, 'Archive failed: $e');
    } finally {
      if (mounted) setState(() => _archivingId = null);
    }
  }

  /// Section header + body, matching the existing panel styling.
  Widget _section(String title, Widget child) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(LucideIcons.radio, size: 18, color: theme.primaryColor),
            const SizedBox(width: 8),
            Text(title,
                style:
                    const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
          ],
        ),
        const SizedBox(height: 10),
        child,
      ],
    );
  }

  Widget _buildRecordings() {
    if (_recordings.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(LucideIcons.archive, size: 18, color: theme.primaryColor),
            const SizedBox(width: 8),
            const Text('Recording Archive',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          'Keep a permanent master copy of every service recording, independent of normal retention.',
          style: TextStyle(color: theme.colorScheme.onSurface.withValues(alpha: 0.6), fontSize: 11),
        ),
        const SizedBox(height: 12),
        ..._recordings.map((s) {
          final status = (s['archive_status'] ?? 'none').toString();
          final busy = _archivingId == s['id'];
          final (color, label) = switch (status) {
            'ready' => (Colors.green, 'ARCHIVED'),
            'queued' => (Colors.orange, 'QUEUED'),
            'processing' => (Colors.orange, 'PROCESSING…'),
            'archiving' => (Colors.orange, 'ARCHIVING…'),
            'failed' => (Colors.red, 'FAILED'),
            _ => (Colors.grey, 'NOT ARCHIVED'),
          };
          return Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Row(
              children: [
                const Icon(LucideIcons.video, size: 18),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(s['title']?.toString() ?? 'Service',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontWeight: FontWeight.w700, fontSize: 13)),
                      Text(
                        '${s['created_at']?.toString().split('T').first ?? ''}'
                        '${(s['archive_error'] ?? '').toString().isNotEmpty ? ' · ${s['archive_error']}' : ''}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                            fontSize: 10,
                            color: theme.colorScheme.onSurface.withValues(alpha: 0.55)),
                      ),
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                      color: color.withValues(alpha: 0.15),
                      borderRadius: BorderRadius.circular(20)),
                  child: Text(label,
                      style: TextStyle(
                          fontSize: 8, fontWeight: FontWeight.w900, color: color)),
                ),
                const SizedBox(width: 6),
                if (status == 'ready' &&
                    (s['archive_url']?.toString().isNotEmpty ?? false))
                  IconButton(
                    tooltip: 'Play R2 archive',
                    onPressed: () => context.push('/live-player', extra: {
                      'streamUrl': s['archive_url'].toString(),
                      'streamId': s['id']?.toString(),
                      'title': s['title']?.toString() ?? 'Service Replay',
                    }),
                    icon: const Icon(Icons.play_circle_fill, size: 20, color: Colors.red),
                  ),
                if (status != 'ready')
                  IconButton(
                    tooltip: 'Archive to R2',
                    onPressed: busy ? null : () => _archive(s),
                    icon: busy
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(LucideIcons.uploadCloud, size: 18),
                  ),
              ],
            ),
          );
        }),
        const SizedBox(height: 24),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return Scaffold(
        appBar: AppBar(title: Text('Streaming Dashboard')),
        body: Shimmer.fromColors(
          baseColor: Colors.grey[300]!,
          highlightColor: Colors.grey[100]!,
          child: const Center(child: CircularProgressIndicator()),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: Text('Streaming Dashboard'),
      ),
      body: ListView(
        padding: EdgeInsets.all(16),
        children: [
          // Usage meter (trial only)
          if (_isTrial) _buildUsageMeter(),
          if (_isTrial) SizedBox(height: 16),

          // Trial banner
          if (_isTrial) _buildTrialBanner(),

          // How it works
          _buildHowItWorks(),
          SizedBox(height: 24),

          // Stream Key
          _buildStreamKeySection(),
          SizedBox(height: 16),

          // RTMP URL
          _buildRTMPSection(),
          SizedBox(height: 24),

          // Projector / share / encoder guidance
          _buildSecondScreenCard(),
          SizedBox(height: 24),

          // Go live button (respects limits)
          _buildGoLiveButton(),
          SizedBox(height: 16),

          // Schedule stream
          _buildScheduleButton(),
          SizedBox(height: 24),

          // Orphans / on-air control: lets a leader stop a broadcast that is
          // still running after they left the app. See [_buildOnAirControl].
          _buildOnAirControl(),
          SizedBox(height: 24),

          // Recording archive (Cloudflare Stream -> R2)
          _buildRecordings(),

          // Tips
          _buildTips(),
        ],
      ),
    );
  }

  /// On-air control panel.
  ///
  /// This exists because a broadcast can outlive the app that started it: with
  /// OBS/RTMPS the encoder keeps publishing to the Cloudflare input even if the
  /// leader closes the app, backgrounds it, or Android kills the process. The
  /// studio previously force-ended the row in `dispose()`, which made the state
  /// a lie — viewers saw the stream die while the congregation was still
  /// watching, and the leader lost the stream id. So the row now stays live
  /// (server decides based on real encoder state) and the leader needs a way to
  /// come back and shut it down.
  ///
  /// The studio re-attaches and restores STOP for the common case. This panel
  /// is the recovery path for the rest: a leader who does not have the studio
  /// open, or a stream whose owner is unavailable.
  Widget _buildOnAirControl() {
    final live = _activeStream;
    if (live == null) {
      return _section(
        'On air',
        Card(
          child: ListTile(
            leading: Icon(Icons.circle_outlined, color: Colors.grey),
            title: const Text('Nothing is live right now'),
            subtitle: const Text(
              'A broadcast that keeps running after you close the app can be '
              'stopped here.',
            ),
          ),
        ),
      );
    }

    final id = live['id']?.toString() ?? '';
    final connected = _inputConnected ?? false;
    final viewers = (live['viewer_count'] as num?)?.toInt() ?? 0;
    final ingest = live['ingest_mode']?.toString() ?? 'rtmps';

    return _section(
      'On air',
      Card(
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: connected ? Colors.red : Colors.orange,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      live['title']?.toString() ?? 'Live service',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  Text(
                    connected ? '$viewers watching' : 'encoder not connected',
                    style: const TextStyle(fontSize: 11),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                connected
                    ? 'This service is genuinely on air. If you closed the app, '
                        'your encoder kept publishing — press Stop to end it for '
                        'everyone.'
                    : 'The input is armed but no encoder is publishing. Stop it '
                        'to clear the slot for the next service.',
                style: const TextStyle(fontSize: 12),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: id.isEmpty
                          ? null
                          : () => _refreshInputState(live),
                      icon: const Icon(Icons.refresh, size: 16),
                      label: const Text('Refresh'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton.icon(
                      style: FilledButton.styleFrom(
                        backgroundColor: Colors.red.shade700,
                      ),
                      onPressed: (id.isEmpty || _stoppingId != null)
                          ? null
                          : () => _forceStop(live),
                      icon: _stoppingId == id
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2, color: Colors.white),
                            )
                          : const Icon(Icons.stop_circle, size: 18),
                      label: Text(_stoppingId == id ? 'STOPPING' : 'STOP'),
                    ),
                  ),
                ],
              ),
              if (ingest == 'whip') ...[
                const SizedBox(height: 8),
                const Text(
                  'Phone-camera broadcasts are live-only and are never '
                  'recorded, so stopping one yields no replay. Use RECORD ONLY '
                  'or OBS if you need the service saved.',
                  style: TextStyle(fontSize: 11),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// Stops a broadcast the leader is no longer sitting in front of.
  ///
  /// Reuses [UnifiedStreamService.endStream], which is the same path the studio
  /// STOP button uses: it records the minutes used, marks the row ended, kicks
  /// off the archive, and disables the Cloudflare input (archive BEFORE
  /// disable, or the recording is lost).
  Future<void> _forceStop(Map<String, dynamic> stream) async {
    final id = stream['id']?.toString();
    if (id == null || id.isEmpty) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Stop this broadcast?'),
        content: const Text(
          'Everyone watching will be disconnected and the stream will end for '
          'good. This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red.shade700),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Stop broadcast'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    setState(() => _stoppingId = id);
    try {
      await UnifiedStreamService(Supabase.instance.client).endStream(id);
      try {
        await Supabase.instance.client.from('church_live_status').upsert({
          'church_id': widget.tenantId,
          'is_live': false,
          'updated_at': DateTime.now().toIso8601String(),
        }, onConflict: 'church_id');
      } catch (_) {}
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Broadcast stopped')),
      );
      _loadConfig();
    } catch (e) {
      debugPrint('force stop failed: $e');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not stop the broadcast: $e')),
      );
    } finally {
      if (mounted) setState(() => _stoppingId = null);
    }
  }

  Future<void> _refreshInputState(Map<String, dynamic> stream) async {
    final cfId = stream['cloudflare_stream_id']?.toString();
    final streamId = stream['id']?.toString();
    if (cfId == null || cfId.isEmpty) return;
    final input =
        await UnifiedStreamService(Supabase.instance.client).getLiveInputState(cfId, streamId: streamId);
    if (!mounted) return;
    setState(() => _inputConnected = input?.connected ?? false);
  }

  Widget _buildUsageMeter() {
    final usage = _usage ?? StreamingUsage(tenantId: widget.tenantId);
    final percentage = usage.minutesPercent * 100;
    final remaining = usage.minutesRemaining;

    return Container(
      padding: EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: usage.canStream
              ? [Colors.green.shade100, Colors.green.shade200]
              : [Colors.red[50]!, Colors.orange[50]!],
        ),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                usage.canStream ? Icons.timer : Icons.timer_off,
                color: usage.canStream ? Colors.green : Colors.red,
              ),
              SizedBox(width: 8),
              Text(
                'Weekly Streaming Usage',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
              ),
            ],
          ),
          SizedBox(height: 12),
          // Progress bar
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: LinearProgressIndicator(
              value: percentage / 100,
              backgroundColor: Colors.grey[200],
              valueColor: AlwaysStoppedAnimation<Color>(
                usage.canStream ? Colors.green : Colors.red,
              ),
              minHeight: 12,
            ),
          ),
          SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                '${usage.minutesUsed} / ${usage.unlimited ? "∞" : usage.minutesLimit} min used',
                style: TextStyle(
                  color: usage.canStream ? Colors.green[800] : Colors.red[800],
                  fontWeight: FontWeight.w500,
                ),
              ),
              Text(
                usage.unlimited
                    ? 'Unlimited'
                    : '$remaining min remaining',
                style: TextStyle(
                  color: usage.canStream ? Colors.green[800] : Colors.red[800],
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
          if (!usage.canStream) ...[
            SizedBox(height: 8),
            Text(
              'Weekly limit reached. Upgrade for unlimited streaming.',
              style: TextStyle(color: Colors.red[800], fontSize: 13),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildTrialBanner() {
    return Container(
      padding: EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.amber[50],
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.amber[200]!),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.star, color: Colors.amber),
              SizedBox(width: 8),
              Text(
                'Free Trial',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
              ),
            ],
          ),
          SizedBox(height: 8),
          Text(
            'Your church is on a 14-day free trial with:',
            style: TextStyle(fontSize: 13),
          ),
          SizedBox(height: 4),
          _buildLimitRow('10 minutes streaming per week', true),
          _buildLimitRow('25 viewers max', true),
          _buildLimitRow('7-day recording storage', true),
          _buildLimitRow('Unlimited streaming', false),
          _buildLimitRow('Permanent recordings', false),
          SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: ElevatedButton(
              onPressed: () => _showUpgradeSheet(),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.amber,
                foregroundColor: Colors.white,
              ),
              child: const Text('Upgrade Plan'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLimitRow(String text, bool included) {
    return Padding(
      padding: EdgeInsets.only(bottom: 4),
      child: Row(
        children: [
          Icon(
            included ? Icons.check_circle : Icons.lock,
            size: 16,
            color: included ? Colors.green : Colors.grey,
          ),
          SizedBox(width: 8),
          Text(
            text,
            style: TextStyle(
              fontSize: 13,
              color: included ? Colors.black87 : Colors.grey,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHowItWorks() {
    return Container(
      padding: EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [Theme.of(context).primaryColor.withValues(alpha: 0.1), Theme.of(context).primaryColor.withValues(alpha: 0.05)],
        ),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.info_outline, color: Theme.of(context).primaryColor),
              SizedBox(width: 8),
              Text(
                'How to Stream',
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
              ),
            ],
          ),
          SizedBox(height: 12),
          _Step(number: '1', text: 'Use the Church On App, or any RTMP source (OBS, Wirecast, vMix or a drone)'),
          _Step(number: '2', text: 'Enter the RTMP URL and Stream Key below'),
          _Step(number: '3', text: 'Click "Start Streaming" in OBS or "Go Live" in the app'),
          _Step(number: '4', text: 'Your stream appears in the Church On App automatically'),
        ],
      ),
    );
  }

  Widget _buildStreamKeySection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Stream Key',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
        ),
        SizedBox(height: 8),
        if ((_streamKey ?? '').isEmpty && (_rtmpUrl ?? '').isEmpty)
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: Theme.of(context).primaryColor.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              children: [
                Icon(LucideIcons.info, size: 16, color: Theme.of(context).primaryColor),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'No active broadcast yet. Press "Go Live Now" to create a fresh '
                    'stream key, or use the phone studio.',
                    style: TextStyle(fontSize: 12),
                  ),
                ),
              ],
            ),
          ),
        Container(
          padding: EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.grey[100],
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  _streamKey ?? '',
                  style: TextStyle(fontFamily: 'monospace', fontSize: 14),
                ),
              ),
              IconButton(
                icon: Icon(Icons.copy),
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: _streamKey ?? ''));
                  PremiumToast.showSuccess(context, 'Stream key copied!');
                },
              ),
              IconButton(
                icon: Icon(Icons.refresh),
                onPressed: _regenerateKey,
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        ElevatedButton.icon(
          onPressed: () {
            final obsConfig = "Server: ${_rtmpUrl ?? ''}\nStream Key: ${_streamKey ?? ''}";
            Clipboard.setData(ClipboardData(text: obsConfig));
            PremiumToast.showSuccess(context, "Copied OBS Server & Stream Key!");
          },
          icon: const Icon(Icons.content_copy, color: Colors.white, size: 18),
          label: const Text("COPY ALL FOR OBS STUDIO", style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.amber.shade800,
            minimumSize: const Size(double.infinity, 48),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
          ),
        ),
      ],
    );
  }

  Widget _buildRTMPSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'RTMP Server URL',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
        ),
        SizedBox(height: 8),
        Container(
          padding: EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: Colors.grey[100],
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  _rtmpUrl ?? '',
                  style: TextStyle(fontFamily: 'monospace', fontSize: 14),
                ),
              ),
              IconButton(
                icon: Icon(Icons.copy),
                onPressed: () {
                  Clipboard.setData(ClipboardData(text: _rtmpUrl ?? ''));
                  PremiumToast.showSuccess(context, 'RTMP URL copied!');
                },
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildSecondScreenCard() {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: theme.colorScheme.primary.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(LucideIcons.cast, color: theme.colorScheme.primary, size: 18),
              const SizedBox(width: 8),
              const Text('Projector, TV & encoders',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'Throw the service to a projector or TV, share a QR link, or connect any '
            'RTMP source — OBS, Wirecast, vMix, a drone controller or a hardware encoder.',
            style: TextStyle(
                fontSize: 12, color: theme.colorScheme.onSurface.withValues(alpha: 0.7)),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _openProjector,
                  icon: const Icon(LucideIcons.monitor, size: 16),
                  label: const Text('PROJECTOR'),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _showShareQr,
                  icon: const Icon(LucideIcons.share2, size: 16),
                  label: const Text('SHARE / QR'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  void _openProjector() {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => StreamProjectorScreen(
          title: 'Live Service',
          hlsUrl: _hlsUrl,
        ),
      ),
    );
  }

  void _showShareQr() {
    const link = 'https://churchonapp.carpsosolutions.store/live-streaming';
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
            const Text(link,
                style: TextStyle(fontSize: 12, fontFamily: 'monospace')),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: () async {
                await Clipboard.setData(const ClipboardData(text: link));
                if (ctx.mounted) Navigator.pop(ctx);
                if (mounted) PremiumToast.showSuccess(context, 'Live link copied');
              },
              icon: const Icon(LucideIcons.copy, size: 16),
              label: const Text('COPY LINK'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildGoLiveButton() {
    final canStream = _usage?.canStream ?? true;

    return SizedBox(
      width: double.infinity,
      height: 56,
      child: ElevatedButton.icon(
        onPressed: canStream ? _startStream : () => _showUpgradeSheet(),
        icon: Icon(
          canStream ? Icons.play_arrow : Icons.lock,
          size: 28,
        ),
        label: Text(
          canStream ? 'Go Live Now' : 'Upgrade to Go Live',
          style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
        ),
        style: ElevatedButton.styleFrom(
          backgroundColor: canStream ? Colors.red : Colors.grey,
          foregroundColor: Colors.white,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
    );
  }

  Widget _buildScheduleButton() {
    final canStream = _usage?.canStream ?? true;

    return SizedBox(
      width: double.infinity,
      height: 56,
      child: OutlinedButton.icon(
        onPressed: canStream ? _scheduleStream : null,
        icon: Icon(Icons.schedule),
        label: Text('Schedule a Stream'),
        style: OutlinedButton.styleFrom(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      ),
    );
  }

  Widget _buildTips() {
    return Container(
      padding: EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.amber[50],
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.lightbulb, color: Colors.amber),
              SizedBox(width: 8),
              Text(
                'Streaming Tips',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
            ],
          ),
          SizedBox(height: 8),
          Text(
            '• Use a stable WiFi connection for best quality\n'
            '• 360p is the default (mobile-first); 480p for paid plans\n'
            '• Test your stream before going live\n'
            '• Keep the app open during the entire service\n'
            '• The app adapts quality to each viewer\'s speed',
            style: TextStyle(fontSize: 13, color: Colors.grey[700]),
          ),
        ],
      ),
    );
  }

  void _regenerateKey() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('Regenerate Stream Key?'),
        content: Text('This will invalidate your current stream key. Update it in OBS.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(context, true), child: Text('Regenerate')),
        ],
      ),
    );

    if (confirm != true) return;

    // Cloudflare provisions the RTMP key per live input — there is no
    // per-church key stored to regenerate. Starting a new stream creates a
    // fresh RTMP URL + key pair (previously this UPDATE hit a non-existent
    // church_stream_config.stream_key column and always failed 42703).
    if (mounted) {
      PremiumToast.showSuccess(
        context,
        'A fresh stream key is created every time you go live. '
        'Press "Go Live Now" to generate one.',
      );
    }
  }

  void _startStream() async {
    // ONE active stream per church: if another broadcast is already live for
    // this church, offer to stop it (ends the row + stops its CF input) first.
    final proceed =
        await confirmReplaceActiveStream(context, ref, widget.tenantId);
    if (!proceed || !mounted) return;

    final titleController = TextEditingController(text: 'Sunday Service');

    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Go Live'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: titleController,
              decoration: const InputDecoration(
                labelText: 'Stream Title',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 16),
            const Text('Stream Key', style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 4),
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.grey[100],
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _streamKey ?? '',
                      style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.copy, size: 18),
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: _streamKey ?? ''));
                      PremiumToast.showSuccess(ctx, 'Copied!');
                    },
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            const Text('RTMP URL', style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 4),
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.grey[100],
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      _rtmpUrl ?? '',
                      style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.copy, size: 18),
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: _rtmpUrl ?? ''));
                      PremiumToast.showSuccess(ctx, 'Copied!');
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          TextButton.icon(
            onPressed: () async {
              final title = titleController.text.trim();
              Navigator.pop(ctx);
              if (title.isEmpty) return;
              try {
                final streamResult = await ref
                    .read(unifiedStreamServiceProvider)
                    .createLiveStream(
                      tenantId: widget.tenantId,
                      title: title,
                    );
                if (!ctx.mounted) return;
                _showObsCredentialsDialog(ctx, streamResult);
              } catch (e) {
                debugPrint('Start OBS stream failed: $e');
                if (ctx.mounted) {
                  PremiumToast.showError(ctx, 'Could not start stream: $e');
                }
              }
            },
            icon: const Icon(Icons.videocam, size: 18),
            label: const Text('Start with OBS'),
          ),
          ElevatedButton.icon(
            onPressed: () {
              Navigator.pop(ctx);
              if (titleController.text.trim().isEmpty) return;
              context.push('/live-studio', extra: {'tenantId': widget.tenantId, 'streamTitle': titleController.text.trim()});
            },
            icon: const Icon(Icons.camera_alt, size: 18),
            label: const Text('Start Studio Stream'),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.red,
              foregroundColor: Colors.white,
            ),
          ),
        ],
      ),
    );
  }

  void _showObsCredentialsDialog(
    BuildContext dialogContext,
    StreamResult streamResult,
  ) {
    showDialog(
      context: dialogContext,
      builder: (ctx) => AlertDialog(
        title: const Text('Paste these in OBS'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Your stream is live. Open OBS → Settings → Stream, set Service to '
              'Custom and enter the credentials below, then Start Streaming.',
              style: TextStyle(fontSize: 13),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFFFFF8E1),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: const Color(0xFFFFE082)),
              ),
              child: const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Recommended for best quality (360p/480p mobile-first):',
                      style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
                  SizedBox(height: 4),
                  Text(
                    '• Output resolution: 1920 × 1080\n'
                    '• Video bitrate: 6000 Kbps (CBR)\n'
                    '• Keyframe interval: 2 s\n'
                    '• Encoder: x264 / NVENC / QuickSync\n'
                    'Your stream is automatically converted into an adaptive '
                    'stream so every viewer gets the best quality their connection allows.',
                    style: TextStyle(fontSize: 11.5, height: 1.4),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            const Text('RTMP URL', style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 4),
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.grey[100],
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      streamResult.rtmpUrl,
                      style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.copy, size: 18),
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: streamResult.rtmpUrl));
                      PremiumToast.showSuccess(ctx, 'Copied!');
                    },
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            const Text('Stream Key', style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 4),
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.grey[100],
                borderRadius: BorderRadius.circular(8),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      streamResult.streamKey,
                      style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.copy, size: 18),
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: streamResult.streamKey));
                      PremiumToast.showSuccess(ctx, 'Copied!');
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  void _scheduleStream() async {
    final titleController = TextEditingController();
    DateTime selectedDate = DateTime.now().add(Duration(days: 1));
    TimeOfDay selectedTime = TimeOfDay(hour: 9, minute: 0);

    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text('Schedule a Stream'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: titleController,
                decoration: InputDecoration(
                  hintText: 'Stream title',
                  border: OutlineInputBorder(),
                ),
              ),
              SizedBox(height: 16),
              ListTile(
                leading: Icon(Icons.calendar_today),
                title: Text('Date'),
                subtitle: Text('${selectedDate.day}/${selectedDate.month}/${selectedDate.year}'),
                onTap: () async {
                  final date = await showDatePicker(
                    context: context,
                    initialDate: selectedDate,
                    firstDate: DateTime.now(),
                    lastDate: DateTime.now().add(Duration(days: 90)),
                  );
                  if (date != null) setDialogState(() => selectedDate = date);
                },
              ),
              ListTile(
                leading: Icon(Icons.access_time),
                title: Text('Time'),
                subtitle: Text(selectedTime.format(context)),
                onTap: () async {
                  final time = await showTimePicker(
                    context: context,
                    initialTime: selectedTime,
                  );
                  if (time != null) setDialogState(() => selectedTime = time);
                },
              ),
            ],
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: Text('Cancel')),
            TextButton(
              onPressed: () {
                final scheduledAt = DateTime(
                  selectedDate.year,
                  selectedDate.month,
                  selectedDate.day,
                  selectedTime.hour,
                  selectedTime.minute,
                );
                Navigator.pop(context, {
                  'title': titleController.text,
                  'scheduledAt': scheduledAt,
                });
              },
              child: Text('Schedule'),
            ),
          ],
        ),
      ),
    );

    if (result == null) return;

    try {
      final streamResult = await ref
          .read(unifiedStreamServiceProvider)
          .createLiveStream(
            tenantId: widget.tenantId,
            title: result['title'],
            scheduledAt: result['scheduledAt'],
          );

      if (!mounted) return;
      _showObsCredentialsDialog(context, streamResult);
    } catch (e) {
      debugPrint('Schedule stream failed: $e');
      if (mounted) {
        PremiumToast.showError(context, 'Could not schedule stream: $e');
      }
    }
  }

  void _showUpgradeSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => Container(
        height: MediaQuery.of(context).size.height * 0.5,
        decoration: BoxDecoration(
          color: Theme.of(context).scaffoldBackgroundColor,
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: Column(
          children: [
            Container(
              margin: EdgeInsets.only(top: 12),
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.grey[400],
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Expanded(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.workspace_premium, size: 48, color: Colors.amber),
                    SizedBox(height: 16),
                    Text(
                      'Unlock Unlimited Streaming',
                      style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
                    ),
                    SizedBox(height: 8),
                    Text(
                      'Upgrade your church to stream unlimited hours, reach unlimited viewers, and keep recordings forever.',
                      style: TextStyle(color: Colors.grey[600]),
                    ),
                    Spacer(),
                    _UpgradeFeature('Unlimited streaming minutes', Icons.all_inclusive),
                    _UpgradeFeature('Unlimited concurrent viewers', Icons.people),
                    _UpgradeFeature('Permanent recording storage', Icons.cloud_done),
                    _UpgradeFeature('Multi-camera support', Icons.videocam),
                    _UpgradeFeature('Custom branding', Icons.palette),
                    SizedBox(height: 16),
                    SizedBox(
                      width: double.infinity,
                      height: 50,
                      child: ElevatedButton(
                        onPressed: () => Navigator.pop(context),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.amber,
                          foregroundColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        child: const Text('Upgrade Plan'),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Step extends StatelessWidget {
  final String number;
  final String text;

  const _Step({required this.number, required this.text});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 24,
            height: 24,
            decoration: BoxDecoration(
              color: Theme.of(context).primaryColor,
              shape: BoxShape.circle,
            ),
            child: Center(
              child: Text(
                number,
                style: TextStyle(color: Colors.black, fontSize: 12, fontWeight: FontWeight.bold),
              ),
            ),
          ),
          SizedBox(width: 12),
          Expanded(
            child: Text(text, style: TextStyle(fontSize: 14)),
          ),
        ],
      ),
    );
  }
}

class _UpgradeFeature extends StatelessWidget {
  final String text;
  final IconData icon;

  const _UpgradeFeature(this.text, this.icon);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          Icon(icon, color: Colors.green, size: 20),
          SizedBox(width: 12),
          Text(text, style: TextStyle(fontSize: 15)),
        ],
      ),
    );
  }
}
