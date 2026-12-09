import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:audio_service/audio_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:http/http.dart' as http;
import 'dart:convert';
import 'package:church_on_app/core/providers/audio_provider.dart';

class RadioStation {
  final String id;
  final String name;
  final String streamUrl;
  final String location;
  final bool isPrivate;
  String currentTrack;

  RadioStation({
    required this.id,
    required this.name,
    required this.streamUrl,
    required this.location,
    this.isPrivate = false,
    this.currentTrack = "Connecting...",
  });

  factory RadioStation.fromMap(Map<String, dynamic> map) {
    return RadioStation(
      id: map['id']?.toString() ?? '',
      name: map['name']?.toString() ?? '',
      streamUrl: map['stream_url']?.toString() ?? '',
      location: map['location']?.toString() ?? '',
      isPrivate: map['is_private'] == true,
    );
  }
}

class RadioService {
  final AudioHandler? _handler;

  /// Lazy client access — constructing the service must not require Supabase
  /// to be initialized (unit tests construct it bare; fetchStations falls
  /// back to the curated offline list when the client is unavailable).
  SupabaseClient get _client => Supabase.instance.client;
  RadioService(this._handler);

  Future<List<RadioStation>> fetchStations() async {
    try {
      final data = await _client.from('radio_stations').select().order('name');
      final stations =
          data.map<RadioStation>((map) => RadioStation.fromMap(map)).toList();
      // Drop rows that can never play (empty/placeholder URLs).
      final seenUrls = <String>{};
      final cleaned = <RadioStation>[];
      for (final s in stations) {
        final url = s.streamUrl.trim();
        final lower = url.toLowerCase();
        if (lower.isEmpty) continue;
        if (lower.contains('private-stream.com')) continue;
        if (!lower.startsWith('http://') && !lower.startsWith('https://')) {
          continue;
        }
        // Dedupe by stream URL so the UI doesn't show multiple rows that play
        // the exact same feed (which can feel like the same station repeating).
        if (!seenUrls.add(lower)) continue;
        cleaned.add(s);
      }
      // If DB is empty or only unusable rows, serve verified public fallback.
      return cleaned.isEmpty ? _fallbackStations() : cleaned;
    } catch (e) {
      debugPrint("Error fetching radio stations: $e");
      return _fallbackStations();
    }
  }

  /// Offline fallback — Christian stations only, from Zambia + worldwide.
  List<RadioStation> _fallbackStations() {
    return [
        // VERIFIED-WORKING public streams (tested 200 + audio/* 2026-11-01).
        // This fallback only shows when the radio_stations DB fetch fails -
        // keep it in sync with the live rows.
        RadioStation(id: '1', name: 'Jesus Is Lord Radio', location: 'Global (Gospel)', streamUrl: 'https://s3.radio.co/s97f38db97/listen'),
        RadioStation(id: '2', name: 'Gospotainment Radio', location: 'Global (Gospel)', streamUrl: 'https://radio.gotright.net/radio/8000/radio.mp3'),
        RadioStation(id: '3', name: 'Nigerian Gospel Music Radio', location: 'Africa (Gospel)', streamUrl: 'https://stream.zeno.fm/3fmqr74a7f8uv'),
        RadioStation(id: '4', name: 'Christian Power Praise', location: 'Global (Worship)', streamUrl: 'https://listen.christianrock.net/stream/13/'),
        RadioStation(id: '5', name: 'Radio Bautista', location: 'Global (Worship)', streamUrl: 'https://s2.radio.co/s3a7dc3d82/listen'),
        RadioStation(id: '6', name: 'Gospel FM Jamaica', location: 'Global (Gospel)', streamUrl: 'https://stream.zeno.fm/zpksre88rm0uv'),
        RadioStation(id: '7', name: 'Jesus Alive Radio', location: 'Global (Worship)', streamUrl: 'https://stream.zeno.fm/qyb8s75nsceuv'),
        RadioStation(id: '8', name: 'Radio Cristiana Jamaica', location: 'Global (Worship)', streamUrl: 'https://stream.zeno.fm/r7zrx18xcfhvv'),
      ];
  }

  /// Fetches playable Christian stations from radio-browser.info (worldwide,
  /// community-voted). Falls back to a curated list if the API is unreachable.
  Future<List<RadioStation>> fetchGlobalChristianStations() async {
    const hosts = [
      'de1.api.radio-browser.info',
      'at1.api.radio-browser.info',
      'nl1.api.radio-browser.info',
    ];
    for (final host in hosts) {
      try {
        final uri = Uri.https(host, '/json/stations/search', {
          'tag': 'christian',
          'order': 'votes',
          'reverse': 'true',
          'limit': '30',
          'hidebroken': 'true',
        });
        final res = await http.get(uri).timeout(const Duration(seconds: 12));
        if (res.statusCode != 200) continue;
        final list = jsonDecode(res.body) as List;
        final stations = <RadioStation>[];
        final seen = <String>{};
        for (final s in list) {
          if (s is! Map<String, dynamic>) continue;
          final name = s['name']?.toString().trim() ?? '';
          final url = s['url_resolved']?.toString().trim() ?? '';
          if (name.isEmpty || url.isEmpty) continue;
          // HTTPS works on web + mobile; plain HTTP is blocked as mixed-content on web.
          if (!url.toLowerCase().startsWith('https://')) continue;
          final lower = name.toLowerCase();
          if (lower.contains('test') || lower.contains('private')) continue;
          if (!seen.add(lower)) continue;
          stations.add(RadioStation(
            id: 'gb_${s['stationuuid']}',
            name: name,
            streamUrl: url,
            location: s['country']?.toString() ?? 'Global',
          ));
        }
        if (stations.isNotEmpty) return stations;
      } catch (e) {
        debugPrint('radio-browser fetch failed ($host): $e');
      }
    }
    return _fallbackStations();
  }

  Future<void> addStation({
    required String name,
    required String streamUrl,
    required String location,
    required bool isPrivate,
  }) async {
    await _client.from('radio_stations').insert({
      'name': name,
      'stream_url': streamUrl,
      'location': location,
      'is_private': isPrivate,
    });
  }

  Future<void> updateStation(String id, Map<String, dynamic> data) async {
    await _client.from('radio_stations').update(data).eq('id', id);
  }

  Future<void> deleteStation(String id) async {
    await _client.from('radio_stations').delete().eq('id', id);
  }

  Future<void> playStation(RadioStation station) async {
    // Throw instead of a silent no-op: on web the audio_service engine cannot
    // initialise, so the old `return;` made every tap do nothing and the screen
    // stayed permanently OFFLINE with no explanation.
    if (_handler == null) {
      throw Exception(
          'Audio playback is not available on this platform (radio needs the mobile app).');
    }
    await _handler.playFromUri(Uri.parse(station.streamUrl), {
      'title': station.name,
      'album': "Radio",
      'artist': station.location,
    });
  }

  Future<void> pause() => _handler?.pause() ?? Future.value();
  Future<void> stop() => _handler?.stop() ?? Future.value();
  Future<void> play() => _handler?.play() ?? Future.value();

  /// Now-playing label for a station. Honest: no per-station metadata API is
  /// wired, so this yields a stable station identity instead of fabricated names.
  Stream<String> getMetadataStream(String stationName) async* {
    final stations = await fetchStations();
    final match = stations.where((s) => s.name == stationName).toList();
    final location = match.isNotEmpty ? match.first.location : '';
    final label =
        location.isEmpty ? '$stationName - Live' : '$stationName - $location';
    yield label;
    yield* Stream<void>.periodic(const Duration(seconds: 30)).map((_) => label);
  }

  Future<String> fetchLiveMetadata(String stationUrl) async {
    return "LIVE: 24/7 Content";
  }
}

final radioServiceProvider = Provider((ref) {
  final handler = ref.watch(audioHandlerProvider);
  return RadioService(handler);
});

final radioStationsFutureProvider = FutureProvider<List<RadioStation>>((ref) async {
  return ref.watch(radioServiceProvider).fetchStations();
});

final globalChristianStationsProvider = FutureProvider<List<RadioStation>>((ref) async {
  return ref.watch(radioServiceProvider).fetchGlobalChristianStations();
});

final radioMetadataProvider = StreamProvider.family<String, String>((ref, stationName) {
  return ref.watch(radioServiceProvider).getMetadataStream(stationName);
});
