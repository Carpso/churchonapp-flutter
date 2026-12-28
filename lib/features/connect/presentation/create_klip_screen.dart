import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:image_picker/image_picker.dart';
import 'package:video_compress/video_compress.dart';
import 'package:church_on_app/core/providers/profile_provider.dart';
import 'package:church_on_app/core/services/r2_service.dart';
import 'package:church_on_app/core/services/tenant_service.dart';
import 'package:church_on_app/core/widgets/app_image.dart';
import 'package:church_on_app/core/widgets/kael_explain_sheet.dart';
import 'package:church_on_app/core/widgets/media_source_picker.dart';
import 'package:universal_io/io.dart';
import 'package:church_on_app/features/connect/data/klips_feed_signal.dart';
import 'package:video_player/video_player.dart';

class CreateKlipScreen extends ConsumerStatefulWidget {
  const CreateKlipScreen({super.key});

  @override
  ConsumerState<CreateKlipScreen> createState() => _CreateKlipScreenState();
}

class _CreateKlipScreenState extends ConsumerState<CreateKlipScreen> {
  final _captionCtrl = TextEditingController();
  String? _videoUrl;
  String? _thumbnailUrl;
  int? _durationSeconds;

  /// Poster-frame picker (mobile): the compressed file + chosen frame are
  /// kept locally and the poster uploads at submit time, so the uploader can
  /// scrub to ANY frame of their clip as the thumbnail (2026-12-09).
  File? _thumbFile;
  String? _compressedPath;
  double _thumbPos = 0;
  bool _thumbBusy = false;
  bool _isSubmitting = false;
  bool _isUploading = false;
  double _uploadProgress = 0;

  static const _maxDurationSeconds = 30;
  static const _warnDurationSeconds = 25;

  @override
  void dispose() {
    _captionCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickVideo() async {
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      backgroundColor: const Color(0xFF111827),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 8, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(width: 36, height: 4, margin: const EdgeInsets.only(bottom: 12), decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(2))),
              const ListTile(dense: true, title: Text('Create a Klip', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800)), subtitle: Text('Record or choose a clip up to 30 seconds.', style: TextStyle(color: Colors.white54, fontSize: 12))),
              ListTile(leading: const Icon(LucideIcons.camera, color: Color(0xFFFFD700)), title: const Text('Record with camera', style: TextStyle(color: Colors.white)), onTap: () => Navigator.pop(ctx, ImageSource.camera)),
              ListTile(leading: const Icon(LucideIcons.image, color: Color(0xFFFFD700)), title: const Text('Choose from gallery', style: TextStyle(color: Colors.white)), onTap: () => Navigator.pop(ctx, ImageSource.gallery)),
            ],
          ),
        ),
      ),
    );
    if (source == null) return;

    final picker = ImagePicker();
    final video = await picker.pickVideo(
      source: source,
      maxDuration: const Duration(seconds: _maxDurationSeconds),
    );
    if (video == null) return;

    // On WEB there is no dart:io / VideoCompress, so compression + duration
    // probing throw and nothing could ever be posted. Upload the picked bytes
    // directly instead.
    if (kIsWeb) {
      await _pickVideoWeb(video);
      return;
    }

    try {
      // Check duration before doing anything expensive
      final mediaInfo = await VideoCompress.getMediaInfo(video.path);
      final durationMs = mediaInfo.duration ?? 0;
      final durationSec = (durationMs / 1000).ceil();

      if (durationSec > _maxDurationSeconds) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Video too long (${durationSec}s). Maximum is ${_maxDurationSeconds}s.'),
              backgroundColor: Colors.red,
            ),
          );
        }
        return;
      }

      if (durationSec > _warnDurationSeconds && mounted) {
        final proceed = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Long Video'),
            content: Text('This video is ${durationSec}s. Klips work best under ${_warnDurationSeconds}s. Continue anyway?'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Continue')),
            ],
          ),
        );
        if (proceed != true) return;
      }

      if (!mounted) return;
      setState(() {
        _isUploading = true;
        _uploadProgress = 0;
      });

      // Compress
      final compressed = await VideoCompress.compressVideo(
        video.path,
        quality: VideoQuality.MediumQuality,
        deleteOrigin: false,
      );

      if (compressed == null || compressed.file == null) {
        throw Exception('Compression failed');
      }

      if (!mounted) return;
      setState(() => _uploadProgress = 0.4);

      // Extract thumbnail
      final thumbFile = await VideoCompress.getFileThumbnail(
        video.path,
        quality: 80,
        position: 0,
      );

      if (!mounted) return;
      setState(() => _uploadProgress = 0.6);

      final supabase = Supabase.instance.client;
      final r2 = ref.read(r2ServiceProvider);
      final userId = supabase.auth.currentUser?.id ?? 'anon';
      final ts = DateTime.now().millisecondsSinceEpoch;

      // Upload compressed video
      final ext = compressed.file!.path.split('.').last;
      final videoPath = 'klips/${userId}_$ts.$ext';
      final videoUrl = await r2.uploadFile(compressed.file!, videoPath);
      if (videoUrl == null) {
        throw Exception(R2Service.lastError ?? 'Video upload failed');
      }

      if (!mounted) return;
      setState(() => _uploadProgress = 0.85);

      // Poster frame: keep it LOCAL for now — the uploader can scrub to any
      // frame below; the poster uploads at submit time. (The old code also
      // called deleteAllCache() here, which would now delete the very files
      // the picker still needs — cleanup happens after submit instead.)
      final localThumb = thumbFile.existsSync() ? thumbFile : null;

      if (mounted) {
        setState(() {
          _videoUrl = videoUrl;
          _thumbnailUrl = null;
          _thumbFile = localThumb;
          _compressedPath = compressed.file!.path;
          _thumbPos = 0;
          _durationSeconds = durationSec;
          _isUploading = false;
          _uploadProgress = 0;
        });
      }
    } catch (e) {
      debugPrint('Klip upload failed: $e');
      if (mounted) {
        setState(() {
          _isUploading = false;
          _uploadProgress = 0;
        });
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Upload failed: ${_describeError(e)}'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  /// Web-safe klip upload: bytes only (no VideoCompress / dart:io).
  Future<void> _pickVideoWeb(XFile video) async {
    setState(() {
      _isUploading = true;
      _uploadProgress = 0.1;
    });
    try {
      // Enforce the 30s Klip limit on web too (no VideoCompress available).
      int? durationSec;
      try {
        final probe = VideoPlayerController.networkUrl(Uri.parse(video.path));
        await probe.initialize();
        durationSec = probe.value.duration.inSeconds;
        await probe.dispose();
      } catch (e) {
        debugPrint('Klip web duration probe failed: $e');
      }
      if (durationSec != null && durationSec > _maxDurationSeconds) {
        if (mounted) {
          setState(() {
            _isUploading = false;
            _uploadProgress = 0;
          });
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('Video too long (${durationSec}s). Maximum is ${_maxDurationSeconds}s.'),
              backgroundColor: Colors.red,
            ),
          );
        }
        return;
      }
      final supabase = Supabase.instance.client;
      final r2 = ref.read(r2ServiceProvider);
      final userId = supabase.auth.currentUser?.id ?? 'anon';
      final ts = DateTime.now().millisecondsSinceEpoch;
      final name = video.name;
      final ext =
          name.contains('.') ? name.split('.').last.toLowerCase() : 'mp4';
      final bytes = await video.readAsBytes();
      if (bytes.isEmpty) throw Exception('The selected video is empty');
      final contentType = ext == 'mov'
          ? 'video/quicktime'
          : ext == 'webm'
              ? 'video/webm'
              : 'video/mp4';
      final url = await r2.uploadBytes(
        bytes,
        'klips/${userId}_$ts.$ext',
        contentType: contentType,
      );
      if (url == null) {
        throw Exception(R2Service.lastError ?? 'Upload failed');
      }
      if (!mounted) return;
      setState(() {
        _videoUrl = url;
        _thumbnailUrl = null;
        _durationSeconds = durationSec;
        _uploadProgress = 0.9;
      });
    } catch (e) {
      debugPrint('Klip web upload failed: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Upload failed: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isUploading = false;
          _uploadProgress = 0;
        });
      }
    }
  }

  /// Opens Kael AI to draft a caption; the user COPIES or INSERTs it.
  void _draftCaptionWithKael() {
    showKaelExplainSheet(
      context,
      action: 'caption',
      title: 'Kael AI caption drafts',
      insertLabel: 'USE THIS',
      prompt:
          'Write one short, uplifting caption for a church short-video klip. '
          'Keep it under 180 characters, warm and encouraging, with light emojis and a call to engage. Return only the caption text.',
      onInsert: (text) => setState(() => _captionCtrl.text = text),
    );
  }

  /// Re-extract the poster frame at the scrubbed position (mobile only).
  Future<void> _regenerateThumb(int positionSeconds) async {
    final path = _compressedPath;
    if (path == null || _thumbBusy) return;
    setState(() => _thumbBusy = true);
    try {
      final thumb = await VideoCompress.getFileThumbnail(
        path,
        quality: 80,
        position: positionSeconds,
      );
      if (!mounted) return;
      setState(() {
        if (thumb.existsSync()) _thumbFile = thumb;
        _thumbnailUrl = null; // local frame wins; uploads at submit
      });
    } catch (e) {
      debugPrint('Poster frame regenerate failed: $e');
    } finally {
      if (mounted) setState(() => _thumbBusy = false);
    }
  }

  Future<void> _submit() async {
    if (_videoUrl == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please select a video'), backgroundColor: Colors.red),
      );
      return;
    }
    if (_captionCtrl.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please add a caption'), backgroundColor: Colors.red),
      );
      return;
    }

    setState(() => _isSubmitting = true);
    try {
      // Upload the uploader-chosen poster frame now (deferred from pick time
      // so the frame could be scrubbed). Best-effort: a klip without a
      // poster still posts, the feed falls back to a tile.
      if (_thumbnailUrl == null && _thumbFile != null) {
        try {
          final r2 = ref.read(r2ServiceProvider);
          final uid = (Supabase.instance.client.auth.currentUser ?? Supabase.instance.client.auth.currentSession?.user)?.id ?? 'anon';
          _thumbnailUrl = await r2.uploadFile(
            _thumbFile!,
            'klips/thumbs/${uid}_${DateTime.now().millisecondsSinceEpoch}_thumb.jpg',
          );
        } catch (e) {
          debugPrint('Klip poster upload failed (non-fatal): $e');
        }
      }
      final supabase = Supabase.instance.client;
      final profile = ref.read(profileProvider).value;
      final tenant = ref.read(currentTenantProvider);
      final inserted = await supabase
          .from('klips')
          .insert({
            'video_url': _videoUrl,
            'thumbnail_url': _thumbnailUrl,
            'description': _captionCtrl.text.trim(),
            'user_id': supabase.auth.currentUser?.id,
            'user_name': profile?.name ?? 'Believer',
            'user_avatar': profile?.avatarUrl,
            'duration': _durationSeconds,
            // The feed SELECTs `is_audio`; a video Klip MUST write false (the
            // column defaults to false, but an explicit value keeps the row
            // consistent even if a future ALTER changes the default).
            'is_audio': false,
            'amen_count': 0,
            'comments_count': 0,
            if (tenant?.id != null) 'tenant_id': tenant!.id,
          })
          .select('id')
          .maybeSingle();
      final klipId = inserted?['id']?.toString();

      // Poster + compressed copies are uploaded by now — free the cache.
      try {
        await VideoCompress.deleteAllCache();
      } catch (_) {}

      // Notify church members about new Klip.
      //
      // This used to fetch up to 500 member ids on the client and invoke
      // push-notifications with them. That capped the congregation at 500,
      // shipped a huge payload, and hit the per-caller rate limit (60/min).
      // `action: broadcast` resolves the recipients server-side in one call.
      if (tenant?.id != null) {
        try {
          final authorName = profile?.name ?? 'Someone';
          final caption = _captionCtrl.text.trim();
          await supabase.functions.invoke('push-notifications', body: {
            'action': 'broadcast',
            'tenantId': tenant!.id,
            'title': 'New Klip from $authorName',
            'body': caption.length > 80 ? '${caption.substring(0, 80)}...' : caption,
            'data': {
              'type': 'klip',
              if (klipId != null) 'reference_id': klipId,
            },
          });
        } catch (e) {
          debugPrint('[CreateKlip] Notification failed: $e');
        }
      }

      if (mounted) {
        // Signal the Klips feed to refetch so the new Klip appears immediately
        // (the feed is kept alive in the Connect TabBarView and would otherwise
        // show a stale list until the app restarts).
        ref.read(klipsFeedRefreshProvider.notifier).state++;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Klip posted!'), backgroundColor: Colors.green),
        );
        Navigator.pop(context, true);
      }
    } catch (e) {
      debugPrint('Failed to create klip: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Could not post Klip: ${_describeError(e)}'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  /// Turns a caught exception into a short, specific message — never a bare
  /// "something went wrong". PostgREST/RLS/storage errors carry the real reason.
  static String _describeError(Object e) {
    var text = e.toString().replaceFirst('Exception: ', '').trim();
    final lower = text.toLowerCase();
    if (lower.contains('row-level security') || lower.contains('row level security')) {
      return 'You do not have permission to post Klips for this church.';
    }
    if (lower.contains('does not exist')) {
      return 'The Klips feature is not fully configured yet. Please update the app.';
    }
    if (text.length > 180) text = '${text.substring(0, 180)}…';
    return text.isEmpty ? 'Unknown error. Please try again.' : text;
  }

  @override
  Widget build(BuildContext context) {
    final profile = ref.watch(profileProvider).value;
    final canPostKlips = profile?.canPostKlips == true;

    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        title: const Text('Create Klip', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
        leading: IconButton(
          icon: const Icon(LucideIcons.x, color: Colors.white),
          onPressed: () => Navigator.pop(context),
        ),
      ),
      body: canPostKlips
          ? SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Column(
                children: [
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      onPressed: _isUploading
                          ? null
                          : () async {
                              // Hosted-video path: paste a direct MP4/HLS or
                              // YouTube URL — previewed in the sheet, stored
                              // by reference, no re-upload (2026-12-09).
                              final url = await showMediaSourceSheet(
                                context,
                                title: 'Klip video URL',
                                folder: 'klips',
                                allowImage: false,
                                allowAudio: false,
                                urlOnly: true,
                              );
                              if (url == null || !mounted) return;
                              setState(() {
                                _videoUrl = url;
                                _thumbnailUrl = youtubeThumbnailUrl(url);
                                _durationSeconds = null;
                              });
                            },
                      icon: const Icon(LucideIcons.link2, size: 15, color: Colors.amber),
                      label: const Text(
                        'Paste video URL',
                        style: TextStyle(color: Colors.amber, fontSize: 12.5, fontWeight: FontWeight.bold),
                      ),
                    ),
                  ),
                  GestureDetector(
                    onTap: _isUploading ? null : _pickVideo,
                    child: Container(
                      height: 300,
                      width: double.infinity,
                      decoration: BoxDecoration(
                        color: Colors.white12,
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: Colors.white24),
                      ),
                      child: _isUploading
                          ? _buildUploadProgress()
                          : _videoUrl != null
                              ? _buildVideoPreview()
                              : _buildPlaceholder(),
                    ),
                  ),
                  if (_compressedPath != null && _durationSeconds != null) ...[
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        const Icon(LucideIcons.image, size: 16, color: Colors.amber),
                        const SizedBox(width: 8),
                        const Text(
                          'Poster frame',
                          style: TextStyle(color: Colors.white70, fontSize: 12, fontWeight: FontWeight.bold),
                        ),
                        Expanded(
                          child: SliderTheme(
                            data: SliderTheme.of(context).copyWith(
                              activeTrackColor: const Color(0xFFFFD700),
                              thumbColor: const Color(0xFFFFD700),
                              inactiveTrackColor: Colors.white24,
                            ),
                            child: Slider(
                              value: _thumbPos.clamp(
                                0,
                                (_durationSeconds! - 1).toDouble(),
                              ),
                              min: 0,
                              max: (_durationSeconds! - 1).toDouble(),
                              divisions: (_durationSeconds! - 1).clamp(1, 90),
                              onChanged: _thumbBusy
                                  ? null
                                  : (v) => setState(() => _thumbPos = v),
                              onChangeEnd: (v) => _regenerateThumb(v.round()),
                            ),
                          ),
                        ),
                        SizedBox(
                          width: 34,
                          child: Text(
                            '${_thumbPos.round()}s',
                            style: const TextStyle(color: Colors.white70, fontSize: 12),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 4),
                  ],
                  if (_durationSeconds != null) ...[
                    const SizedBox(height: 8),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(LucideIcons.clock, size: 14, color: Colors.white54),
                        const SizedBox(width: 4),
                        Text(
                          '${_durationSeconds}s',
                          style: TextStyle(
                            color: _durationSeconds! > _warnDurationSeconds
                                ? Colors.orangeAccent
                                : Colors.white54,
                            fontSize: 13,
                          ),
                        ),
                        if (_thumbnailUrl != null) ...[
                          const SizedBox(width: 12),
                          Icon(LucideIcons.image, size: 14, color: Colors.greenAccent),
                          const SizedBox(width: 4),
                          const Text('Poster ready', style: TextStyle(color: Colors.greenAccent, fontSize: 13)),
                        ],
                      ],
                    ),
                  ],
                  const SizedBox(height: 24),
                  TextField(
                    controller: _captionCtrl,
                    maxLines: 4,
                    style: const TextStyle(color: Colors.white),
                    decoration: InputDecoration(
                      hintText: 'Write a caption...',
                      hintStyle: const TextStyle(color: Colors.white38),
                      filled: true,
                      fillColor: Colors.white12,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(15), borderSide: BorderSide.none),
                    ),
                  ),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      onPressed: _draftCaptionWithKael,
                      icon: const Icon(LucideIcons.sparkles, size: 16, color: Colors.amber),
                      label: const Text(
                        'Draft with Kael',
                        style: TextStyle(color: Colors.amber, fontWeight: FontWeight.bold, fontSize: 12),
                      ),
                    ),
                  ),
                  const SizedBox(height: 32),
                  ElevatedButton(
                    onPressed: _isSubmitting || _videoUrl == null ? null : _submit,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: const Color(0xFFFFD700),
                      minimumSize: const Size(double.infinity, 60),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                    ),
                    child: _isSubmitting
                        ? const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.black))
                        : const Text('POST KLIP', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: Colors.black)),
                  ),
                ],
              ),
            )
          : Center(
              child: Padding(
                padding: const EdgeInsets.all(40),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(LucideIcons.lock, color: Colors.white30, size: 64),
                    const SizedBox(height: 20),
                    const Text(
                      'Klips are for Church Leaders',
                      style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 10),
                    const Text(
                      'Only pastors, bishops, and church leaders can create Klips. You can still view and react to Klips in the feed.',
                      style: TextStyle(color: Colors.white54, fontSize: 14),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 30),
                    ElevatedButton(
                      onPressed: () => Navigator.pop(context),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.white12,
                        minimumSize: const Size(double.infinity, 50),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(15)),
                      ),
                      child: const Text('BACK TO FEED', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                    ),
                  ],
                ),
              ),
            ),
    );
  }

  Widget _buildUploadProgress() {
    return Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          CircularProgressIndicator(value: _uploadProgress, color: const Color(0xFFFFD700)),
          const SizedBox(height: 16),
          Text(
            _uploadProgress < 0.4
                ? 'Compressing video...'
                : _uploadProgress < 0.85
                    ? 'Uploading video...'
                    : 'Generating poster...',
            style: const TextStyle(color: Colors.white54, fontSize: 14),
          ),
          const SizedBox(height: 8),
          Text(
            '${(_uploadProgress * 100).toInt()}%',
            style: const TextStyle(color: Colors.white38, fontSize: 12),
          ),
        ],
      ),
    );
  }

  Widget _buildVideoPreview() {
    return ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: Stack(
        fit: StackFit.expand,
        children: [
          _thumbFile != null
              ? Image.file(
                  _thumbFile!,
                  fit: BoxFit.cover,
                  // Downsampled decode (Play bitmap-downsampling rule).
                  cacheWidth: (MediaQuery.sizeOf(context).width *
                          MediaQuery.devicePixelRatioOf(context))
                      .round(),
                )
              : _thumbnailUrl != null
                  ? AppImage(_thumbnailUrl!, fit: BoxFit.cover,
                      errorWidget: (_, __) => const Center(
                        child: Icon(LucideIcons.video, color: Colors.white54, size: 64),
                      ))
                  : const Center(child: Icon(LucideIcons.video, color: Colors.white54, size: 64)),
          Positioned(
            top: 8,
            right: 8,
            child: GestureDetector(
              onTap: () => setState(() {
                _videoUrl = null;
                _thumbnailUrl = null;
                _thumbFile = null;
                _compressedPath = null;
                _thumbPos = 0;
                _durationSeconds = null;
              }),
              child: Container(
                padding: const EdgeInsets.all(6),
                decoration: const BoxDecoration(shape: BoxShape.circle, color: Colors.black54),
                child: const Icon(LucideIcons.x, color: Colors.white, size: 18),
              ),
            ),
          ),
          // Play button overlay
          const Center(
            child: Icon(LucideIcons.play, color: Colors.white70, size: 48),
          ),
        ],
      ),
    );
  }

  Widget _buildPlaceholder() {
    return const Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(LucideIcons.video, color: Colors.white54, size: 64),
        SizedBox(height: 16),
        Text('Tap to select video', style: TextStyle(color: Colors.white54, fontSize: 16)),
        SizedBox(height: 8),
        Text('Max 30 seconds', style: TextStyle(color: Colors.white30, fontSize: 12)),
      ],
    );
  }
}
