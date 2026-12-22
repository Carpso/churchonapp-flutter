-- ============================================================================
-- 20261316_quiz_spectating_ops.sql
-- Watching a quiz WITHOUT video, and monitoring it as an operator.
--
-- WHY: a Bible quiz match is text. Every answer is already persisted to
-- `pvp_answers` (question index, player, correct, response time) and the score
-- lives on `pvp_matches`. A spectator therefore needs a read model, not a
-- video pipeline: no Cloudflare Stream, no delivered minutes, no encoder.
-- Spectators POLL this read model, so watching costs one row read per viewer
-- instead of one realtime connection per viewer.
--
-- 1. get_quiz_match_live_state(match) -> scoreboard + answer trail (guarded:
--    participants, same church, public tournament, or staff).
-- 2. get_quiz_ops_overview(days)      -> the COA operator picture: live and
--    stuck matches, legs in progress, queue health, spectators, integrity
--    flags (double-booked players, live tournament with no bracket, ...).
-- 3. void_stuck_quiz_leg(leg)         -> remediation for a dead leg: cancels
--    the PvP match, voids the leg, and settles the fixture from the legs that
--    did finish.
-- ============================================================================

-- ── 0. Indexes the operators actually need ─────────────────────────────────
CREATE INDEX IF NOT EXISTS idx_pvp_matches_status_created
  ON public.pvp_matches (status, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_pvp_answers_match
  ON public.pvp_answers (match_id, created_at);
CREATE INDEX IF NOT EXISTS idx_quiz_tmatches_status
  ON public.quiz_tournament_matches (status, started_at);

-- A fixture that has been 'playing' for 30+ minutes with no answer in the last
-- 10 is stuck: nobody is playing, but the slot stays blocked. One definition,
-- used by the count, the flag and the operator's action list.
CREATE OR REPLACE FUNCTION private.quiz_stuck_matches()
RETURNS TABLE (
  bracket_match_id uuid,
  tournament_id    uuid,
  tournament       text,
  home_user_id     uuid,
  away_user_id     uuid,
  started_at       timestamptz
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT bm.id, bm.tournament_id, t.title, bm.home_user_id, bm.away_user_id,
         bm.started_at
    FROM public.quiz_tournament_matches bm
    JOIN public.quiz_tournaments t ON t.id = bm.tournament_id
   WHERE bm.status = 'playing'
     AND COALESCE(bm.started_at, bm.created_at) < now() - interval '30 minutes'
     AND NOT EXISTS (
       SELECT 1 FROM public.quiz_tournament_match_legs l
       JOIN public.pvp_answers a ON a.match_id = l.pvp_match_id
       WHERE l.match_id = bm.id AND a.created_at > now() - interval '10 minutes')
     AND NOT EXISTS (
       SELECT 1 FROM public.pvp_answers a
       WHERE a.match_id = bm.match_id AND a.created_at > now() - interval '10 minutes');
$$;

-- ── 1. Spectator read model ────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.get_quiz_match_live_state(p_match_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid     uuid := auth.uid();
  v_m       public.pvp_matches%ROWTYPE;
  v_role    text;
  v_tid     text;
  v_tid1    text;
  v_tid2    text;
  v_allowed boolean := false;
  v_bracket record;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'not authenticated'; END IF;

  SELECT * INTO v_m FROM public.pvp_matches WHERE id = p_match_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('error', 'not_found');
  END IF;

  SELECT tenant_id, role INTO v_tid, v_role FROM public.profiles WHERE id = v_uid;
  SELECT tenant_id INTO v_tid1 FROM public.profiles WHERE id = v_m.player1_id;
  SELECT tenant_id INTO v_tid2 FROM public.profiles WHERE id = v_m.player2_id;

  -- Who may watch: the players, their churches, staff, or anyone when the
  -- match belongs to a PUBLIC tournament. Never another church's private game.
  v_allowed := v_uid IN (v_m.player1_id, v_m.player2_id)
    OR v_role IN ('superadmin', 'super_admin', 'coa_employee', 'employee')
    OR (v_tid IS NOT NULL AND v_tid IN (v_tid1, v_tid2))
    OR EXISTS (
      SELECT 1
        FROM public.quiz_tournament_matches bm
        JOIN public.quiz_tournaments t ON t.id = bm.tournament_id
       WHERE t.visibility = 'public'
         AND (bm.match_id = v_m.id
           OR EXISTS (SELECT 1 FROM public.quiz_tournament_match_legs l
                       WHERE l.match_id = bm.id AND l.pvp_match_id = v_m.id))
    );

  IF NOT v_allowed THEN
    RETURN jsonb_build_object('error', 'not_allowed');
  END IF;

  SELECT bm.tournament_id, bm.round, bm.slot, bm.stage, bm.group_label,
         t.title, t.id AS tid
    INTO v_bracket
    FROM public.quiz_tournament_matches bm
    JOIN public.quiz_tournaments t ON t.id = bm.tournament_id
   WHERE bm.match_id = v_m.id
      OR EXISTS (SELECT 1 FROM public.quiz_tournament_match_legs l
                  WHERE l.match_id = bm.id AND l.pvp_match_id = v_m.id)
   LIMIT 1;

  RETURN jsonb_build_object(
    'match_id', v_m.id,
    'status', v_m.status,
    'question_count', v_m.question_count,
    'time_per_question', v_m.time_per_question,
    'wager_amount', v_m.wager_amount,
    'cross_tenant', COALESCE(v_m.cross_tenant, false),
    'created_at', v_m.created_at,
    'completed_at', v_m.completed_at,
    'tournament', CASE WHEN v_bracket.tid IS NULL THEN NULL ELSE jsonb_build_object(
      'id', v_bracket.tid, 'title', v_bracket.title, 'round', v_bracket.round,
      'slot', v_bracket.slot, 'stage', v_bracket.stage,
      'group_label', v_bracket.group_label) END,
    'players', jsonb_build_array(
      jsonb_build_object(
        'id', v_m.player1_id, 'slot', 1,
        'name', (SELECT full_name FROM public.profiles WHERE id = v_m.player1_id),
        'church', (SELECT name FROM public.tenants WHERE id::text = v_tid1),
        'country', (SELECT public.quiz_country_code(country) FROM public.tenants WHERE id::text = v_tid1),
        'score', v_m.player1_score, 'correct', v_m.player1_correct),
      jsonb_build_object(
        'id', v_m.player2_id, 'slot', 2,
        'name', (SELECT full_name FROM public.profiles WHERE id = v_m.player2_id),
        'church', (SELECT name FROM public.tenants WHERE id::text = v_tid2),
        'country', (SELECT public.quiz_country_code(country) FROM public.tenants WHERE id::text = v_tid2),
        'score', v_m.player2_score, 'correct', v_m.player2_correct)),
    'answers', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
               'question_index', a.question_index,
               'player_id', a.player_id,
               'is_correct', a.is_correct,
               'response_time_ms', a.response_time_ms,
               'at', a.created_at) ORDER BY a.created_at)
        FROM public.pvp_answers a WHERE a.match_id = v_m.id), '[]'::jsonb)
  );
END;
$$;

REVOKE EXECUTE ON FUNCTION public.get_quiz_match_live_state(uuid) FROM anon;
REVOKE EXECUTE ON FUNCTION public.get_quiz_match_live_state(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_quiz_match_live_state(uuid) TO authenticated;

-- ── 2. COA operator overview ───────────────────────────────────────────────
-- Read-only. Answers "is anything on fire right now?" without the operator
-- having to open five screens: tournament states, live/stuck matches, legs in
-- progress, queue health, spectators, and integrity flags.
CREATE OR REPLACE FUNCTION public.get_quiz_ops_overview(p_days int DEFAULT 7)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid   uuid := auth.uid();
  v_role  text;
  v_days  int := GREATEST(LEAST(COALESCE(p_days, 7), 90), 1);
  v_since timestamptz := now() - make_interval(days => GREATEST(LEAST(COALESCE(p_days, 7), 90), 1));
  v_out   jsonb;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'not authenticated'; END IF;
  SELECT role INTO v_role FROM public.profiles WHERE id = v_uid;
  IF v_role NOT IN ('superadmin', 'super_admin', 'coa_employee', 'employee') THEN
    RETURN jsonb_build_object('error', 'not_allowed');
  END IF;

  SELECT jsonb_build_object(
    'generated_at', now(),
    'window_days', v_days,
    'tournaments', jsonb_build_object(
      'live', (SELECT count(*) FROM public.quiz_tournaments WHERE status = 'live'),
      'scheduled', (SELECT count(*) FROM public.quiz_tournaments WHERE status = 'scheduled'),
      'draft', (SELECT count(*) FROM public.quiz_tournaments WHERE status = 'draft'),
      'completed_in_window', (SELECT count(*) FROM public.quiz_tournaments
                               WHERE status = 'completed' AND COALESCE(ends_at, updated_at) >= v_since),
      'team_events', (SELECT count(*) FROM public.quiz_tournaments
                       WHERE event_kind = 'team' AND created_at >= v_since)),
    'matches', jsonb_build_object(
      'pvp_live_now', (SELECT count(*) FROM public.pvp_matches
                        WHERE status IN ('accepted', 'playing')),
      'pvp_invited', (SELECT count(*) FROM public.pvp_matches
                       WHERE status IN ('invited', 'pending')),
      'pvp_completed_window', (SELECT count(*) FROM public.pvp_matches
                                WHERE status = 'completed' AND completed_at >= v_since),
      'cross_tenant_window', (SELECT count(*) FROM public.pvp_matches
                               WHERE cross_tenant AND created_at >= v_since),
      'bracket_playing', (SELECT count(*) FROM public.quiz_tournament_matches
                           WHERE status = 'playing'),
      'bracket_pending', (SELECT count(*) FROM public.quiz_tournament_matches
                           WHERE status = 'pending'),
      'legs_in_progress', (SELECT count(*) FROM public.quiz_tournament_match_legs
                            WHERE status = 'playing'),
      -- A fixture that has been "playing" for over 30 minutes with no answer
      -- in the last 10 is stuck: nobody is playing, but the slot is blocked.
      'stuck', (SELECT count(*) FROM private.quiz_stuck_matches()),
      'avg_duration_min', (
        SELECT round(avg(extract(epoch FROM (completed_at - created_at)) / 60)::numeric, 1)
          FROM public.pvp_matches
         WHERE status = 'completed' AND completed_at >= v_since)),
    'spectators', jsonb_build_object(
      'now', (SELECT count(*) FROM public.quiz_tournament_viewers
               WHERE last_seen > now() - interval '45 seconds'),
      'peak_window', (SELECT count(DISTINCT user_id) FROM public.quiz_tournament_viewers
                       WHERE last_seen >= v_since)),
    'queue', jsonb_build_object(
      'waiting', (SELECT count(*) FROM public.pvp_matchmaking_queue WHERE status = 'waiting'),
      'oldest_min', (SELECT round(COALESCE(max(extract(epoch FROM (now() - created_at)) / 60), 0)::numeric, 1)
                      FROM public.pvp_matchmaking_queue WHERE status = 'waiting')),
    -- Actionable list for the operator: each stuck fixture with its legs.
    'stuck_list', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
               'bracket_match_id', s.bracket_match_id,
               'tournament_id', s.tournament_id,
               'tournament', s.tournament,
               'home_user_id', s.home_user_id,
               'away_user_id', s.away_user_id,
               'started_at', s.started_at,
               'legs', COALESCE((
                 SELECT jsonb_agg(jsonb_build_object(
                          'id', l.id, 'leg_no', l.leg_no,
                          'status', l.status, 'pvp_match_id', l.pvp_match_id)
                        ORDER BY l.leg_no)
                   FROM public.quiz_tournament_match_legs l
                  WHERE l.match_id = s.bracket_match_id), '[]'::jsonb))
             ORDER BY s.started_at)
        FROM private.quiz_stuck_matches() s), '[]'::jsonb),
    'top_churches', COALESCE((
      SELECT jsonb_agg(jsonb_build_object('church', church, 'tournaments', n) ORDER BY n DESC)
        FROM (
          SELECT COALESCE(tn.name, 'Unknown') AS church, count(*)::int AS n
            FROM public.quiz_tournaments q
            LEFT JOIN public.tenants tn ON tn.id::text = q.host_tenant_id
           WHERE q.created_at >= v_since
           GROUP BY 1
           ORDER BY n DESC
           LIMIT 10
        ) c), '[]'::jsonb),
    'flags', COALESCE((
      SELECT jsonb_agg(flag ORDER BY severity, code)
        FROM (
          SELECT 'high' AS severity, 'stuck_matches' AS code,
                 jsonb_build_object('code', 'stuck_matches', 'severity', 'high',
                                    'count', count(*),
                                    'detail', 'Fixtures playing with no activity for 10+ minutes') AS flag
            FROM private.quiz_stuck_matches()
          HAVING count(*) > 0
          UNION ALL
          SELECT 'high', 'double_booked_players',
                 jsonb_build_object('code', 'double_booked_players', 'severity', 'high',
                                    'count', count(*),
                                    'detail', 'A player is in more than one live match at once')
            FROM (
              SELECT player_id FROM (
                SELECT pm.player1_id AS player_id FROM public.pvp_matches pm
                 WHERE pm.status IN ('accepted', 'playing') AND pm.player1_id IS NOT NULL
                UNION ALL
                SELECT pm.player2_id FROM public.pvp_matches pm
                 WHERE pm.status IN ('accepted', 'playing') AND pm.player2_id IS NOT NULL
              ) x GROUP BY player_id HAVING count(*) > 1
            ) d
          HAVING count(*) > 0
          UNION ALL
          SELECT 'medium', 'live_tournament_without_bracket',
                 jsonb_build_object('code', 'live_tournament_without_bracket', 'severity', 'medium',
                                    'count', count(*),
                                    'detail', 'Tournament is live but no match has been generated')
            FROM public.quiz_tournaments q
           WHERE q.status = 'live'
             AND NOT EXISTS (SELECT 1 FROM public.quiz_tournament_matches m WHERE m.tournament_id = q.id)
          HAVING count(*) > 0
          UNION ALL
          SELECT 'medium', 'stale_invites',
                 jsonb_build_object('code', 'stale_invites', 'severity', 'medium',
                                    'count', count(*),
                                    'detail', 'PvP invites older than 30 minutes still pending')
            FROM public.pvp_matches
           WHERE status IN ('invited', 'pending') AND created_at < now() - interval '30 minutes'
          HAVING count(*) > 0
          UNION ALL
          SELECT 'low', 'queue_stale',
                 jsonb_build_object('code', 'queue_stale', 'severity', 'low',
                                    'count', count(*),
                                    'detail', 'Players waiting in matchmaking for 10+ minutes')
            FROM public.pvp_matchmaking_queue
           WHERE status = 'waiting' AND created_at < now() - interval '10 minutes'
          HAVING count(*) > 0
        ) f), '[]'::jsonb)
  ) INTO v_out;

  RETURN v_out;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.get_quiz_ops_overview(int) FROM anon;
REVOKE EXECUTE ON FUNCTION public.get_quiz_ops_overview(int) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_quiz_ops_overview(int) TO authenticated;

-- ── 3. Remediation: void a dead leg and settle the fixture ────────────────
CREATE OR REPLACE FUNCTION public.void_stuck_quiz_leg(p_leg_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid    uuid := auth.uid();
  v_role   text;
  v_leg    public.quiz_tournament_match_legs%ROWTYPE;
  v_open   int;
  v_home   int;
  v_away   int;
  v_result jsonb;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'not authenticated'; END IF;
  SELECT role INTO v_role FROM public.profiles WHERE id = v_uid;
  IF v_role NOT IN ('superadmin', 'super_admin', 'coa_employee', 'employee') THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_staff');
  END IF;

  SELECT * INTO v_leg FROM public.quiz_tournament_match_legs
   WHERE id = p_leg_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_found');
  END IF;
  IF v_leg.status = 'completed' THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'leg_already_completed');
  END IF;

  -- Stop the dead PvP match (no scores are invented).
  UPDATE public.pvp_matches
     SET status = 'cancelled', ended_reason = COALESCE(ended_reason, 'voided_by_staff')
   WHERE id = v_leg.pvp_match_id
     AND status NOT IN ('completed');

  UPDATE public.quiz_tournament_match_legs
     SET status = 'void', completed_at = now()
   WHERE id = p_leg_id;

  SELECT count(*) INTO v_open
    FROM public.quiz_tournament_match_legs
   WHERE match_id = v_leg.match_id AND status IN ('pending', 'playing');

  IF v_open > 0 THEN
    RETURN jsonb_build_object('ok', true, 'voided', true, 'legs_remaining', v_open);
  END IF;

  -- Last open leg: settle the fixture from the legs that were really played.
  SELECT COALESCE(SUM(home_score), 0), COALESCE(SUM(away_score), 0)
    INTO v_home, v_away
    FROM public.quiz_tournament_match_legs
   WHERE match_id = v_leg.match_id AND status = 'completed';

  v_result := private.apply_bracket_result(v_leg.match_id, v_home, v_away);
  RETURN jsonb_build_object('ok', true, 'voided', true,
                            'team_home', v_home, 'team_away', v_away,
                            'bracket', v_result);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.void_stuck_quiz_leg(uuid) FROM anon;
REVOKE EXECUTE ON FUNCTION public.void_stuck_quiz_leg(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.void_stuck_quiz_leg(uuid) TO authenticated;
