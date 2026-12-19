import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:universal_io/io.dart';

import 'package:church_on_app/core/services/r2_service.dart';
import 'package:church_on_app/core/services/unified_stream_service.dart';

/// Uploads a locally recorded service (the phone-camera / WHIP path) to R2 and
/// points the stream row's `archive_url` at it.
///
/// WHY THIS EXISTS: Cloudflare never records a WHIP/WebRTC broadcast, so for a
/// quick-camera broadcast the local MP4 the studio writes during the service is
/// the ONLY replay that will ever exist. Once `archive_url` is set on an
/// ended/archived row, the `trg_live_stream_recorded_service` trigger fires
/// `sync_recorded_service`, and `playable_recording_url` prefers the R2 master
/// — the sermon replay appears in the Sermons tab with no Cloudflare Stream
/// recording involved.
///
/// Uploads can fail (a rural network dropping mid-service is the norm, not the
/// exception), so a failed attempt is queued in SharedPreferences and retried
/// automatically the next time the studio opens. The local file is NEVER
/// deleted here — the OS manages eviction of the temporary directory.
class ServiceRecordingUpload {
  ServiceRecordingUpload._();

  static const _pendingKey = 'coa_pending_service_recordings';

  /// Bumped every time a recording is archived onto its stream row.
  ///
  /// The Sermons tab is kept alive by the navigation shell, so a sermon that
  /// is created by the DB trigger after the upload would otherwise never show
  /// up without a manual pull-to-refresh. The library listens to this and
  /// reloads itself.
  static final ValueNotifier<int> archiveRevision = ValueNotifier<int>(0);

  /// The stream facts the replay gate depends on, or null when unavailable.
  static Future<Map<String, dynamic>?> fetchStreamGateRow(
      String streamId) async {
    try {
      final row = await Supabase.instance.client
          .from('live_streams')
          .select('church_id, broadcast_started_at, minutes_consumed')
          .eq('id', streamId)
          .maybeSingle();
      return row == null ? null : Map<String, dynamic>.from(row);
    } catch (e) {
      debugPrint('Service recording gate row unavailable (fail-open): $e');
      return null;
    }
  }

  /// A stream that actually broadcast already drew its minutes down, so its
  /// replay is always publishable (mirrors private.gate_recording_upload).
  static bool isConfirmedBroadcastRow(Map<String, dynamic>? row) {
    if (row == null) return false;
    if (row['minutes_consumed'] == true) return true;
    return row['broadcast_started_at'] != null;
  }

  /// True when the replay upload would be rejected by the plan gate.
  ///
  /// Fails OPEN (returns false) when the check itself cannot complete: the DB
  /// trigger is the hard gate and a network error must never block a church
  /// from publishing a service it already recorded.
  static Future<bool> isUploadGated(String streamId) async {
    final row = await fetchStreamGateRow(streamId);
    if (row == null) return false;
    if (isConfirmedBroadcastRow(row)) return false;
    final churchId = row['church_id']?.toString();
    if (churchId == null || churchId.isEmpty) return false;
    try {
      final ent = await UnifiedStreamService(Supabase.instance.client)
          .fetchStreamingEntitlement(churchId);
      if (ent == null || !ent.configured) return false;
      return !ent.canUpload;
    } catch (_) {
      return false;
    }
  }

  /// Uploads [filePath] and archives it onto stream [streamId].
  ///
  /// Returns the stored public URL on success, or null on failure (the local
  /// file is kept either way; call [enqueuePending] to schedule a retry).
  static Future<String?> uploadAndArchive({
    required String streamId,
    required String filePath,
  }) async {
    // PLAN GATE (mirrors trg_live_streams_gate_upload server-side): without a
    // paid plan or remaining trial+bonus minutes, do not even START the upload
    // — the DB would reject the archive_url write, and every retry would burn
    // the bandwidth for a replay that cannot be published. A stream that
    // actually broadcast is exempt (it already consumed its minutes). The
    // pending queue holds the recording until the church subscribes.
    if (await isUploadGated(streamId)) {
      debugPrint(
          'Service recording upload gated: no active plan/trial minutes for stream $streamId');
      return null;
    }

    try {
      final f = File(filePath);
      if (!await f.exists() || await f.length() == 0) {
        debugPrint(
            'Service recording missing/empty - nothing to upload: $filePath');
        return null;
      }

      // One object per stream: re-uploads (manual or queued retry) overwrite
      // idempotently instead of accumulating duplicates in the bucket.
      final key = 'sermons/service-recording/$streamId.mp4';
      final url = await R2Service(Supabase.instance.client)
          .uploadLargeFile(f, key);
      if (url == null) {
        debugPrint('Service recording upload failed: ${R2Service.lastError}');
        return null;
      }

      // Setting archive_url on the row fires trg_live_stream_recorded_service
      // -> sync_recorded_service -> the sermon replay. archive_status='ready'
      // is deliberately NOT in mark_whip_unrecordable's clobber list, so the
      // WHIP trigger will not overwrite it.
      await Supabase.instance.client.from('live_streams').update({
        'archive_url': url,
        'archive_status': 'ready',
      }).eq('id', streamId);

      // The update above fires trg_live_stream_recorded_service ->
      // sync_recorded_service, so the sermon row exists by the time this
      // future completes. Tell the Sermons tab to reload.
      archiveRevision.value++;

      debugPrint('Service recording archived: $url');
      return url;
    } catch (e) {
      debugPrint('Service recording archive error: $e');
      return null;
    }
  }

  /// Remembers a failed upload so it can be retried later. Idempotent per
  /// stream (a stream only ever has one recording entry).
  static Future<void> enqueuePending(String streamId, String filePath) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = prefs.getStringList(_pendingKey) ?? <String>[];
      final filtered =
          list.where((e) => !e.startsWith('$streamId|')).toList()
            ..add('$streamId|$filePath');
      await prefs.setStringList(_pendingKey, filtered);
    } catch (e) {
      debugPrint('Failed to queue pending service recording: $e');
    }
  }

  /// Retries any queued recordings. Called when the studio opens. Files that
  /// no longer exist (OS-evicted temp) are dropped; successful uploads are
  /// dequeued; failures stay queued for the next attempt.
  static Future<void> retryPending() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final list = prefs.getStringList(_pendingKey) ?? <String>[];
      if (list.isEmpty) return;
      debugPrint('Retrying ${list.length} pending service recording(s)…');
      final remaining = <String>[];
      for (final entry in list) {
        final i = entry.indexOf('|');
        if (i <= 0) continue;
        final streamId = entry.substring(0, i);
        final path = entry.substring(i + 1);
        final url =
            await uploadAndArchive(streamId: streamId, filePath: path);
        if (url == null) {
          final f = File(path);
          if (await f.exists()) remaining.add(entry);
        }
      }
      await prefs.setStringList(_pendingKey, remaining);
    } catch (e) {
      debugPrint('Pending service-recording retry failed: $e');
    }
  }
}
