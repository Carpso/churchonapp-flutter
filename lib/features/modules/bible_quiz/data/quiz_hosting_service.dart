import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:church_on_app/core/services/r2_service.dart';
import 'package:church_on_app/core/services/tenant_service.dart';
import 'package:church_on_app/core/providers/profile_provider.dart';

/// A church's Quiz Engine lease (season / year). Hosting requires an active
/// lease (Kwacha via `coa_payments`, or Church Coins via the CC store).
class QuizEngineLease {
  final String id;
  final String tenantId;
  final String status; // pending | active | expired | revoked
  final String? seasonLabel;
  final DateTime startsAt;
  final DateTime endsAt;
  final double feeKwacha;

  const QuizEngineLease({
    required this.id,
    required this.tenantId,
    required this.status,
    this.seasonLabel,
    required this.startsAt,
    required this.endsAt,
    this.feeKwacha = 0,
  });

  bool get isActive => status == 'active' && endsAt.isAfter(DateTime.now());

  factory QuizEngineLease.fromMap(Map<String, dynamic> m) => QuizEngineLease(
        id: m['id'].toString(),
        tenantId: m['tenant_id'].toString(),
        status: (m['status'] ?? 'pending').toString(),
        seasonLabel: m['season_label']?.toString(),
        startsAt: DateTime.tryParse(m['starts_at']?.toString() ?? '') ??
            DateTime.now(),
        endsAt: DateTime.tryParse(m['ends_at']?.toString() ?? '') ??
            DateTime.now(),
        feeKwacha: (m['fee_kwacha'] as num?)?.toDouble() ?? 0,
      );
}

class QuizQuestionSet {
  final String id;
  final String title;
  final String? description;
  final String? sourceFileUrl;
  final String? sourceFileName;
  final String? sourceFileType;
  final String extractStatus; // pending|processing|ready|failed
  final String? extractError;
  final int extractedCount;
  final bool studyPackOpen;
  final DateTime createdAt;

  const QuizQuestionSet({
    required this.id,
    required this.title,
    this.description,
    this.sourceFileUrl,
    this.sourceFileName,
    this.sourceFileType,
    this.extractStatus = 'pending',
    this.extractError,
    this.extractedCount = 0,
    this.studyPackOpen = true,
    required this.createdAt,
  });

  factory QuizQuestionSet.fromMap(Map<String, dynamic> m) => QuizQuestionSet(
        id: m['id'].toString(),
        title: (m['title'] ?? 'Question set').toString(),
        description: m['description']?.toString(),
        sourceFileUrl: m['source_file_url']?.toString(),
        sourceFileName: m['source_file_name']?.toString(),
        sourceFileType: m['source_file_type']?.toString(),
        extractStatus: (m['extract_status'] ?? 'pending').toString(),
        extractError: m['extract_error']?.toString(),
        extractedCount: (m['extracted_count'] as num?)?.toInt() ?? 0,
        studyPackOpen: m['study_pack_open'] != false,
        createdAt: DateTime.tryParse(m['created_at']?.toString() ?? '') ??
            DateTime.now(),
      );
}

class QuizSetQuestion {
  final String id;
  final String prompt;
  final List<String> options;
  final List<String> correctAnswers;
  final String? verseReference;
  final String? category;
  final String? difficulty;
  final int points;
  final bool isStudyVisible;

  const QuizSetQuestion({
    required this.id,
    required this.prompt,
    required this.options,
    required this.correctAnswers,
    this.verseReference,
    this.category,
    this.difficulty,
    this.points = 10,
    this.isStudyVisible = true,
  });

  factory QuizSetQuestion.fromMap(Map<String, dynamic> m) => QuizSetQuestion(
        id: m['id'].toString(),
        prompt: (m['prompt'] ?? '').toString(),
        options: ((m['options'] as List?) ?? const [])
            .map((e) => e.toString())
            .toList(),
        correctAnswers: ((m['correct_answers'] as List?) ?? const [])
            .map((e) => e.toString())
            .toList(),
        verseReference: m['verse_reference']?.toString(),
        category: m['category']?.toString(),
        difficulty: m['difficulty']?.toString(),
        points: (m['points'] as num?)?.toInt() ?? 10,
        isStudyVisible: m['is_study_visible'] != false,
      );
}

class QuizTournament {
  final String id;
  final String hostTenantId;
  final String? questionSetId;
  final String title;
  final String? description;
  final String format;
  final String visibility; // tenant | invited | public
  final String status; // draft|scheduled|live|completed|cancelled
  final int questionCount;
  final int timePerQuestion;
  final int maxParticipants;
  final DateTime? startsAt;
  final DateTime createdAt;

  // International metadata (migration 20261314).
  final String? countryCode;
  final String? region;
  final String division; // open|junior|teen|kids
  final String eventKind; // individual|team
  final int teamSize;
  final int swissRounds;
  final int groupCount;
  final int advancePerGroup;
  final String stage; // setup|group|swiss|league|playoff|completed
  final int currentRound;

  const QuizTournament({
    required this.id,
    required this.hostTenantId,
    this.questionSetId,
    required this.title,
    this.description,
    this.format = 'knockout',
    this.visibility = 'tenant',
    this.status = 'draft',
    this.questionCount = 10,
    this.timePerQuestion = 15,
    this.maxParticipants = 32,
    this.startsAt,
    required this.createdAt,
    this.countryCode,
    this.region,
    this.division = 'open',
    this.eventKind = 'individual',
    this.teamSize = 6,
    this.swissRounds = 5,
    this.groupCount = 4,
    this.advancePerGroup = 2,
    this.stage = 'setup',
    this.currentRound = 0,
  });

  bool get isHostedByMe => false; // compared in UI against profile tenant
  bool get isTeamEvent => eventKind == 'team';
  bool get isSwiss => format == 'swiss';
  bool get isGroups => format == 'groups_playoffs';
  bool get isKnockout => format == 'knockout' || format == 'single';
  bool get isRoundRobin => format == 'roundRobin' || format == 'round_robin';

  String get formatLabel {
    switch (format) {
      case 'swiss':
        return 'Swiss';
      case 'groups_playoffs':
        return 'Groups + playoffs';
      case 'roundRobin':
      case 'round_robin':
        return 'Round robin';
      case 'single':
      case 'knockout':
        return 'Knockout';
      default:
        return format;
    }
  }

  factory QuizTournament.fromMap(Map<String, dynamic> m) => QuizTournament(
        id: m['id'].toString(),
        hostTenantId: m['host_tenant_id'].toString(),
        questionSetId: m['question_set_id']?.toString(),
        title: (m['title'] ?? 'Tournament').toString(),
        description: m['description']?.toString(),
        format: (m['format'] ?? 'knockout').toString(),
        visibility: (m['visibility'] ?? 'tenant').toString(),
        status: (m['status'] ?? 'draft').toString(),
        questionCount: (m['question_count'] as num?)?.toInt() ?? 10,
        timePerQuestion: (m['time_per_question'] as num?)?.toInt() ?? 15,
        maxParticipants: (m['max_participants'] as num?)?.toInt() ?? 32,
        startsAt: m['starts_at'] != null
            ? DateTime.tryParse(m['starts_at'].toString())
            : null,
        createdAt: DateTime.tryParse(m['created_at']?.toString() ?? '') ??
            DateTime.now(),
        countryCode: m['country_code']?.toString(),
        region: m['region']?.toString(),
        division: (m['division'] ?? 'open').toString(),
        eventKind: (m['event_kind'] ?? 'individual').toString(),
        teamSize: (m['team_size'] as num?)?.toInt() ?? 6,
        swissRounds: (m['swiss_rounds'] as num?)?.toInt() ?? 5,
        groupCount: (m['group_count'] as num?)?.toInt() ?? 4,
        advancePerGroup: (m['advance_per_group'] as num?)?.toInt() ?? 2,
        stage: (m['stage'] ?? 'setup').toString(),
        currentRound: (m['current_round'] as num?)?.toInt() ?? 0,
      );
}

class QuizTournamentMatch {
  final String id;
  final int round;
  final int slot;
  final String? homeUserId;
  final String? awayUserId;
  final int? homeScore;
  final int? awayScore;
  final String? winnerUserId;
  final String status;
  /// The live PvP match backing this slot (set by `start_bracket_match`).
  /// Null until a player taps PLAY; the arena result auto-records via the
  /// trg_pvp_matches_bracket_sync trigger.
  final String? matchId;

  // International bracket metadata (migration 20261314).
  final String stage; // group|swiss|league|playoff|final
  final String? groupLabel;
  final String? homeTenantId;
  final String? awayTenantId;
  final String? homeTeamId;
  final String? awayTeamId;
  final bool isCrossTenant;

  const QuizTournamentMatch({
    required this.id,
    required this.round,
    required this.slot,
    this.homeUserId,
    this.awayUserId,
    this.homeScore,
    this.awayScore,
    this.winnerUserId,
    this.status = 'pending',
    this.matchId,
    this.stage = 'playoff',
    this.groupLabel,
    this.homeTenantId,
    this.awayTenantId,
    this.homeTeamId,
    this.awayTeamId,
    this.isCrossTenant = false,
  });

  /// A placeholder row in the knockout tree that no player has reached yet.
  bool get isAwaiting => status == 'awaiting';
  bool get isPlayable =>
      status == 'pending' && homeUserId != null && awayUserId != null;

  /// A fixture between two rosters (played as legs) rather than two people.
  bool get isTeamMatch => homeTeamId != null && awayTeamId != null;

  factory QuizTournamentMatch.fromMap(Map<String, dynamic> m) =>
      QuizTournamentMatch(
        id: m['id'].toString(),
        round: (m['round'] as num?)?.toInt() ?? 1,
        slot: (m['slot'] as num?)?.toInt() ?? 1,
        homeUserId: m['home_user_id']?.toString(),
        awayUserId: m['away_user_id']?.toString(),
        homeScore: (m['home_score'] as num?)?.toInt(),
        awayScore: (m['away_score'] as num?)?.toInt(),
        winnerUserId: m['winner_user_id']?.toString(),
        status: (m['status'] ?? 'pending').toString(),
        matchId: m['match_id']?.toString(),
        stage: (m['stage'] ?? 'playoff').toString(),
        groupLabel: m['group_label']?.toString(),
        homeTenantId: m['home_tenant_id']?.toString(),
        awayTenantId: m['away_tenant_id']?.toString(),
        homeTeamId: m['home_team_id']?.toString(),
        awayTeamId: m['away_team_id']?.toString(),
        isCrossTenant: m['is_cross_tenant'] == true,
      );
}

/// One leg of a team fixture: a 1v1 arena match between a member of each
/// roster. The team result is the SUM of its legs' scores.
class QuizTournamentMatchLeg {
  final String id;
  final String matchId;
  final int legNo;
  final String? homeUserId;
  final String? awayUserId;
  final String? winnerUserId;
  final String? pvpMatchId;
  final int? homeScore;
  final int? awayScore;
  final String status; // pending|playing|completed|void

  const QuizTournamentMatchLeg({
    required this.id,
    required this.matchId,
    required this.legNo,
    this.homeUserId,
    this.awayUserId,
    this.winnerUserId,
    this.pvpMatchId,
    this.homeScore,
    this.awayScore,
    this.status = 'pending',
  });

  bool get isDone => status == 'completed';

  factory QuizTournamentMatchLeg.fromMap(Map<String, dynamic> m) =>
      QuizTournamentMatchLeg(
        id: m['id'].toString(),
        matchId: m['match_id'].toString(),
        legNo: (m['leg_no'] as num?)?.toInt() ?? 1,
        homeUserId: m['home_user_id']?.toString(),
        awayUserId: m['away_user_id']?.toString(),
        winnerUserId: m['winner_user_id']?.toString(),
        pvpMatchId: m['pvp_match_id']?.toString(),
        homeScore: (m['home_score'] as num?)?.toInt(),
        awayScore: (m['away_score'] as num?)?.toInt(),
        status: (m['status'] ?? 'pending').toString(),
      );
}

class QuizTournamentInvite {
  final String id;
  final String tournamentId;
  final String tenantId;
  final String status;
  final String? tournamentTitle;

  const QuizTournamentInvite({
    required this.id,
    required this.tournamentId,
    required this.tenantId,
    required this.status,
    this.tournamentTitle,
  });

  factory QuizTournamentInvite.fromMap(Map<String, dynamic> m) =>
      QuizTournamentInvite(
        id: m['id'].toString(),
        tournamentId: m['tournament_id'].toString(),
        tenantId: m['tenant_id'].toString(),
        status: (m['status'] ?? 'invited').toString(),
        tournamentTitle: m['quiz_tournaments'] is Map
            ? (m['quiz_tournaments'] as Map)['title']?.toString()
            : null,
      );
}

/// One row of `get_quiz_tournament_standings` (individual standings).
class QuizStanding {
  final int rank;
  final String participantId;
  final String userId;
  final String fullName;
  final String? tenantId;
  final String? churchName;
  final String? countryCode;
  final String? groupLabel;
  final String? teamName;
  final int played;
  final int wins;
  final int losses;
  final int draws;
  final int pointsFor;
  final int pointsAgainst;
  final double buchholz;
  final int? seed;
  final String status;

  const QuizStanding({
    required this.rank,
    required this.participantId,
    required this.userId,
    required this.fullName,
    this.tenantId,
    this.churchName,
    this.countryCode,
    this.groupLabel,
    this.teamName,
    this.played = 0,
    this.wins = 0,
    this.losses = 0,
    this.draws = 0,
    this.pointsFor = 0,
    this.pointsAgainst = 0,
    this.buchholz = 0,
    this.seed,
    this.status = 'registered',
  });

  String get record => '$wins-$losses${draws > 0 ? '-$draws' : ''}';

  factory QuizStanding.fromMap(Map<String, dynamic> m) => QuizStanding(
        rank: (m['rank'] as num?)?.toInt() ?? 0,
        participantId: m['participant_id'].toString(),
        userId: m['user_id'].toString(),
        fullName: (m['full_name'] ?? 'Player').toString(),
        tenantId: m['tenant_id']?.toString(),
        churchName: m['church_name']?.toString(),
        countryCode: m['country_code']?.toString(),
        groupLabel: m['group_label']?.toString(),
        teamName: m['team_name']?.toString(),
        played: (m['played'] as num?)?.toInt() ?? 0,
        wins: (m['wins'] as num?)?.toInt() ?? 0,
        losses: (m['losses'] as num?)?.toInt() ?? 0,
        draws: (m['draws'] as num?)?.toInt() ?? 0,
        pointsFor: (m['points_for'] as num?)?.toInt() ?? 0,
        pointsAgainst: (m['points_against'] as num?)?.toInt() ?? 0,
        buchholz: (m['buchholz'] as num?)?.toDouble() ?? 0,
        seed: (m['seed'] as num?)?.toInt(),
        status: (m['status'] ?? 'registered').toString(),
      );
}

/// One row of `get_quiz_team_standings` (team events).
class QuizTeamStanding {
  final int rank;
  final String teamId;
  final String teamName;
  final String? tenantId;
  final String? churchName;
  final String? countryCode;
  final String? groupLabel;
  final int members;
  final int wins;
  final int losses;
  final int draws;
  final int pointsFor;
  final int pointsAgainst;

  const QuizTeamStanding({
    required this.rank,
    required this.teamId,
    required this.teamName,
    this.tenantId,
    this.churchName,
    this.countryCode,
    this.groupLabel,
    this.members = 0,
    this.wins = 0,
    this.losses = 0,
    this.draws = 0,
    this.pointsFor = 0,
    this.pointsAgainst = 0,
  });

  factory QuizTeamStanding.fromMap(Map<String, dynamic> m) => QuizTeamStanding(
        rank: (m['rank'] as num?)?.toInt() ?? 0,
        teamId: m['team_id'].toString(),
        teamName: (m['team_name'] ?? 'Team').toString(),
        tenantId: m['tenant_id']?.toString(),
        churchName: m['church_name']?.toString(),
        countryCode: m['country_code']?.toString(),
        groupLabel: m['group_label']?.toString(),
        members: (m['members'] as num?)?.toInt() ?? 0,
        wins: (m['wins'] as num?)?.toInt() ?? 0,
        losses: (m['losses'] as num?)?.toInt() ?? 0,
        draws: (m['draws'] as num?)?.toInt() ?? 0,
        pointsFor: (m['points_for'] as num?)?.toInt() ?? 0,
        pointsAgainst: (m['points_against'] as num?)?.toInt() ?? 0,
      );
}

/// One spectator chat message of a quiz match.
class QuizChatMessage {
  final String id;
  final String userId;
  final String fullName;
  final String body;
  final bool isHidden;
  final DateTime createdAt;

  const QuizChatMessage({
    required this.id,
    required this.userId,
    required this.fullName,
    required this.body,
    this.isHidden = false,
    required this.createdAt,
  });

  factory QuizChatMessage.fromMap(Map<String, dynamic> m) => QuizChatMessage(
        id: m['id'].toString(),
        userId: m['user_id'].toString(),
        fullName: (m['full_name'] ?? 'Member').toString(),
        body: (m['body'] ?? '').toString(),
        isHidden: m['is_hidden'] == true,
        createdAt: DateTime.tryParse(m['created_at']?.toString() ?? '') ??
            DateTime.now(),
      );
}

class QuizHostingService {
  final SupabaseClient _client;
  final Ref _ref;
  QuizHostingService(this._client, this._ref);

  String? get _tenantId =>
      _ref.read(profileProvider).value?.tenantId ??
      _ref.read(currentTenantProvider)?.id;

  // ── Lease ─────────────────────────────────────────────────────────────────
  Future<QuizEngineLease?> fetchLease() async {
    final tid = _tenantId;
    if (tid == null) return null;
    final rows = await _client
        .from('quiz_engine_leases')
        .select()
        .eq('tenant_id', tid)
        .order('ends_at', ascending: false)
        .limit(1);
    final list = rows as List;
    if (list.isEmpty) return null;
    return QuizEngineLease.fromMap(Map<String, dynamic>.from(list.first as Map));
  }

  Future<bool> canHost() async {
    final tid = _tenantId;
    if (tid == null) return false;
    final res = await _client.rpc('tenant_can_host_quiz', params: {
      'p_tenant_id': tid,
    });
    return res == true;
  }

  /// Confirm a Kwacha payment already recorded in `coa_payments` and record the
  /// lease. Returns the RPC map (`leased`, `reason`, `fee_kwacha`…).
  Future<Map<String, dynamic>> leaseWithKwacha({
    String? seasonLabel,
    String? paymentRef,
  }) async {
    final res = await _client.rpc('lease_quiz_engine', params: {
      'p_season_label': seasonLabel,
      'p_payment_ref': paymentRef,
    });
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }

  // ── Question sets ─────────────────────────────────────────────────────────
  Future<List<QuizQuestionSet>> fetchSets() async {
    final tid = _tenantId;
    if (tid == null) return [];
    final rows = await _client
        .from('quiz_question_sets')
        .select()
        .eq('tenant_id', tid)
        .order('created_at', ascending: false);
    return (rows as List)
        .map((e) => QuizQuestionSet.fromMap(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  Future<String?> createSet(String title, {String? description}) async {
    final res = await _client.rpc('create_quiz_set', params: {
      'p_title': title,
      'p_description': description,
    });
    final map = res is Map ? Map<String, dynamic>.from(res) : null;
    return map?['set_id']?.toString();
  }

  Future<List<QuizSetQuestion>> fetchQuestions(String setId) async {
    final rows = await _client
        .from('quiz_set_questions')
        .select()
        .eq('set_id', setId)
        .order('created_at', ascending: true);
    return (rows as List)
        .map((e) => QuizSetQuestion.fromMap(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  Future<void> updateStudyPack(String setId, bool open) async {
    await _client
        .from('quiz_question_sets')
        .update({'study_pack_open': open}).eq('id', setId);
  }

  Future<void> updateQuestionVisibility(String questionId, bool visible) async {
    await _client
        .from('quiz_set_questions')
        .update({'is_study_visible': visible}).eq('id', questionId);
  }

  Future<void> deleteSet(String setId) async {
    await _client.from('quiz_question_sets').delete().eq('id', setId);
  }

  /// Upload a paper to R2 then run extraction through `quiz-import`.
  /// Returns the import result map.
  Future<Map<String, dynamic>> uploadAndExtract({
    required String setId,
    Uint8List? bytes,
    String? fileName,
    String? pastedText,
  }) async {
    String? fileUrl;
    if (bytes != null && fileName != null) {
      final ext = fileName.split('.').last.toLowerCase();
      fileUrl = await R2Service(_client).uploadBytes(
        bytes,
        'quiz-questions/${setId}_${DateTime.now().millisecondsSinceEpoch}.$ext',
        contentType: _contentTypeFor(ext),
      );
    }

    final body = <String, dynamic>{'setId': setId};
    if (pastedText != null && pastedText.trim().isNotEmpty) {
      body['text'] = pastedText;
    } else if (bytes != null && fileName != null) {
      body['fileName'] = fileName;
      body['dataBase64'] = base64Encode(bytes);
    } else {
      throw Exception('Provide a file or pasted text');
    }
    if (fileUrl != null) body['sourceFileUrl'] = fileUrl;
    if (fileName != null) body['sourceFileName'] = fileName;
    if (fileUrl != null) body['sourceFileType'] = fileName?.split('.').last;

    final res = await _client.functions.invoke('quiz-import', body: body);
    final data = res.data;
    if (data is Map) return Map<String, dynamic>.from(data);
    return <String, dynamic>{};
  }

  String _contentTypeFor(String ext) {
    switch (ext) {
      case 'pdf':
        return 'application/pdf';
      case 'doc':
        return 'application/msword';
      case 'docx':
        return 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
      case 'csv':
        return 'text/csv';
      case 'md':
        return 'text/markdown';
      default:
        return 'text/plain';
    }
  }

  // ── Tournaments ───────────────────────────────────────────────────────────
  Future<List<QuizTournament>> fetchTournaments() async {
    final rows = await _client
        .from('quiz_tournaments')
        .select()
        .order('created_at', ascending: false)
        .limit(100);
    return (rows as List)
        .map((e) => QuizTournament.fromMap(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  Future<Map<String, dynamic>> createTournament({
    required String title,
    String? description,
    String? questionSetId,
    String visibility = 'tenant',
    String format = 'knockout',
    int questionCount = 10,
    int timePerQuestion = 15,
    int maxParticipants = 32,
    DateTime? startsAt,
    List<String>? invitedTenants,
    // International configuration (applied via set_quiz_tournament_config).
    String? countryCode,
    String? division,
    String eventKind = 'individual',
    int teamSize = 6,
    int swissRounds = 5,
    int groupCount = 4,
    int advancePerGroup = 2,
  }) async {
    final res = await _client.rpc('create_quiz_tournament', params: {
      'p_title': title,
      'p_description': description,
      'p_question_set_id': questionSetId,
      'p_visibility': visibility,
      'p_format': format,
      'p_question_count': questionCount,
      'p_time_per_question': timePerQuestion,
      'p_starts_at': startsAt?.toIso8601String(),
      'p_max_participants': maxParticipants,
      'p_invited_tenants': invitedTenants,
    });
    final map = res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};

    // The creation RPC keeps its original signature; the international
    // settings are applied by a separate host-guarded RPC so older builds
    // keep working.
    final id = map['tournament_id']?.toString();
    if (id != null) {
      try {
        await setConfig(
          id,
          format: format,
          countryCode: countryCode,
          division: division,
          eventKind: eventKind,
          teamSize: teamSize,
          swissRounds: swissRounds,
          groupCount: groupCount,
          advancePerGroup: advancePerGroup,
        );
      } catch (e) {
        debugPrint('Tournament config not applied: $e');
      }
    }
    return map;
  }

  Future<Map<String, dynamic>> setConfig(
    String tournamentId, {
    String? format,
    String? countryCode,
    String? region,
    String? division,
    String? eventKind,
    int? teamSize,
    int? swissRounds,
    int? groupCount,
    int? advancePerGroup,
  }) async {
    final res = await _client.rpc('set_quiz_tournament_config', params: {
      'p_tournament_id': tournamentId,
      'p_format': format,
      'p_country_code': countryCode,
      'p_region': region,
      'p_division': division,
      'p_event_kind': eventKind,
      'p_team_size': teamSize,
      'p_swiss_rounds': swissRounds,
      'p_group_count': groupCount,
      'p_advance_per_group': advancePerGroup,
    });
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }

  Future<QuizTournament?> fetchTournament(String id) async {
    final row = await _client
        .from('quiz_tournaments')
        .select()
        .eq('id', id)
        .maybeSingle();
    return row == null
        ? null
        : QuizTournament.fromMap(Map<String, dynamic>.from(row));
  }

  Future<List<QuizStanding>> fetchStandings(String tournamentId) async {
    final rows = await _client.rpc('get_quiz_tournament_standings',
        params: {'p_tournament_id': tournamentId});
    return (rows as List)
        .map((e) => QuizStanding.fromMap(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  Future<List<QuizTeamStanding>> fetchTeamStandings(String tournamentId) async {
    final rows = await _client.rpc('get_quiz_team_standings',
        params: {'p_tournament_id': tournamentId});
    return (rows as List)
        .map((e) =>
            QuizTeamStanding.fromMap(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  /// Next Swiss round (paired by record, never rematching when avoidable).
  Future<Map<String, dynamic>> generateNextRound(String id) async {
    final res = await _client
        .rpc('generate_next_quiz_round', params: {'p_tournament_id': id});
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }

  /// Groups -> playoffs (top N of every group).
  Future<Map<String, dynamic>> advanceGroupStage(String id) async {
    final res = await _client
        .rpc('advance_quiz_group_stage', params: {'p_tournament_id': id});
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }

  Future<Map<String, dynamic>> verifyParticipant(String participantId,
      {bool verified = true}) async {
    final res = await _client.rpc('verify_quiz_participant', params: {
      'p_participant_id': participantId,
      'p_verified': verified,
    });
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }

  /// A player's record across every organisation that hosted them.
  Future<Map<String, dynamic>> fetchPlayerRecord(String userId) async {
    final res = await _client
        .rpc('get_quiz_player_record', params: {'p_user_id': userId});
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }

  Future<Map<String, dynamic>> createTeam(String tournamentId, String name,
      {String? captainId}) async {
    final res = await _client.rpc('create_quiz_team', params: {
      'p_tournament_id': tournamentId,
      'p_name': name,
      'p_captain_id': captainId,
    });
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }

  Future<Map<String, dynamic>> joinTeam(String teamId) async {
    final res =
        await _client.rpc('join_quiz_team', params: {'p_team_id': teamId});
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }

  /// Legs of the team fixtures in a tournament (empty for individual events).
  Future<List<QuizTournamentMatchLeg>> fetchLegs(List<String> matchIds) async {
    if (matchIds.isEmpty) return [];
    final rows = await _client
        .from('quiz_tournament_match_legs')
        .select()
        .inFilter('match_id', matchIds)
        .order('leg_no', ascending: true);
    return (rows as List)
        .map((e) =>
            QuizTournamentMatchLeg.fromMap(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  /// Team rosters (team, member, country, captain flag).
  Future<List<Map<String, dynamic>>> fetchTeamRosters(
      String tournamentId) async {
    final rows = await _client.rpc('get_quiz_team_rosters',
        params: {'p_tournament_id': tournamentId});
    return (rows as List)
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
  }

  /// Live scoreboard + answer trail of one match (spectator read model).
  /// Returns `{'error': 'not_allowed'}` when the caller may not watch it.
  Future<Map<String, dynamic>> fetchMatchLiveState(String matchId) async {
    final res = await _client
        .rpc('get_quiz_match_live_state', params: {'p_match_id': matchId});
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }

  /// COA operator overview (staff only): live/stuck matches, queue, flags.
  Future<Map<String, dynamic>> fetchOpsOverview({int days = 7}) async {
    final res =
        await _client.rpc('get_quiz_ops_overview', params: {'p_days': days});
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }

  /// Staff remediation: cancel a dead leg and settle the fixture.
  Future<Map<String, dynamic>> voidStuckLeg(String legId) async {
    final res =
        await _client.rpc('void_stuck_quiz_leg', params: {'p_leg_id': legId});
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }

  // ── Spectator gamification ────────────────────────────────────────────────

  /// Presence heartbeat; returns the live viewer count. Throws when the
  /// caller may not watch the match.
  Future<int> watchMatch(String matchId) async {
    final res = await _client
        .rpc('watch_quiz_match', params: {'p_match_id': matchId});
    return (res as num?)?.toInt() ?? 0;
  }

  Future<Map<String, dynamic>> reactToMatch(String matchId, String emoji) async {
    final res = await _client.rpc('react_to_quiz_match',
        params: {'p_match_id': matchId, 'p_emoji': emoji});
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }

  Future<Map<String, dynamic>> predictWinner(
      String matchId, String winnerId) async {
    final res = await _client.rpc('predict_quiz_match_winner',
        params: {'p_match_id': matchId, 'p_winner_id': winnerId});
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }

  Future<List<QuizChatMessage>> fetchMatchChat(String matchId,
      {int limit = 100}) async {
    final rows = await _client.rpc('get_quiz_match_chat',
        params: {'p_match_id': matchId, 'p_limit': limit});
    return (rows as List)
        .map((e) => QuizChatMessage.fromMap(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  Future<Map<String, dynamic>> sendMatchChat(
      String matchId, String body) async {
    final res = await _client.rpc('send_quiz_match_chat',
        params: {'p_match_id': matchId, 'p_body': body});
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }

  Future<Map<String, dynamic>> reportMatchChat(String chatId,
      {String? reason}) async {
    final res = await _client.rpc('report_quiz_match_chat',
        params: {'p_chat_id': chatId, 'p_reason': reason});
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }

  Future<Map<String, dynamic>> hideMatchChat(String chatId,
      {String? reason}) async {
    final res = await _client.rpc('hide_quiz_match_chat',
        params: {'p_chat_id': chatId, 'p_reason': reason});
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }

  Future<List<Map<String, dynamic>>> fetchSpectatorLeaderboard(
      {int limit = 25}) async {
    final rows = await _client.rpc('get_quiz_spectator_leaderboard',
        params: {'p_limit': limit});
    return (rows as List)
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
  }

  /// Whether spectator chat may use realtime for this match (server decides:
  /// big final + under the viewer cap), or must poll.
  Future<Map<String, dynamic>> fetchChatMode(String matchId) async {
    final res = await _client.rpc('get_quiz_match_chat_mode',
        params: {'p_match_id': matchId});
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }

  // ── COA chat moderation ───────────────────────────────────────────────────

  Future<List<Map<String, dynamic>>> fetchChatReports({int limit = 50}) async {
    final rows = await _client.rpc('get_quiz_chat_reports',
        params: {'p_limit': limit});
    return (rows as List)
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
  }

  Future<Map<String, dynamic>> resolveChatReport(String chatId,
      {bool hide = false, String? reason}) async {
    final res = await _client.rpc('resolve_quiz_chat_report', params: {
      'p_chat_id': chatId,
      'p_hide': hide,
      'p_reason': reason,
    });
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }

  /// People the caller can see, for pickers (name search).
  Future<List<Map<String, dynamic>>> searchPeople(String query) async {
    var q = _client.from('profiles').select('id, full_name, tenant_id');
    if (query.trim().isNotEmpty) {
      q = q.ilike('full_name', '%${query.trim()}%');
    }
    final rows = await q.limit(20);
    return (rows as List)
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
  }

  // ── Team management ──────────────────────────────────────────────────────

  Future<Map<String, dynamic>> addTeamMember(String teamId, String userId) async {
    final res = await _client.rpc('add_quiz_team_member',
        params: {'p_team_id': teamId, 'p_user_id': userId});
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }

  Future<Map<String, dynamic>> removeTeamMember(
      String teamId, String userId) async {
    final res = await _client.rpc('remove_quiz_team_member',
        params: {'p_team_id': teamId, 'p_user_id': userId});
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }

  Future<Map<String, dynamic>> deleteTeam(String teamId) async {
    final res =
        await _client.rpc('delete_quiz_team', params: {'p_team_id': teamId});
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }

  Future<void> startTournament(String id) async {
    await _client.rpc('start_quiz_tournament', params: {'p_tournament_id': id});
  }

  Future<int> generateBracket(String id) async {
    final res = await _client
        .rpc('generate_quiz_bracket', params: {'p_tournament_id': id});
    final map = res is Map ? Map<String, dynamic>.from(res) : null;
    return (map?['round1_matches'] as num?)?.toInt() ?? 0;
  }

  Future<List<QuizTournamentMatch>> fetchBracket(String tournamentId) async {
    final rows = await _client
        .from('quiz_tournament_matches')
        .select()
        .eq('tournament_id', tournamentId)
        .order('round', ascending: true)
        .order('slot', ascending: true);
    return (rows as List)
        .map((e) =>
            QuizTournamentMatch.fromMap(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  Future<void> recordResult(String matchId, int homeScore, int awayScore) async {
    await _client.rpc('record_quiz_match_result', params: {
      'p_match_id': matchId,
      'p_home_score': homeScore,
      'p_away_score': awayScore,
    });
  }

  /// Turns a pending bracket slot into a real zero-wager PvP match (server
  /// validates the caller is one of the two players or the host) and returns
  /// the PvP match id. The opponent gets an in-app notification whose deep
  /// link opens the existing invite handler; when the arena match completes,
  /// the trg_pvp_matches_bracket_sync trigger auto-records the bracket result
  /// and advances the winner.
  Future<String> startBracketMatch(String bracketMatchId) async {
    final res = await _client.rpc('start_bracket_match',
        params: {'p_bracket_match_id': bracketMatchId});
    final data =
        res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
    if (data['success'] != true || data['match_id'] == null) {
      throw Exception(
          data['error']?.toString() ?? 'Could not start the bracket match');
    }
    return data['match_id'].toString();
  }

  Future<bool> joinTournament(String id) async {
    final res = await _client.rpc('join_quiz_tournament', params: {
      'p_tournament_id': id,
    });
    final map = res is Map ? Map<String, dynamic>.from(res) : null;
    return map?['joined'] == true;
  }

  Future<void> respondInvite(String tournamentId, bool accept) async {
    await _client.rpc('respond_quiz_tournament_invite', params: {
      'p_tournament_id': tournamentId,
      'p_accept': accept,
    });
  }

  Future<List<QuizTournamentInvite>> fetchInvites() async {
    final tid = _tenantId;
    if (tid == null) return [];
    final rows = await _client
        .from('quiz_tournament_invites')
        .select('*, quiz_tournaments(title)')
        .eq('tenant_id', tid)
        .order('created_at', ascending: false);
    return (rows as List)
        .map((e) =>
            QuizTournamentInvite.fromMap(Map<String, dynamic>.from(e as Map)))
        .toList();
  }

  /// Record presence as a spectator and return the live viewer count.
  Future<int> watch(String tournamentId) async {
    final res = await _client.rpc('quiz_tournament_watch', params: {
      'p_tournament_id': tournamentId,
    });
    return (res as num?)?.toInt() ?? 0;
  }

  /// Names of tenants available to invite (other churches).
  Future<List<Map<String, dynamic>>> fetchInvitableTenants() async {
    try {
      final rows = await _client
          .from('tenants')
          .select('id, name')
          .eq('type', 'church')
          .order('name')
          .limit(100);
      final myTid = _tenantId;
      return (rows as List)
          .map((e) => Map<String, dynamic>.from(e as Map))
          .where((t) => t['id']?.toString() != myTid)
          .toList();
    } catch (e) {
      debugPrint('fetchInvitableTenants failed: $e');
      return [];
    }
  }
}

final quizHostingServiceProvider = Provider<QuizHostingService>((ref) {
  return QuizHostingService(Supabase.instance.client, ref);
});

final quizLeaseProvider = FutureProvider<QuizEngineLease?>((ref) async {
  return ref.watch(quizHostingServiceProvider).fetchLease();
});

final quizCanHostProvider = FutureProvider<bool>((ref) async {
  return ref.watch(quizHostingServiceProvider).canHost();
});

final quizSetsProvider = FutureProvider<List<QuizQuestionSet>>((ref) async {
  return ref.watch(quizHostingServiceProvider).fetchSets();
});

final quizSetQuestionsProvider =
    FutureProvider.family<List<QuizSetQuestion>, String>((ref, setId) async {
  return ref.watch(quizHostingServiceProvider).fetchQuestions(setId);
});

final quizTournamentsProvider =
    FutureProvider<List<QuizTournament>>((ref) async {
  return ref.watch(quizHostingServiceProvider).fetchTournaments();
});

final quizTournamentInvitesProvider =
    FutureProvider<List<QuizTournamentInvite>>((ref) async {
  return ref.watch(quizHostingServiceProvider).fetchInvites();
});

final quizBracketProvider =
    FutureProvider.family<List<QuizTournamentMatch>, String>(
        (ref, tournamentId) async {
  return ref.watch(quizHostingServiceProvider).fetchBracket(tournamentId);
});

final quizStandingsProvider = FutureProvider.family<List<QuizStanding>, String>(
    (ref, tournamentId) async {
  return ref.watch(quizHostingServiceProvider).fetchStandings(tournamentId);
});

final quizTeamStandingsProvider =
    FutureProvider.family<List<QuizTeamStanding>, String>((ref, tournamentId) async {
  return ref.watch(quizHostingServiceProvider).fetchTeamStandings(tournamentId);
});

final quizTournamentByIdProvider =
    FutureProvider.family<QuizTournament?, String>((ref, id) async {
  return ref.watch(quizHostingServiceProvider).fetchTournament(id);
});

/// Legs of every team fixture in a tournament, keyed by tournament id (a
/// String key, so the family instances compare by value).
final quizLegsProvider =
    FutureProvider.family<List<QuizTournamentMatchLeg>, String>(
        (ref, tournamentId) async {
  final matches = await ref.watch(quizBracketProvider(tournamentId).future);
  return ref
      .watch(quizHostingServiceProvider)
      .fetchLegs(matches.map((m) => m.id).toList());
});

final quizTeamRostersProvider =
    FutureProvider.family<List<Map<String, dynamic>>, String>(
        (ref, tournamentId) async {
  return ref.watch(quizHostingServiceProvider).fetchTeamRosters(tournamentId);
});

/// Polled by the spectator screen (no realtime connection per viewer).
final quizMatchLiveStateProvider =
    FutureProvider.family<Map<String, dynamic>, String>((ref, matchId) async {
  return ref.watch(quizHostingServiceProvider).fetchMatchLiveState(matchId);
});

/// COA operator overview, keyed by the window in days.
final quizOpsOverviewProvider =
    FutureProvider.family<Map<String, dynamic>, int>((ref, days) async {
  return ref.watch(quizHostingServiceProvider).fetchOpsOverview(days: days);
});

final quizMatchChatProvider =
    FutureProvider.family<List<QuizChatMessage>, String>((ref, matchId) async {
  return ref.watch(quizHostingServiceProvider).fetchMatchChat(matchId);
});

/// Server-decided chat transport for a match ('realtime' only for a big final
/// under the viewer cap; 'poll' everywhere else).
final quizChatModeProvider =
    FutureProvider.family<Map<String, dynamic>, String>((ref, matchId) async {
  return ref.watch(quizHostingServiceProvider).fetchChatMode(matchId);
});

/// COA moderation queue of reported chat messages.
final quizChatReportsProvider =
    FutureProvider<List<Map<String, dynamic>>>((ref) async {
  return ref.watch(quizHostingServiceProvider).fetchChatReports();
});
