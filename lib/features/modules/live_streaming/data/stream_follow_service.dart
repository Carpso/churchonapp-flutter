import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Following a church's broadcasts and asking for a pre-service reminder.
///
/// Both are member-scoped and enforced server-side (`toggle_stream_follow`,
/// `set_stream_reminder`), and the reminder itself is delivered by the
/// `stream-reminder-push` cron, so nothing here can spam a congregation.
class StreamFollowService {
  final SupabaseClient _client;

  StreamFollowService(this._client);

  String? get _userId => (_client.auth.currentUser ?? _client.auth.currentSession?.user)?.id;

  Stream<bool> watchFollow(String churchId) {
    final userId = _userId;
    if (userId == null || churchId.isEmpty) return Stream.value(false);
    return _client
        .from('stream_follows')
        .stream(primaryKey: ['id'])
        .eq('church_id', churchId)
        .map((rows) => rows.any((r) => r['user_id'] == userId));
  }

  Future<bool> toggleFollow(String churchId) async {
    final res =
        await _client.rpc('toggle_stream_follow', params: {'p_church_id': churchId});
    return res == true;
  }

  Stream<bool> watchReminder(String streamId) {
    final userId = _userId;
    if (userId == null || streamId.isEmpty) return Stream.value(false);
    return _client
        .from('stream_reminders')
        .stream(primaryKey: ['id'])
        .eq('stream_id', streamId)
        .map((rows) => rows.any((r) => r['user_id'] == userId));
  }

  Future<bool> setReminder(String streamId, bool on) async {
    final res = await _client.rpc('set_stream_reminder', params: {
      'p_stream_id': streamId,
      'p_on': on,
    });
    return res == true;
  }
}

final streamFollowServiceProvider = Provider<StreamFollowService>((ref) {
  return StreamFollowService(Supabase.instance.client);
});

/// Whether I follow this church's broadcasts (keyed by church id).
final streamFollowProvider = StreamProvider.family<bool, String>((ref, churchId) {
  return ref.watch(streamFollowServiceProvider).watchFollow(churchId);
});

/// Whether I asked for a reminder for this stream (keyed by stream id).
final streamReminderProvider = StreamProvider.family<bool, String>((ref, streamId) {
  return ref.watch(streamFollowServiceProvider).watchReminder(streamId);
});
