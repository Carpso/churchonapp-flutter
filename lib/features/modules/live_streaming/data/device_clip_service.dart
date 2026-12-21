import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:universal_io/io.dart';

import 'package:church_on_app/core/services/r2_service.dart';

/// On-device clipping (the R2-first path).
///
/// Cloudflare Stream can clip a video only while it still stores it, and the
/// platform's Stream storage is a prepaid, finite resource. R2 is storage only
/// (it cannot run ffmpeg), so the cheapest real option is the PHONE: download
/// the R2 master once, trim it losslessly with the platform muxer, and upload
/// only the small highlight back to R2.
///
/// Android is implemented natively (`VideoClipper.kt`: MediaExtractor +
/// MediaMuxer, no re-encode, no ffmpeg). Other platforms report
/// [isSupported] = false and the UI keeps the server path.
class DeviceClipService {
  static const MethodChannel _channel =
      MethodChannel('com.churchonapp.churchonapp/video_clip');

  bool get isSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Downloads [sourceUrl], trims it, uploads the highlight and returns the
  /// public R2 URL. [onProgress] reports a human stage + optional 0..1.
  Future<String> trimAndUpload({
    required String sourceUrl,
    required int startSeconds,
    required int endSeconds,
    required String clipId,
    void Function(String stage, double? progress)? onProgress,
  }) async {
    if (!isSupported) {
      throw UnsupportedError(
        'Clipping on this device is not supported yet. Use the server clip.',
      );
    }
    if (endSeconds <= startSeconds) {
      throw ArgumentError('The clip must be at least one second long');
    }

    final dir = await getTemporaryDirectory();
    final sourceFile = File('${dir.path}/clip_src_$clipId.mp4');
    final outFile = File('${dir.path}/clip_out_$clipId.mp4');

    try {
      onProgress?.call('Downloading the service recording', 0);
      await _download(
        sourceUrl,
        sourceFile,
        (p) => onProgress?.call('Downloading the service recording', p),
      );

      onProgress?.call('Cutting the highlight', null);
      await _channel.invokeMethod<Map<Object?, Object?>>('trim', {
        'source': sourceFile.path,
        'dest': outFile.path,
        'startMs': startSeconds * 1000,
        'endMs': endSeconds * 1000,
      });

      onProgress?.call('Uploading the clip', null);
      final url = await R2Service(Supabase.instance.client)
          .uploadLargeFile(outFile, 'klips/stream-clip_$clipId.mp4');
      if (url == null || url.isEmpty) {
        throw Exception(R2Service.lastError ?? 'Upload failed');
      }
      return url;
    } finally {
      // Temp files only: the R2 master is never touched.
      try {
        if (sourceFile.existsSync()) sourceFile.deleteSync();
      } catch (_) {}
      try {
        if (outFile.existsSync()) outFile.deleteSync();
      } catch (_) {}
    }
  }

  Future<void> _download(
    String url,
    File destination,
    void Function(double) onProgress,
  ) async {
    final client = http.Client();
    IOSink? sink;
    try {
      final response =
          await client.send(http.Request('GET', Uri.parse(url)));
      if (response.statusCode != 200) {
        throw Exception('Download failed (HTTP ${response.statusCode})');
      }
      final total = response.contentLength ?? 0;
      var received = 0;
      sink = destination.openWrite();
      await for (final chunk in response.stream) {
        sink.add(chunk);
        received += chunk.length;
        if (total > 0) onProgress(received / total);
      }
    } finally {
      await sink?.close();
      client.close();
    }
  }
}

final deviceClipServiceProvider = Provider<DeviceClipService>((ref) {
  return DeviceClipService();
});
