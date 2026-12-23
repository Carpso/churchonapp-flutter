import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// A live stream attached to an event.
///
/// Event ticketing and live streaming were two separate products: an event
/// could sell tickets while the stream had no idea the event existed (the link
/// lives on `live_streams.event_id`). This is that link, read from the app.
class EventStreamLink {
  final String id;
  final String title;
  final String status;
  final bool isTicketed;
  final String? eventId;
  final String hlsUrl;
  final String? startedAt;

  const EventStreamLink({
    required this.id,
    required this.title,
    required this.status,
    required this.isTicketed,
    this.eventId,
    this.hlsUrl = '',
    this.startedAt,
  });

  bool get isLive => status == 'live';

  factory EventStreamLink.fromMap(Map<String, dynamic> m) => EventStreamLink(
        id: m['id'].toString(),
        title: (m['title'] ?? 'Live Stream').toString(),
        status: (m['status'] ?? 'scheduled').toString(),
        isTicketed: m['is_ticketed'] == true,
        eventId: m['event_id']?.toString(),
        hlsUrl: (m['hls_url'] ?? '').toString(),
        startedAt: m['broadcast_started_at']?.toString(),
      );
}

/// The server's answer to "may this viewer watch this stream?".
class StreamWatchAccess {
  final bool allowed;
  final String reason;
  final bool hasTicket;
  final String? eventId;

  const StreamWatchAccess({
    required this.allowed,
    required this.reason,
    this.hasTicket = false,
    this.eventId,
  });

  factory StreamWatchAccess.fromMap(Map<String, dynamic> m) => StreamWatchAccess(
        allowed: m['allowed'] == true,
        reason: (m['reason'] ?? 'unknown').toString(),
        hasTicket: m['has_ticket'] == true,
        eventId: m['event_id']?.toString(),
      );

  String get message {
    switch (reason) {
      case 'ticket_required':
        return 'This service is ticketed. Buy a ticket to watch.';
      case 'members_only':
        return 'This service is open to the church members only.';
      case 'not_authenticated':
        return 'Sign in to watch this service.';
      case 'stream_not_found':
        return 'This stream no longer exists.';
      default:
        return reason.replaceAll('_', ' ');
    }
  }
}

class EventStreamService {
  final SupabaseClient _client;
  EventStreamService(this._client);

  static const String _columns =
      'id, title, status, is_ticketed, event_id, hls_url, created_at, broadcast_started_at';

  /// The newest stream linked to an event.
  Future<EventStreamLink?> latestForEvent(String eventId) async {
    try {
      final row = await _client
          .from('live_streams')
          .select(_columns)
          .eq('event_id', eventId)
          .order('created_at', ascending: false)
          .limit(1)
          .maybeSingle();
      return row == null ? null : EventStreamLink.fromMap(row);
    } catch (e) {
      debugPrint('[EventStream] latestForEvent failed: $e');
      return null;
    }
  }

  /// Streams the signed-in church can attach (RLS already limits the rows).
  Future<List<EventStreamLink>> myChurchStreams() async {
    try {
      final rows = await _client
          .from('live_streams')
          .select(_columns)
          .order('created_at', ascending: false)
          .limit(20);
      return (rows as List)
          .map((r) => EventStreamLink.fromMap(Map<String, dynamic>.from(r as Map)))
          .toList();
    } catch (e) {
      debugPrint('[EventStream] myChurchStreams failed: $e');
      return const [];
    }
  }

  Future<StreamWatchAccess> watchAccess(String streamId) async {
    final res = await _client.rpc(
      'stream_watch_access',
      params: {'p_stream_id': streamId},
    );
    final map = res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
    return StreamWatchAccess.fromMap(map);
  }

  /// Links (or unlinks with [eventId] = null) a stream to an event. The server
  /// checks authorship and the plan's ticketing capability.
  Future<void> link({
    required String streamId,
    String? eventId,
    bool ticketed = false,
  }) async {
    await _client.rpc('set_stream_event', params: {
      'p_stream_id': streamId,
      'p_event_id': eventId,
      'p_ticketed': eventId != null && ticketed,
    });
  }
}

final eventStreamServiceProvider = Provider<EventStreamService>(
  (ref) => EventStreamService(Supabase.instance.client),
);

final eventStreamLinkProvider =
    FutureProvider.autoDispose.family<EventStreamLink?, String>(
  (ref, eventId) => ref.watch(eventStreamServiceProvider).latestForEvent(eventId),
  // Riverpod 3 retries a failed provider up to 10x with backoff. In a screen
  // that is disposed (or in a widget test) those retry timers outlive the
  // widget. One attempt + an explicit RETRY is the behaviour we want.
  retry: (_, __) => null,
);

final eventWatchAccessProvider =
    FutureProvider.autoDispose.family<StreamWatchAccess, String>(
  (ref, streamId) => ref.watch(eventStreamServiceProvider).watchAccess(streamId),
  retry: (_, __) => null,
);

final myStreamsProvider = FutureProvider.autoDispose<List<EventStreamLink>>(
  (ref) => ref.watch(eventStreamServiceProvider).myChurchStreams(),
  retry: (_, __) => null,
);
