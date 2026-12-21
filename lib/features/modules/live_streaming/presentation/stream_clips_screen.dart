import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:video_player/video_player.dart';

import 'package:church_on_app/core/services/unified_stream_service.dart';
import 'package:church_on_app/features/modules/live_streaming/data/device_clip_service.dart';
import 'package:church_on_app/features/modules/live_streaming/data/live_stream_service.dart';

/// Clip editor for a finished service.
///
/// Picks a 5-120 s window out of the replay, asks the server to cut it (plan
/// quota is enforced in the DB, the cut runs in the `cloudflare-stream` Edge
/// Function) and lists the church's clips as they flip pending -> ready.
class StreamClipsScreen extends ConsumerStatefulWidget {
  const StreamClipsScreen({super.key, required this.streamId});

  final String streamId;

  @override
  ConsumerState<StreamClipsScreen> createState() => _StreamClipsScreenState();
}

class _StreamClipsScreenState extends ConsumerState<StreamClipsScreen> {
  static const int _minClipSeconds = 5;
  static const int _maxClipSeconds = 120;

  final _titleController = TextEditingController();

  Map<String, dynamic>? _streamRow;
  String? _replayUrl;
  Map<String, dynamic> _quota = const {};
  RangeValues _range = const RangeValues(0, 30);
  double _maxSeconds = 600;

  VideoPlayerController? _video;
  bool _loading = true;
  bool _creating = false;
  String? _error;

  late final Stream<List<Map<String, dynamic>>> _clipsStream =
      ref.read(unifiedStreamServiceProvider).watchStreamClips(widget.streamId);

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _titleController.dispose();
    _video?.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final row = await Supabase.instance.client
          .from('live_streams')
          .select('id, church_id, title, status, started_at, ended_at, '
              'archive_url, recording_hls_url, hls_url, thumbnail_url')
          .eq('id', widget.streamId)
          .maybeSingle();

      if (!mounted) return;
      setState(() {
        _streamRow = row;
        _replayUrl = row == null ? null : LiveStreamService.replayUrlFor(row);
        _error = _replayUrl == null ? 'This service has no recording to clip yet.' : null;
      });

      if (_replayUrl != null) await _initVideo(_replayUrl!);

      final churchId = row?['church_id']?.toString();
      if (churchId != null && churchId.isNotEmpty) {
        final quota = await ref
            .read(unifiedStreamServiceProvider)
            .fetchClipQuota(churchId);
        if (!mounted) return;
        setState(() => _quota = quota);
      }
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not open the recording: $e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _initVideo(String url) async {
    final controller = VideoPlayerController.networkUrl(Uri.parse(url));
    try {
      await controller.initialize();
      if (!mounted) {
        await controller.dispose();
        return;
      }
      final seconds = controller.value.duration.inSeconds;
      setState(() {
        _video = controller;
        if (seconds > 0) {
          _maxSeconds = seconds.toDouble();
          _range = RangeValues(0, seconds >= 30 ? 30 : seconds.toDouble());
        }
      });
    } catch (_) {
      // Duration is unknown (or the browser cannot decode it): keep the
      // slider usable from the stream's own duration instead of failing.
      await controller.dispose();
      final started = DateTime.tryParse(_streamRow?['started_at']?.toString() ?? '');
      final ended = DateTime.tryParse(_streamRow?['ended_at']?.toString() ?? '');
      if (started != null && ended != null && ended.isAfter(started)) {
        final seconds = ended.difference(started).inSeconds.toDouble();
        if (mounted) {
          setState(() {
            _maxSeconds = seconds;
            _range = RangeValues(0, seconds >= 30 ? 30 : seconds);
          });
        }
      }
    }
  }

  int get _clipLength => (_range.end - _range.start).round();

  String get _rangeLabel {
    String fmt(num s) {
      final v = s.round();
      final m = v ~/ 60;
      final sec = v % 60;
      return '$m:${sec.toString().padLeft(2, '0')}';
    }

    return '${fmt(_range.start)} → ${fmt(_range.end)}  ·  $_clipLength s';
  }

  bool get _canCreate {
    if (_creating || _replayUrl == null) return false;
    if (_quota['can_clip'] != true) return false;
    final remaining = (_quota['remaining'] as num?)?.toInt() ?? 0;
    return remaining > 0 &&
        _clipLength >= _minClipSeconds &&
        _clipLength <= _maxClipSeconds;
  }

  Future<void> _create() async {
    final churchId = _streamRow?['church_id']?.toString();
    if (churchId == null) return;
    setState(() => _creating = true);
    try {
      final res = await ref.read(unifiedStreamServiceProvider).createClip(
            streamId: widget.streamId,
            startSeconds: _range.start.round(),
            endSeconds: _range.end.round(),
            title: _titleController.text.trim().isEmpty
                ? null
                : _titleController.text.trim(),
          );
      final quota = await ref
          .read(unifiedStreamServiceProvider)
          .fetchClipQuota(churchId);
      if (!mounted) return;
      setState(() => _quota = quota);
      _titleController.clear();
      final render = res['render'];
      final pending = render is Map && render['status'] == 'pending';
      _toast(pending
          ? 'Clip queued — it will appear here when Cloudflare finishes it.'
          : 'Clip created.');
    } catch (e) {
      if (!mounted) return;
      final msg = e.toString();
      _toast(
        msg.contains('clips_requires_plan')
            ? 'Clips are not included in your plan.'
            : msg.contains('clips_quota_exceeded')
                ? 'You reached this month\'s clip limit.'
                : msg.contains('clip_source_unavailable')
                    ? 'This service has no recording to clip from yet.'
                    : 'Could not create the clip: $e',
        error: true,
      );
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }

  /// Cuts the highlight on the phone (no Cloudflare, no server compute) and
  /// publishes it to the clip row when the upload finishes.
  Future<void> _createOnDevice() async {
    final sourceUrl = _replayUrl;
    final churchId = _streamRow?['church_id']?.toString();
    if (sourceUrl == null || churchId == null) return;

    setState(() => _creating = true);
    final progress = ValueNotifier<String>('Preparing…');
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('Creating clip on this device'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 14),
            ValueListenableBuilder<String>(
              valueListenable: progress,
              builder: (_, value, __) => Text(value, textAlign: TextAlign.center),
            ),
          ],
        ),
      ),
    );

    try {
      final start = _range.start.round();
      final end = _range.end.round();
      final row = await ref.read(unifiedStreamServiceProvider).createClipRow(
            streamId: widget.streamId,
            startSeconds: start,
            endSeconds: end,
            title: _titleController.text.trim().isEmpty
                ? null
                : _titleController.text.trim(),
          );
      final clipId = row['clip_id']?.toString();
      if (clipId == null) throw Exception('Could not create the clip row');

      final url = await ref.read(deviceClipServiceProvider).trimAndUpload(
            sourceUrl: sourceUrl,
            startSeconds: start,
            endSeconds: end,
            clipId: clipId,
            onProgress: (stage, p) {
              progress.value =
                  p == null ? stage : '$stage ${(p * 100).round()}%';
            },
          );

      await ref
          .read(unifiedStreamServiceProvider)
          .attachClipMedia(clipId: clipId, clipUrl: url);
      _titleController.clear();
      _toast('Clip saved.');
    } catch (e) {
      _toast('Could not create the clip: $e', error: true);
    } finally {
      if (mounted) {
        Navigator.of(context, rootNavigator: true).pop();
        final quota = await ref
            .read(unifiedStreamServiceProvider)
            .fetchClipQuota(churchId);
        if (mounted) setState(() => _quota = quota);
      }
      progress.dispose();
      if (mounted) setState(() => _creating = false);
    }
  }

  void _toast(String message, {bool error = false}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(message),
      backgroundColor: error ? Colors.red.shade700 : null,
    ));
  }

  Future<void> _copy(String url) async {
    final messenger = ScaffoldMessenger.of(context);
    await Clipboard.setData(ClipboardData(text: url));
    messenger.showSnackBar(const SnackBar(content: Text('Clip link copied')));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final quotaMax = (_quota['max'] as num?)?.toInt() ?? 0;
    final quotaUsed = (_quota['used'] as num?)?.toInt() ?? 0;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Clips'),
        actions: [
          if (quotaMax > 0)
            Padding(
              padding: const EdgeInsets.only(right: 16),
              child: Center(
                child: Text(
                  '$quotaUsed/$quotaMax this month',
                  style: theme.textTheme.labelMedium,
                ),
              ),
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (_error != null) _errorCard(theme, _error!),
                if (_replayUrl != null) ...[
                  _preview(theme),
                  const SizedBox(height: 16),
                  Text(_rangeLabel,
                      style: theme.textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700)),
                  RangeSlider(
                    values: _range,
                    min: 0,
                    max: _maxSeconds < 30 ? 30 : _maxSeconds,
                    divisions: (_maxSeconds < 30 ? 30 : _maxSeconds).round(),
                    labels: RangeLabels(
                      _range.start.round().toString(),
                      _range.end.round().toString(),
                    ),
                    onChanged: (v) {
                      // Keep the window inside the allowed clip length.
                      if (v.end - v.start > _maxClipSeconds) return;
                      setState(() => _range = v);
                    },
                  ),
                  Text(
                    'Pick $_minClipSeconds–$_maxClipSeconds seconds.',
                    style: theme.textTheme.bodySmall,
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: _titleController,
                    decoration: const InputDecoration(
                      labelText: 'Clip title (optional)',
                      border: OutlineInputBorder(),
                    ),
                    maxLength: 80,
                  ),
                  const SizedBox(height: 8),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton.icon(
                      onPressed: _canCreate ? _create : null,
                      icon: _creating
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(LucideIcons.scissors),
                      label: Text(_quota['can_clip'] == true
                          ? 'CREATE CLIP'
                          : 'CLIPS (PLAN)'),
                    ),
                  ),
                  // The R2-first path: no Cloudflare storage involved. The
                  // phone downloads the master, trims it losslessly and uploads
                  // only the highlight.
                  if (ref.read(deviceClipServiceProvider).isSupported) ...[
                    const SizedBox(height: 8),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        onPressed: _canCreate ? _createOnDevice : null,
                        icon: const Icon(LucideIcons.smartphone),
                        label: const Text('TRIM ON THIS DEVICE'),
                      ),
                    ),
                  ],
                  const SizedBox(height: 24),
                ],
                Text('YOUR CLIPS',
                    style: theme.textTheme.titleSmall
                        ?.copyWith(fontWeight: FontWeight.w800)),
                const SizedBox(height: 8),
                StreamBuilder<List<Map<String, dynamic>>>(
                  stream: _clipsStream,
                  builder: (context, snapshot) {
                    final clips = snapshot.data ?? const [];
                    if (clips.isEmpty) {
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 24),
                        child: Text(
                          'No clips yet. Pick a moment above and create one.',
                          style: theme.textTheme.bodySmall,
                        ),
                      );
                    }
                    return Column(
                      children: [for (final c in clips) _clipTile(theme, c)],
                    );
                  },
                ),
              ],
            ),
    );
  }

  Widget _errorCard(ThemeData theme, String message) {
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: theme.colorScheme.errorContainer.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Icon(LucideIcons.info, size: 18, color: theme.colorScheme.error),
          const SizedBox(width: 10),
          Expanded(child: Text(message, style: theme.textTheme.bodySmall)),
        ],
      ),
    );
  }

  Widget _preview(ThemeData theme) {
    final video = _video;
    if (video != null && video.value.isInitialized) {
      return AspectRatio(
        aspectRatio: video.value.aspectRatio == 0
            ? 16 / 9
            : video.value.aspectRatio,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: VideoPlayer(video),
        ),
      );
    }
    return Container(
      height: 180,
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(14),
      ),
      child: const Center(child: Icon(LucideIcons.video, size: 36)),
    );
  }

  Widget _clipTile(ThemeData theme, Map<String, dynamic> clip) {
    final status = clip['status']?.toString() ?? 'pending';
    final url = clip['clip_url']?.toString();
    final ready = status == 'ready' && url != null && url.isNotEmpty;
    final title = (clip['title']?.toString().trim().isNotEmpty ?? false)
        ? clip['title'].toString()
        : 'Highlight ${clip['start_seconds']}s–${clip['end_seconds']}s';

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      child: ListTile(
        leading: SizedBox(
          width: 56,
          height: 40,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: (clip['thumbnail_url']?.toString().isNotEmpty ?? false)
                ? Image.network(
                    clip['thumbnail_url'].toString(),
                    fit: BoxFit.cover,
                    errorBuilder: (_, __, ___) =>
                        const Icon(LucideIcons.image, size: 18),
                  )
                : const Icon(LucideIcons.image, size: 18),
          ),
        ),
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        subtitle: Text(
          switch (status) {
            'ready' => 'Ready to share',
            'failed' => clip['error']?.toString() ?? 'Could not be created',
            'processing' => 'Cloudflare is cutting it…',
            _ => 'Queued',
          },
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodySmall,
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (ready)
              IconButton(
                tooltip: 'Copy link',
                icon: const Icon(LucideIcons.copy, size: 18),
                onPressed: () => _copy(url),
              ),
            IconButton(
              tooltip: 'Delete',
              icon: const Icon(LucideIcons.trash2, size: 18),
              onPressed: () async {
                await ref.read(unifiedStreamServiceProvider).deleteClip(
                      clip['id'].toString(),
                    );
              },
            ),
          ],
        ),
      ),
    );
  }
}
