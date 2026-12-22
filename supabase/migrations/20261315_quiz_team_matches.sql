-- ============================================================================
-- 20261315_quiz_team_matches.sql
-- Real TEAM vs TEAM play (Church A's team against Church B's team).
--
-- BEFORE this migration a "team event" was only a label: the bracket paired two
-- teams but the match itself was a single 1v1 between the two CAPTAINS, so a
-- three-player team fielded one player and the team score was whatever that one
-- person scored.
--
-- NOW a team bracket match is a fixture between two rosters, played as LEGS:
--   * one leg per paired member (home roster [i] vs away roster [i]),
--   * every leg is a normal 1v1 PvP match, so the existing arena, realtime,
--     anti-cheat and disconnect handling are reused unchanged,
--   * the team result is the SUM of the leg scores, recorded automatically when
--     the last leg finishes (a host can still override by hand).
--
-- Rules kept explicit rather than implied:
--   * if the rosters differ in size, only min(size) legs are played (the extra
--     members do not get a free win),
--   * an empty roster refuses to start (`teams_need_players`) instead of
--     silently awarding the match,
--   * legs are immutable once completed; the aggregate is derived, never typed.
-- ============================================================================

-- ── 1. Legs ────────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.quiz_tournament_match_legs (
  id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  match_id      uuid NOT NULL REFERENCES public.quiz_tournament_matches(id) ON DELETE CASCADE,
  leg_no        int  NOT NULL,
  home_user_id  uuid,
  away_user_id  uuid,
  home_score    int,
  away_score    int,
  winner_user_id uuid,
  pvp_match_id  uuid,
  status        text NOT NULL DEFAULT 'pending', -- pending|playing|completed|void
  created_at    timestamptz NOT NULL DEFAULT now(),
  completed_at  timestamptz,
  UNIQUE (match_id, leg_no)
);

CREATE INDEX IF NOT EXISTS idx_quiz_match_legs_match
  ON public.quiz_tournament_match_legs (match_id, leg_no);
CREATE UNIQUE INDEX IF NOT EXISTS ux_quiz_match_legs_pvp
  ON public.quiz_tournament_match_legs (pvp_match_id)
  WHERE pvp_match_id IS NOT NULL;

ALTER TABLE public.quiz_tournament_match_legs ENABLE ROW LEVEL SECURITY;

-- Read only when the parent tournament is visible; writes via the RPCs below.
DROP POLICY IF EXISTS "quiz_match_legs_read" ON public.quiz_tournament_match_legs;
CREATE POLICY "quiz_match_legs_read"
  ON public.quiz_tournament_match_legs FOR SELECT TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.quiz_tournament_matches m
      WHERE m.id = quiz_tournament_match_legs.match_id
        AND public.can_view_quiz_tournament(m.tournament_id)
    )
  );

-- ── 2. Applying a leg result ───────────────────────────────────────────────
-- Records the leg and, once every leg of the fixture is in, feeds the SUM into
-- the one bracket-result path (which also advances the winner).
CREATE OR REPLACE FUNCTION private.apply_leg_result(
  p_leg_id     uuid,
  p_home_score int,
  p_away_score int
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_leg    public.quiz_tournament_match_legs%ROWTYPE;
  v_open   int;
  v_home   int;
  v_away   int;
  v_status text;
  v_result jsonb;
BEGIN
  SELECT * INTO v_leg
    FROM public.quiz_tournament_match_legs
   WHERE id = p_leg_id
   FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('applied', false, 'reason', 'leg_not_found');
  END IF;
  IF v_leg.status = 'completed' THEN
    RETURN jsonb_build_object('applied', false, 'reason', 'leg_already_completed');
  END IF;

  UPDATE public.quiz_tournament_match_legs
     SET home_score = COALESCE(p_home_score, 0),
         away_score = COALESCE(p_away_score, 0),
         winner_user_id = CASE
           WHEN COALESCE(p_home_score, 0) >= COALESCE(p_away_score, 0) THEN home_user_id
           ELSE away_user_id END,
         status = 'completed',
         completed_at = now()
   WHERE id = p_leg_id;

  -- The fixture is decided only when every leg is in.
  SELECT count(*) INTO v_open
    FROM public.quiz_tournament_match_legs
   WHERE match_id = v_leg.match_id AND status IN ('pending', 'playing');
  IF v_open > 0 THEN
    RETURN jsonb_build_object('applied', true, 'legs_remaining', v_open);
  END IF;

  SELECT status INTO v_status
    FROM public.quiz_tournament_matches WHERE id = v_leg.match_id;
  IF v_status = 'completed' THEN
    RETURN jsonb_build_object('applied', true, 'reason', 'fixture_already_completed');
  END IF;

  SELECT COALESCE(SUM(home_score), 0), COALESCE(SUM(away_score), 0)
    INTO v_home, v_away
    FROM public.quiz_tournament_match_legs
   WHERE match_id = v_leg.match_id AND status = 'completed';

  v_result := private.apply_bracket_result(v_leg.match_id, v_home, v_away);
  RETURN jsonb_build_object('applied', true, 'team_home', v_home,
                            'team_away', v_away, 'bracket', v_result);
END;
$$;

-- ── 3. Arena results reach legs too ────────────────────────────────────────
-- The trigger on pvp_matches already calls this; it now checks whether the PvP
-- match is a TEAM LEG before treating it as a 1v1 bracket slot.
CREATE OR REPLACE FUNCTION private.sync_bracket_from_pvp()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_bm   record;
  v_leg  public.quiz_tournament_match_legs%ROWTYPE;
  v_home integer;
  v_away integer;
BEGIN
  IF NEW.status <> 'completed' THEN RETURN NEW; END IF;
  -- The status-only UPDATE fires before scores exist; wait for the score write.
  IF NEW.player1_score IS NULL AND NEW.player2_score IS NULL THEN RETURN NEW; END IF;

  -- Team leg?
  SELECT * INTO v_leg
    FROM public.quiz_tournament_match_legs
   WHERE pvp_match_id = NEW.id AND status <> 'completed'
   LIMIT 1;
  IF FOUND THEN
    v_home := CASE WHEN v_leg.home_user_id = NEW.player1_id
                   THEN COALESCE(NEW.player1_score, 0)
                   ELSE COALESCE(NEW.player2_score, 0) END;
    v_away := CASE WHEN v_leg.away_user_id = NEW.player1_id
                   THEN COALESCE(NEW.player1_score, 0)
                   ELSE COALESCE(NEW.player2_score, 0) END;
    PERFORM private.apply_leg_result(v_leg.id, v_home, v_away);
    RETURN NEW;
  END IF;

  SELECT * INTO v_bm
    FROM public.quiz_tournament_matches
   WHERE match_id = NEW.id
     AND status <> 'completed'
   LIMIT 1;
  IF NOT FOUND THEN RETURN NEW; END IF;

  v_home := CASE
    WHEN v_bm.home_user_id = NEW.player1_id THEN COALESCE(NEW.player1_score, 0)
    WHEN v_bm.home_user_id = NEW.player2_id THEN COALESCE(NEW.player2_score, 0)
  END;
  v_away := CASE
    WHEN v_bm.away_user_id = NEW.player1_id THEN COALESCE(NEW.player1_score, 0)
    WHEN v_bm.away_user_id = NEW.player2_id THEN COALESCE(NEW.player2_score, 0)
  END;
  IF v_home IS NULL OR v_away IS NULL THEN RETURN NEW; END IF;

  PERFORM private.apply_bracket_result(v_bm.id, v_home, v_away);
  RETURN NEW;
END;
$$;

-- ── 4. Starting a match: team fixtures create their legs ──────────────────
CREATE OR REPLACE FUNCTION public.start_bracket_match(p_bracket_match_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid      uuid := auth.uid();
  v_tid      text;
  v_elo      integer;
  v_m        public.quiz_tournament_matches%ROWTYPE;
  v_t        public.quiz_tournaments%ROWTYPE;
  v_pvp      uuid;
  v_first    uuid;
  v_opp      uuid;
  v_home_tid text;
  v_away_tid text;
  v_cross    boolean;
  v_home     uuid[];
  v_away     uuid[];
  v_legs     int;
  v_i        int;
  v_allowed  boolean := false;
BEGIN
  IF v_uid IS NULL THEN RETURN jsonb_build_object('error', 'Not authenticated'); END IF;
  SELECT tenant_id, elo_rating INTO v_tid, v_elo FROM public.profiles WHERE id = v_uid;

  SELECT * INTO v_m
    FROM public.quiz_tournament_matches
   WHERE id = p_bracket_match_id
   FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('error', 'Match not found'); END IF;
  IF v_m.home_user_id IS NULL OR v_m.away_user_id IS NULL THEN
    RETURN jsonb_build_object('error', 'This slot is not a playable match yet');
  END IF;
  IF v_m.match_id IS NOT NULL THEN
    RETURN jsonb_build_object('error', 'This match has already started');
  END IF;
  IF COALESCE(v_m.status, 'pending') <> 'pending' THEN
    RETURN jsonb_build_object('error', 'This match is not playable right now');
  END IF;

  SELECT * INTO v_t FROM public.quiz_tournaments WHERE id = v_m.tournament_id;
  IF NOT FOUND THEN RETURN jsonb_build_object('error', 'Tournament not found'); END IF;
  IF v_t.status IN ('cancelled', 'completed') THEN
    RETURN jsonb_build_object('error', 'This tournament is closed');
  END IF;

  v_allowed := v_uid IN (v_m.home_user_id, v_m.away_user_id)
               OR v_t.host_tenant_id = v_tid;

  -- A team fixture may be started by ANY member of either roster.
  IF NOT v_allowed AND v_m.home_team_id IS NOT NULL THEN
    v_allowed := EXISTS (
      SELECT 1 FROM public.quiz_tournament_participants p
       WHERE p.tournament_id = v_m.tournament_id
         AND p.user_id = v_uid
         AND p.team_id IN (v_m.home_team_id, v_m.away_team_id));
  END IF;
  IF NOT v_allowed THEN
    RETURN jsonb_build_object('error', 'Only the players or the host can start this match');
  END IF;

  SELECT tenant_id INTO v_home_tid FROM public.profiles WHERE id = v_m.home_user_id;
  SELECT tenant_id INTO v_away_tid FROM public.profiles WHERE id = v_m.away_user_id;
  v_cross := v_home_tid IS DISTINCT FROM v_away_tid;

  -- ── Team fixture: one leg per paired member ─────────────────────────────
  IF v_m.home_team_id IS NOT NULL AND v_m.away_team_id IS NOT NULL THEN
    SELECT array_agg(user_id ORDER BY created_at, user_id) INTO v_home
      FROM public.quiz_tournament_participants
     WHERE tournament_id = v_m.tournament_id AND team_id = v_m.home_team_id;
    SELECT array_agg(user_id ORDER BY created_at, user_id) INTO v_away
      FROM public.quiz_tournament_participants
     WHERE tournament_id = v_m.tournament_id AND team_id = v_m.away_team_id;

    v_legs := LEAST(COALESCE(array_length(v_home, 1), 0),
                    COALESCE(array_length(v_away, 1), 0));
    IF v_legs < 1 THEN
      RETURN jsonb_build_object('error', 'Both teams need at least one player');
    END IF;

    FOR v_i IN 1..v_legs LOOP
      v_pvp := gen_random_uuid();
      INSERT INTO public.pvp_matches (
        id, player1_id, player2_id, status, channel_name,
        question_count, time_per_question, wager_amount,
        player1_elo_at_match, tenant_id, is_invite, cross_tenant
      ) VALUES (
        v_pvp, v_home[v_i], v_away[v_i], 'invited',
        'pvp_' || v_pvp::text,
        GREATEST(LEAST(COALESCE(v_t.question_count, 10), 30), 5),
        GREATEST(LEAST(COALESCE(v_t.time_per_question, 15), 30), 5),
        0, v_elo, v_t.host_tenant_id, true,
        (SELECT tenant_id FROM public.profiles WHERE id = v_home[v_i])
          IS DISTINCT FROM
        (SELECT tenant_id FROM public.profiles WHERE id = v_away[v_i])
      );

      INSERT INTO public.quiz_tournament_match_legs
        (match_id, leg_no, home_user_id, away_user_id, pvp_match_id, status)
      VALUES (p_bracket_match_id, v_i, v_home[v_i], v_away[v_i], v_pvp, 'playing');

      INSERT INTO public.notifications (user_id, title, body, is_read, type, reference_id)
      VALUES (v_away[v_i], 'Team Match Ready',
              'Your team match leg is ready. Tap to play!', false, 'quiz', v_pvp::text);

      IF v_first IS NULL THEN v_first := v_pvp; END IF;
    END LOOP;

    UPDATE public.quiz_tournament_matches
       SET match_id = v_first, status = 'playing', started_at = now(),
           home_tenant_id = v_home_tid, away_tenant_id = v_away_tid,
           is_cross_tenant = v_cross
     WHERE id = p_bracket_match_id;

    RETURN jsonb_build_object('success', true, 'match_id', v_first,
                              'team_match', true, 'legs', v_legs,
                              'cross_tenant', v_cross);
  END IF;

  -- ── Individual match ────────────────────────────────────────────────────
  v_opp := CASE WHEN v_uid = v_m.home_user_id THEN v_m.away_user_id ELSE v_m.home_user_id END;

  v_pvp := gen_random_uuid();
  INSERT INTO public.pvp_matches (
    id, player1_id, player2_id, status, channel_name,
    question_count, time_per_question, wager_amount,
    player1_elo_at_match, tenant_id, is_invite, cross_tenant
  ) VALUES (
    v_pvp, v_m.home_user_id, v_m.away_user_id, 'invited',
    'pvp_' || v_pvp::text,
    GREATEST(LEAST(COALESCE(v_t.question_count, 10), 30), 5),
    GREATEST(LEAST(COALESCE(v_t.time_per_question, 15), 30), 5),
    0, v_elo, v_t.host_tenant_id, true, v_cross
  );

  UPDATE public.quiz_tournament_matches
     SET match_id = v_pvp, status = 'playing', started_at = now(),
         home_tenant_id = v_home_tid, away_tenant_id = v_away_tid,
         is_cross_tenant = v_cross
   WHERE id = p_bracket_match_id;

  INSERT INTO public.notifications (user_id, title, body, is_read, type, reference_id)
  VALUES (v_opp, 'Tournament Match Ready',
          'Your tournament match is ready. Tap to play!', false, 'quiz', v_pvp::text);

  RETURN jsonb_build_object('success', true, 'match_id', v_pvp,
                            'team_match', false, 'cross_tenant', v_cross);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.start_bracket_match(uuid) FROM anon;
REVOKE EXECUTE ON FUNCTION public.start_bracket_match(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.start_bracket_match(uuid) TO authenticated;

-- ── 5. Rosters for the bracket UI ──────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.get_quiz_team_rosters(p_tournament_id uuid)
RETURNS TABLE (
  team_id    uuid,
  team_name  text,
  user_id    uuid,
  full_name  text,
  country_code text,
  is_captain boolean
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT t.id, t.name, p.user_id, pr.full_name,
         COALESCE(p.country_code, t.country_code),
         (t.captain_user_id = p.user_id)
    FROM public.quiz_tournament_teams t
    JOIN public.quiz_tournament_participants p
      ON p.tournament_id = t.tournament_id AND p.team_id = t.id
    LEFT JOIN public.profiles pr ON pr.id = p.user_id
   WHERE t.tournament_id = p_tournament_id
     AND public.can_view_quiz_tournament(p_tournament_id)
   ORDER BY t.name, p.created_at;
$$;

REVOKE EXECUTE ON FUNCTION public.get_quiz_team_rosters(uuid) FROM anon;
REVOKE EXECUTE ON FUNCTION public.get_quiz_team_rosters(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_quiz_team_rosters(uuid) TO authenticated;
