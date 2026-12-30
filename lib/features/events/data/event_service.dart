import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/services/fresh_auth_header.dart';

/// Thrown when an action needs a signed-in session and there is none. The UI
/// turns this into a SIGN IN action instead of a dead-end error message.
class AuthRequiredException implements Exception {
  final String message;
  AuthRequiredException([this.message = 'Please sign in to continue']);
  @override
  String toString() => message;
}

class ChurchEvent {
  final String id;
  final String title;
  final String description;
  final String location;
  final DateTime date;
  final String imageUrl;
  final double ticketPrice;
  final int attendeeCount;
  final String category;
  final DateTime? endDate;
  final String speakers;
  final String organizerMomoPhone;
  final String organizerMomoName;
  final bool interchurch;

  /// Owning church/tenant id (`events.tenant_id`) — needed so the Discover
  /// feed can offer a "My church" filter and label another church's events.
  final String? tenantId;

  ChurchEvent({
    required this.id,
    required this.title,
    required this.description,
    required this.location,
    required this.date,
    required this.imageUrl,
    required this.ticketPrice,
    required this.attendeeCount,
    required this.category,
    this.endDate,
    required this.speakers,
    required this.organizerMomoPhone,
    required this.organizerMomoName,
    this.interchurch = false,
    this.tenantId,
  });

  factory ChurchEvent.fromMap(Map<String, dynamic> map) {
    return ChurchEvent(
      id: map['id']?.toString() ?? '',
      title: map['title'] ?? '',
      description: map['description'] ?? '',
      location: map['location'] ?? '',
      // `date` is nullable/blank in legacy rows — an unguarded DateTime.parse
      // threw a FormatException and took down the whole community Events list.
      date: DateTime.tryParse(map['date']?.toString() ?? '') ?? DateTime.now(),
      imageUrl: map['image_url'] ?? '',
      ticketPrice: (map['ticket_price'] as num?)?.toDouble() ?? 0,
      attendeeCount: (map['attendee_count'] as num?)?.toInt() ?? 0,
      category: map['category'] ?? 'General',
      endDate: map['end_date'] != null
          ? DateTime.tryParse(map['end_date'].toString())
          : null,
      speakers: map['speakers'] ?? '',
      organizerMomoPhone: map['organizer_momo_phone'] ?? '',
      organizerMomoName: map['organizer_momo_name'] ?? '',
      interchurch: map['is_inter_tenant'] == true,
      tenantId: map['tenant_id']?.toString(),
    );
  }
}

class EventService {
  final SupabaseClient _client;
  final Ref _ref;
  EventService(this._client, this._ref);

  List<ChurchEvent> _mapEvents(List<dynamic> data) => _sortEvents(
        data
            .map((map) => ChurchEvent.fromMap(Map<String, dynamic>.from(map as Map)))
            .toList(),
      );

  Stream<List<ChurchEvent>> getEventsStream() async* {
    // Events are global — all visible to all users via RLS.
    //
    // Realtime first, and NEVER let a dropped socket end the stream: the old
    // code fell back to a single fetch and then finished, so the list stopped
    // updating for the rest of the session (it looked like events reloaded and
    // disappeared after coming back from a details page). Now a failure emits
    // a fetched snapshot and re-subscribes, up to 3 times.
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        yield* _client
            .from('events')
            .stream(primaryKey: ['id'])
            .limit(100)
            .map(_mapEvents);
        return;
      } catch (e) {
        debugPrint('events realtime stream failed (attempt ${attempt + 1}): $e');
      }

      // Snapshot so the screen never ends in an error state.
      try {
        final data = await _client.from('events').select().limit(100);
        yield _mapEvents(data as List);
      } catch (e) {
        debugPrint('events fallback fetch failed: $e');
      }

      await Future<void>.delayed(Duration(seconds: 2 * (attempt + 1)));
    }
  }

  /// Realtime streams must NOT use server-side `.order()` — it causes refresh
  /// loops / disappearing content (see AGENTS.md). Sort client-side instead.
  List<ChurchEvent> _sortEvents(List<ChurchEvent> events) {
    final list = List<ChurchEvent>.from(events);
    list.sort((a, b) => a.date.compareTo(b.date));
    return list;
  }

  Future<Map<String, dynamic>> createEvent(Map<String, dynamic> eventData) async {
    final user = _client.auth.currentUser ?? _client.auth.currentSession?.user;
    if (user == null) throw Exception("Please login first");

    String dateStr;
    if (eventData['date'] is DateTime) {
      dateStr = (eventData['date'] as DateTime).toIso8601String();
    } else if (eventData['date'] is String) {
      try {
        dateStr = DateTime.parse(eventData['date']).toIso8601String();
      } catch (_) {
        dateStr = eventData['date'];
      }
    } else {
      dateStr = DateTime.now().add(const Duration(days: 7)).toIso8601String();
    }

    final dbData = {
      'title': eventData['title'],
      'description': eventData['description'] ?? 'No description',
      'location': eventData['location'] ?? 'Main Hall',
      'date': dateStr,
      'image_url': eventData['cover'] ?? eventData['image_url'] ?? '',
      'ticket_price': (eventData['price'] ?? eventData['ticket_price'] ?? 0.0).toDouble(),
      'category': eventData['type'] ?? eventData['category'] ?? 'General',
      // RLS "Authenticated users can create events" requires auth.uid() to
      // equal user_id OR hosted_by — created_by alone failed the WITH CHECK
      // and every create crashed with a policy error.
      'user_id': user.id,
      'hosted_by': user.id,
      'created_by': user.id,
      'tenant_id': eventData['tenant_id'],
      'organizer_momo_phone': eventData['organizer_momo_phone'],
      'organizer_momo_name': eventData['organizer_momo_name'],
      'speakers': eventData['speakers'],
      'end_date': eventData['end_date'],
      // Client uses the `interchurch` alias; the real column is `is_inter_tenant`.
      'is_inter_tenant': eventData['is_inter_tenant'] ?? eventData['interchurch'] ?? false,
    };

    final result = await _client.from('events').insert(dbData).select().single();
    final eventId = result['id'];

    // Notify church members about new event (bulk insert)
    final tenantId = eventData['tenant_id'];
    if (tenantId != null) {
      final members = await _client
          .from('profiles')
          .select('id')
          .eq('tenant_id', tenantId);
      final title = eventData['title'] ?? 'New Event';
      final notifications = members
          .where((member) => member['id'] != user.id)
          .map((member) => {
                'user_id': member['id'],
                'tenant_id': tenantId,
                'title': 'New Event: $title',
                'body': 'A new event has been created in your church.',
                'type': 'event',
                'reference_id': eventId,
              })
          .toList();
      if (notifications.isNotEmpty) {
        await _client.from('notifications').insert(notifications);
        // FCM push to each member (fire-and-forget, best-effort batch)
        for (final n in notifications) {
          try {
            _client.functions.invoke('push-notifications', body: {
              'userId': n['user_id'],
              'title': n['title'],
              'body': n['body'],
              'type': 'event',
              'referenceId': eventId,
            });
          } catch (_) {}
        }
      }
    }

    _ref.invalidate(eventsStreamProvider);
    return result;
  }

    Future<void> registerForEvent(String eventId) async {
      var user = _client.auth.currentUser;
      if (user == null) {
        // The app can still render a signed-in user while the client session is
        // mid-recovery (a null session event no longer signs the user out), and
        // an expired access token leaves `currentUser` null. Try one refresh
        // before telling someone who IS signed in to sign in again. Routed
        // through FreshAuthHeader so this cannot add to a refresh-token
        // 429 storm (deduped + failure cooldown).
        try {
          await FreshAuthHeader.refreshNow(_client);
        } catch (e) {
          debugPrint('registerForEvent: session refresh failed: $e');
        }
        user = _client.auth.currentUser;
      }
      if (user == null) {
        throw AuthRequiredException('Sign in to RSVP for this event');
      }

      try {
        // ATOMIC registration via the register_for_event RPC (20261265): the
        // already-registered guard, the insert, the attendee_count increment
        // and the confirmation notification all happen server-side in one
        // transaction. The old client flow read attendee_count then wrote
        // count+1 in two round trips - concurrent registrations lost counts.
        final res = await _client.rpc('register_for_event',
            params: {'p_event_id': eventId});
        final data =
            res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
        if (data['registered'] != true) {
          throw Exception(
              data['error']?.toString() ?? 'Registration failed. Try again.');
        }

        _ref.invalidate(myTicketsStreamProvider);
      } catch (e) {
        if (e.toString().contains('22023')) {
          throw Exception("Registration failed: Invalid user session or profile role missing.");
        }
        rethrow;
      }
    }
  

  Stream<List<ChurchEvent>> getMyTicketsStream() {
    final user = _client.auth.currentUser ?? _client.auth.currentSession?.user;
    if (user == null) return Stream.value([]);

    return _client
        .from('event_registrations')
        .stream(primaryKey: ['id'])
        .eq('user_id', user.id)
        .asyncMap((data) async {
           if (data.isEmpty) return <ChurchEvent>[];
           final eventIds = data.map((e) => e['event_id']).toList();
           final res = await _client.from('events').select().inFilter('id', eventIds);
           return (res as List).map((e) => ChurchEvent.fromMap(e)).toList();
        })
        // A realtime subscribe timeout must not become an uncaught error.
        .handleError((e) => debugPrint('myTickets stream error (non-fatal): $e'));
  }

  Future<Map<String, dynamic>?> getEventById(String eventId) async {
    try {
      final res = await _client.from('events').select().eq('id', eventId).maybeSingle();
      if (res != null) {
        return {
          ...res,
          'cover': res['image_url'] ?? '',
          'price': (res['ticket_price'] ?? 0).toDouble(),
        };
      }
    } catch (e) {
      debugPrint("Error fetching event by ID: $e");
    }
    return null;
  }
}

final eventServiceProvider = Provider((ref) => EventService(Supabase.instance.client, ref));

final eventsStreamProvider = StreamProvider<List<ChurchEvent>>((ref) {
  return ref.watch(eventServiceProvider).getEventsStream();
});

final myTicketsStreamProvider = StreamProvider<List<ChurchEvent>>((ref) {
  return ref.watch(eventServiceProvider).getMyTicketsStream();
});

