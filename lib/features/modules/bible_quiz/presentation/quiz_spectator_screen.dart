import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:church_on_app/core/providers/profile_provider.dart';
import 'package:church_on_app/features/modules/bible_quiz/data/quiz_hosting_service.dart';

/// Watches a quiz match live WITHOUT video.
///
/// A Bible quiz is text: the arena already writes every answer to
/// `pvp_answers` and the score to `pvp_matches`, so this screen renders the
/// server read model (`get_quiz_match_live_state`) and simply polls it.
/// A spectator costs one query every few seconds instead of a realtime
/// connection, and there is no streaming bill at all.
///
/// It is also the spectator's game surface: cheer reactions, a winner
/// prediction that settles when the match ends, XP/streaks, a chat room with
/// masking + moderation, and the questions themselves once they are CLOSED.
class QuizSpectatorScreen extends ConsumerStatefulWidget {
  const QuizSpectatorScreen({super.key, required this.matchId});

  final String matchId;

  @override
  ConsumerState<QuizSpectatorScreen> createState() =>
      _QuizSpectatorScreenState();
}

class _QuizSpectatorScreenState extends ConsumerState<QuizSpectatorScreen>
    with SingleTickerProviderStateMixin {
  Timer? _poll;
  bool _busy = false;
  final _chatCtrl = TextEditingController();
  late final TabController _tabs = TabController(length: 2, vsync: this);

  /// Opened only when the server says the room is a big final under the cap
  /// (see get_quiz_match_chat_mode). Otherwise chat is polled.
  RealtimeChannel? _chatChannel;

  static const _emojis = <String, String>{
    'fire': '🔥',
    'pray': '🙏',
    'clap': '👏',
    'wow': '😮',
    'love': '❤️',
    'laugh': '😂',
  };

  @override
  void initState() {
    super.initState();
    _beat();
    _poll = Timer.periodic(const Duration(seconds: 5), (_) => _beat());
  }

  @override
  void dispose() {
    _poll?.cancel();
    _chatChannel?.unsubscribe();
    _tabs.dispose();
    _chatCtrl.dispose();
    super.dispose();
  }

  /// Presence heartbeat + refresh of the polled read models.
  Future<void> _beat() async {
    try {
      await ref.read(quizHostingServiceProvider).watchMatch(widget.matchId);
    } catch (_) {
      // Private match or signed out: the state call below shows the reason.
    }
    ref.invalidate(quizMatchLiveStateProvider(widget.matchId));
    // With a realtime chat subscription the poll would be redundant.
    if (_chatChannel == null) {
      ref.invalidate(quizMatchChatProvider(widget.matchId));
    }
  }

  /// Subscribes or unsubscribes the chat channel to match the server decision.
  void _syncChatChannel(String mode) {
    final wantRealtime = mode == 'realtime';
    if (wantRealtime && _chatChannel == null) {
      _chatChannel = Supabase.instance.client
          .channel('quiz_chat_${widget.matchId}')
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'pvp_match_chat',
            filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'match_id',
              value: widget.matchId,
            ),
            callback: (_) {
              if (!mounted) return;
              ref.invalidate(quizMatchChatProvider(widget.matchId));
            },
          )
          .subscribe();
      setState(() {});
    } else if (!wantRealtime && _chatChannel != null) {
      _chatChannel!.unsubscribe();
      _chatChannel = null;
      setState(() {});
    }
  }

  String? get _uid => (Supabase.instance.client.auth.currentUser ?? Supabase.instance.client.auth.currentSession?.user)?.id;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final async = ref.watch(quizMatchLiveStateProvider(widget.matchId));

    // The server decides the chat transport (big final + under the cap only).
    ref.listen(quizChatModeProvider(widget.matchId), (prev, next) {
      final mode = next.value?['mode']?.toString();
      if (mode != null && mode != prev?.value?['mode']) _syncChatChannel(mode);
    });

    return Scaffold(
      backgroundColor: theme.colorScheme.surface,
      appBar: AppBar(
        title: const Text('Live Match'),
        actions: [
          IconButton(
            tooltip: 'Top spectators',
            onPressed: _showLeaderboard,
            icon: const Icon(LucideIcons.trophy, size: 20),
          ),
          IconButton(
            tooltip: 'Refresh',
            onPressed: _beat,
            icon: const Icon(LucideIcons.refreshCw),
          ),
        ],
        bottom: TabBar(
          controller: _tabs,
          tabs: const [
            Tab(text: 'LIVE BOARD', icon: Icon(LucideIcons.activity, size: 16)),
            Tab(text: 'CHAT', icon: Icon(LucideIcons.users, size: 16)),
          ],
        ),
      ),
      body: async.when(
        data: (state) {
          final error = state['error']?.toString();
          if (error == 'not_allowed') {
            return const _Centered(
              icon: LucideIcons.lock,
              title: 'This match is private',
              subtitle:
                  'Only the players, their churches and the COA team can watch it.',
            );
          }
          if (error != null) {
            return _Centered(
              icon: LucideIcons.alertTriangle,
              title: 'Match unavailable',
              subtitle: error.replaceAll('_', ' '),
            );
          }
          return TabBarView(
            controller: _tabs,
            children: [
              _buildBoard(theme, state),
              _buildChat(theme),
            ],
          );
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('Could not load the match: $e')),
      ),
    );
  }

  // ── Board ─────────────────────────────────────────────────────────────────

  Widget _buildBoard(ThemeData theme, Map<String, dynamic> state) {
    final players = _list(state['players']);
    final answers = _list(state['answers']);
    final questions = _list(state['questions']);
    final status = (state['status'] ?? '').toString();
    final questionCount = (state['question_count'] as num?)?.toInt() ?? 0;
    final tournament = state['tournament'] is Map
        ? Map<String, dynamic>.from(state['tournament'] as Map)
        : null;

    final p1 = players.isNotEmpty ? players[0] : <String, dynamic>{};
    final p2 = players.length > 1 ? players[1] : <String, dynamic>{};

    final s1 = (p1['score'] as num?)?.toInt() ?? 0;
    final s2 = (p2['score'] as num?)?.toInt() ?? 0;
    final finished = status == 'completed';
    final live = status == 'playing' || status == 'accepted';
    final answered =
        answers.map((a) => (a['question_index'] as num?)?.toInt() ?? 0).fold<int>(
                -1, (m, i) => i > m ? i : m) +
            1;
    final isPlayer = _uid != null &&
        players.any((p) => p['id']?.toString() == _uid);
    final viewers = (state['viewers'] as num?)?.toInt() ?? 0;
    final reactions = state['reactions'] is Map
        ? Map<String, dynamic>.from(state['reactions'] as Map)
        : <String, dynamic>{};
    final prediction = state['my_prediction'] is Map
        ? Map<String, dynamic>.from(state['my_prediction'] as Map)
        : null;
    final stats = state['my_stats'] is Map
        ? Map<String, dynamic>.from(state['my_stats'] as Map)
        : null;

    return RefreshIndicator(
      onRefresh: _beat,
      child: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Row(
            children: [
              _StatusChip(status: status),
              const SizedBox(width: 8),
              if (tournament != null)
                Expanded(
                  child: InkWell(
                    onTap: () => context.push(
                        '/quiz/tournament/${tournament['id']}',
                        extra: {'title': tournament['title']}),
                    child: Text(
                      '${tournament['title']} · R${tournament['round']}'
                      '${tournament['group_label'] != null ? ' · Group ${tournament['group_label']}' : ''}',
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                          color: theme.colorScheme.onSurface
                              .withValues(alpha: 0.55)),
                    ),
                  ),
                )
              else
                const Spacer(),
              const Icon(LucideIcons.eye, size: 13),
              const SizedBox(width: 3),
              Text('$viewers',
                  style: const TextStyle(
                      fontSize: 11, fontWeight: FontWeight.w900)),
              const SizedBox(width: 8),
              if (state['cross_tenant'] == true)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                      color: Colors.blue.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(6)),
                  child: const Text('INTER-CHURCH',
                      style: TextStyle(
                          fontSize: 8,
                          fontWeight: FontWeight.w900,
                          color: Colors.blue)),
                ),
            ],
          ),
          const SizedBox(height: 16),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: _playerTile(theme, p1, highlight: s1 > s2)),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 22),
                child: Text('VS',
                    style: TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 11,
                        color: theme.colorScheme.onSurface
                            .withValues(alpha: 0.35))),
              ),
              Expanded(child: _playerTile(theme, p2, highlight: s2 > s1)),
            ],
          ),
          if (questionCount > 0) ...[
            const SizedBox(height: 16),
            LinearProgressIndicator(
              value: (answered / questionCount).clamp(0.0, 1.0),
              minHeight: 6,
              borderRadius: BorderRadius.circular(3),
            ),
            const SizedBox(height: 6),
            Text('Question $answered of $questionCount',
                style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    color:
                        theme.colorScheme.onSurface.withValues(alpha: 0.55))),
          ],
          if (finished) ...[
            const SizedBox(height: 16),
            _winnerBanner(theme, p1, p2, s1, s2),
          ],
          // Prediction: spectators only, and only while the match is open.
          if (!isPlayer) ...[
            const SizedBox(height: 16),
            _predictionCard(theme, p1, p2, prediction, finished),
          ],
          const SizedBox(height: 16),
          _cheerBar(theme, reactions),
          if (stats != null) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                const Icon(LucideIcons.zap, size: 13),
                const SizedBox(width: 4),
                Text(
                    'Your spectator score: ${stats['points'] ?? 0} XP · '
                    'streak ${stats['streak'] ?? 0} · '
                    '${stats['correct'] ?? 0}/${stats['total'] ?? 0} predictions',
                    style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                        color: theme.colorScheme.onSurface
                            .withValues(alpha: 0.55))),
              ],
            ),
          ],
          const SizedBox(height: 20),
          Row(
            children: [
              const Icon(LucideIcons.eye, size: 14),
              const SizedBox(width: 6),
              Text('QUESTIONS',
                  style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 1.1,
                      color:
                          theme.colorScheme.onSurface.withValues(alpha: 0.5))),
              const Spacer(),
              if (live)
                const _PulseDot(),
            ],
          ),
          const SizedBox(height: 8),
          if (state['questions_hidden'] == true)
            _hintCard(theme, 'Questions stay hidden until the study pack opens.')
          else if (questions.isEmpty)
            _hintCard(theme,
                'Questions appear here once they close (both players answered).')
          else
            ...questions.reversed.map((q) => _questionCard(theme, q)),
          if (answers.isNotEmpty) ...[
            const SizedBox(height: 16),
            Text('ANSWER TRAIL',
                style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 1.1,
                    color:
                        theme.colorScheme.onSurface.withValues(alpha: 0.5))),
            const SizedBox(height: 6),
            ..._groupAnswers(answers, p1, p2)
                .entries
                .take(8)
                .map((e) => _answerRow(theme, e.key, e.value[0],
                    e.value.length > 1 ? e.value[1] : null)),
          ],
        ],
      ),
    );
  }

  List<Map<String, dynamic>> _list(dynamic v) => ((v as List?) ?? const [])
      .map((e) => Map<String, dynamic>.from(e as Map))
      .toList();

  /// question_index -> [player1 answer, player2 answer]
  Map<int, List<Map<String, dynamic>>> _groupAnswers(
      List<Map<String, dynamic>> answers,
      Map<String, dynamic> p1,
      Map<String, dynamic> p2) {
    final out = <int, List<Map<String, dynamic>>>{};
    for (final a in answers) {
      final idx = (a['question_index'] as num?)?.toInt() ?? 0;
      final slot = a['player_id']?.toString() == p1['id']?.toString() ? 0 : 1;
      final list = out.putIfAbsent(
          idx, () => [<String, dynamic>{}, <String, dynamic>{}]);
      list[slot] = a;
    }
    final keys = out.keys.toList()..sort((a, b) => b.compareTo(a));
    return {for (final k in keys) k: out[k]!};
  }

  Widget _playerTile(ThemeData theme, Map<String, dynamic> p,
      {required bool highlight}) {
    final name = (p['name'] ?? 'Player').toString();
    final score = (p['score'] as num?)?.toInt() ?? 0;
    final correct = (p['correct'] as num?)?.toInt() ?? 0;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(16),
        border:
            highlight ? Border.all(color: theme.primaryColor, width: 1.5) : null,
      ),
      child: Column(
        children: [
          CircleAvatar(
            radius: 20,
            backgroundColor: theme.primaryColor.withValues(alpha: 0.2),
            child: Text(
              name.isNotEmpty ? name[0].toUpperCase() : '?',
              style: const TextStyle(fontWeight: FontWeight.w900),
            ),
          ),
          const SizedBox(height: 8),
          Text(name,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style:
                  const TextStyle(fontSize: 12, fontWeight: FontWeight.w800)),
          const SizedBox(height: 2),
          Text(
              '${p['church'] ?? ''}${p['country'] != null ? ' · ${p['country']}' : ''}',
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 9,
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.55))),
          const SizedBox(height: 8),
          Text('$score',
              style: TextStyle(
                  fontSize: 26,
                  fontWeight: FontWeight.w900,
                  color: highlight ? theme.primaryColor : null)),
          Text('$correct correct',
              style: const TextStyle(fontSize: 9, fontWeight: FontWeight.w700)),
        ],
      ),
    );
  }

  Widget _winnerBanner(ThemeData theme, Map<String, dynamic> p1,
      Map<String, dynamic> p2, int s1, int s2) {
    final name = s1 == s2
        ? 'Draw'
        : (s1 > s2 ? p1['name'] : p2['name'])?.toString() ?? 'Winner';
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.primaryColor.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          const Icon(LucideIcons.crown, size: 18),
          const SizedBox(width: 8),
          Text(s1 == s2 ? 'Match drawn' : '$name wins',
              style: const TextStyle(fontWeight: FontWeight.w900)),
          const Spacer(),
          Text('$s1 - $s2',
              style: const TextStyle(fontWeight: FontWeight.w900)),
        ],
      ),
    );
  }

  Widget _predictionCard(ThemeData theme, Map<String, dynamic> p1,
      Map<String, dynamic> p2, Map<String, dynamic>? mine, bool finished) {
    final n1 = (p1['name'] ?? 'Player 1').toString();
    final n2 = (p2['name'] ?? 'Player 2').toString();
    final picked = mine?['winner_id']?.toString();

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(children: [
            Icon(LucideIcons.trophy, size: 14),
            SizedBox(width: 6),
            Text('WHO WINS?',
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.w900)),
          ]),
          const SizedBox(height: 8),
          if (!finished)
            Row(
              children: [
                Expanded(
                    child: _pickButton(theme, n1, p1['id']?.toString(), picked)),
                const SizedBox(width: 8),
                Expanded(
                    child: _pickButton(theme, n2, p2['id']?.toString(), picked)),
              ],
            )
          else if (mine != null)
            Row(
              children: [
                Icon(
                    mine['is_correct'] == true
                        ? LucideIcons.checkCircle
                        : LucideIcons.xCircle,
                    size: 16,
                    color: mine['is_correct'] == true
                        ? Colors.green
                        : Colors.red),
                const SizedBox(width: 6),
                Text(
                    mine['is_correct'] == true
                        ? 'Your pick won · +10 XP'
                        : 'Your pick lost',
                    style: const TextStyle(fontSize: 12)),
              ],
            )
          else
            const Text('No prediction was made.',
                style: TextStyle(fontSize: 11)),
        ],
      ),
    );
  }

  Widget _pickButton(ThemeData theme, String name, String? id, String? picked) {
    final selected = id != null && id == picked;
    return OutlinedButton(
      onPressed: _busy || id == null
          ? null
          : () async {
              setState(() => _busy = true);
              try {
                final res = await ref
                    .read(quizHostingServiceProvider)
                    .predictWinner(widget.matchId, id);
                if (!mounted) return;
                if (res['ok'] != true) {
                  _snack(_reason(res['reason']?.toString()));
                }
                ref.invalidate(quizMatchLiveStateProvider(widget.matchId));
              } catch (e) {
                _snack('Could not save your pick: $e');
              } finally {
                if (mounted) setState(() => _busy = false);
              }
            },
      style: OutlinedButton.styleFrom(
          backgroundColor: selected ? theme.primaryColor.withValues(alpha: 0.2) : null),
      child: Text(name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 11)),
    );
  }

  Widget _cheerBar(ThemeData theme, Map<String, dynamic> reactions) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: _emojis.entries.map((e) {
        final count = (reactions[e.key] as num?)?.toInt() ?? 0;
        return InkWell(
          onTap: _busy ? null : () => _cheer(e.key),
          borderRadius: BorderRadius.circular(20),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(20)),
            child: Text('${e.value} $count',
                style: const TextStyle(fontSize: 13)),
          ),
        );
      }).toList(),
    );
  }

  Future<void> _cheer(String emoji) async {
    setState(() => _busy = true);
    try {
      final res = await ref
          .read(quizHostingServiceProvider)
          .reactToMatch(widget.matchId, emoji);
      if (res['ok'] != true && mounted) _snack(_reason(res['reason']?.toString()));
      ref.invalidate(quizMatchLiveStateProvider(widget.matchId));
    } catch (e) {
      _snack('Cheer failed: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _questionCard(ThemeData theme, Map<String, dynamic> q) {
    final options = ((q['options'] as List?) ?? const [])
        .map((e) => e.toString())
        .toList();
    final correct = (q['correct_answer'] as num?)?.toInt();
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(14)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Text('Q${((q['question_index'] as num?)?.toInt() ?? 0) + 1}',
                  style: const TextStyle(
                      fontSize: 10, fontWeight: FontWeight.w900)),
              const Spacer(),
              if (q['scripture_reference'] != null)
                Text(q['scripture_reference'].toString(),
                    style: TextStyle(
                        fontSize: 9,
                        fontWeight: FontWeight.w700,
                        color: theme.colorScheme.onSurface
                            .withValues(alpha: 0.5))),
            ],
          ),
          const SizedBox(height: 6),
          Text(q['prompt']?.toString() ?? '',
              style:
                  const TextStyle(fontSize: 13, fontWeight: FontWeight.w700)),
          if (options.isNotEmpty) ...[
            const SizedBox(height: 8),
            ...List.generate(options.length, (i) {
              final isCorrect = correct != null && i == correct;
              return Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(
                  children: [
                    Icon(
                        isCorrect
                            ? LucideIcons.checkCircle
                            : LucideIcons.clock,
                        size: 13,
                        color: isCorrect ? Colors.green : Colors.grey),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(options[i],
                          style: TextStyle(
                              fontSize: 11,
                              fontWeight:
                                  isCorrect ? FontWeight.w900 : FontWeight.w500,
                              color: isCorrect ? Colors.green : null)),
                    ),
                  ],
                ),
              );
            }),
          ],
          if (q['explanation'] != null) ...[
            const SizedBox(height: 6),
            Text(q['explanation'].toString(),
                style: TextStyle(
                    fontSize: 10,
                    fontStyle: FontStyle.italic,
                    color:
                        theme.colorScheme.onSurface.withValues(alpha: 0.6))),
          ],
        ],
      ),
    );
  }

  Widget _hintCard(ThemeData theme, String text) => Container(
        padding: const EdgeInsets.all(14),
        margin: const EdgeInsets.only(bottom: 8),
        decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(12)),
        child: Text(text, style: const TextStyle(fontSize: 11)),
      );

  Widget _answerRow(ThemeData theme, int index, Map<String, dynamic> a1,
      Map<String, dynamic>? a2) {
    Widget pill(Map<String, dynamic> a) {
      if (a.isEmpty) return _pill(theme, '…', Colors.grey, dim: true);
      final correct = a['is_correct'] == true;
      final ms = (a['response_time_ms'] as num?)?.toInt();
      return _pill(
          theme,
          '${correct ? 'Correct' : 'Wrong'}${ms != null ? ' · ${(ms / 1000).toStringAsFixed(1)}s' : ''}',
          correct ? Colors.green : Colors.red);
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          SizedBox(
            width: 34,
            child: Text('Q${index + 1}',
                style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w900,
                    color:
                        theme.colorScheme.onSurface.withValues(alpha: 0.45))),
          ),
          Expanded(child: pill(a1)),
          const SizedBox(width: 6),
          Expanded(child: pill(a2 ?? const {})),
        ],
      ),
    );
  }

  Widget _pill(ThemeData theme, String text, Color color, {bool dim = false}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: dim ? 0.06 : 0.12),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (!dim) ...[
            Icon(
                text.startsWith('Correct')
                    ? LucideIcons.checkCircle
                    : LucideIcons.xCircle,
                size: 12,
                color: color),
            const SizedBox(width: 4),
          ],
          Flexible(
            child: Text(text,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                    fontSize: 10,
                    fontWeight: FontWeight.w700,
                    color: dim
                        ? theme.colorScheme.onSurface.withValues(alpha: 0.4)
                        : color)),
          ),
        ],
      ),
    );
  }

  // ── Chat ─────────────────────────────────────────────────────────────────

  Widget _buildChat(ThemeData theme) {
    final chatAsync = ref.watch(quizMatchChatProvider(widget.matchId));
    final isStaff =
        ref.watch(profileProvider).value?.isEmployee == true;
    final mode = ref.watch(quizChatModeProvider(widget.matchId)).value;
    final realtime = mode?['mode'] == 'realtime';

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          child: Row(
            children: [
              Icon(realtime ? LucideIcons.radio : LucideIcons.timer,
                  size: 12,
                  color: realtime ? Colors.green : Colors.grey),
              const SizedBox(width: 4),
              Text(
                  realtime
                      ? 'LIVE CHAT'
                      : 'Polling chat${mode != null ? ' · ${mode['viewers'] ?? 0} watching' : ''}',
                  style: TextStyle(
                      fontSize: 9,
                      fontWeight: FontWeight.w900,
                      color: realtime ? Colors.green : Colors.grey)),
              const Spacer(),
              if (mode?['cap'] != null)
                Text('realtime cap ${mode!['cap']}',
                    style: const TextStyle(fontSize: 9, color: Colors.grey)),
            ],
          ),
        ),
        Expanded(
          child: chatAsync.when(
            data: (messages) {
              if (messages.isEmpty) {
                return const _Centered(
                    icon: LucideIcons.users,
                    title: 'No messages yet',
                    subtitle: 'Say something encouraging.');
              }
              return ListView.builder(
                padding: const EdgeInsets.all(12),
                itemCount: messages.length,
                itemBuilder: (_, i) {
                  final m = messages[i];
                  final mine = m.userId == _uid;
                  return Container(
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                        color: mine
                            ? theme.primaryColor.withValues(alpha: 0.12)
                            : theme.colorScheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(10)),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Text(m.fullName,
                                style: const TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w900)),
                            if (m.isHidden)
                              const Padding(
                                padding: EdgeInsets.only(left: 6),
                                child: Text('HIDDEN',
                                    style: TextStyle(
                                        fontSize: 8,
                                        color: Colors.red,
                                        fontWeight: FontWeight.w900)),
                              ),
                            const Spacer(),
                            Text(
                                '${m.createdAt.hour.toString().padLeft(2, '0')}:${m.createdAt.minute.toString().padLeft(2, '0')}',
                                style: TextStyle(
                                    fontSize: 9,
                                    color: theme.colorScheme.onSurface
                                        .withValues(alpha: 0.45))),
                            PopupMenuButton<String>(
                              padding: EdgeInsets.zero,
                              iconSize: 14,
                              onSelected: (v) {
                                if (v == 'report') {
                                  _chatAction(() => ref
                                      .read(quizHostingServiceProvider)
                                      .reportMatchChat(m.id));
                                } else if (v == 'hide') {
                                  _chatAction(() => ref
                                      .read(quizHostingServiceProvider)
                                      .hideMatchChat(m.id, reason: 'moderated'));
                                }
                              },
                              itemBuilder: (_) => [
                                if (!mine)
                                  const PopupMenuItem(
                                      value: 'report', child: Text('Report')),
                                if (isStaff)
                                  const PopupMenuItem(
                                      value: 'hide',
                                      child: Text('Hide (moderator)')),
                              ],
                            ),
                          ],
                        ),
                        Text(m.body, style: const TextStyle(fontSize: 12)),
                      ],
                    ),
                  );
                },
              );
            },
            loading: () => const Center(child: CircularProgressIndicator()),
            error: (e, _) => Center(child: Text('Could not load chat: $e')),
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _chatCtrl,
                    maxLength: 200,
                    buildCounter: (_,
                            {required currentLength,
                            required isFocused,
                            required maxLength}) =>
                        null,
                    textInputAction: TextInputAction.send,
                    onSubmitted: (_) => _sendChat(),
                    decoration: const InputDecoration(
                      hintText: 'Message the room…',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filled(
                  onPressed: _busy ? null : _sendChat,
                  icon: const Icon(LucideIcons.zap, size: 18),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _sendChat() async {
    final body = _chatCtrl.text.trim();
    if (body.isEmpty) return;
    setState(() => _busy = true);
    try {
      final res = await ref
          .read(quizHostingServiceProvider)
          .sendMatchChat(widget.matchId, body);
      if (res['ok'] == true) {
        _chatCtrl.clear();
      } else {
        _snack(_reason(res['reason']?.toString()));
      }
      ref.invalidate(quizMatchChatProvider(widget.matchId));
    } catch (e) {
      _snack('Message failed: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _chatAction(Future<Map<String, dynamic>> Function() action) async {
    try {
      final res = await action();
      if (res['ok'] != true) _snack(_reason(res['reason']?.toString()));
      ref.invalidate(quizMatchChatProvider(widget.matchId));
    } catch (e) {
      _snack('Action failed: $e');
    }
  }

  /// Platform-wide spectator XP board (the gamification loop's top end).
  Future<void> _showLeaderboard() async {
    List<Map<String, dynamic>> rows;
    try {
      rows = await ref
          .read(quizHostingServiceProvider)
          .fetchSpectatorLeaderboard();
    } catch (e) {
      _snack('Could not load the leaderboard: $e');
      return;
    }
    if (!mounted) return;
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('TOP SPECTATORS',
                  style:
                      TextStyle(fontSize: 13, fontWeight: FontWeight.w900)),
              const SizedBox(height: 4),
              const Text('XP from predicting winners and cheering.',
                  style: TextStyle(fontSize: 10, color: Colors.grey)),
              const SizedBox(height: 8),
              if (rows.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text('Nobody has earned spectator XP yet.'),
                )
              else
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    children: rows
                        .map((r) => ListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              leading: CircleAvatar(
                                radius: 12,
                                child: Text('${r['rank']}',
                                    style: const TextStyle(fontSize: 10)),
                              ),
                              title: Text(r['full_name']?.toString() ?? 'Member',
                                  style: const TextStyle(fontSize: 12)),
                              trailing: Text(
                                  '${r['points']} XP · ${r['correct_predictions']} picks',
                                  style: const TextStyle(fontSize: 10)),
                            ))
                        .toList(),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  String _reason(String? reason) {
    switch (reason) {
      case 'slow_down':
        return 'Slow down a little.';
      case 'too_long':
        return 'That message is too long (200 characters).';
      case 'empty':
        return 'Write something first.';
      case 'message_limit':
        return 'You reached the message limit for this match.';
      case 'not_allowed':
        return 'You cannot do that here.';
      case 'match_completed':
        return 'This match has already ended.';
      case 'players_cannot_predict':
        return 'Players cannot predict their own match.';
      case 'invalid_emoji':
        return 'Unknown reaction.';
      case 'not_staff':
        return 'Only the COA team can moderate.';
      case 'cannot_report_own':
        return 'You cannot report your own message.';
      default:
        return reason?.replaceAll('_', ' ') ?? 'Something went wrong.';
    }
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.status});
  final String status;

  @override
  Widget build(BuildContext context) {
    final live = status == 'playing' || status == 'accepted';
    final waiting = status == 'invited' || status == 'pending';
    final color = live ? Colors.red : (waiting ? Colors.orange : Colors.grey);
    final label =
        live ? 'LIVE' : (waiting ? 'WAITING' : status.toUpperCase());
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
          color: color.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(20)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (live)
            Container(
              width: 6,
              height: 6,
              margin: const EdgeInsets.only(right: 5),
              decoration: const BoxDecoration(
                  color: Colors.red, shape: BoxShape.circle),
            ),
          Text(label,
              style: TextStyle(
                  fontSize: 9, fontWeight: FontWeight.w900, color: color)),
        ],
      ),
    );
  }
}

class _PulseDot extends StatefulWidget {
  const _PulseDot();

  @override
  State<_PulseDot> createState() => _PulseDotState();
}

class _PulseDotState extends State<_PulseDot>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 900))
    ..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: _c,
      child: const Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(LucideIcons.radio, size: 12, color: Colors.red),
          SizedBox(width: 4),
          Text('LIVE',
              style: TextStyle(
                  fontSize: 9,
                  fontWeight: FontWeight.w900,
                  color: Colors.red)),
        ],
      ),
    );
  }
}

class _Centered extends StatelessWidget {
  const _Centered(
      {required this.icon, required this.title, required this.subtitle});
  final IconData icon;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 44, color: Colors.grey),
            const SizedBox(height: 12),
            Text(title,
                style:
                    const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            const SizedBox(height: 6),
            Text(subtitle,
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 12, color: Colors.grey)),
          ],
        ),
      ),
    );
  }
}
