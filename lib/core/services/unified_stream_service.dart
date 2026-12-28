import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'fresh_auth_header.dart';

/// Unified streaming service for Church On App
/// Cloudflare Stream (ingest + delivery) + R2 (recordings) + Supabase (metadata)
///
/// COST CONTROLS (keeps costs within bounds):
/// - Allowances follow the CHURCH'S PLAN (20261295): Silver = trial minutes
///   only; Gold = 900 min/week + 720p + 1,000 viewers; Platinum = 3,000
///   min/week + 1080p + 5,000 viewers. The plan numbers come from
///   `platform_settings` (`streaming_{plan}_*`) via the server entitlement RPC,
///   so upgrading a plan raises the allowance automatically — tenants never
///   buy minute add-ons.
/// - The server triggers are the hard gate: `trial_minutes_exhausted`,
///   `weekly_minutes_exhausted`, `upload_requires_plan`.
/// - Recordings are archived to R2 and the Cloudflare Stream copy is deleted,
///   so Stream storage stays near zero (delivery is the only metered cost).
///
enum StreamingBackend { cloudflare }

class UnifiedStreamService {
  final SupabaseClient _client;

  UnifiedStreamService(this._client);

  /// True when there is a signed-in session to make RPCs with.
  ///
  /// The streaming RPCs are granted to `authenticated` only (anon is revoked on
  /// purpose — they expose a tenant's plan and usage). Calling them from a
  /// signed-out browser tab therefore produced a stream of console noise that
  /// looked like a permissions bug:
  ///
  ///   401 / 42501 "permission denied for function get_streaming_entitlement"
  ///
  /// It is not a grants problem, it is simply an anonymous caller. Guarding here
  /// keeps the logs honest and skips a guaranteed-to-fail round trip.
  bool get _hasSession => _client.auth.currentSession != null;

  /// Get streaming config for a church
  Future<StreamingConfig> getStreamingConfig(String tenantId) async {
    final result = await _client
        .from('church_stream_config')
        // NOTE: select everything — this table has NONE of the live_streams
        // columns (title/status/hls_url…). Selecting those caused a 42703 and
        // broke stream start entirely.
        .select()
        .eq('church_id', tenantId)
        .maybeSingle();

    if (result == null) {
      // Every church bought Cloudflare streaming — never fall back to a trial
      // config. A church registered after the paid-unlock migration (20261006)
      // has no row and would otherwise be stuck at 10 min/week.
      return StreamingConfig.paidConfig(tenantId);
    }

    return StreamingConfig.fromMap(result);
  }

  /// Check if church can start a stream (cost control gate).
  ///
  /// The SERVER is the authority (`private.stream_entitlement_core`): the
  /// allowance follows the church's plan (Silver = trial minutes only, Gold =
  /// 900 min/week, Platinum = 3,000 min/week; all editable in
  /// `platform_settings`). The client gate reads the entitlement so it can
  /// never disagree with the plan, and fails OPEN when the RPC is unreachable
  /// (the DB triggers reject the insert server-side regardless).
  Future<StreamGateResult> checkStreamGate(String tenantId) async {
    // Auto-expire abandoned 'live' rows first (app killed mid-start, WHIP
    // failed, operator forgot END, phone closed). Otherwise a stuck row counts
    // against max_concurrent_streams and every future attempt is blocked with
    // "Maximum concurrent streams reached" — the classic "streaming stopped
    // working out of nowhere" symptom.
    if (_hasSession) {
      try {
        await _client.rpc(
          'expire_stale_live_streams',
          params: {'p_church_id': tenantId},
        );
      } catch (e) {
        debugPrint('Stale stream expiry failed (non-fatal): $e');
      }
    }

    final ent = await fetchStreamingEntitlement(tenantId);
    final config = await getStreamingConfig(tenantId);

    if (ent != null && ent.configured) {
      // Plan-aware minutes gate. Mirrors `private.gate_stream_creation()`:
      // trial (+bonus) drawdown on Silver, weekly allowance on Gold/Platinum.
      if (!ent.canStream) {
        if (ent.isPaid) {
          return StreamGateResult(
            allowed: false,
            reason: 'Weekly streaming limit reached '
                '(${ent.weeklyUsed}/${ent.weeklyMax} min used on '
                '${ent.planLabel}). It resets next week — or use RECORD ONLY '
                'to capture this service.',
            upgradeRequired: false,
          );
        }
        return StreamGateResult(
          allowed: false,
          reason: 'Free trial streaming minutes are used up '
              '(${ent.trialUsed}/${ent.trialTotalEffective} min). Upgrade to '
              'Gold or Platinum to keep streaming live — RECORD ONLY still '
              'works.',
          upgradeRequired: true,
        );
      }
    } else if (!config.planManaged) {
      // Pinned per-church override (COA set `plan_managed = false`): only then
      // does the row's own max_minutes_per_week govern. A plan-managed row's
      // stored max_minutes_per_week is a synced display value, never the cap.
      final usage = await getStreamingUsage(tenantId);
      final limit = config.maxMinutesPerWeek;
      if (limit > 0 && usage.minutesUsed >= limit) {
        return StreamGateResult(
          allowed: false,
          reason: 'Weekly streaming limit reached '
              '(${usage.minutesUsed}/$limit min used)',
          upgradeRequired: true,
        );
      }
    }

    // Check concurrent streams
    final activeStreams = await _client
        .from('live_streams')
        .select('id')
        .eq('church_id', tenantId)
        .eq('status', 'live')
        .count();

    if (activeStreams.count >= config.maxConcurrentStreams) {
      return StreamGateResult(
        allowed: false,
        reason: 'Maximum concurrent streams reached (${config.maxConcurrentStreams})',
        upgradeRequired: false,
      );
    }

    // Storage is NOT a tenant gate anymore: recordings are archived to R2
    // (platform-managed) and the Cloudflare Stream copy is deleted, so there
    // is no per-church storage cap to enforce here. The server gate only
    // checks plan/trial minutes and concurrency.

    return StreamGateResult(allowed: true);
  }

  /// Fetches this church's streaming entitlement: trial-minute grant state and
  /// what the current plan allows (stream / upload / HD).
  ///
  /// Returns null on any failure — the client gate fails OPEN because the DB
  /// triggers are the hard gate; a transient network error must never lock a
  /// paying church out of its own studio.
  Future<StreamingEntitlement?> fetchStreamingEntitlement(String tenantId) async {
    // Signed out → no entitlement can exist. Skip the RPC (it is granted to
    // `authenticated` only) instead of logging a 42501 permission error.
    if (!_hasSession) return null;
    try {
      final res = await _client
          .rpc('get_streaming_entitlement', params: {'p_church_id': tenantId});
      if (res is Map) {
        return StreamingEntitlement.fromMap(Map<String, dynamic>.from(res));
      }
      return null;
    } catch (e) {
      debugPrint('[Stream] Entitlement fetch failed (fail-open): $e');
      return null;
    }
  }

  /// Keep a live row fresh so the concurrent gate never expires an active
  /// stream. The studio calls this every ~30 seconds while broadcasting; OBS
  /// encoders don't (expiry for NULL-heartbeat rows only applies past the max
  /// stream duration).
  Future<void> sendHeartbeat(String streamId) async {
    try {
      await _client
          .from('live_streams')
          .update({'last_heartbeat': DateTime.now().toUtc().toIso8601String()})
          .eq('id', streamId);
    } catch (e) {
      debugPrint('[Stream] Heartbeat failed (non-fatal): $e');
    }
  }

  /// Get streaming usage for a church (this week)
  Future<StreamingUsage> getStreamingUsage(String tenantId) async {
    // Signed out → `get_streaming_usage` would 401. Return the neutral value
    // without a round trip.
    if (!_hasSession) return StreamingUsage(tenantId: tenantId);
    try {
      final result = await _client
          .rpc('get_streaming_usage', params: {'p_church_id': tenantId});

      // get_streaming_usage RETURNS TABLE → postgrest returns a List with one
      // row, not a Map. The old `is Map` check never matched, so usage always
      // fell back to 0/10 defaults and the gate misbehaved.
      if (result is List && result.isNotEmpty && result.first is Map) {
        final row = Map<String, dynamic>.from(result.first as Map);
        final limit = (row['minutes_limit'] as num?)?.toInt() ?? 10;
        final canStream = row['can_stream'];
        return StreamingUsage(
          tenantId: tenantId,
          minutesUsed: (row['minutes_used'] as num?)?.toInt() ?? 0,
          minutesLimit: limit,
          peakViewers: (row['peak_viewers'] as num?)?.toInt() ?? 0,
          unlimited: limit <= 0 && canStream == true,
          serverCanStream: canStream is bool ? canStream : null,
        );
      }
      if (result != null && result is Map) {
        return StreamingUsage.fromMap(result as Map<String, dynamic>);
      }
    } catch (e) {
      debugPrint('Failed to get streaming usage: $e');
    }

    return StreamingUsage(tenantId: tenantId);
  }

  /// Approximate retained bytes for a finished broadcast, from its duration.
  ///
  /// Used only to make the storage gate real (see getStorageUsage): a
  /// 1080p service is billed and retained by Cloudflare at roughly 1 Mbps
  /// (~7.5 MB/min), so duration is a close enough proxy and avoids trusting a
  /// client-reported number.
  static int _estimateRecordingBytes(Object? startedAt) {
    if (startedAt == null) return 0;
    final started = DateTime.tryParse(startedAt.toString());
    if (started == null) return 0;
    final minutes = DateTime.now().difference(started).inMinutes;
    if (minutes <= 0) return 0;
    return minutes * 8 * 1024 * 1024; // ~8 MB per minute
  }

  /// Get R2 storage usage in GB
  Future<double> getStorageUsage(String tenantId) async {
    try {
      final result = await _client
          .from('live_streams')
          .select('storage_bytes')
          .eq('church_id', tenantId);

      final totalBytes = result.fold<int>(0, (sum, r) => sum + ((r['storage_bytes'] as int?) ?? 0));
      return totalBytes / (1024 * 1024 * 1024); // Convert to GB
    } catch (e) {
      return 0;
    }
  }

  /// Create a live stream using the configured backend
  Future<StreamResult> createLiveStream({
    required String tenantId,
    required String title,
    String? description,
    DateTime? scheduledAt,
    bool audioOnly = false,
    String? thumbnailUrl,
  }) async {
    // Gate check: ensure church is within limits
    final gate = await checkStreamGate(tenantId);
    if (!gate.allowed) {
      throw StreamLimitException(
        gate.reason ?? 'Streaming is not available for this church right now.',
      );
    }

    final config = await getStreamingConfig(tenantId);

    try {
      return await _createCloudflareStream(
        config: config,
        title: title,
        description: description,
        scheduledAt: scheduledAt,
        audioOnly: audioOnly,
        thumbnailUrl: thumbnailUrl,
      );
    } catch (e) {
      // The DB creation gate is the hard stop: if the client gate somehow
      // missed it (stale entitlement, race), translate the server rejection
      // into the same friendly limit error.
      if (e.toString().contains('trial_minutes_exhausted')) {
        throw StreamLimitException(
            'Free trial streaming minutes are used up. Upgrade to Gold or Platinum to keep streaming live — RECORD ONLY still works.');
      }
      if (e.toString().contains('weekly_minutes_exhausted')) {
        throw StreamLimitException(
            'Weekly streaming limit reached for your plan. It resets next week — or use RECORD ONLY to capture this service.');
      }
      if (e.toString().contains('upload_requires_plan')) {
        throw StreamLimitException(
            'Uploading replays needs an active plan. Subscribe to upload recordings.');
      }
      // Platform-level capacity (account prepaid storage exhausted, CF 10011):
      // this is COA's problem, never the tenant's. Tenant copy must only talk
      // about THEIR plan's streaming minutes and the record-only fallback —
      // no provider, storage or platform details are ever shown to a church.
      if (e.toString().contains('storage_capacity')) {
        throw StreamLimitException(
            'Live streaming is unavailable right now. Check your plan\'s streaming minutes in Streaming, '
            'or use RECORD ONLY to capture the service — the replay still uploads.');
      }
      // An inactive platform video subscription surfaces as a 403
      // "Authentication error" from the create_live_input call. Also a
      // platform-level condition: keep the tenant copy provider-neutral and
      // point at the mode that still works.
      if (e.toString().contains('403') ||
          e.toString().contains('Authentication error')) {
        throw StreamLimitException(
            'Live streaming is temporarily unavailable. '
            'Use RECORD ONLY to capture the service — replays still upload.');
      }
      rethrow;
    }
  }

  /// Create stream via Cloudflare Stream API
  Future<StreamResult> _createCloudflareStream({
    required StreamingConfig config,
    required String title,
    String? description,
    DateTime? scheduledAt,
    bool audioOnly = false,
    String? thumbnailUrl,
  }) async {
    // Belt-and-braces: attach the current access token explicitly. On stale
    // sessions functions.invoke may omit the header and the edge function
    // answers 401 "Missing authorization header" → surfaced to the user as an
    // opaque "authentication error".
    final response = await _client.functions.invoke(
      'cloudflare-stream',
      body: {
        'action': 'create_live_input',
        // Cloudflare `meta` only accepts STRING values — never send ints or
        // arrays here (that returns 400/10005).
        'meta': {
          'name': title,
          if (description != null && description.isNotEmpty)
            'description': description,
          'church_id': config.tenantId,
          'max_duration': config.maxStreamDurationSec.toString(),
          'audio_only': audioOnly ? 'true' : 'false',
        },
      },
      headers: await _cloudflareHeaders(),
    );

    if (response.data == null) {
      throw Exception('Failed to create Cloudflare Stream');
    }

    final data = response.data as Map<String, dynamic>;
    final streamId = data['uid'] as String? ?? '';
    final rtmps = (data['rtmps'] as Map?)?.cast<String, dynamic>() ?? {};
    final rtmpUrl = rtmps['url'] as String? ?? '';
    final streamKey = rtmps['streamKey'] as String? ?? '';
    final playback = (data['playback'] as Map?)?.cast<String, dynamic>() ?? {};
    final hlsUrl = playback['hls'] as String? ?? (data['hls'] as String? ?? '');
    final dashUrl = playback['dash'] as String? ?? (data['dash'] as String? ?? '');
    final previewUrl = data['webRTCPlayback'] is Map ? (data['webRTCPlayback'] as Map)['url'] as String? : null;
    final webRtc = (data['webRTC'] as Map?)?.cast<String, dynamic>() ?? <String, dynamic>{};
    final whipUrl = webRtc['url'] as String?;

    late final Map<String, dynamic> result;
    try {
      result = await _client
          .from('live_streams')
          .insert({
            'church_id': config.tenantId,
            'title': title,
            'description': description,
            'status': scheduledAt != null ? 'scheduled' : 'live',
            'scheduled_at': scheduledAt?.toIso8601String(),
            'started_at': scheduledAt == null ? DateTime.now().toIso8601String() : null,
            'streaming_backend': 'cloudflare',
            'cloudflare_stream_id': streamId,
            'rtmp_url': rtmpUrl,
            'stream_key': streamKey,
            'hls_url': hlsUrl.isEmpty ? null : hlsUrl,
            'dash_url': dashUrl.isEmpty ? null : dashUrl,
            'preview_url': previewUrl,
            'whip_url': whipUrl,
            'is_audio_only': audioOnly,
            if (thumbnailUrl != null && thumbnailUrl.isNotEmpty)
              'thumbnail_url': thumbnailUrl,
            'created_by': (_client.auth.currentUser ?? _client.auth.currentSession?.user)?.id,
          })
          // NOT `.select()` (= RETURNING *): the credentials columns
          // (stream_key/rtmp_url/whip_url) are deliberately not SELECT-granted, so
          // a star select fails with 42501. `id` is all we need here.
          .select('id')
          .single();
    } catch (e) {
      final raw = e.toString();
      if (raw.contains('concurrent_streams_exceeded')) {
        // Plan capability, enforced by private.enforce_stream_concurrency
        // (replaces the old one-live-stream-unique-index).
        throw StreamLimitException(
            'Your plan allows a limited number of live streams at a time and one is already running. '
            'End the running service first.');
      }
      if (raw.contains('visibility_requires_plan')) {
        throw StreamLimitException(
            'This stream visibility is not included in your plan. Choose "Members only" or upgrade.');
      }
      if (raw.contains('23505') ||
          raw.contains('ux_live_streams_one_live_per_church') ||
          raw.contains('duplicate key')) {
        // Race: another leader started at the same moment. Best-effort disable
        // the orphaned CF input we just created, then surface a friendly error.
        if (streamId.isNotEmpty) {
          try {
            await _client.functions.invoke(
              'cloudflare-stream',
              body: {'action': 'disable_live_input', 'inputId': streamId},
              headers: await _cloudflareHeaders(),
            );
          } catch (_) {}
        }
        throw StreamLimitException(
            'Another stream is already live for this church. Only one live stream is allowed at a time.');
      }
      rethrow;
    }

    return StreamResult(
      streamId: result['id'],
      backend: StreamingBackend.cloudflare,
      rtmpUrl: rtmpUrl,
      streamKey: streamKey,
      hlsUrl: hlsUrl,
      dashUrl: dashUrl,
      previewUrl: previewUrl,
      whipUrl: whipUrl,
      cloudflareInputId: data['uid']?.toString() ?? data['input_id']?.toString(),
    );
  }

  /// The church's current live stream row via the server-side RPC
  /// `get_active_stream_for_church`. Mirrors the one-live-stream-per-church
  /// guard so the client can offer a "stop it and start yours?" hand-off before
  /// hitting the unique index.
  Future<Map<String, dynamic>?> findActiveStreamForChurch(String churchId) async {
    if (churchId.isEmpty) return null;
    if (!_hasSession) return null;
    try {
      final res = await _client.rpc(
        'get_active_stream_for_church',
        params: {'p_church_id': churchId},
      );
      if (res is Map) return Map<String, dynamic>.from(res);
      if (res is List && res.isNotEmpty && res.first is Map) {
        return Map<String, dynamic>.from(res.first as Map);
      }
    } catch (e) {
      debugPrint('[Stream] get_active_stream_for_church failed (non-fatal): $e');
    }
    return null;
  }

  /// Enforces ONE active stream per church. Ends every other live row for the
  /// church (server-side, `stop_other_streams`) and disables each stopped
  /// Cloudflare live input so it can no longer ingest. Returns the number of
  /// streams stopped. Throws `StreamLimitException` on an authorization error.
  Future<int> stopOtherStreams({
    required String churchId,
    String? keepId,
  }) async {
    final res = await _client.rpc(
      'stop_other_streams',
      params: {
        'p_church_id': churchId,
        if (keepId != null && keepId.isNotEmpty) 'p_keep_id': keepId,
      },
    );

    final stopped = <Map<String, dynamic>>[];
    if (res is Map) {
      final list = res['stopped'];
      if (list is List) {
        for (final e in list) {
          if (e is Map) stopped.add(Map<String, dynamic>.from(e));
        }
      }
    }

    // Stop the Cloudflare ingestion too — an ended row must not keep receiving
    // a broadcast (which would make the "another stream is live" state linger on
    // Cloudflare's side and keep burning minutes).
    for (final s in stopped) {
      final inputId = s['cloudflare_stream_id']?.toString();
      if (inputId == null || inputId.isEmpty) continue;
      try {
        await _client.functions.invoke(
          'cloudflare-stream',
          body: {'action': 'disable_live_input', 'input_id': inputId},
          headers: await _cloudflareHeaders(),
        );
      } catch (e) {
        debugPrint('[Stream] Failed to disable stopped input (non-fatal): $e');
      }
    }
    return stopped.length;
  }


  /// Archives a finished Cloudflare Stream recording into R2 (the cheap master
  /// copy) by streaming it server-side — no VPS. The Edge Function updates the
  /// `live_streams` row (`archive_url`, `archive_status`).
  Future<Map<String, dynamic>> archiveRecording(String streamId) async {
    final response = await _client.functions.invoke(
      'cloudflare-stream',
      body: {
        'action': 'archive_recording',
        'stream_id': streamId,
      },
      headers: await _cloudflareHeaders(),
    );
    final data = response.data;
    if (data is Map) return Map<String, dynamic>.from(data);
    return <String, dynamic>{};
  }

  /// End a live stream and trigger recording archival
  Future<void> endStream(String streamId) async {
    final stream = await _client
        .from('live_streams')
        .select('streaming_backend, cloudflare_stream_id, church_id, started_at, '
            'ingest_mode')
        .eq('id', streamId)
        .single();

    final isCloudflare = stream['streaming_backend'] == 'cloudflare' &&
        stream['cloudflare_stream_id'] != null;

    // Minutes are consumed SERVER-SIDE by the trg_live_streams_consume_minutes
    // trigger when the row transitions to ended/archived — computed from
    // broadcast_started_at on every end path (leader STOP, cron expiry, the
    // archive sweep). The client used to self-report minutes here, which was
    // both untrusted and wrong whenever the app died mid-broadcast.

    // Update status FIRST so the nightly `auto_archive_stream_recordings()`
    // sweep will pick this row up even if the immediate archive below fails.
    await _client
        .from('live_streams')
        .update({
          'status': 'ended',
          'ended_at': DateTime.now().toIso8601String(),
          // Record the real size of what this broadcast retained. storage_bytes
          // was previously only ever reset to 0, which meant getStorageUsage()
          // always returned 0 and the storage gate could never fire — a tenant
          // could accumulate recordings forever without ever being stopped.
          // An RTMPS broadcast retains a Cloudflare recording; a WHIP one
          // retains nothing (Cloudflare does not record WebRTC), so its size is
          // deliberately left at 0.
          'storage_bytes': stream['ingest_mode'] == 'whip'
              ? 0
              : _estimateRecordingBytes(stream['started_at']),
        })
        .eq('id', streamId);

    // Clear church_live_status so home screen / indicator flips to offline immediately
    if (stream['church_id'] != null) {
      try {
        await _client.from('church_live_status').upsert({
          'church_id': stream['church_id'],
          'is_live': false,
          'updated_at': DateTime.now().toIso8601String(),
        }, onConflict: 'church_id');
      } catch (e) {
        debugPrint('[Stream] Failed to clear church_live_status on end: $e');
      }
    }

    // Best-effort immediate R2 archive. Cloudflare usually needs a few minutes
    // to finalise the recording, so a 409 here is normal — the cron retries.
    // This MUST happen before the live input is touched, so the recording can
    // still be resolved.
    try {
      await archiveRecording(streamId);
    } catch (e) {
      debugPrint('[Stream] Immediate archive attempt failed (non-fatal): $e');
    }

    // Stop ingest by DISABLING the live input — never delete it here. Deleting
    // removes the input the archive resolves recordings through, which is why
    // recordings were previously un-archivable. Recordings stay for the CF
    // retention window; R2 is the permanent master.
    if (isCloudflare) {
      try {
        await _client.functions.invoke(
          'cloudflare-stream',
          body: {
            'action': 'disable_live_input',
            'input_id': stream['cloudflare_stream_id'],
          },
          headers: await _cloudflareHeaders(),
        );
      } catch (e) {
        debugPrint('[Stream] Failed to disable live input (non-fatal): $e');
      }
    }

    // Trigger auto-cleanup of old recordings (background)
    _cleanupOldRecordings(stream['church_id']);
  }

  /// Auto-delete recordings past retention period (cost control)
  Future<void> _cleanupOldRecordings(String tenantId) async {
    try {
      final config = await getStreamingConfig(tenantId);
      final retentionDays = config.retentionDays;

      // Find recordings older than retention
      final cutoff = DateTime.now().subtract(Duration(days: retentionDays));
      final oldStreams = await _client
          .from('live_streams')
          .select('id, cloudflare_stream_id, cloudflare_video_id, archive_status')
          .eq('church_id', tenantId)
          .eq('status', 'ended')
          .lt('ended_at', cutoff.toIso8601String())
          .not('cloudflare_stream_id', 'is', null);

      for (final stream in oldStreams) {
        final archived = stream['archive_status'] == 'ready';

        // Never delete the Cloudflare recording until the R2 master exists —
        // otherwise the service recording is lost forever when CF expires it.
        if (!archived) {
          try {
            final res = await archiveRecording(stream['id'].toString());
            if (res['success'] != true) continue; // retry on the next pass
          } catch (e) {
            debugPrint('[Stream] Deferred cleanup archive failed: $e');
            continue;
          }
        }

        // Delete the RECORDING (the video uid) from Cloudflare Stream — NOT the
        // live input id, which is a different identifier (passing it deleted
        // nothing). R2 holds the permanent master. `stream_id` is required by
        // the Edge ownership check alongside `video_id`.
        final videoUid = stream['cloudflare_video_id']?.toString();
        if (videoUid != null && videoUid.isNotEmpty) {
          await _client.functions.invoke(
            'cloudflare-stream',
            body: {
              'action': 'delete_video',
              'stream_id': stream['id']?.toString(),
              'video_id': videoUid,
            },
            headers: await _cloudflareHeaders(),
          );
        }

        // Mark as archived (CF recording deleted; R2 archive_url is retained).
        await _client
            .from('live_streams')
            .update({
              'status': 'archived',
              'hls_url': null,
              'dash_url': null,
              'storage_bytes': 0,
            })
            .eq('id', stream['id']);
      }

      debugPrint('Cleaned up ${oldStreams.length} old recordings for $tenantId');
    } catch (e) {
      debugPrint('Recording cleanup failed: $e');
    }
  }

  /// Get stream analytics
  /// Stamps `broadcast_started_at` the first time media is CONFIRMED flowing.
  ///
  /// This is the single source of truth for "the service has started": the
  /// database announces the start (and flips the home LIVE pill) only on this
  /// column, so the congregation is never told a service is live while the
  /// encoder is still sitting on the Start button. Idempotent — the column only
  /// moves from NULL, so repeated heartbeats are harmless.
  Future<void> markBroadcastStarted(String streamId) async {
    try {
      await _client
          .from('live_streams')
          .update({'broadcast_started_at': DateTime.now().toUtc().toIso8601String()})
          .eq('id', streamId)
          // `isFilter` is IS TRUE/FALSE only, so IS NULL is expressed through
          // the raw filter form: broadcast_started_at=is.null
          .filter('broadcast_started_at', 'is', null);
    } catch (e) {
      debugPrint('[UnifiedStream] markBroadcastStarted failed: $e');
    }
  }
  /// Reads the live input's authoritative playback state from Cloudflare.
  ///
  /// Returns `null` on any failure so a transient error can never be mistaken
  /// for "the broadcaster stopped" (which would wrongly end the service).
  Future<LiveInputState?> getLiveInputState(String cloudflareStreamId, {String? streamId}) async {
    try {
      final token = _client.auth.currentSession?.accessToken;
      final res = await _client.functions.invoke(
        'cloudflare-stream',
        body: {
          'action': 'refresh_live_input',
          'input_id': cloudflareStreamId,
          if (streamId != null && streamId.isNotEmpty) 'stream_id': streamId,
        },
        headers: (token == null || token.isEmpty)
            ? null
            : {'Authorization': 'Bearer $token'},
      );
      final data = res.data;
      if (data is! Map) return null;
      final m = Map<String, dynamic>.from(data);
      return LiveInputState(
        connected: m['connected'] == true,
        inputStatus: m['input_status']?.toString() ?? 'unknown',
        hlsUrl: m['hls']?.toString(),
        whepUrl: m['whep']?.toString(),
        mode: m['mode']?.toString(),
      );
    } catch (e) {
      debugPrint('[UnifiedStream] getLiveInputState failed: $e');
      return null;
    }
  }

  Future<StreamAnalytics> getAnalytics(String streamId) async {
    final stream = await _client
        .from('live_streams')
        // Explicit columns (NOT `select()`): the credential columns are not
        // SELECT-granted, so a star select fails with 42501.
        .select('viewer_count, peak_viewer_count, started_at, ended_at, status, '
            'streaming_backend, cloudflare_stream_id, cloudflare_video_id, '
            'ingest_mode, archive_status, recording_hls_url, archive_url')
        .eq('id', streamId)
        .single();

    // `status` and `streaming_backend` were previously NOT selected, so this
    // always read null: isLive was permanently false, backend was permanently
    // 'unknown', and the Cloudflare-analytics branch below never ran.
    int peakViewers = (stream['peak_viewer_count'] as num?)?.toInt() ??
        (stream['viewer_count'] as num?)?.toInt() ??
        0;
    Duration duration = Duration.zero;

    if (stream['started_at'] != null) {
      final started = DateTime.parse(stream['started_at']);
      final ended = stream['ended_at'] != null
          ? DateTime.parse(stream['ended_at'])
          : DateTime.now();
      duration = ended.difference(started);
    }

    if (stream['streaming_backend'] == 'cloudflare' && stream['cloudflare_stream_id'] != null) {
      try {
        final response = await _client.functions.invoke(
          'cloudflare-stream',
          body: {
            'action': 'get_analytics',
            'input_id': stream['cloudflare_stream_id'],
          },
          headers: await _cloudflareHeaders(),
        );

        if (response.data != null) {
          final analytics = response.data as Map<String, dynamic>;
          peakViewers = analytics['peakViewers'] ?? peakViewers;
        }
      } catch (e) {
        debugPrint('Failed to fetch Cloudflare analytics: $e');
      }
    }

    return StreamAnalytics(
      peakViewers: peakViewers,
      duration: duration,
      isLive: stream['status'] == 'live',
      backend: stream['streaming_backend'] ?? 'unknown',
      ingestMode: stream['ingest_mode']?.toString(),
      hasRecording: (stream['recording_hls_url'] != null ||
              stream['archive_status'] == 'ready') &&
          (stream['ingest_mode']?.toString() != 'whip'),
    );
  }

  // ── Clips ───────────────────────────────────────────────────────────────
  // Cutting is done server-side (Edge `cloudflare-stream` action `create_clip`)
  // because Cloudflare clips VIDEOS, not live inputs: the function re-ingests
  // the R2 master when the Cloudflare copy is already gone.

  /// Clips of one stream, newest first. Empty when signed out (RLS is
  /// members-only for the tenant).
  Future<List<Map<String, dynamic>>> fetchStreamClips(String streamId) async {
    if (!_hasSession) return const [];
    final rows = await _client
        .from('stream_clips')
        .select('id, stream_id, title, caption, start_seconds, end_seconds, '
            'status, clip_url, thumbnail_url, error, created_at')
        .eq('stream_id', streamId)
        .order('created_at', ascending: false);
    return rows.map((r) => Map<String, dynamic>.from(r)).toList();
  }

  /// Live clip list so a pending clip flips to ready without a manual refresh.
  Stream<List<Map<String, dynamic>>> watchStreamClips(String streamId) {
    return _client
        .from('stream_clips')
        .stream(primaryKey: ['id'])
        .eq('stream_id', streamId)
        .map((rows) => rows.map((r) => Map<String, dynamic>.from(r)).toList());
  }

  /// This month's clip quota for a church (plan capability, server-computed).
  Future<Map<String, dynamic>> fetchClipQuota(String churchId) async {
    if (!_hasSession) return const {};
    final res = await _client
        .rpc('get_stream_clip_quota', params: {'p_church_id': churchId});
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }

  /// Creates a clip (the RPC checks the plan quota and that a real recording
  /// exists) and asks the Edge Function to cut it.
  ///
  /// If the cut times out the row stays pending and the `process_clips` cron
  /// finishes it, so the returned `render` is informational, never the truth.
  Future<Map<String, dynamic>> createClip({
    required String streamId,
    required int startSeconds,
    required int endSeconds,
    String? title,
    String? caption,
  }) async {
    final res = await _client.rpc('create_stream_clip', params: {
      'p_stream_id': streamId,
      'p_start': startSeconds,
      'p_end': endSeconds,
      'p_title': title,
      'p_caption': caption,
    });
    final out = res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
    final clipId = out['clip_id'];
    if (clipId == null) return out;
    try {
      final render = await _client.functions.invoke(
        'cloudflare-stream',
        body: {'action': 'create_clip', 'clip_id': clipId},
        headers: await _cloudflareHeaders(),
      );
      if (render.data is Map) {
        out['render'] = Map<String, dynamic>.from(render.data as Map);
      }
    } catch (e) {
      // Never fail the user's action because the renderer was slow: the cron
      // picks it up.
      debugPrint('[Stream] Clip render deferred (non-fatal): $e');
      out['render'] = {'success': false, 'status': 'pending', 'error': '$e'};
    }
    return out;
  }

  /// Creates ONLY the clip row (plan quota + source checked server-side),
  /// without asking the Edge Function to cut it. Used by the on-device path,
  /// where the phone does the cut and then calls [attachClipMedia].
  Future<Map<String, dynamic>> createClipRow({
    required String streamId,
    required int startSeconds,
    required int endSeconds,
    String? title,
    String? caption,
  }) async {
    final res = await _client.rpc('create_stream_clip', params: {
      'p_stream_id': streamId,
      'p_start': startSeconds,
      'p_end': endSeconds,
      'p_title': title,
      'p_caption': caption,
    });
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }

  /// Publishes media produced elsewhere (the on-device trim) onto a clip row.
  Future<Map<String, dynamic>> attachClipMedia({
    required String clipId,
    required String clipUrl,
    String? thumbnailUrl,
  }) async {
    final res = await _client.rpc('attach_stream_clip_media', params: {
      'p_clip_id': clipId,
      'p_clip_url': clipUrl,
      'p_thumbnail_url': thumbnailUrl,
    });
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }

  Future<void> deleteClip(String clipId) async {
    await _client.from('stream_clips').delete().eq('id', clipId);
  }

  /// Belt-and-braces: attach a FRESH access token explicitly (deduped +
  /// throttled refresh — see FreshAuthHeader; per-call refreshes raced the
  /// refresh-token rate limit and killed sessions, 2026-12-09).
  Future<Map<String, String>?> _cloudflareHeaders() =>
      FreshAuthHeader.headers(_client);
}

/// Streaming configuration for a church
class StreamingConfig {
  final String tenantId;
  final StreamingBackend backend;
  final String? cloudflareAccountId;
  final String? cloudflareApiToken;
  final bool autoRecord;
  final bool enableChat;
  final bool enablePrayerRequests;
  final int maxConcurrentStreams;
  // Cost controls
  final bool isPaid;
  final int maxMinutesPerWeek;
  final int maxViewers;
  final int retentionDays;
  final double maxStorageGb;
  final int maxStreamDurationSec;
  final int maxQuality; // 0=auto, 480, 720, 1080

  /// True (default) = the allowance follows the church's plan via the server
  /// entitlement RPC; the stored is_paid/max_minutes_per_week columns are a
  /// synced display value only. False = COA pinned an explicit override.
  final bool planManaged;

  StreamingConfig({
    required this.tenantId,
    this.backend = StreamingBackend.cloudflare,
    this.cloudflareAccountId,
    this.cloudflareApiToken,
    this.autoRecord = true,
    this.enableChat = true,
    this.enablePrayerRequests = true,
    this.maxConcurrentStreams = 1,
    this.isPaid = false,
    this.maxMinutesPerWeek = 10,
    this.maxViewers = 25,
    this.retentionDays = 7,
    this.maxStorageGb = 1.0,
    this.maxStreamDurationSec = 3600,
    this.maxQuality = 720,
    this.planManaged = true,
  });

  factory StreamingConfig.defaultConfig(String tenantId) {
    return StreamingConfig(
      tenantId: tenantId,
      backend: StreamingBackend.cloudflare,
      isPaid: false,
      maxMinutesPerWeek: 10,
      maxViewers: 25,
      retentionDays: 7,
      maxStorageGb: 1.0,
      maxStreamDurationSec: 3600,
      maxQuality: 720,
      autoRecord: true,
      enableChat: true,
      enablePrayerRequests: true,
    );
  }

  factory StreamingConfig.paidConfig(String tenantId) {
    return StreamingConfig(
      tenantId: tenantId,
      backend: StreamingBackend.cloudflare,
      isPaid: true,
      maxMinutesPerWeek: 480, // 8 hours
      maxViewers: 1000, // 1,000 viewers included, then K5/viewer extra
      retentionDays: 90,
      maxStorageGb: 10.0,
      maxStreamDurationSec: 14400, // 4 hours
      maxQuality: 1080,
      autoRecord: true,
      enableChat: true,
      enablePrayerRequests: true,
    );
  }

  factory StreamingConfig.fromMap(Map<String, dynamic> map) {
    return StreamingConfig(
      tenantId: map['church_id'],
      backend: StreamingBackend.values.firstWhere(
        (b) => b.name == (map['backend'] ?? 'cloudflare'),
        orElse: () => StreamingBackend.cloudflare,
      ),
      cloudflareAccountId: map['cloudflare_account_id'],
      cloudflareApiToken: map['cloudflare_api_token'],
      autoRecord: map['auto_record'] ?? true,
      enableChat: map['enable_chat'] ?? true,
      enablePrayerRequests: map['enable_prayer_requests'] ?? true,
      maxConcurrentStreams: map['max_concurrent_streams'] ?? 1,
      isPaid: map['is_paid'] ?? false,
      maxMinutesPerWeek: map['max_minutes_per_week'] ?? 10,
      maxViewers: map['max_viewers'] ?? 25,
      retentionDays: map['retention_days'] ?? 7,
      maxStorageGb: (map['max_storage_gb'] ?? 1.0).toDouble(),
      maxStreamDurationSec: map['max_stream_duration_sec'] ?? 3600,
      maxQuality: map['max_quality'] ?? 720,
      planManaged: map['plan_managed'] ?? true,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'church_id': tenantId,
      'backend': backend.name,
      'cloudflare_account_id': cloudflareAccountId,
      'cloudflare_api_token': cloudflareApiToken,
      'auto_record': autoRecord,
      'enable_chat': enableChat,
      'enable_prayer_requests': enablePrayerRequests,
      'max_concurrent_streams': maxConcurrentStreams,
      'is_paid': isPaid,
      'max_minutes_per_week': maxMinutesPerWeek,
      'max_viewers': maxViewers,
      'retention_days': retentionDays,
      'max_storage_gb': maxStorageGb,
      'max_stream_duration_sec': maxStreamDurationSec,
      'max_quality': maxQuality,
      'plan_managed': planManaged,
    };
  }
}

/// Stream creation result
class StreamResult {
  final String streamId;
  final StreamingBackend backend;
  final String rtmpUrl;
  final String streamKey;
  final String hlsUrl;
  final String? dashUrl;
  final String? previewUrl;
  final String? whipUrl;

  /// The Cloudflare live-input UID. Needed to ask Cloudflare whether real media
  /// has started arriving, which is the only reliable "the service is on air"
  /// signal for an RTMPS/OBS broadcast.
  final String? cloudflareInputId;

  StreamResult({
    required this.streamId,
    required this.backend,
    required this.rtmpUrl,
    required this.streamKey,
    required this.hlsUrl,
    this.dashUrl,
    this.previewUrl,
    this.whipUrl,
    this.cloudflareInputId,
  });
}

/// Stream analytics
/// Authoritative live-input state read back from Cloudflare.
class LiveInputState {
  const LiveInputState({
    required this.connected,
    required this.inputStatus,
    this.hlsUrl,
    this.whepUrl,
    this.mode,
  });

  /// True only when Cloudflare reports real media arriving on the input.
  final bool connected;
  final String inputStatus;

  /// Non-null once the input is emitting HLS (RTMPS/SRT ingests only).
  final String? hlsUrl;

  /// WHEP endpoint, for WHIP/WebRTC ingests.
  final String? whepUrl;

  /// 'hls' or 'webrtc'.
  final String? mode;
}

class StreamAnalytics {
  final int peakViewers;
  final Duration duration;
  final bool isLive;
  final String backend;

  /// 'rtmps' (HLS + auto-recording, replay available) or 'whip' (WebRTC only,
  /// never recordable). Lets the studio tell a leader WHY there is no replay
  /// instead of silently offering a download that will never appear.
  final String? ingestMode;

  /// True when a replay/recovery URL is actually available.
  final bool hasRecording;

  StreamAnalytics({
    required this.peakViewers,
    required this.duration,
    required this.isLive,
    required this.backend,
    this.ingestMode,
    this.hasRecording = false,
  });
}

/// Streaming usage (weekly)
class StreamingUsage {
  final String tenantId;
  final int minutesUsed;
  final int minutesLimit;
  final int peakViewers;
  final int viewersLimit;
  final double storageUsedGb;
  final double storageLimitGb;
  final bool unlimited;

  /// Server verdict from `get_streaming_usage.can_stream` (plan-aware).
  final bool? serverCanStream;

  StreamingUsage({
    required this.tenantId,
    this.minutesUsed = 0,
    this.minutesLimit = 10,
    this.peakViewers = 0,
    this.viewersLimit = 25,
    this.storageUsedGb = 0,
    this.storageLimitGb = 1.0,
    this.unlimited = false,
    this.serverCanStream,
  });

  int get minutesRemaining => unlimited ? 999999 : (minutesLimit - minutesUsed).clamp(0, minutesLimit);
  bool get canStream =>
      serverCanStream ?? (unlimited || (minutesLimit > 0 && minutesUsed < minutesLimit));
  bool get storageExceeded => storageUsedGb >= storageLimitGb;
  double get storagePercent => storageLimitGb > 0 ? (storageUsedGb / storageLimitGb).clamp(0, 1) : 0;
  double get minutesPercent {
    if (unlimited) return 0;
    if (minutesLimit <= 0) return 0;
    return (minutesUsed / minutesLimit).clamp(0, 1);
  }

  factory StreamingUsage.fromMap(Map<String, dynamic> map) {
    return StreamingUsage(
      tenantId: map['church_id'] ?? '',
      minutesUsed: map['minutes_used'] ?? 0,
      minutesLimit: map['minutes_limit'] ?? 10,
      peakViewers: map['peak_viewers'] ?? 0,
      viewersLimit: map['viewers_limit'] ?? 25,
      storageUsedGb: (map['storage_used_gb'] ?? 0).toDouble(),
      storageLimitGb: (map['storage_limit_gb'] ?? 1.0).toDouble(),
      unlimited: map['unlimited'] ?? false,
      serverCanStream: map['can_stream'] is bool ? map['can_stream'] as bool : null,
    );
  }
}

/// Gate result
class StreamGateResult {
  final bool allowed;
  final String? reason;
  final bool upgradeRequired;
  final bool storageExceeded;

  StreamGateResult({
    required this.allowed,
    this.reason,
    this.upgradeRequired = false,
    this.storageExceeded = false,
  });
}

/// Stream limit exception
class StreamLimitException implements Exception {
  final String message;
  StreamLimitException(this.message);

  @override
  String toString() => 'StreamLimitException: $message';
}

/// What this church's current plan allows in the streaming studio.
///
/// Backed by the `get_streaming_entitlement` RPC (plan-driven since migration
/// 20261295): the allowance follows the church's SUBSCRIPTION PLAN —
///   silver   = trial minutes only (default 60, platform_settings)
///   gold     = weekly allowance (default 900 min/week), 720p, 1,000 viewers
///   platinum = weekly allowance (default 3,000 min/week), 1080p, 5,000 viewers
/// An unpaid church that burned through its trial grant must upgrade to
/// stream live or upload replays; RECORD ONLY capture stays free. COA can
/// pin an explicit override per church (`planManaged = false`).
class StreamingEntitlement {
  final bool configured;
  final bool isPaid;
  final int trialTotal;
  final int trialUsed;

  /// COA-granted top-up minutes on top of the trial grant (20261288).
  final int bonusMinutes;
  final int weeklyUsed;
  final int weeklyMax;

  /// Effective plan label: 'silver' | 'gold' | 'platinum' | 'custom'.
  final String plan;

  /// The plan stored on `churches.plan` (before any lapse downgrade).
  final String? billedPlan;

  /// False when a paid plan's billed window lapsed (> 7 days past
  /// `subscription_ends_at`), so the effective plan fell back to silver.
  final bool planActive;

  /// True = allowance follows the plan; false = COA pinned an override.
  final bool planManaged;

  /// 'plan' or 'config' — where the live allowance numbers came from.
  final String allowanceSource;

  final int maxViewers;
  final int retentionDays;
  final int maxQuality;

  /// True when a paid plan has no weekly cap (weekly_max == 0).
  final bool unlimitedWeekly;

  /// Server-computed gate when the RPC provides it (mirrors the DB triggers:
  /// paid → weekly cap, unpaid → trial+bonus remaining). Null = compute locally.
  final bool? serverCanStream;

  /// Server-computed replay-upload gate (`can_upload`). Distinct from
  /// [serverCanStream] on a paid plan that hit its weekly cap: streaming is
  /// blocked but the DB still allows publishing a replay.
  final bool? serverCanUpload;

  /// Server-computed HD capture gate (`can_hd`, paid plans only).
  final bool? serverCanHd;

  /// The canonical streaming id the RPC resolved for the church passed in
  /// (tenant id). `churches.id` differs from it for some churches.
  final String? resolvedChurchId;

  /// How many streams this church may run at once (plan capability). The DB
  /// trigger `private.enforce_stream_concurrency` is the hard gate.
  final int concurrentStreams;

  /// Clips the church may create per calendar month (0 = not on the plan).
  final int clipsPerMonth;

  /// People the church may add as co-hosts (0 = not on the plan).
  final int cohostsMax;

  /// 'basic' | 'standard' | 'full' — which chat moderation tools are allowed.
  final String moderationLevel;

  /// 'members' | 'members_public' | 'all' — the strongest visibility the plan
  /// permits. Viewing is members-only by default for every plan.
  final String visibilityMax;

  /// Whether the plan may sell tickets for a stream (tied to an event).
  final bool canTicketed;

  /// Whether the plan gets simulcast/cross-post guidance.
  final bool canCrosspost;

  StreamingEntitlement({
    required this.configured,
    required this.isPaid,
    required this.trialTotal,
    required this.trialUsed,
    this.bonusMinutes = 0,
    this.weeklyUsed = 0,
    this.weeklyMax = 0,
    this.plan = 'silver',
    this.billedPlan,
    this.planActive = true,
    this.planManaged = true,
    this.allowanceSource = 'plan',
    this.maxViewers = 0,
    this.retentionDays = 7,
    this.maxQuality = 360,
    this.unlimitedWeekly = false,
    this.serverCanStream,
    this.serverCanUpload,
    this.serverCanHd,
    this.resolvedChurchId,
    this.concurrentStreams = 1,
    this.clipsPerMonth = 0,
    this.cohostsMax = 0,
    this.moderationLevel = 'basic',
    this.visibilityMax = 'members',
    this.canTicketed = false,
    this.canCrosspost = false,
  });

  String get planLabel {
    switch (plan) {
      case 'gold':
        return 'Gold';
      case 'platinum':
        return 'Platinum';
      case 'silver':
        return 'Silver';
      case 'custom':
        return 'Custom';
      default:
        return plan.isEmpty ? 'Silver' : plan;
    }
  }

  int get trialTotalEffective => trialTotal + bonusMinutes;

  int get trialRemaining =>
      (trialTotalEffective - trialUsed) > 0
          ? (trialTotalEffective - trialUsed)
          : 0;

  int get weeklyRemaining => unlimitedWeekly
      ? 999999
      : (weeklyMax <= 0 ? 0 : (weeklyMax - weeklyUsed > 0 ? weeklyMax - weeklyUsed : 0));

  /// Live streaming: server verdict when present, else paid-with-weekly-cap
  /// or trial+bonus minutes remaining.
  bool get canStream =>
      serverCanStream ??
      (isPaid
          ? (weeklyMax <= 0 || weeklyUsed < weeklyMax)
          : trialRemaining > 0);

  /// Uploading a replay: the server verdict when present, else a paid plan or
  /// remaining trial+bonus minutes (the DB gate also exempts broadcasts that
  /// already consumed their minutes).
  bool get canUpload =>
      serverCanUpload ?? (isPaid || trialRemaining > 0);

  /// HD (720p/1080p) capture is a paid-plan option; Silver records 360p.
  bool get canHd => serverCanHd ?? isPaid;

  factory StreamingEntitlement.fromMap(Map<String, dynamic> map) {
    int asInt(dynamic v) => (v is num) ? v.toInt() : int.tryParse('$v') ?? 0;
    bool? asBool(dynamic v) => v is bool ? v : null;
    String asStr(dynamic v, String fallback) {
      final s = v?.toString().trim() ?? '';
      return s.isEmpty ? fallback : s.toLowerCase();
    }

    final churchId = map['church_id']?.toString();
    final plan = asStr(map['plan'], 'silver');
    return StreamingEntitlement(
      configured: map['configured'] == true,
      isPaid: map['is_paid'] == true,
      trialTotal: asInt(map['trial_total']),
      trialUsed: asInt(map['trial_used']),
      bonusMinutes: asInt(map['bonus_minutes']),
      weeklyUsed: asInt(map['weekly_used']),
      weeklyMax: asInt(map['weekly_max']),
      plan: plan,
      billedPlan: map['billed_plan']?.toString(),
      planActive: map['plan_active'] is bool ? map['plan_active'] as bool : true,
      planManaged: map['plan_managed'] is bool ? map['plan_managed'] as bool : true,
      allowanceSource: asStr(map['allowance_source'], 'plan'),
      maxViewers: asInt(map['max_viewers']),
      retentionDays: asInt(map['retention_days']) == 0 ? 7 : asInt(map['retention_days']),
      maxQuality: asInt(map['max_quality']) == 0 ? 360 : asInt(map['max_quality']),
      unlimitedWeekly: map['unlimited_weekly'] == true,
      serverCanStream: asBool(map['can_stream']),
      serverCanUpload: asBool(map['can_upload']),
      serverCanHd: asBool(map['can_hd']),
      resolvedChurchId:
          (churchId == null || churchId.isEmpty) ? null : churchId,
      concurrentStreams: asInt(map['concurrent_streams']) == 0
          ? 1
          : asInt(map['concurrent_streams']),
      clipsPerMonth: asInt(map['clips_per_month']),
      cohostsMax: asInt(map['cohosts_max']),
      moderationLevel: asStr(map['moderation_level'], 'basic'),
      visibilityMax: asStr(map['visibility_max'], 'members'),
      canTicketed: map['can_ticketed'] == true,
      canCrosspost: map['can_crosspost'] == true,
    );
  }
}

final unifiedStreamServiceProvider = Provider<UnifiedStreamService>((ref) {
  return UnifiedStreamService(Supabase.instance.client);
});
