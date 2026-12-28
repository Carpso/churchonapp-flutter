import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// A member's saved services ("watch later" / keep for the family).
///
/// Bookmarks are personal rows (`stream_saves`, RLS owner-only) and can only be
/// created for a stream the member is allowed to watch - the RPC re-uses
/// `stream_watch_access` so a bookmark can never become a way to peek at
/// another church's private broadcast.
class StreamLibraryService {
  final SupabaseClient _client;

  StreamLibraryService(this._client);

  /// Explicit column list: `live_streams` has credential columns that are not
  /// SELECT-granted, so a star select (or an embedded `*`) fails with 42501.
  static const String _streamColumns =
      'id, church_id, title, status, hls_url, archive_url, archive_status, '
      'archive_error, archived_at, ended_at, thumbnail_url, recording_hls_url, '
      'is_audio_only, created_at';

  Stream<bool> watchSaved(String streamId) {
    final userId = (_client.auth.currentUser ?? _client.auth.currentSession?.user)?.id;
    if (userId == null) return Stream.value(false);
    return _client
        .from('stream_saves')
        .stream(primaryKey: ['id'])
        .eq('stream_id', streamId)
        .map((rows) => rows.any((r) => r['user_id'] == userId));
  }

  Future<bool> toggle(String streamId) async {
    final res = await _client.rpc('toggle_stream_save', params: {'p_stream_id': streamId});
    return res == true;
  }

  Future<List<Map<String, dynamic>>> savedStreams() async {
    final userId = (_client.auth.currentUser ?? _client.auth.currentSession?.user)?.id;
    if (userId == null) return const [];
    final rows = await _client
        .from('stream_saves')
        .select('stream_id, created_at, live_streams($_streamColumns)')
        .eq('user_id', userId)
        .order('created_at', ascending: false);
    return rows
        .map((r) => Map<String, dynamic>.from(
            (r['live_streams'] as Map?) ?? const <String, dynamic>{}))
        .where((s) => s.isNotEmpty)
        .toList();
  }
}

final streamLibraryServiceProvider = Provider<StreamLibraryService>((ref) {
  return StreamLibraryService(Supabase.instance.client);
});

/// Whether the signed-in member saved this stream.
final streamSavedProvider = StreamProvider.family<bool, String>((ref, streamId) {
  return ref.watch(streamLibraryServiceProvider).watchSaved(streamId);
});

/// The member's saved services, newest first.
final savedStreamsProvider = FutureProvider<List<Map<String, dynamic>>>((ref) {
  return ref.watch(streamLibraryServiceProvider).savedStreams();
});
