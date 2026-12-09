import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:file_picker/file_picker.dart';

import 'app_image.dart';
import 'premium_ui.dart';
import '../services/r2_service.dart';
import '../config/app_constants.dart';

/// Shared "file OR url" media sourcing for every upload surface (2026-12-09):
/// sermon/klip/product/social/event/song media can come from a device file
/// (uploaded to R2) OR from an already-hosted URL (YouTube, direct MP4/MP3,
/// image CDN…). Both modes show a live preview before the URL is accepted.
///
/// Usage in a tap handler:
/// ```dart
/// final url = await showMediaSourceSheet(context,
///   title: 'Product photo', folder: 'products', allowVideo: false, allowAudio: false);
/// if (url != null) setState(() => _imageUrl = url);
/// ```
enum MediaKind { image, video, audio, file }

MediaKind mediaKindForUrl(String url) {
  final u = url.toLowerCase();
  if (isYouTubeUrl(u)) return MediaKind.video;
  final path = Uri.tryParse(u)?.path.toLowerCase() ?? u;
  if (RegExp(r'\.(jpg|jpeg|png|gif|webp|heic|heif)(\?|$)').hasMatch(path)) {
    return MediaKind.image;
  }
  if (RegExp(r'\.(mp4|mov|webm|mkv|avi|m3u8|mpd)(\?|$)').hasMatch(path)) {
    return MediaKind.video;
  }
  if (RegExp(r'\.(mp3|wav|aac|ogg|m4a)(\?|$)').hasMatch(path)) {
    return MediaKind.audio;
  }
  return MediaKind.file;
}

bool isYouTubeUrl(String url) =>
    url.contains('youtube.com/') || url.contains('youtu.be/');

String? youtubeThumbnailUrl(String url) {
  final uri = Uri.tryParse(url);
  if (uri == null) return null;
  String? id;
  if (uri.host.contains('youtu.be')) {
    id = uri.pathSegments.isNotEmpty ? uri.pathSegments.first : null;
  } else if (uri.host.contains('youtube.com')) {
    id = uri.queryParameters['v'];
    if ((id == null || id.isEmpty) && uri.pathSegments.length > 1) {
      id = uri.pathSegments[1]; // /shorts/<id>, /embed/<id>
    }
  }
  if (id == null || id.isEmpty) return null;
  return 'https://img.youtube.com/vi/$id/hqdefault.jpg';
}

String _fileNameOf(String url) {
  final p = Uri.tryParse(url)?.pathSegments.last ?? url;
  return p.isEmpty ? url : p;
}

/// Live preview tile for a candidate media URL — image thumb, YouTube thumb
/// with a play badge, or a labelled icon tile for video/audio/files.
/// Uses [AppImage] so decodes are downsampled (Play bitmap-downsampling rule).
class MediaPreview extends StatelessWidget {
  const MediaPreview({super.key, required this.url, this.height = 140});

  final String url;
  final double height;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final kind = mediaKindForUrl(url);
    final ytThumb = isYouTubeUrl(url) ? youtubeThumbnailUrl(url) : null;

    Widget tile(IconData icon, String caption) => Container(
          height: height,
          width: double.infinity,
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHighest
                .withValues(alpha: 0.55),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: theme.colorScheme.outlineVariant),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 34, color: theme.colorScheme.primary),
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(
                  caption,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        );

    if (kind == MediaKind.image) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: AppImage(
          url,
          height: height,
          width: double.infinity,
          fit: BoxFit.cover,
          placeholder: tile(LucideIcons.image, 'Loading preview…'),
          errorWidget: (c, u) => tile(LucideIcons.imageOff, 'Preview unavailable'),
        ),
      );
    }
    if (ytThumb != null) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: Stack(
          fit: StackFit.expand,
          children: [
            SizedBox(
              height: height,
              child: AppImage(
                ytThumb,
                height: height,
                width: double.infinity,
                fit: BoxFit.cover,
                placeholder: tile(LucideIcons.play, _fileNameOf(url)),
                errorWidget: (c, u) => tile(LucideIcons.play, _fileNameOf(url)),
              ),
            ),
            Center(
              child: Container(
                width: 52,
                height: 52,
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.62),
                  shape: BoxShape.circle,
                ),
                child: const Icon(LucideIcons.play, color: Colors.white, size: 22),
              ),
            ),
          ],
        ),
      );
    }
    return switch (kind) {
      MediaKind.video => tile(LucideIcons.film, _fileNameOf(url)),
      MediaKind.audio => tile(LucideIcons.music, _fileNameOf(url)),
      _ => tile(LucideIcons.fileText, _fileNameOf(url)),
    };
  }
}

bool _allowedForKind(MediaKind kind, bool allowImage, bool allowVideo, bool allowAudio) =>
    switch (kind) {
      MediaKind.image => allowImage,
      MediaKind.video => allowVideo,
      MediaKind.audio => allowAudio,
      MediaKind.file => true,
    };

String _contentTypeForExt(String ext) => switch (ext) {
      'jpg' || 'jpeg' => 'image/jpeg',
      'png' => 'image/png',
      'gif' => 'image/gif',
      'webp' => 'image/webp',
      'mp4' || 'm4v' => 'video/mp4',
      'mov' => 'video/quicktime',
      'webm' => 'video/webm',
      'mp3' => 'audio/mpeg',
      'wav' => 'audio/wav',
      'aac' => 'audio/aac',
      'ogg' => 'audio/ogg',
      'm4a' => 'audio/mp4',
      'pdf' => 'application/pdf',
      'txt' => 'text/plain',
      'csv' => 'text/csv',
      'md' => 'text/markdown',
      _ => 'application/octet-stream',
    };

/// Bottom sheet offering BOTH upload routes with preview:
/// 1) pick a device file → upload to R2 (`folder`) → preview → use URL;
/// 2) paste an already-hosted URL → live preview → use URL.
/// Returns the final URL, or null when cancelled. Set [urlOnly] for surfaces
/// that already have a dedicated file flow (e.g. klip compression).
Future<String?> showMediaSourceSheet(
  BuildContext context, {
  required String title,
  required String folder,
  bool allowImage = true,
  bool allowVideo = true,
  bool allowAudio = true,
  bool urlOnly = false,
}) {
  final urlCtrl = TextEditingController();
  var mode = urlOnly ? 1 : 0; // 0 = file, 1 = url
  var busy = false;
  var urlWarned = false;

  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setSheet) {
        final theme = Theme.of(ctx);
        final messenger = ScaffoldMessenger.of(ctx);
        final navigator = Navigator.of(ctx);
        final entered = urlCtrl.text.trim();
        final enteredKind = entered.isEmpty ? null : mediaKindForUrl(entered);
        final kindOk = enteredKind == null ||
            _allowedForKind(enteredKind, allowImage, allowVideo, allowAudio);

        Future<void> pickAndUpload() async {
          final allowedExts = <String>[
            if (allowImage) ...['jpg', 'jpeg', 'png', 'gif', 'webp', 'heic', 'heif'],
            if (allowVideo) ...['mp4', 'mov', 'webm', 'mkv', 'm4v'],
            if (allowAudio) ...['mp3', 'wav', 'aac', 'ogg', 'm4a'],
          ];
          final picked = await FilePicker.pickFiles(
            type: FileType.custom,
            allowedExtensions: allowedExts,
            withData: true,
          );
          final f = picked?.files.single;
          if (f == null || f.bytes == null) return;
          setSheet(() => busy = true);
          final ext = f.name.contains('.')
              ? f.name.split('.').last.toLowerCase()
              : 'bin';
          final fileName =
              '${DateTime.now().millisecondsSinceEpoch}_${f.name.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_')}';
          final url = await R2Service(Supabase.instance.client).uploadBytes(
            f.bytes!,
            '$folder/$fileName',
            contentType: _contentTypeForExt(ext),
          );
          if (!ctx.mounted) return;
          setSheet(() => busy = false);
          if (url == null) {
            messenger.showSnackBar(
              SnackBar(
                content: Text(R2Service.lastError ?? 'Upload failed'),
                backgroundColor: Colors.red.shade700,
              ),
            );
            return;
          }
          navigator.pop(url);
        }

        Future<void> useEnteredUrl({required bool force}) async {
          final uri = Uri.tryParse(entered);
          if (uri == null ||
              !(uri.scheme == 'http' || uri.scheme == 'https') ||
              uri.host.isEmpty) {
            messenger.showSnackBar(
              const SnackBar(content: Text('Paste a full http(s) URL')),
            );
            return;
          }
          if (!force && !urlWarned) {
            setSheet(() => busy = true);
            try {
              final res = await http
                  .head(uri, headers: {'User-Agent': 'Mozilla/5.0'})
                  .timeout(const Duration(seconds: 8));
              if (!ctx.mounted) return;
              setSheet(() => busy = false);
              if (res.statusCode >= 200 && res.statusCode < 400) {
                navigator.pop(entered);
                return;
              }
              setSheet(() => urlWarned = true);
              return;
            } catch (_) {
              if (!ctx.mounted) return;
              setSheet(() {
                busy = false;
                urlWarned = true;
              });
              return;
            }
          }
          navigator.pop(entered);
        }

        return Container(
          decoration: BoxDecoration(
            color: theme.colorScheme.surface,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
          ),
          child: SafeArea(
            top: false,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(ctx).size.height * 0.88,
              ),
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(
                  20,
                  12,
                  20,
                  MediaQuery.of(ctx).viewInsets.bottom + 24,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Center(
                      child: Container(
                        width: 44,
                        height: 4,
                        decoration: BoxDecoration(
                          color: theme.colorScheme.outlineVariant,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Row(
                      children: [
                        Container(
                          width: 40,
                          height: 40,
                          alignment: Alignment.center,
                          decoration: BoxDecoration(
                            color: AppConstants.sunflowerYellow
                                .withValues(alpha: 0.18),
                            borderRadius: BorderRadius.circular(12),
                          ),
                          child: Icon(
                            LucideIcons.uploadCloud,
                            size: 19,
                            color: theme.colorScheme.primary,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            title,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w800,
                              color: theme.colorScheme.onSurface,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: 'Close',
                          onPressed: () => navigator.maybePop(),
                          icon: Icon(
                            LucideIcons.x,
                            size: 18,
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    if (!urlOnly)
                      SegmentedButton<int>(
                        segments: const [
                          ButtonSegment(
                            value: 0,
                            icon: Icon(LucideIcons.upload, size: 15),
                            label: Text('Upload file'),
                          ),
                          ButtonSegment(
                            value: 1,
                            icon: Icon(LucideIcons.link, size: 15),
                            label: Text('Paste URL'),
                          ),
                        ],
                        selected: {mode},
                        onSelectionChanged: (s) => setSheet(() => mode = s.first),
                      ),
                    const SizedBox(height: 16),
                    if (mode == 0 && !urlOnly) ...[
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          onPressed: busy ? null : pickAndUpload,
                          icon: busy
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(strokeWidth: 2),
                                )
                              : const Icon(LucideIcons.folderOpen, size: 17),
                          label: Text(busy ? 'UPLOADING…' : 'CHOOSE FILE'),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size.fromHeight(50),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        'Stored in your church media (R2) and previewed before use.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ] else ...[
                      TextField(
                        controller: urlCtrl,
                        keyboardType: TextInputType.url,
                        textInputAction: TextInputAction.done,
                        onChanged: (_) => setSheet(() => urlWarned = false),
                        onSubmitted: (_) => useEnteredUrl(force: urlWarned),
                        decoration: InputDecoration(
                          hintText: 'https://… (direct file, image or YouTube link)',
                          prefixIcon: const Icon(LucideIcons.link, size: 17),
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                          filled: true,
                        ),
                      ),
                      if (entered.isNotEmpty && kindOk) ...[
                        const SizedBox(height: 12),
                        MediaPreview(url: entered, height: 150),
                      ],
                      if (entered.isNotEmpty && !kindOk) ...[
                        const SizedBox(height: 10),
                        Text(
                          'That link is not an accepted media type for this use.',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.error,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                      if (urlWarned) ...[
                        const SizedBox(height: 10),
                        PremiumCard(
                          radius: 14,
                          padding: const EdgeInsets.all(12),
                          child: Row(
                            children: [
                              Icon(
                                LucideIcons.alertTriangle,
                                size: 16,
                                color: theme.colorScheme.error,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  'We could not reach that link right now. It may be offline or block hotlinking — you can still use it.',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: theme.colorScheme.onSurface,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      const SizedBox(height: 14),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton(
                          onPressed: busy || entered.isEmpty || !kindOk
                              ? null
                              : () => useEnteredUrl(force: urlWarned),
                          style: FilledButton.styleFrom(
                            minimumSize: const Size.fromHeight(50),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                            backgroundColor: AppConstants.sunflowerYellow,
                            foregroundColor: Colors.black,
                            textStyle: const TextStyle(fontWeight: FontWeight.w800),
                          ),
                          child: Text(urlWarned ? 'USE URL ANYWAY' : 'USE THIS URL'),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        );
      },
    ),
  );
}
