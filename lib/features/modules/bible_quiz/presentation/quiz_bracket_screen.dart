import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:church_on_app/features/modules/bible_quiz/data/quiz_hosting_service.dart';
import 'package:church_on_app/features/modules/bible_quiz/data/pvp_service.dart';

/// Bracket / standings / spectator view for a hosted tournament.
///
/// Works for every format the engine supports (knockout, round robin, Swiss,
/// groups + playoffs):
///   * BRACKET  - matches grouped by stage + group, with the live spectator
///                count (presence heartbeat via `quiz_tournament_watch`).
///   * STANDINGS - the individual (or team) table with country, church and
///                win-loss records; the host can verify a participant's
///                standing and, for team events, create teams.
///
/// TEAM FIXTURES: a match between two rosters shows the team names and the
/// legs played so far. Each member plays their own leg in the arena; the team
/// score is the sum of the legs (server-side).
///
/// Hosts can also advance the tournament (next Swiss round, groups ->
/// playoffs) without leaving the screen.
class QuizBracketScreen extends ConsumerStatefulWidget {
  const QuizBracketScreen({
    super.key,
    required this.tournamentId,
    required this.title,
    this.isHost = false,
  });

  final String tournamentId;
  final String title;
  final bool isHost;

  @override
  ConsumerState<QuizBracketScreen> createState() => _QuizBracketScreenState();
}

class _QuizBracketScreenState extends ConsumerState<QuizBracketScreen> {
  Timer? _heartbeat;
  int _viewers = 0;
  final Map<String, String> _names = {};
  bool _busy = false;
  bool _showStandings = false;
  String? _uid;

  @override
  void initState() {
    super.initState();
    _uid = (Supabase.instance.client.auth.currentUser ?? Supabase.instance.client.auth.currentSession?.user)?.id;
    _tick();
    _heartbeat = Timer.periodic(const Duration(seconds: 30), (_) => _tick());
  }

  @override
  void dispose() {
    _heartbeat?.cancel();
    super.dispose();
  }

  Future<void> _tick() async {
    try {
      final n =
          await ref.read(quizHostingServiceProvider).watch(widget.tournamentId);
      if (mounted) setState(() => _viewers = n);
    } catch (_) {}
  }

  Future<void> _loadNames(List<QuizTournamentMatch> matches) async {
    final ids = <String>{};
    for (final m in matches) {
      if (m.homeUserId != null) ids.add(m.homeUserId!);
      if (m.awayUserId != null) ids.add(m.awayUserId!);
    }
    final missing = ids.where((id) => !_names.containsKey(id)).toList();
    if (missing.isEmpty) return;
    try {
      final rows = await Supabase.instance.client
          .from('profiles')
          .select('id, full_name')
          .inFilter('id', missing);
      if (!mounted) return;
      setState(() {
        for (final r in (rows as List)) {
          _names[r['id'].toString()] = r['full_name']?.toString() ?? 'Player';
        }
      });
    } catch (_) {}
  }

  void _refresh() {
    ref.invalidate(quizBracketProvider(widget.tournamentId));
    ref.invalidate(quizStandingsProvider(widget.tournamentId));
    ref.invalidate(quizTeamStandingsProvider(widget.tournamentId));
    ref.invalidate(quizTeamRostersProvider(widget.tournamentId));
    ref.invalidate(quizLegsProvider(widget.tournamentId));
    ref.invalidate(quizTournamentByIdProvider(widget.tournamentId));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bracketAsync = ref.watch(quizBracketProvider(widget.tournamentId));
    final tournament =
        ref.watch(quizTournamentByIdProvider(widget.tournamentId)).value;

    return Scaffold(
      backgroundColor: theme.colorScheme.surface,
      appBar: AppBar(
        title: Text(widget.title),
        actions: [
          IconButton(
            tooltip: _showStandings ? 'Show bracket' : 'Show standings',
            onPressed: () => setState(() => _showStandings = !_showStandings),
            icon: Icon(
                _showStandings ? LucideIcons.network : LucideIcons.trophy),
          ),
          if (widget.isHost)
            PopupMenuButton<String>(
              enabled: !_busy && tournament != null,
              onSelected: _hostAction,
              itemBuilder: (_) => [
                if (tournament != null && tournament.isSwiss)
                  const PopupMenuItem(
                      value: 'next_round', child: Text('Next Swiss round')),
                if (tournament != null &&
                    tournament.isGroups &&
                    tournament.stage == 'group')
                  const PopupMenuItem(
                      value: 'advance', child: Text('Advance to playoffs')),
                const PopupMenuItem(
                    value: 'regen', child: Text('Regenerate bracket')),
              ],
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              children: [
                const Icon(LucideIcons.eye, size: 16),
                const SizedBox(width: 4),
                Text('$_viewers',
                    style: const TextStyle(
                        fontWeight: FontWeight.w900, fontSize: 13)),
              ],
            ),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async => _refresh(),
        child: _showStandings
            ? _buildStandings(theme, tournament)
            : _buildBracket(theme, bracketAsync, tournament),
      ),
    );
  }

  // ── Bracket ───────────────────────────────────────────────────────────────

  Widget _buildBracket(ThemeData theme,
      AsyncValue<List<QuizTournamentMatch>> bracketAsync,
      QuizTournament? tournament) {
    return bracketAsync.when(
      data: (matches) {
        if (matches.isEmpty) {
          return ListView(
            children: [
              const SizedBox(height: 120),
              const Icon(LucideIcons.network, size: 48, color: Colors.grey),
              const SizedBox(height: 12),
              const Center(
                  child: Text('No bracket generated yet',
                      style: TextStyle(color: Colors.grey))),
              if (widget.isHost) ...[
                const SizedBox(height: 16),
                Center(
                  child: FilledButton.icon(
                    onPressed: _busy
                        ? null
                        : () async {
                            setState(() => _busy = true);
                            try {
                              await ref
                                  .read(quizHostingServiceProvider)
                                  .generateBracket(widget.tournamentId);
                              _refresh();
                            } finally {
                              if (mounted) setState(() => _busy = false);
                            }
                          },
                    icon: const Icon(LucideIcons.shuffle),
                    label: const Text('GENERATE BRACKET'),
                  ),
                ),
              ],
            ],
          );
        }
        _loadNames(matches);

        final legsByMatch = <String, List<QuizTournamentMatchLeg>>{};
        for (final l in ref.watch(quizLegsProvider(widget.tournamentId)).value ??
            const <QuizTournamentMatchLeg>[]) {
          legsByMatch.putIfAbsent(l.matchId, () => []).add(l);
        }

        final teamNames = <String, String>{};
        final myTeamIds = <String>{};
        if (tournament?.isTeamEvent == true) {
          for (final t in ref
                  .watch(quizTeamStandingsProvider(widget.tournamentId))
                  .value ??
              const <QuizTeamStanding>[]) {
            teamNames[t.teamId] = t.teamName;
          }
          for (final r in ref
                  .watch(quizTeamRostersProvider(widget.tournamentId))
                  .value ??
              const <Map<String, dynamic>>[]) {
            if (_uid != null && r['user_id']?.toString() == _uid) {
              myTeamIds.add(r['team_id'].toString());
            }
          }
        }

        // Placeholder rows nobody has reached yet are noise.
        final visible = matches
            .where((m) =>
                !(m.status == 'awaiting' &&
                    m.homeUserId == null &&
                    m.awayUserId == null))
            .toList();

        final maxRound = visible.isEmpty
            ? 1
            : visible.map((m) => m.round).reduce((a, b) => a > b ? a : b);

        // Group by stage (+ group label) then round.
        final groups = <String, Map<int, List<QuizTournamentMatch>>>{};
        for (final m in visible) {
          final key = m.stage == 'group'
              ? 'GROUP ${m.groupLabel ?? '?'}'
              : _stageLabel(m.stage, m.round, maxRound);
          groups.putIfAbsent(key, () => {}).putIfAbsent(m.round, () => []).add(m);
        }

        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            ...groups.entries.map((entry) {
              final rounds = entry.value.keys.toList()..sort();
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(entry.key,
                      style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 1.2,
                          color: theme.colorScheme.onSurface
                              .withValues(alpha: 0.5))),
                  const SizedBox(height: 8),
                  ...rounds.expand((r) => entry.value[r]!.map((m) => _matchCard(
                        theme,
                        m,
                        showRound: entry.value.length > 1,
                        round: r,
                        legs: legsByMatch[m.id] ?? const [],
                        teamNames: teamNames,
                        myTeamIds: myTeamIds,
                      ))),
                  const SizedBox(height: 16),
                ],
              );
            }),
          ],
        );
      },
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => Center(child: Text('Could not load bracket: $e')),
    );
  }

  String _stageLabel(String stage, int round, int maxRound) {
    switch (stage) {
      case 'swiss':
        return 'SWISS · ROUND $round';
      case 'league':
        return 'ROUND $round';
      case 'group':
        return 'GROUP STAGE';
      default:
        if (round == maxRound) return 'FINAL';
        if (round == maxRound - 1) return 'SEMI-FINALS';
        if (round == maxRound - 2) return 'QUARTER-FINALS';
        return 'KNOCKOUT · ROUND $round';
    }
  }

  String _name(String? id) => id == null ? 'TBD' : (_names[id] ?? 'Player');

  Widget _matchCard(ThemeData theme, QuizTournamentMatch m,
      {bool showRound = false,
      int round = 1,
      List<QuizTournamentMatchLeg> legs = const [],
      Map<String, String> teamNames = const {},
      Set<String> myTeamIds = const {}}) {
    final isBye = m.status == 'bye';
    final isAwaiting = m.status == 'awaiting';

    final doneLegs = legs.where((l) => l.isDone).length;
    final legHome = legs.fold<int>(0, (s, l) => s + (l.homeScore ?? 0));
    final legAway = legs.fold<int>(0, (s, l) => s + (l.awayScore ?? 0));

    final homeLabel = m.isTeamMatch
        ? (teamNames[m.homeTeamId] ?? 'Team')
        : _name(m.homeUserId);
    final awayLabel = m.isTeamMatch
        ? (teamNames[m.awayTeamId] ?? 'Team')
        : (m.awayUserId == null && isBye ? 'BYE' : _name(m.awayUserId));

    final homeScore = m.isTeamMatch ? (m.homeScore ?? legHome) : m.homeScore;
    final awayScore = m.isTeamMatch ? (m.awayScore ?? legAway) : m.awayScore;

    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(14),
        border: m.status == 'playing' || m.status == 'live'
            ? Border.all(color: Colors.red, width: 1.5)
            : null,
      ),
      child: Column(
        children: [
          if (showRound || m.groupLabel != null || m.isCrossTenant)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Row(
                children: [
                  if (showRound)
                    Text('R$round',
                        style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            color: theme.colorScheme.onSurface
                                .withValues(alpha: 0.45))),
                  if (m.groupLabel != null) ...[
                    if (showRound) const SizedBox(width: 6),
                    Text('GROUP ${m.groupLabel}',
                        style: TextStyle(
                            fontSize: 10,
                            fontWeight: FontWeight.w700,
                            color: theme.colorScheme.onSurface
                                .withValues(alpha: 0.45))),
                  ],
                  const Spacer(),
                  if (m.isCrossTenant)
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 6, vertical: 2),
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
            ),
          _playerRow(theme, homeLabel, homeScore,
              winner: m.winnerUserId != null && m.winnerUserId == m.homeUserId),
          const SizedBox(height: 6),
          _playerRow(theme, awayLabel, awayScore,
              winner: m.winnerUserId != null && m.winnerUserId == m.awayUserId),
          if (m.isTeamMatch && legs.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(
                children: [
                  Icon(LucideIcons.users,
                      size: 12,
                      color: theme.colorScheme.onSurface.withValues(alpha: 0.5)),
                  const SizedBox(width: 4),
                  Text('LEGS $doneLegs/${legs.length}',
                      style: TextStyle(
                          fontSize: 10,
                          fontWeight: FontWeight.w800,
                          color: theme.colorScheme.onSurface
                              .withValues(alpha: 0.55))),
                ],
              ),
            ),
          if (!isBye && !isAwaiting && m.status != 'completed') ...[
            const SizedBox(height: 10),
            // PLAY: a participant turns the slot into a real zero-wager PvP
            // match (or rejoins the one already created) and both players go
            // to the arena - the result auto-records server-side on completion.
            // For a team fixture this opens MY leg of the fixture.
            if (_isMine(m, myTeamIds, legs) && m.matchId == null)
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: _busy
                      ? null
                      : () => _playMatch(m, legs: legs),
                  icon: const Icon(LucideIcons.play, size: 16),
                  label: Text(m.isTeamMatch ? 'PLAY MY LEG' : 'PLAY MATCH',
                      style: const TextStyle(fontWeight: FontWeight.bold)),
                ),
              )
            else if (_isMine(m, myTeamIds, legs) &&
                m.matchId != null &&
                m.status == 'playing')
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: _busy
                      ? null
                      : () => _playMatch(m, legs: legs),
                  icon: const Icon(LucideIcons.play, size: 16),
                  label: const Text('OPEN ARENA',
                      style: TextStyle(fontWeight: FontWeight.bold)),
                ),
              ),
            // Host fallback: hand-enter a result (e.g. a player forfeited).
            if (widget.isHost) ...[
              if (_isMine(m, myTeamIds, legs)) const SizedBox(height: 6),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: _busy ? null : () => _record(m),
                  icon: const Icon(LucideIcons.pencil, size: 16),
                  label: const Text('RECORD RESULT'),
                ),
              ),
            ],
          ],
          // Watching is text-only and needs no video stack: the scoreboard and
          // answer trail of the running match (or of the last played one).
          if (m.matchId != null) ...[
            const SizedBox(height: 6),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: () => context
                    .push('/quiz/spectate/${_watchId(m, legs)}'),
                icon: const Icon(LucideIcons.eye, size: 16),
                label: const Text('WATCH'),
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// The match a spectator should open: the first leg still in play, else the
  /// fixture's own PvP match.
  String _watchId(QuizTournamentMatch m, List<QuizTournamentMatchLeg> legs) {
    for (final l in legs) {
      if (!l.isDone && l.pvpMatchId != null) return l.pvpMatchId!;
    }
    return m.matchId!;
  }

  Widget _playerRow(ThemeData theme, String name, int? score,
      {required bool winner}) {
    return Row(
      children: [
        Icon(
          winner ? LucideIcons.crown : LucideIcons.user,
          size: 16,
          color: winner ? theme.primaryColor : Colors.grey,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(name,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                  fontSize: 13,
                  fontWeight: winner ? FontWeight.w900 : FontWeight.w600)),
        ),
        Text(score?.toString() ?? '—',
            style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w900)),
      ],
    );
  }

  // ── Standings ─────────────────────────────────────────────────────────────

  Widget _buildStandings(ThemeData theme, QuizTournament? tournament) {
    if (tournament != null && tournament.isTeamEvent) {
      final teamsAsync =
          ref.watch(quizTeamStandingsProvider(widget.tournamentId));
      return teamsAsync.when(
        data: (teams) => ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: _busy ? null : _createTeam,
                icon: const Icon(LucideIcons.plus, size: 16),
                label: const Text('NEW TEAM'),
              ),
            ),
            if (teams.isEmpty)
              const Padding(
                padding: EdgeInsets.only(top: 80),
                child: Center(child: Text('No teams yet')),
              ),
            ...teams.map((t) => ListTile(
                  leading: CircleAvatar(
                    radius: 14,
                    backgroundColor: theme.primaryColor.withValues(alpha: 0.2),
                    child: Text('${t.rank}',
                        style: const TextStyle(
                            fontSize: 12, fontWeight: FontWeight.w900)),
                  ),
                  title: Text(t.teamName,
                      style: const TextStyle(fontWeight: FontWeight.w700)),
                  subtitle: Text(
                      '${t.churchName ?? ''}${t.countryCode != null ? ' · ${t.countryCode}' : ''} · ${t.members} members'),
                  trailing: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text('${t.wins}-${t.losses}',
                          style: const TextStyle(
                              fontWeight: FontWeight.w900, fontSize: 13)),
                      Text('${t.pointsFor} pts',
                          style: const TextStyle(fontSize: 11)),
                    ],
                  ),
                  onTap: () => _showTeamSheet(t),
                )),
          ],
        ),
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(child: Text('Could not load teams: $e')),
      );
    }

    final standingsAsync = ref.watch(quizStandingsProvider(widget.tournamentId));
    return standingsAsync.when(
      data: (rows) {
        if (rows.isEmpty) {
          return const Center(child: Text('No participants yet'));
        }
        return ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  Expanded(
                      child: Text('STANDINGS',
                          style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w900,
                              letterSpacing: 1.2,
                              color: theme.colorScheme.onSurface
                                  .withValues(alpha: 0.5)))),
                  if (tournament?.countryCode != null)
                    Text(tournament!.countryCode!,
                        style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w900,
                            color: theme.colorScheme.onSurface
                                .withValues(alpha: 0.5))),
                ],
              ),
            ),
            ...rows.map((s) => ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: CircleAvatar(
                    radius: 14,
                    backgroundColor: s.rank <= 3
                        ? theme.primaryColor.withValues(alpha: 0.25)
                        : theme.colorScheme.surfaceContainerHighest,
                    child: Text('${s.rank}',
                        style: const TextStyle(
                            fontSize: 12, fontWeight: FontWeight.w900)),
                  ),
                  title: Row(
                    children: [
                      Flexible(
                        child: Text(s.fullName,
                            overflow: TextOverflow.ellipsis,
                            style:
                                const TextStyle(fontWeight: FontWeight.w700)),
                      ),
                      if (s.groupLabel != null) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 5, vertical: 1),
                          decoration: BoxDecoration(
                              color: theme.colorScheme.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(5)),
                          child: Text(s.groupLabel!,
                              style: const TextStyle(
                                  fontSize: 9, fontWeight: FontWeight.w900)),
                        ),
                      ],
                    ],
                  ),
                  subtitle: Text(
                    [
                      if (s.churchName != null) s.churchName!,
                      if (s.countryCode != null) s.countryCode!,
                      if (s.teamName != null) s.teamName!,
                    ].join(' · '),
                    style: const TextStyle(fontSize: 11),
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(s.record,
                              style: const TextStyle(
                                  fontWeight: FontWeight.w900, fontSize: 13)),
                          Text('${s.pointsFor} pts',
                              style: const TextStyle(fontSize: 11)),
                        ],
                      ),
                      if (widget.isHost)
                        IconButton(
                          tooltip: 'Verify standing',
                          icon: const Icon(LucideIcons.badgeCheck, size: 18),
                          onPressed:
                              _busy ? null : () => _verify(s.participantId),
                        ),
                    ],
                  ),
                )),
          ],
        );
      },
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, _) => Center(child: Text('Could not load standings: $e')),
    );
  }

  /// Team sheet: roster + join. Only shown for team events.
  void _showTeamSheet(QuizTeamStanding team) {
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(team.teamName,
                  style: const TextStyle(
                      fontSize: 18, fontWeight: FontWeight.bold)),
              const SizedBox(height: 4),
              Text(
                  '${team.churchName ?? ''}${team.countryCode != null ? ' · ${team.countryCode}' : ''} · ${team.wins}-${team.losses}'),
              const Divider(height: 20),
              Consumer(builder: (ctx, ref, _) {
                final rows = ref.watch(quizTeamRostersProvider(
                    widget.tournamentId)).value ??
                    const <Map<String, dynamic>>[];
                final members = rows
                    .where((r) => r['team_id']?.toString() == team.teamId)
                    .toList();
                if (members.isEmpty) {
                  return const Text('No members yet',
                      style: TextStyle(fontSize: 12));
                }
                return Column(
                  children: members
                      .map((r) => ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(LucideIcons.user, size: 18),
                            title: Text(r['full_name']?.toString() ?? 'Player',
                                style: const TextStyle(fontSize: 13)),
                            trailing: r['is_captain'] == true
                                ? const Text('CAPTAIN',
                                    style: TextStyle(
                                        fontSize: 9,
                                        fontWeight: FontWeight.w900))
                                : null,
                          ))
                      .toList(),
                );
              }),
              const SizedBox(height: 8),
              SizedBox(
                width: double.infinity,
                child: FilledButton.icon(
                  onPressed: () {
                    Navigator.pop(ctx);
                    _joinTeam(team.teamId);
                  },
                  icon: const Icon(LucideIcons.userPlus, size: 16),
                  label: const Text('JOIN TEAM'),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // ── Actions ──────────────────────────────────────────────────────────────

  bool _isMine(QuizTournamentMatch m, [Set<String> myTeamIds = const {},
      List<QuizTournamentMatchLeg> legs = const []]) {
    if (_uid == null) return false;
    if (m.isTeamMatch) {
      if (m.homeTeamId != null && myTeamIds.contains(m.homeTeamId)) return true;
      if (m.awayTeamId != null && myTeamIds.contains(m.awayTeamId)) return true;
      return legs.any((l) => l.homeUserId == _uid || l.awayUserId == _uid);
    }
    return m.homeUserId == _uid || m.awayUserId == _uid;
  }

  Future<void> _hostAction(String action) async {
    setState(() => _busy = true);
    try {
      final service = ref.read(quizHostingServiceProvider);
      Map<String, dynamic> result = const {};
      switch (action) {
        case 'next_round':
          result = await service.generateNextRound(widget.tournamentId);
        case 'advance':
          result = await service.advanceGroupStage(widget.tournamentId);
        case 'regen':
          await service.generateBracket(widget.tournamentId);
      }
      _refresh();
      if (!mounted) return;
      final reason = result['reason']?.toString();
      final msg = reason != null
          ? _humanReason(reason)
          : action == 'regen'
              ? 'Bracket generated'
              : 'Round created';
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(msg)));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _humanReason(String reason) {
    switch (reason) {
      case 'round_in_progress':
        return 'Finish the current round first';
      case 'group_matches_pending':
        return 'Some group matches are still unplayed';
      case 'tournament_complete':
        return 'All Swiss rounds are done — tournament complete';
      case 'already_advanced':
        return 'Playoffs already generated';
      case 'need_two_players':
        return 'At least two players are needed';
      case 'not_host':
        return 'Only the host church can do that';
      case 'team_event_requires_knockout_or_round_robin':
        return 'Team events support knockout or round robin';
      case 'team_full':
        return 'That team is already full';
      case 'not_a_team_event':
        return 'This is not a team event';
      default:
        return reason.replaceAll('_', ' ');
    }
  }

  Future<void> _verify(String participantId) async {
    setState(() => _busy = true);
    try {
      await ref
          .read(quizHostingServiceProvider)
          .verifyParticipant(participantId);
      _refresh();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Standing verified')));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _createTeam() async {
    final ctrl = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('New team'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          decoration: const InputDecoration(labelText: 'Team name'),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('CANCEL')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
              child: const Text('CREATE')),
        ],
      ),
    );
    ctrl.dispose();
    if (name == null || name.isEmpty || !mounted) return;

    setState(() => _busy = true);
    try {
      final res = await ref
          .read(quizHostingServiceProvider)
          .createTeam(widget.tournamentId, name);
      _refresh();
      if (mounted && res['ok'] != true) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(_humanReason(res['reason']?.toString() ?? 'failed'))));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _joinTeam(String teamId) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final res = await ref.read(quizHostingServiceProvider).joinTeam(teamId);
      _refresh();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(res['ok'] == true
                ? 'Joined team'
                : _humanReason(res['reason']?.toString() ?? 'failed'))));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// PLAY / OPEN ARENA: creates the PvP match for this bracket slot on first
  /// tap (server-validated), notifies the opponent, and takes both players to
  /// the existing arena. On return the bracket is refreshed - the server
  /// trigger has already recorded the result and advanced the winner.
  ///
  /// For a TEAM fixture the server creates one leg per paired member; this
  /// opens the leg the signed-in user actually plays.
  Future<void> _playMatch(QuizTournamentMatch m,
      {List<QuizTournamentMatchLeg> legs = const []}) async {
    setState(() => _busy = true);
    try {
      final service = ref.read(quizHostingServiceProvider);
      var matchId = m.matchId ?? '';
      if (matchId.isEmpty) {
        matchId = await service.startBracketMatch(m.id);
        // Individual slots push the opponent from the client; team legs are
        // notified per leg by the server, so avoid a duplicate push there.
        if (!m.isTeamMatch) {
          final oppId = m.homeUserId == _uid ? m.awayUserId : m.homeUserId;
          if (oppId != null) {
            try {
              await Supabase.instance.client.functions.invoke(
                'push-notifications',
                body: {
                  'userId': oppId,
                  'title': 'Tournament Match!',
                  'body': 'Your ${widget.title} match is ready. Tap to play!',
                  'data': {
                    'type': 'pvp_invite',
                    'reference_id': matchId,
                    'match_id': matchId,
                  },
                },
              );
            } catch (_) {}
          }
        }
      }

      if (m.isTeamMatch) {
        final fresh = await service.fetchLegs([m.id]);
        final mine = fresh
            .where((l) =>
                l.pvpMatchId != null &&
                !l.isDone &&
                (l.homeUserId == _uid || l.awayUserId == _uid))
            .toList();
        if (mine.isEmpty) {
          _refresh();
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                content: Text(
                    'Team fixture started — every member plays their leg from the bracket.')));
          }
          return;
        }
        matchId = mine.first.pvpMatchId!;
      }

      final pvp = await ref.read(pvpServiceProvider).getMatchById(matchId);
      if (!mounted) return;
      if (pvp == null) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Match not found — pull to refresh the bracket.')));
        return;
      }
      await context.push('/quiz/arena', extra: {
        'mode': 'Invite',
        'pvpMatch': pvp,
      });
      // Back from the arena: the trigger recorded the result - refresh.
      if (mounted) _refresh();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Could not start: $e')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _record(QuizTournamentMatch m) async {
    final homeCtrl = TextEditingController(text: (m.homeScore ?? 0).toString());
    final awayCtrl = TextEditingController(text: (m.awayScore ?? 0).toString());
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(m.isTeamMatch ? 'Record team result' : 'Record result'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: homeCtrl,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(labelText: _name(m.homeUserId)),
            ),
            const SizedBox(height: 8),
            TextField(
              controller: awayCtrl,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(labelText: _name(m.awayUserId)),
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('CANCEL')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('SAVE')),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    setState(() => _busy = true);
    try {
      await ref.read(quizHostingServiceProvider).recordResult(
            m.id,
            int.tryParse(homeCtrl.text) ?? 0,
            int.tryParse(awayCtrl.text) ?? 0,
          );
      _refresh();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Failed: $e')));
      }
    } finally {
      homeCtrl.dispose();
      awayCtrl.dispose();
      if (mounted) setState(() => _busy = false);
    }
  }
}
