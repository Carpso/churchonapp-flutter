import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// The reaction set is fixed server-side (`send_stream_reaction` validates it),
/// so the UI and the DB can never drift.
const Map<String, String> kStreamReactionEmojis = {
  'amen': '🙏',
  'love': '❤️',
  'fire': '🔥',
  'clap': '👏',
  'wow': '😮',
  'pray': '✝️',
};

/// Reactions and chat moderation for one live broadcast.
///
/// Everything is a server RPC: the membership rule, the plan tool level and the
/// flood guard live in Postgres, so this class stays a thin, honest wrapper.
class StreamEngagementService {
  final SupabaseClient _client;

  StreamEngagementService(this._client);

  static Map<String, int> _aggregate(List<Map<String, dynamic>> rows) {
    final counts = <String, int>{};
    for (final row in rows) {
      final emoji = row['emoji']?.toString();
      if (emoji == null) continue;
      counts[emoji] = (counts[emoji] ?? 0) + 1;
    }
    return counts;
  }

  Future<Map<String, int>> reactionCounts(String streamId) async {
    final rows = await _client
        .from('stream_reactions')
        .select('emoji')
        .eq('stream_id', streamId);
    return _aggregate(rows.map((r) => Map<String, dynamic>.from(r)).toList());
  }

  /// Live counts: the rows themselves are streamed and aggregated locally so a
  /// reaction appears instantly for everyone in the congregation.
  Stream<Map<String, int>> watchReactionCounts(String streamId) {
    return _client
        .from('stream_reactions')
        .stream(primaryKey: ['id'])
        .eq('stream_id', streamId)
        .map(_aggregate);
  }

  Future<Map<String, int>> sendReaction(String streamId, String emoji) async {
    final res = await _client.rpc(
      'send_stream_reaction',
      params: {'p_stream_id': streamId, 'p_emoji': emoji},
    );
    if (res is Map) {
      return res.map((k, v) => MapEntry(k.toString(), (v as num).toInt()));
    }
    return const {};
  }

  /// My own mute/ban state for this stream (null when never moderated).
  Stream<Map<String, dynamic>?> watchMyModeration(String streamId) {
    final userId = (_client.auth.currentUser ?? _client.auth.currentSession?.user)?.id;
    if (userId == null) return Stream.value(null);
    return _client
        .from('stream_chat_moderation')
        .stream(primaryKey: ['id'])
        .eq('stream_id', streamId)
        .map((rows) {
      for (final row in rows) {
        if (row['user_id'] == userId) return Map<String, dynamic>.from(row);
      }
      return null;
    });
  }

  /// Runs a moderation action. The server decides whether the plan allows it
  /// and throws `moderation_requires_plan` / `not_authorized` otherwise.
  Future<Map<String, dynamic>> moderate({
    required String streamId,
    required String action,
    String? userId,
    String? messageId,
    int? minutes,
    String? reason,
  }) async {
    final res = await _client.rpc('moderate_stream_chat', params: {
      'p_stream_id': streamId,
      'p_action': action,
      'p_user_id': userId,
      'p_message_id': messageId,
      'p_minutes': minutes,
      'p_reason': reason,
    });
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }

  /// Flags a chat message for the church's leaders. Members only, deduped per
  /// reporter per message server-side.
  Future<Map<String, dynamic>> reportMessage({
    required String messageId,
    required String reason,
    String? details,
  }) async {
    final res = await _client.rpc('report_stream_chat_message', params: {
      'p_message_id': messageId,
      'p_reason': reason,
      'p_details': details,
    });
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }

  /// Open reports for a stream (leaders only - RLS enforces it).
  Future<List<Map<String, dynamic>>> openReports(String streamId) async {
    final rows = await _client
        .from('stream_chat_reports')
        .select('id, message_id, reporter_id, reason, details, status, created_at')
        .eq('stream_id', streamId)
        .eq('status', 'open')
        .order('created_at');
    return rows.map((r) => Map<String, dynamic>.from(r)).toList();
  }

  Future<void> resolveReport(String reportId, String status) async {
    await _client
        .from('stream_chat_reports')
        .update({'status': status, 'reviewed_by': (_client.auth.currentUser ?? _client.auth.currentSession?.user)?.id, 'updated_at': DateTime.now().toUtc().toIso8601String()})
        .eq('id', reportId);
  }

  /// Co-host roster for a stream (co-control: start/stop, overlays,
  /// moderation, camera handoff - one live input means one video feed).
  Stream<List<Map<String, dynamic>>> watchCohosts(String streamId) {
    return _client
        .from('stream_cohosts')
        .stream(primaryKey: ['id'])
        .eq('stream_id', streamId);
  }

  Future<Map<String, dynamic>> addCohost({
    required String streamId,
    required String userId,
    String role = 'cohost',
  }) async {
    final res = await _client.rpc('add_stream_cohost', params: {
      'p_stream_id': streamId,
      'p_user_id': userId,
      'p_role': role,
    });
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }

  Future<void> removeCohost(String streamId, String userId) async {
    await _client.rpc('remove_stream_cohost', params: {
      'p_stream_id': streamId,
      'p_user_id': userId,
    });
  }

  /// Members of the broadcasting church, for the co-host picker.
  Future<List<Map<String, dynamic>>> churchMembers(String churchId,
      {String? query, int limit = 30}) async {
    var req = _client
        .from('profiles')
        .select('id, full_name, avatar_url, role')
        .eq('tenant_id', churchId);
    final q = query?.trim();
    if (q != null && q.isNotEmpty) {
      req = req.ilike('full_name', '%$q%');
    }
    final rows = await req.limit(limit);
    return rows.map((r) => Map<String, dynamic>.from(r)).toList();
  }

  Future<String> setVisibility(String streamId, String visibility) async {
    final res = await _client.rpc('set_stream_visibility', params: {
      'p_stream_id': streamId,
      'p_visibility': visibility,
    });
    return res is Map ? (res['visibility']?.toString() ?? visibility) : visibility;
  }

  Future<List<String>> blockedWords(String tenantId) async {
    final rows = await _client
        .from('stream_chat_blocklist')
        .select('word')
        .eq('tenant_id', tenantId)
        .order('word');
    return rows.map((r) => r['word'].toString()).toList();
  }

  Future<void> addBlockedWord(String tenantId, String word) async {
    final clean = word.trim().toLowerCase();
    if (clean.isEmpty) return;
    await _client.from('stream_chat_blocklist').upsert(
      {'tenant_id': tenantId, 'word': clean, 'added_by': (_client.auth.currentUser ?? _client.auth.currentSession?.user)?.id},
      onConflict: 'tenant_id,word',
      ignoreDuplicates: true,
    );
  }

  Future<void> removeBlockedWord(String tenantId, String word) async {
    await _client
        .from('stream_chat_blocklist')
        .delete()
        .eq('tenant_id', tenantId)
        .eq('word', word);
  }
}

final streamEngagementServiceProvider = Provider<StreamEngagementService>((ref) {
  return StreamEngagementService(Supabase.instance.client);
});

/// Live reaction counts for a stream, keyed by emoji id ('amen', 'fire', ...).
final streamReactionCountsProvider =
    StreamProvider.family<Map<String, int>, String>((ref, streamId) {
  return ref.watch(streamEngagementServiceProvider).watchReactionCounts(streamId);
});

/// The signed-in member's mute/ban state on a stream.
final myStreamModerationProvider =
    StreamProvider.family<Map<String, dynamic>?, String>((ref, streamId) {
  return ref.watch(streamEngagementServiceProvider).watchMyModeration(streamId);
});
