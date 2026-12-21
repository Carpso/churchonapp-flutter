import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Lower-thirds and lyric slides for a live service.
///
/// The queue is server-owned (`stream_lower_thirds`): the broadcaster manages
/// it, the projector and the congregation read it in realtime, and exactly one
/// slide is `live` at a time (the RPC demotes the previous one).
class LowerThirdService {
  final SupabaseClient _client;

  LowerThirdService(this._client);

  Stream<List<Map<String, dynamic>>> watch(String streamId) {
    return _client
        .from('stream_lower_thirds')
        .stream(primaryKey: ['id'])
        .eq('stream_id', streamId)
        .order('sort_order')
        .map((rows) => rows.map((r) => Map<String, dynamic>.from(r)).toList());
  }

  Future<String?> enqueue({
    required String streamId,
    required String title,
    String? subtitle,
    String? body,
    String kind = 'text',
    String style = 'lower_third',
    int duration = 8,
  }) async {
    final res = await _client.rpc('enqueue_lower_third', params: {
      'p_stream_id': streamId,
      'p_kind': kind,
      'p_title': title,
      'p_subtitle': subtitle,
      'p_body': body,
      'p_style': style,
      'p_duration': duration,
    });
    return res?.toString();
  }

  /// Imports a pasted lyrics/script block. Slides are separated by blank lines;
  /// an over-long block is split on its own line breaks.
  Future<int> importLyrics({
    required String streamId,
    required String raw,
    String style = 'full_screen',
    int duration = 10,
  }) async {
    final slides = parseSlides(raw);
    if (slides.isEmpty) return 0;
    final res = await _client.rpc('enqueue_lyric_slides', params: {
      'p_stream_id': streamId,
      'p_slides': slides,
      'p_style': style,
      'p_duration': duration,
    });
    return res is int ? res : int.tryParse('$res') ?? slides.length;
  }

  Future<void> setStatus(String id, String status) async {
    await _client.rpc('set_lower_third_status', params: {
      'p_id': id,
      'p_status': status,
    });
  }

  Future<int> clear(String streamId) async {
    final res = await _client.rpc('clear_lower_thirds', params: {'p_stream_id': streamId});
    return res is int ? res : int.tryParse('$res') ?? 0;
  }

  /// Max characters a slide should carry before it is split.
  static const int maxSlideChars = 140;

  /// Splits a pasted block into slides: blank-line separated blocks, further
  /// split on line breaks while a slide would exceed [maxSlideChars].
  static List<String> parseSlides(String raw) {
    final slides = <String>[];
    final blocks = raw
        .replaceAll('\r\n', '\n')
        .split(RegExp(r'\n\s*\n'))
        .map((b) => b.trim())
        .where((b) => b.isNotEmpty);

    for (final block in blocks) {
      if (block.length <= maxSlideChars) {
        slides.add(block);
        continue;
      }
      var current = '';
      for (final line in block.split('\n')) {
        if (current.isNotEmpty && (current.length + line.length + 1) > maxSlideChars) {
          slides.add(current.trim());
          current = '';
        }
        current = current.isEmpty ? line : '$current\n$line';
      }
      if (current.trim().isNotEmpty) slides.add(current.trim());
    }
    return slides;
  }
}

final lowerThirdServiceProvider = Provider<LowerThirdService>((ref) {
  return LowerThirdService(Supabase.instance.client);
});

final lowerThirdsProvider =
    StreamProvider.family<List<Map<String, dynamic>>, String>((ref, streamId) {
  return ref.watch(lowerThirdServiceProvider).watch(streamId);
});

/// The slide currently on air (or null).
final activeLowerThirdProvider =
    Provider.family<Map<String, dynamic>?, String>((ref, streamId) {
  final rows = ref.watch(lowerThirdsProvider(streamId)).value ?? const [];
  for (final row in rows) {
    if (row['status'] == 'live') return row;
  }
  return null;
});
