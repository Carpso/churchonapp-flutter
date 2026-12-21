import 'dart:async';
import 'package:flutter/material.dart';
import 'package:shimmer/shimmer.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:church_on_app/core/providers/profile_provider.dart';
import 'package:church_on_app/core/widgets/branded_stream_poster.dart';
import 'package:go_router/go_router.dart';
import 'package:church_on_app/features/modules/live_streaming/data/live_stream_service.dart';
import 'package:church_on_app/features/modules/live_streaming/data/stream_library_service.dart';
import 'package:church_on_app/features/modules/live_streaming/presentation/widgets/stream_reminder_bell.dart';
import 'package:church_on_app/core/services/unified_stream_service.dart';
import 'package:church_on_app/features/media/presentation/transcript_status_chip.dart';

class LiveStreamingScreen extends ConsumerWidget {
  const LiveStreamingScreen({super.key, this.initialChurchId});

  /// When set (a shared `?tenant=<id>` link), the screen goes straight to that
  /// church's broadcast instead of showing the platform-wide list.
  final String? initialChurchId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final initial = initialChurchId;
    if (initial != null && initial.isNotEmpty) {
      // A per-church share link must land on that church's service, not on a
      // list the member then has to search.
      return _ChurchLiveGate(churchId: initial);
    }
    final activeStreamsAsync = ref.watch(activeStreamsProvider);
    final upcomingStreamsAsync = ref.watch(upcomingStreamsProvider);
    final recentAsync = ref.watch(recentRecordingsProvider);
    final profile = ref.watch(profileProvider).value;
    final isLeader = profile?.isLeadershipTeam == true || profile?.isSuperadmin == true;
    // The member's own church — its service is pinned above every other
    // church's in each section (the list itself is platform-wide by RLS).
    final myTenantId = profile?.tenantId;

    return Scaffold(
      appBar: AppBar(
        title: Row(
          children: [
            Container(
              width: 10,
              height: 10,
              decoration: const BoxDecoration(color: Colors.red, shape: BoxShape.circle),
            ),
            const SizedBox(width: 8),
            const Text('Live Streaming'),
          ],
        ),
        actions: [
          // The plan every tenant church buys, in plain numbers.
          IconButton(
            tooltip: 'Streaming plan',
            icon: const Icon(LucideIcons.crown, size: 20),
            onPressed: () => context.push('/streaming-plan'),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(activeStreamsProvider);
          ref.invalidate(upcomingStreamsProvider);
          ref.invalidate(recentRecordingsProvider);
        },
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            if (isLeader)
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  gradient: const LinearGradient(colors: [Color(0xFFD32F2F), Color(0xFFFF6D00)]),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Row(
                      children: [
                        Icon(Icons.videocam, color: Colors.white, size: 24),
                        SizedBox(width: 10),
                        Text("Leader Studio", style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16)),
                      ],
                    ),
                    const SizedBox(height: 6),
                    const Text("Stream live church service directly from your phone.", style: TextStyle(color: Colors.white70, fontSize: 12)),
                    const SizedBox(height: 14),
                    ElevatedButton.icon(
                      onPressed: () {
                        final tid = profile?.tenantId ?? '';
                        context.push('/live-studio', extra: {'tenantId': tid, 'streamTitle': "${profile?.name ?? 'Pastor'}'s Live Service"});
                      },
                      icon: const Icon(Icons.camera_front, color: Colors.red, size: 18),
                      label: const Text("START CAMERA STREAM", style: TextStyle(color: Colors.red, fontWeight: FontWeight.bold, fontSize: 12)),
                      style: ElevatedButton.styleFrom(backgroundColor: Colors.white, minimumSize: const Size(double.infinity, 45), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
                    ),
                  ],
                ),
              ),
            if (isLeader) const SizedBox(height: 16),
            activeStreamsAsync.when(
              data: (streams) => _activeSection(context, streams, myTenantId, isLeader),
              loading: () => Shimmer.fromColors(
                baseColor: Colors.grey.shade300,
                highlightColor: Colors.grey.shade100,
                child: Column(
                  children: [
                    Container(height: 20, width: 100, decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(4))),
                    const SizedBox(height: 12),
                    ...List.generate(2, (_) => Container(height: 80, margin: const EdgeInsets.only(bottom: 12), decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12)))),
                  ],
                ),
              ),
              error: (e, _) => Center(child: Text('Error: $e')),
            ),
            const SizedBox(height: 24),
            upcomingStreamsAsync.when(
              data: (streams) =>
                  _upcomingSection(context, ref, streams, isLeader, myTenantId),
              loading: () => Shimmer.fromColors(
                baseColor: Colors.grey.shade300,
                highlightColor: Colors.grey.shade100,
                child: Column(
                  children: [
                    Container(height: 20, width: 100, decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(4))),
                    const SizedBox(height: 12),
                    ...List.generate(2, (_) => Container(height: 80, margin: const EdgeInsets.only(bottom: 12), decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12)))),
                  ],
                ),
              ),
              error: (e, _) => Center(child: Text('Error: $e')),
            ),
            const SizedBox(height: 24),
            recentAsync.when(
              data: (streams) =>
                  _replaySection(context, ref, streams, isLeader, myTenantId),
              loading: () => const SizedBox.shrink(),
              error: (_, __) => const SizedBox.shrink(),
            ),
            const SizedBox(height: 24),
            // The member's own library, newest first (bookmark on any replay).
            ref.watch(savedStreamsProvider).maybeWhen(
                  data: (saved) => saved.isEmpty
                      ? const SizedBox.shrink()
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(LucideIcons.bookmark,
                                    size: 16,
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurface
                                        .withValues(alpha: 0.7)),
                                const SizedBox(width: 6),
                                const Text('SAVED',
                                    style: TextStyle(
                                        fontSize: 14,
                                        fontWeight: FontWeight.bold)),
                              ],
                            ),
                            const SizedBox(height: 10),
                            ...saved.map((s) =>
                                _replayTile(context, ref, s, isLeader)),
                          ],
                        ),
                  orElse: () => const SizedBox.shrink(),
                ),
          ],
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Sections — the member's own church is always pinned first
  // ---------------------------------------------------------------------------

  /// The church BROADCASTING a row.
  ///
  /// The join returns `{id,name}` from `tenants` (streaming rows are keyed by
  /// the tenancy id). `churches` is still accepted so an older row shape keeps
  /// rendering a name instead of "Church".
  String? _churchName(Map<String, dynamic> stream) {
    final c = stream['tenants'] ?? stream['churches'];
    if (c is Map) {
      final name = c['name']?.toString();
      if (name != null && name.trim().isNotEmpty) return name.trim();
    } else if (c is List && c.isNotEmpty) {
      final first = c.first;
      if (first is Map) {
        final name = first['name']?.toString();
        if (name != null && name.trim().isNotEmpty) return name.trim();
      }
    }
    return null;
  }

  bool _isMyChurch(Map<String, dynamic> stream, String? myTenantId) {
    if (myTenantId == null || myTenantId.isEmpty) return false;
    return stream['church_id']?.toString() == myTenantId;
  }

  Widget _sectionHeader(
    BuildContext context,
    String label, {
    IconData? icon,
    Color? color,
    String? subtitle,
  }) {
    final c = color ?? const Color(0xFF64748B);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            if (icon != null) ...[
              Icon(icon, size: 15, color: c),
              const SizedBox(width: 6),
            ],
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.6,
                    color: c),
              ),
            ),
          ],
        ),
        if (subtitle != null) ...[
          const SizedBox(height: 3),
          Text(
            subtitle,
            style: TextStyle(
                fontSize: 11,
                color: Theme.of(context)
                    .colorScheme
                    .onSurface
                    .withValues(alpha: 0.55)),
          ),
        ],
      ],
    );
  }

  Widget _activeSection(
    BuildContext context,
    List<Map<String, dynamic>> streams,
    String? myTenantId,
    bool isLeader,
  ) {
    if (streams.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 18),
        child: Column(
          children: [
            Icon(LucideIcons.radio,
                size: 26,
                color: Theme.of(context)
                    .colorScheme
                    .onSurface
                    .withValues(alpha: 0.3)),
            const SizedBox(height: 8),
            Text(
              myTenantId == null
                  ? "No live streams right now"
                  : "No live streams right now\nYour church will appear here the moment it goes live",
              textAlign: TextAlign.center,
              style: TextStyle(
                  color: Theme.of(context)
                      .colorScheme
                      .onSurface
                      .withValues(alpha: 0.55),
                  fontSize: 12),
            ),
          ],
        ),
      );
    }

    final mine = streams.where((s) => _isMyChurch(s, myTenantId)).toList();
    final others = streams.where((s) => !_isMyChurch(s, myTenantId)).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (mine.isNotEmpty) ...[
          _sectionHeader(
            context,
            'MY CHURCH · LIVE NOW',
            icon: LucideIcons.church,
            color: const Color(0xFFD32F2F),
            subtitle: 'Your church is streaming right now',
          ),
          const SizedBox(height: 10),
          ...mine.map((stream) =>
              _streamTile(context, stream, mine: true, isLeader: isLeader)),
          if (others.isNotEmpty) const SizedBox(height: 20),
        ],
        if (others.isNotEmpty) ...[
          _sectionHeader(
            context,
            mine.isEmpty ? 'LIVE NOW' : 'OTHER CHURCHES · LIVE NOW',
            icon: LucideIcons.radio,
            color: mine.isEmpty ? const Color(0xFFD32F2F) : null,
          ),
          const SizedBox(height: 10),
          ...others.map((stream) => _streamTile(context, stream)),
        ],
      ],
    );
  }

  Widget _upcomingSection(
    BuildContext context,
    WidgetRef ref,
    List<Map<String, dynamic>> streams,
    bool isLeader,
    String? myTenantId,
  ) {
    if (streams.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 18),
        child: Center(
          child: Text(
            "No upcoming streams",
            style: TextStyle(
                color: Theme.of(context)
                    .colorScheme
                    .onSurface
                    .withValues(alpha: 0.55),
                fontSize: 12),
          ),
        ),
      );
    }

    final mine = streams.where((s) => _isMyChurch(s, myTenantId)).toList();
    final others = streams.where((s) => !_isMyChurch(s, myTenantId)).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (mine.isNotEmpty) ...[
          _sectionHeader(
            context,
            'MY CHURCH · UPCOMING',
            icon: LucideIcons.calendarClock,
            color: const Color(0xFFD32F2F),
          ),
          const SizedBox(height: 10),
          ...mine.map(
              (stream) => _upcomingTile(context, ref, stream, isLeader, mine: true)),
          if (others.isNotEmpty) const SizedBox(height: 20),
        ],
        if (others.isNotEmpty) ...[
          _sectionHeader(
            context,
            mine.isEmpty ? 'UPCOMING' : 'OTHER CHURCHES · UPCOMING',
            icon: LucideIcons.calendarClock,
          ),
          const SizedBox(height: 10),
          ...others.map((stream) => _upcomingTile(context, ref, stream, isLeader)),
        ],
      ],
    );
  }

  Widget _replaySection(
    BuildContext context,
    WidgetRef ref,
    List<Map<String, dynamic>> streams,
    bool isLeader,
    String? myTenantId,
  ) {
    if (streams.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    // Own-church replays first; the rest keep their recency order.
    final ordered = [
      ...streams.where((s) => _isMyChurch(s, myTenantId)),
      ...streams.where((s) => !_isMyChurch(s, myTenantId)),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(LucideIcons.history, size: 16, color: theme.colorScheme.onSurface.withValues(alpha: 0.7)),
            const SizedBox(width: 6),
            const Text('RECENT SERVICES', style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold)),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          'Saved replays (archived to Church On storage — playable any time).',
          style: TextStyle(fontSize: 11, color: theme.colorScheme.onSurface.withValues(alpha: 0.55)),
        ),
        const SizedBox(height: 12),
        ...ordered.map((stream) => _replayTile(context, ref, stream, isLeader)),
      ],
    );
  }

  Widget _audioOnlyBadge() => Container(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
        decoration: BoxDecoration(
          color: Colors.black.withValues(alpha: 0.7),
          borderRadius: BorderRadius.circular(6),
        ),
        child: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(LucideIcons.mic, size: 10, color: Colors.white),
            SizedBox(width: 3),
            Text('AUDIO',
                style: TextStyle(color: Colors.white, fontSize: 8, fontWeight: FontWeight.w900, letterSpacing: 0.5)),
          ],
        ),
      );

  Widget _thumb(Map<String, dynamic> stream) {
    final isAudioOnly = stream['is_audio_only'] == true;
    // Branded default poster when a stream has no custom thumbnail (audio-only
    // keeps its mic icon instead — a poster would misrepresent it).
    return SizedBox(
      width: 64,
      height: 44,
      child: Stack(
        children: [
          Positioned.fill(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: isAudioOnly
                  ? Container(
                      color: Colors.black12,
                      child: const Icon(
                        LucideIcons.mic,
                        size: 18,
                        color: Colors.grey,
                      ),
                    )
                  : SmartStreamPoster(
                      url: stream['thumbnail_url']?.toString(),
                      seed: stream['id'] ?? stream['title'] ?? '',
                      fit: BoxFit.cover,
                    ),
            ),
          ),
          if (isAudioOnly)
            Positioned(left: 3, bottom: 3, child: _audioOnlyBadge()),
        ],
      ),
    );
  }

  Widget _streamTile(
    BuildContext context,
    Map<String, dynamic> stream, {
    bool mine = false,
    bool isLeader = false,
  }) {
    final theme = Theme.of(context);
    final churchName = _churchName(stream);
    final watching = stream['viewer_count'] ?? 0;
    final details = [
      churchName ?? (mine ? 'Your church' : 'Church'),
      '$watching watching',
      if (stream['is_audio_only'] == true) 'Audio only',
    ].join(' · ');

    return Card(
      shape: mine
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: const BorderSide(color: Color(0xFFD32F2F), width: 1.4),
            )
          : null,
      child: ListTile(
        leading: _thumb(stream),
        title: Text(
          stream['title']?.toString() ?? 'Live Stream',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: theme.colorScheme.onSurface, fontWeight: FontWeight.bold),
        ),
        subtitle: Text(
          details,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: theme.colorScheme.onSurface.withValues(alpha: 0.6)),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Broadcast controls: visibility, slow mode, co-hosts, blocked
            // words. Leaders of the broadcasting church only (the RPCs check).
            if (mine && isLeader)
              IconButton(
                tooltip: 'Broadcast settings',
                icon: const Icon(LucideIcons.settings, size: 18),
                onPressed: () => context.push(
                  '/stream-settings/${stream['id']}',
                ),
              ),
            const Icon(Icons.play_circle_fill, color: Colors.red),
          ],
        ),
        onTap: () => _openPlayer(context, stream, live: true),
      ),
    );
  }

  Widget _upcomingTile(
    BuildContext context,
    WidgetRef ref,
    Map<String, dynamic> stream,
    bool isLeader, {
    bool mine = false,
  }) {
    final theme = Theme.of(context);
    final churchName = _churchName(stream);
    return Card(
      shape: mine
          ? RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
              side: const BorderSide(color: Color(0xFFD32F2F), width: 1.4),
            )
          : null,
      child: ListTile(
        leading: _thumb(stream),
        title: Text(
          stream['title']?.toString() ?? 'Scheduled Stream',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: theme.colorScheme.onSurface, fontWeight: FontWeight.w600),
        ),
                subtitle: stream['scheduled_at'] != null
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${churchName ?? (mine ? 'Your church' : 'Church')} ? ${_formatScheduled(stream['scheduled_at'])}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: theme.colorScheme.onSurface.withValues(alpha: 0.6)),
                  ),
                  const SizedBox(height: 4),
                  _LiveCountdownChip(scheduledAt: stream['scheduled_at']),
                ],
              )
            : (churchName == null
                ? null
                : Text(churchName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                        color: theme.colorScheme.onSurface.withValues(alpha: 0.6)))),
        trailing: isLeader && mine
            ? TextButton(
                onPressed: () => _startScheduledNow(context, ref, stream),
                child: const Text('Start Now', style: TextStyle(color: Colors.red, fontWeight: FontWeight.bold)),
              )
            : StreamReminderBell(streamId: stream['id']?.toString() ?? ''),
      ),
    );
  }

  Widget _replayTile(
    BuildContext context,
    WidgetRef ref,
    Map<String, dynamic> stream,
    bool isLeader,
  ) {
    final theme = Theme.of(context);
    final streamId = stream['id']?.toString();
    final url = LiveStreamService.replayUrlFor(stream);
    final ready = url != null;
    final status = (stream['archive_status'] ?? 'none').toString();
    final working =
        status == 'queued' || status == 'processing' || status == 'archiving';
    final error = (stream['archive_error'] ?? '').toString();

    // A playable Cloudflare recording exists even when the R2 archive failed,
    // so never call a replay "failed" while it can still be watched.
    final failed = !ready && status == 'failed';
    final subtitle = working && !ready
        ? 'Processing recording…'
        : failed
            ? (error.isNotEmpty ? 'Archive failed · $error' : 'Archive failed')
            : 'Recorded ${_formatScheduled(stream['ended_at'] ?? stream['archived_at'])}';
    // Which church this service belongs to — the list spans every church.
    final churchName = _churchName(stream);
    final labelled = churchName == null ? subtitle : '$churchName · $subtitle';

    return Card(
      child: ListTile(
        leading: _thumb(stream),
        title: Text(
          stream['title']?.toString() ?? 'Service Replay',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: theme.colorScheme.onSurface, fontWeight: FontWeight.bold),
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              labelled,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: theme.colorScheme.onSurface.withValues(alpha: 0.6)),
            ),
            if (streamId != null && streamId.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: TranscriptStatusChip(liveStreamId: streamId),
                ),
              ),
          ],
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (ready && streamId != null) _SaveButton(streamId: streamId),
            // Clips live with the replay: the service is already recorded.
            if (ready && isLeader && streamId != null)
              IconButton(
                tooltip: 'Clips',
                icon: const Icon(LucideIcons.scissors, size: 18),
                onPressed: () => context.push('/stream-clips/$streamId'),
              ),
            if (ready)
              const Icon(Icons.play_circle_fill, color: Colors.red)
            else if (working)
              const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            else if (failed && isLeader && streamId != null)
              IconButton(
                tooltip: 'Retry archive',
                icon: const Icon(LucideIcons.refreshCw,
                    size: 18, color: Colors.red),
                onPressed: () => _retryArchive(context, ref, streamId),
              )
            else
              const SizedBox.shrink(),
          ],
        ),
        onTap: ready ? () => _openPlayer(context, stream, live: false) : null,
      ),
    );
  }

  Future<void> _retryArchive(
    BuildContext context,
    WidgetRef ref,
    String streamId,
  ) async {
    try {
      await ref.read(unifiedStreamServiceProvider).archiveRecording(streamId);
      ref.invalidate(recentRecordingsProvider);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Archive retry started…')),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Archive retry failed: $e')),
        );
      }
    }
  }

  /// Opens the viewer. Live streams use HLS; replays use the R2 archive URL —
  /// the permanent master copy, so a finished service stays playable in-app
  /// even after Cloudflare Stream expires the recording.
  Future<void> _openPlayer(BuildContext context, Map<String, dynamic> stream, {required bool live}) async {
    final streamId = stream['id']?.toString();
    // Live: HLS first, then the WHEP endpoint (a WHIP broadcast has no HLS).
    // Replay: R2 master → Cloudflare recording → last-resort live manifest.
    final hls = stream['hls_url']?.toString() ?? '';
    final preview = stream['preview_url']?.toString() ?? '';
    final url = live
        ? (hls.isNotEmpty ? hls : preview)
        : (LiveStreamService.replayUrlFor(stream) ?? '');
    // A live row may have an empty/stale hls_url (Cloudflare's manifest is not
    // ready until the input connects). Still open the viewer with the streamId
    // so it can resolve/refresh the real playback URL instead of dead-ending.
    final canRepair = live && streamId != null && streamId.isNotEmpty;
    if (url.isEmpty && !canRepair) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('This stream is not ready for playback yet.')),
      );
      return;
    }

    // Membership / ticket gate. The server is authoritative (the viewer
    // session RPC refuses too); this only decides what the member sees.
    var playUrl = url;
    if (streamId != null && streamId.isNotEmpty) {
      try {
        final access = await Supabase.instance.client
            .rpc('stream_watch_access', params: {'p_stream_id': streamId});
        final map = access is Map ? Map<String, dynamic>.from(access) : <String, dynamic>{};
        if (map['allowed'] != true) {
          if (!context.mounted) return;
          await _showAccessDenied(context, map, stream);
          return;
        }
      } catch (e) {
        // Fail open: a flaky network must never hide a member's own service.
        debugPrint('[Stream] watch access check failed (fail-open): $e');
      }

      // Signed playback (when the platform has it enabled) returns a URL that
      // only this allowed caller can use; it falls back to the raw URL.
      try {
        final res = await Supabase.instance.client.functions.invoke(
          'cloudflare-stream',
          body: {
            'action': 'sign_playback',
            'stream_id': streamId,
            'kind': live ? 'live' : 'recording',
          },
        );
        final data = res.data;
        if (data is Map && data['url'] is String && (data['url'] as String).isNotEmpty) {
          playUrl = data['url'] as String;
        }
      } catch (e) {
        debugPrint('[Stream] signed playback unavailable, using the raw URL: $e');
      }
    }

    if (!context.mounted) return;
    context.push('/live-player', extra: {
      'streamUrl': playUrl,
      'streamId': streamId,
      // The broadcasting church — the viewer brands (logo/name/announcements)
      // and chat-gates on THIS id, never on the viewer's own church.
      'churchId': stream['church_id']?.toString(),
      'title': stream['title']?.toString() ?? 'Live Service',
      'isAudioOnly': stream['is_audio_only'] == true,
      'thumbnailUrl': stream['thumbnail_url']?.toString(),
    });
  }

  /// Explains why a member cannot watch, and offers the ticket flow when that
  /// is the reason (the stream is sold through the normal event ticketing).
  Future<void> _showAccessDenied(
    BuildContext context,
    Map<String, dynamic> access,
    Map<String, dynamic> stream,
  ) async {
    final reason = access['reason']?.toString() ?? '';
    final eventId = access['event_id']?.toString();
    final theme = Theme.of(context);
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(switch (reason) {
          'ticket_required' => 'Ticket required',
          'members_only' => 'Members only',
          _ => 'Cannot watch right now',
        }),
        content: Text(
          switch (reason) {
            'ticket_required' =>
              'This service is sold as an event ticket. Get a ticket to watch it live or on replay.',
            'members_only' =>
              'This broadcast is open to members of its church only.',
            'not_authenticated' => 'Please sign in to watch this service.',
            _ => 'This service is not available to your account.',
          },
          style: theme.textTheme.bodyMedium,
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
          if (reason == 'ticket_required' && eventId != null)
            FilledButton(
              onPressed: () {
                Navigator.pop(ctx);
                context.push('/events/$eventId/tickets');
              },
              child: const Text('GET A TICKET'),
            ),
        ],
      ),
    );
  }

  String _formatScheduled(dynamic scheduledAt) {
    try {
      final dt = DateTime.parse(scheduledAt.toString()).toLocal();
      return '${dt.day}/${dt.month}/${dt.year} at ${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}';
    } catch (_) {
      return 'Upcoming';
    }
  }

  Future<void> _startScheduledNow(BuildContext context, WidgetRef ref, Map<String, dynamic> stream) async {
    final service = ref.read(liveStreamServiceProvider);
    final streamId = stream['id']?.toString();
    if (streamId == null || streamId.isEmpty) return;

    try {
      await service.startStream(streamId);
      ref.invalidate(activeStreamsProvider);
      ref.invalidate(upcomingStreamsProvider);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Stream is now live. Connect your encoder to start broadcasting.')),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not start stream: $e')),
        );
      }
    }
  }
}

/// Resolves ONE church's current broadcast for a shared per-church link
/// (`/live-streaming?tenant=<id>` or `/church/<id>/live`).
///
/// Why this exists: a church's own share link used to drop the member on the
/// platform-wide list, where their own service was one row among every other
/// church's. This gate does the lookup and hands off straight to the player —
/// the tenant's members land on their own tenant's service, which is the whole
/// point of the link.
class _ChurchLiveGate extends ConsumerStatefulWidget {
  const _ChurchLiveGate({required this.churchId});

  final String churchId;

  @override
  ConsumerState<_ChurchLiveGate> createState() => _ChurchLiveGateState();
}

class _ChurchLiveGateState extends ConsumerState<_ChurchLiveGate> {
  bool _redirecting = false;

  Future<void> _resolve() async {
    if (_redirecting) return;
    _redirecting = true;
    final service = ref.read(liveStreamServiceProvider);
    try {
      final row = await service.getActiveStreamForChurch(widget.churchId);
      if (!mounted) return;

      if (row != null) {
        final id = row['id']?.toString() ?? '';
        final hls = row['hls_url']?.toString() ?? '';
        final preview = row['preview_url']?.toString() ?? '';
        context.pushReplacement('/live-player', extra: {
          'streamUrl': hls.isNotEmpty ? hls : preview,
          'streamId': id.isEmpty ? null : id,
          'churchId': widget.churchId,
          'title': row['title']?.toString() ?? 'Live Service',
          'isAudioOnly': row['is_audio_only'] == true,
          'thumbnailUrl': row['thumbnail_url']?.toString(),
        });
        return;
      }

      // Not live right now — fall back to the most recent playable recording so
      // the link still leads somewhere useful instead of a dead end. Queried for
      // THIS church: the platform-wide list can be filled with other churches.
      final replays = await service.getRecentRecordingsForChurch(widget.churchId);
      if (!mounted) return;
      for (final r in replays) {
        final url = LiveStreamService.replayUrlFor(r);
        if (url == null) continue;
        context.pushReplacement('/live-player', extra: {
          'streamUrl': url,
          'streamId': r['id']?.toString(),
          'churchId': widget.churchId,
          'title': r['title']?.toString() ?? 'Recent Service',
        });
        return;
      }
    } catch (e) {
      debugPrint('[LiveStreaming] per-church link failed: $e');
    }

    if (!mounted) return;
    setState(() => _redirecting = false);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _resolve());
  }

  @override
  Widget build(BuildContext context) {
    final brand = Theme.of(context).colorScheme.primary;
    return Scaffold(
      appBar: AppBar(
        title: const Row(
          children: [
            Icon(Icons.circle, size: 10, color: Colors.red),
            SizedBox(width: 8),
            Text('Live Service'),
          ],
        ),
      ),
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (_redirecting) ...[
                CircularProgressIndicator(color: brand),
                const SizedBox(height: 16),
                const Text('Finding the service...', textAlign: TextAlign.center),
              ] else ...[
                Icon(Icons.wifi_off, size: 48, color: Colors.grey.withValues(alpha: 0.4)),
                const SizedBox(height: 12),
                const Text(
                  'This church is not streaming right now',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                Text(
                  'You will get a notification the moment the service starts.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.grey.shade600),
                ),
                const SizedBox(height: 18),
                OutlinedButton.icon(
                  onPressed: _resolve,
                  icon: const Icon(Icons.refresh, size: 16),
                  label: const Text('CHECK AGAIN'),
                ),
                const SizedBox(height: 8),
                TextButton(
                  onPressed: () => context.go('/live-streaming'),
                  child: const Text('Browse all churches'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _LiveCountdownChip extends StatefulWidget {
  final dynamic scheduledAt;
  const _LiveCountdownChip({required this.scheduledAt});

  @override
  State<_LiveCountdownChip> createState() => _LiveCountdownChipState();
}

class _LiveCountdownChipState extends State<_LiveCountdownChip> {
  Timer? _t;
  DateTime? _at;

  @override
  void initState() {
    super.initState();
    _at = DateTime.tryParse(widget.scheduledAt?.toString() ?? '')?.toLocal();
    _t = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {});
    });
  }

  @override
  void dispose() {
    _t?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final at = _at;
    if (at == null) return const SizedBox.shrink();
    final d = at.difference(DateTime.now());
    final text = d.isNegative
        ? 'Starting soon'
        : d.inDays > 0
            ? 'Starts in ${d.inDays}d ${d.inHours % 24}h'
            : d.inHours > 0
                ? 'Starts in ${d.inHours}h ${(d.inMinutes % 60).toString().padLeft(2, '0')}m'
                : 'Starts in ${(d.inMinutes % 60).toString().padLeft(2, '0')}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: const Color(0xFFD32F2F).withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: const Color(0xFFD32F2F).withValues(alpha: 0.25)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.timer_outlined, size: 12, color: Color(0xFFD32F2F)),
          const SizedBox(width: 5),
          Text(text, style: const TextStyle(color: Color(0xFFD32F2F), fontSize: 11, fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }
}

/// Bookmark toggle for one replay. Saved services get their own section, so a
/// member can keep a service without digging through the archive again.
class _SaveButton extends ConsumerWidget {
  const _SaveButton({required this.streamId});

  final String streamId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final saved = ref.watch(streamSavedProvider(streamId)).value ?? false;
    return IconButton(
      tooltip: saved ? 'Remove from saved' : 'Save this service',
      icon: Icon(
        LucideIcons.bookmark,
        size: 18,
        color: saved ? const Color(0xFFFFD700) : null,
      ),
      onPressed: () async {
        try {
          await ref.read(streamLibraryServiceProvider).toggle(streamId);
          ref.invalidate(savedStreamsProvider);
        } catch (e) {
          if (!context.mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(e.toString().contains('watch_not_allowed')
                  ? 'You can only save services you can watch.'
                  : 'Could not save this service.'),
            ),
          );
        }
      },
    );
  }
}
