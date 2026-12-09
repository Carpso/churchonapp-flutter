import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:church_on_app/features/events/data/event_service.dart';
import '../../../test_mocks.dart';

final _mockClientProvider = Provider<SupabaseClient>((_) => throw UnimplementedError());

final _eventServiceProvider = Provider<EventService>((ref) {
  return EventService(ref.read(_mockClientProvider), ref);
});

void main() {
  late MockSupabaseClient mockClient;
  late MockAuth mockAuth;
  late MockUser mockUser;
  late MockQueryBuilder mockQuery;
  late MockFilterBuilder mockFilter;
  late MockSingleBuilder mockSingle;
  late MockMaybeSingleBuilder mockMaybeSingle;
  late MockSupabaseStreamBuilder mockStream;
  late ProviderContainer container;
  late EventService service;

  setUp(() {
    mockClient = MockSupabaseClient();
    mockAuth = MockAuth();
    mockUser = MockUser();
    mockQuery = MockQueryBuilder();
    mockFilter = MockFilterBuilder();
    mockSingle = MockSingleBuilder();
    mockMaybeSingle = MockMaybeSingleBuilder();
    mockStream = MockSupabaseStreamBuilder();
    container = ProviderContainer(overrides: [
      _mockClientProvider.overrideWithValue(mockClient),
    ]);
    service = container.read(_eventServiceProvider);

    when(() => mockClient.auth).thenReturn(mockAuth);
    when(() => mockAuth.currentUser).thenReturn(mockUser);
    when(() => mockUser.id).thenReturn('user_1');
  });

  tearDown(() {
    container.dispose();
  });

  group('createEvent', () {
    test('creates event successfully and returns result', () async {
      when(() => mockClient.from('events')).thenAnswer((_) => mockQuery);
      when(() => mockQuery.insert(any())).thenAnswer((_) => mockFilter);
      when(() => mockFilter.select()).thenAnswer((_) => mockFilter);
      when(() => mockFilter.single()).thenAnswer((_) => mockSingle);
      mockSingle.result = {'id': 'new_event_1'};

      final result = await service.createEvent({
        'title': 'Test Event',
        'description': 'A test event',
        'location': 'Main Hall',
        'date': DateTime.now().add(const Duration(days: 7)).toIso8601String(),
        'price': 0.0,
      });
      expect(result['id'], 'new_event_1');
    });

    test('throws when user is not authenticated', () async {
      when(() => mockAuth.currentUser).thenReturn(null);

      expect(
        () => service.createEvent({'title': 'Test'}),
        throwsA(isA<Exception>().having((e) => e.toString(), 'message', contains('login'))),
      );
    });
  });

  group('registerForEvent', () {
    test('registers user successfully', () async {
      // registerForEvent is ATOMIC server-side (register_for_event RPC): the
      // client only sends the event id and reads the jsonb result.
      when(() => mockClient.rpc('register_for_event',
              params: {'p_event_id': 'event_1'}))
          .thenAnswer((_) => MockRpcBuilder({'registered': true}));

      await service.registerForEvent('event_1');

      verify(() => mockClient.rpc('register_for_event',
          params: {'p_event_id': 'event_1'})).called(1);
    });

    test('throws when user is not authenticated', () async {
      when(() => mockAuth.currentUser).thenReturn(null);

      expect(
        () => service.registerForEvent('event_1'),
        throwsA(isA<Exception>()),
      );
    });

    test('throws when already registered', () async {
      // The server owns the already-registered guard; its jsonb error is what
      // the client surfaces.
      when(() => mockClient.rpc('register_for_event',
              params: {'p_event_id': 'event_1'}))
          .thenAnswer((_) => MockRpcBuilder({
                'registered': false,
                'error': 'User is already registered for this event',
              }));

      expect(
        () => service.registerForEvent('event_1'),
        throwsA(isA<Exception>().having(
            (e) => e.toString(), 'message', contains('already registered'))),
      );
    });
  });

  group('getEventsStream', () {
    test('returns stream from supabase', () {
      when(() => mockClient.from('events')).thenAnswer((_) => mockQuery);
      when(() => mockQuery.stream(primaryKey: ['id'])).thenAnswer((_) => mockStream);
      mockStream.streamResult = Stream.value([]);

      final stream = service.getEventsStream();
      expect(stream, isA<Stream<List<ChurchEvent>>>());
    });
  });

  group('getMyTicketsStream', () {
    test('returns empty stream when user is null', () async {
      when(() => mockAuth.currentUser).thenReturn(null);

      final stream = service.getMyTicketsStream();
      final events = await stream.first;
      expect(events, isEmpty);
    });
  });

  group('getEventById', () {
    test('returns null when event not found', () async {
      when(() => mockClient.from('events')).thenAnswer((_) => mockQuery);
      when(() => mockQuery.select()).thenAnswer((_) => mockFilter);
      when(() => mockFilter.eq('id', 'nonexistent')).thenAnswer((_) => mockFilter);
      when(() => mockFilter.maybeSingle()).thenAnswer((_) => mockMaybeSingle);
      mockMaybeSingle.result = null;

      final result = await service.getEventById('nonexistent');
      expect(result, isNull);
    });
  });

  group('ChurchEvent model', () {
    test('fromMap parses all fields correctly', () {
      final map = {
        'id': 'e1',
        'title': 'Test Event',
        'description': 'Desc',
        'location': 'Lusaka',
        'date': DateTime.now().toIso8601String(),
        'image_url': 'https://example.com/img.jpg',
        'ticket_price': 50.0,
        'attendee_count': 100,
        'category': 'Conference',
        'speakers': 'John Doe',
        'organizer_momo_phone': '0976847775',
        'organizer_momo_name': 'John',
      };
      final event = ChurchEvent.fromMap(map);
      expect(event.title, 'Test Event');
      expect(event.ticketPrice, 50.0);
      expect(event.location, 'Lusaka');
    });
  });
}
