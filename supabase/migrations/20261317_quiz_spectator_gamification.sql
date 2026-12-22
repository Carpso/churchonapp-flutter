-- ============================================================================
-- 20261317_quiz_spectator_gamification.sql
-- Makes watching a quiz a real experience: viewers, cheers, predictions,
-- XP/streaks, a spectator leaderboard, and the questions AFTER they close.
--
-- RULES THAT MATTER
--   * A question is revealed only when it is CLOSED - both players have moved
--     past it, both answered it, or the match is over. A spectator can never
--     see the live question and relay it.
--   * If the tournament's question set is HIDDEN (study_pack_open = false),
--     only that match's participants and staff see revealed questions, so a
--     spectator cannot use an early match to read the set for a later round.
--   * Watching earns STATUS (XP, streaks, a leaderboard), never money or Church
--     Coins: a spectator reward would be farmable with multiple accounts for
--     zero play. That line is deliberate.
--   * Everything is a SECURITY DEFINER RPC with its own authorisation check;
--     the reaction/prediction tables have no client write policies at all.
-- ============================================================================

-- ── 0. ONE watch rule, shared by every spectator RPC ──────────────────────
CREATE OR REPLACE FUNCTION private.can_watch_match(p_match_id uuid, p_uid uuid)
RETURNS boolean
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_m    public.pvp_matches%ROWTYPE;
  v_role text;
  v_tid  text;
  v_t1   text;
  v_t2   text;
BEGIN
  IF p_uid IS NULL THEN RETURN false; END IF;
  SELECT * INTO v_m FROM public.pvp_matches WHERE id = p_match_id;
  IF NOT FOUND THEN RETURN false; END IF;

  SELECT tenant_id, role INTO v_tid, v_role FROM public.profiles WHERE id = p_uid;
  SELECT tenant_id INTO v_t1 FROM public.profiles WHERE id = v_m.player1_id;
  SELECT tenant_id INTO v_t2 FROM public.profiles WHERE id = v_m.player2_id;

  RETURN p_uid IN (v_m.player1_id, v_m.player2_id)
    OR v_role IN ('superadmin', 'super_admin', 'coa_employee', 'employee')
    OR (v_tid IS NOT NULL AND v_tid IN (v_t1, v_t2))
    OR EXISTS (
      SELECT 1
        FROM public.quiz_tournament_matches bm
        JOIN public.quiz_tournaments t ON t.id = bm.tournament_id
       WHERE t.visibility = 'public'
         AND (bm.match_id = v_m.id
           OR EXISTS (SELECT 1 FROM public.quiz_tournament_match_legs l
                       WHERE l.match_id = bm.id AND l.pvp_match_id = v_m.id))
    );
END;
$$;

-- ── 1. Presence ───────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.pvp_match_viewers (
  match_id  uuid NOT NULL,
  user_id   uuid NOT NULL,
  last_seen timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (match_id, user_id)
);

ALTER TABLE public.pvp_match_viewers ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "pvp_match_viewers_own" ON public.pvp_match_viewers;
CREATE POLICY "pvp_match_viewers_own"
  ON public.pvp_match_viewers FOR ALL TO authenticated
  USING (user_id = auth.uid())
  WITH CHECK (user_id = auth.uid());

-- ── 2. Cheers ────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.pvp_match_reactions (
  id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  match_id   uuid NOT NULL,
  user_id    uuid NOT NULL,
  emoji      text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_pvp_reactions_match
  ON public.pvp_match_reactions (match_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_pvp_reactions_user
  ON public.pvp_match_reactions (match_id, user_id, created_at DESC);

-- No client policies: writes go through react_to_quiz_match, reads through the
-- aggregate in get_quiz_match_live_state.
ALTER TABLE public.pvp_match_reactions ENABLE ROW LEVEL SECURITY;

-- ── 3. Predictions ───────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.pvp_match_predictions (
  match_id            uuid NOT NULL,
  user_id             uuid NOT NULL,
  predicted_winner_id uuid NOT NULL,
  is_correct          boolean,
  settled_at          timestamptz,
  created_at          timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (match_id, user_id)
);

CREATE INDEX IF NOT EXISTS idx_pvp_predictions_match
  ON public.pvp_match_predictions (match_id);

ALTER TABLE public.pvp_match_predictions ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "pvp_predictions_own_read" ON public.pvp_match_predictions;
CREATE POLICY "pvp_predictions_own_read"
  ON public.pvp_match_predictions FOR SELECT TO authenticated
  USING (user_id = auth.uid());

-- ── 4. Spectator profile (XP, streaks) ───────────────────────────────────
CREATE TABLE IF NOT EXISTS public.pvp_spectator_stats (
  user_id            uuid PRIMARY KEY,
  points             int NOT NULL DEFAULT 0,
  correct_predictions int NOT NULL DEFAULT 0,
  total_predictions  int NOT NULL DEFAULT 0,
  cheers_sent        int NOT NULL DEFAULT 0,
  streak             int NOT NULL DEFAULT 0,
  best_streak        int NOT NULL DEFAULT 0,
  updated_at         timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.pvp_spectator_stats ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS "pvp_spectator_stats_own" ON public.pvp_spectator_stats;
CREATE POLICY "pvp_spectator_stats_own"
  ON public.pvp_spectator_stats FOR SELECT TO authenticated
  USING (user_id = auth.uid());

-- ── 5. Presence heartbeat ────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.watch_quiz_match(p_match_id uuid)
RETURNS int
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_n   int;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'not authenticated'; END IF;
  IF NOT private.can_watch_match(p_match_id, v_uid) THEN
    RAISE EXCEPTION 'not_allowed';
  END IF;

  INSERT INTO public.pvp_match_viewers (match_id, user_id, last_seen)
  VALUES (p_match_id, v_uid, now())
  ON CONFLICT (match_id, user_id) DO UPDATE SET last_seen = now();

  SELECT count(*) INTO v_n
    FROM public.pvp_match_viewers
   WHERE match_id = p_match_id AND last_seen > now() - interval '45 seconds';
  RETURN v_n;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.watch_quiz_match(uuid) FROM anon;
REVOKE EXECUTE ON FUNCTION public.watch_quiz_match(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.watch_quiz_match(uuid) TO authenticated;

-- ── 6. Cheer ─────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.react_to_quiz_match(
  p_match_id uuid,
  p_emoji    text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid      uuid := auth.uid();
  v_allowed  text[] := ARRAY['fire', 'pray', 'clap', 'wow', 'love', 'laugh'];
  v_recent   int;
  v_counts   jsonb;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'not authenticated'; END IF;
  IF p_emoji IS NULL OR NOT (p_emoji = ANY (v_allowed)) THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'invalid_emoji');
  END IF;
  IF NOT private.can_watch_match(p_match_id, v_uid) THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_allowed');
  END IF;

  -- Flood guard: 5 cheers per 10 s per user.
  SELECT count(*) INTO v_recent
    FROM public.pvp_match_reactions
   WHERE match_id = p_match_id AND user_id = v_uid
     AND created_at > now() - interval '10 seconds';
  IF v_recent >= 5 THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'slow_down');
  END IF;

  INSERT INTO public.pvp_match_reactions (match_id, user_id, emoji)
  VALUES (p_match_id, v_uid, p_emoji);

  INSERT INTO public.pvp_spectator_stats (user_id, cheers_sent, points)
  VALUES (v_uid, 1, 1)
  ON CONFLICT (user_id) DO UPDATE
    SET cheers_sent = pvp_spectator_stats.cheers_sent + 1,
        points = pvp_spectator_stats.points + 1,
        updated_at = now();

  SELECT COALESCE(jsonb_object_agg(emoji, n), '{}'::jsonb) INTO v_counts
    FROM (SELECT emoji, count(*) AS n
            FROM public.pvp_match_reactions
           WHERE match_id = p_match_id
           GROUP BY emoji) x;

  RETURN jsonb_build_object('ok', true, 'counts', v_counts);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.react_to_quiz_match(uuid, text) FROM anon;
REVOKE EXECUTE ON FUNCTION public.react_to_quiz_match(uuid, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.react_to_quiz_match(uuid, text) TO authenticated;

-- ── 7. Predict the winner ───────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.predict_quiz_match_winner(
  p_match_id uuid,
  p_winner_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_m   public.pvp_matches%ROWTYPE;
  v_had boolean;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'not authenticated'; END IF;
  SELECT * INTO v_m FROM public.pvp_matches WHERE id = p_match_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_found');
  END IF;
  IF NOT private.can_watch_match(p_match_id, v_uid) THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_allowed');
  END IF;
  -- Predictions are for SPECTATORS: a player cannot predict their own match.
  IF v_uid IN (v_m.player1_id, v_m.player2_id) THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'players_cannot_predict');
  END IF;
  IF v_m.status = 'completed' THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'match_completed');
  END IF;
  IF p_winner_id IS NULL OR p_winner_id NOT IN (v_m.player1_id, v_m.player2_id) THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'invalid_winner');
  END IF;

  SELECT EXISTS (SELECT 1 FROM public.pvp_match_predictions
                  WHERE match_id = p_match_id AND user_id = v_uid)
    INTO v_had;

  INSERT INTO public.pvp_match_predictions (match_id, user_id, predicted_winner_id)
  VALUES (p_match_id, v_uid, p_winner_id)
  ON CONFLICT (match_id, user_id) DO UPDATE
    SET predicted_winner_id = EXCLUDED.predicted_winner_id
    WHERE pvp_match_predictions.settled_at IS NULL;

  -- Count each match once, no matter how often the pick is changed.
  IF NOT v_had THEN
    INSERT INTO public.pvp_spectator_stats (user_id, total_predictions)
    VALUES (v_uid, 1)
    ON CONFLICT (user_id) DO UPDATE
      SET total_predictions = pvp_spectator_stats.total_predictions + 1,
          updated_at = now();
  END IF;

  RETURN jsonb_build_object('ok', true, 'predicted_winner_id', p_winner_id);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.predict_quiz_match_winner(uuid, uuid) FROM anon;
REVOKE EXECUTE ON FUNCTION public.predict_quiz_match_winner(uuid, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.predict_quiz_match_winner(uuid, uuid) TO authenticated;

-- ── 8. Settling predictions when a match completes ───────────────────────
CREATE OR REPLACE FUNCTION private.settle_quiz_predictions()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_winner uuid;
  r        record;
  v_correct boolean;
BEGIN
  IF NEW.status <> 'completed' THEN RETURN NEW; END IF;

  v_winner := COALESCE(
    NEW.winner_id,
    CASE
      WHEN COALESCE(NEW.player1_score, 0) > COALESCE(NEW.player2_score, 0) THEN NEW.player1_id
      WHEN COALESCE(NEW.player2_score, 0) > COALESCE(NEW.player1_score, 0) THEN NEW.player2_id
      ELSE NULL
    END);

  FOR r IN
    SELECT * FROM public.pvp_match_predictions
     WHERE match_id = NEW.id AND settled_at IS NULL
     FOR UPDATE
  LOOP
    v_correct := v_winner IS NOT NULL AND r.predicted_winner_id = v_winner;

    UPDATE public.pvp_match_predictions
       SET is_correct = v_correct, settled_at = now()
     WHERE match_id = r.match_id AND user_id = r.user_id;

    INSERT INTO public.pvp_spectator_stats
      (user_id, points, correct_predictions, total_predictions, streak, best_streak)
    VALUES
      (r.user_id, CASE WHEN v_correct THEN 10 ELSE 0 END,
       CASE WHEN v_correct THEN 1 ELSE 0 END, 0,
       CASE WHEN v_correct THEN 1 ELSE 0 END,
       CASE WHEN v_correct THEN 1 ELSE 0 END)
    ON CONFLICT (user_id) DO UPDATE
      SET points = pvp_spectator_stats.points + CASE WHEN v_correct THEN 10 ELSE 0 END,
          correct_predictions = pvp_spectator_stats.correct_predictions + CASE WHEN v_correct THEN 1 ELSE 0 END,
          streak = CASE WHEN v_correct THEN pvp_spectator_stats.streak + 1 ELSE 0 END,
          best_streak = GREATEST(pvp_spectator_stats.best_streak,
                                 CASE WHEN v_correct THEN pvp_spectator_stats.streak + 1 ELSE pvp_spectator_stats.best_streak END),
          updated_at = now();
  END LOOP;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_pvp_settle_predictions ON public.pvp_matches;
CREATE TRIGGER trg_pvp_settle_predictions
  AFTER UPDATE OF status ON public.pvp_matches
  FOR EACH ROW EXECUTE FUNCTION private.settle_quiz_predictions();

-- ── 9. Spectator leaderboard ────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.get_quiz_spectator_leaderboard(p_limit int DEFAULT 25)
RETURNS TABLE (
  rank               int,
  user_id            uuid,
  full_name          text,
  points             int,
  streak             int,
  best_streak        int,
  correct_predictions int
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT (row_number() OVER (ORDER BY s.points DESC, s.correct_predictions DESC, s.updated_at))::int,
         s.user_id, pr.full_name, s.points, s.streak, s.best_streak,
         s.correct_predictions
    FROM public.pvp_spectator_stats s
    LEFT JOIN public.profiles pr ON pr.id = s.user_id
   WHERE s.points > 0
   ORDER BY 1
   LIMIT GREATEST(LEAST(COALESCE(p_limit, 25), 100), 1);
$$;

REVOKE EXECUTE ON FUNCTION public.get_quiz_spectator_leaderboard(int) FROM anon;
REVOKE EXECUTE ON FUNCTION public.get_quiz_spectator_leaderboard(int) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_quiz_spectator_leaderboard(int) TO authenticated;

-- ── 10. Live state v2: viewers, cheers, prediction, stats, closed questions ─
CREATE OR REPLACE FUNCTION public.get_quiz_match_live_state(p_match_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid      uuid := auth.uid();
  v_m        public.pvp_matches%ROWTYPE;
  v_t1       text;
  v_t2       text;
  v_bracket  record;
  v_hidden   boolean := false;
  v_max1     int;
  v_max2     int;
  v_is_part  boolean;
  v_is_staff boolean;
  v_questions jsonb := '[]'::jsonb;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'not authenticated'; END IF;

  SELECT * INTO v_m FROM public.pvp_matches WHERE id = p_match_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('error', 'not_found');
  END IF;
  IF NOT private.can_watch_match(p_match_id, v_uid) THEN
    RETURN jsonb_build_object('error', 'not_allowed');
  END IF;

  SELECT tenant_id INTO v_t1 FROM public.profiles WHERE id = v_m.player1_id;
  SELECT tenant_id INTO v_t2 FROM public.profiles WHERE id = v_m.player2_id;

  SELECT bm.tournament_id, bm.round, bm.slot, bm.stage, bm.group_label,
         t.title, t.id AS tid
    INTO v_bracket
    FROM public.quiz_tournament_matches bm
    JOIN public.quiz_tournaments t ON t.id = bm.tournament_id
   WHERE bm.match_id = v_m.id
      OR EXISTS (SELECT 1 FROM public.quiz_tournament_match_legs l
                  WHERE l.match_id = bm.id AND l.pvp_match_id = v_m.id)
   LIMIT 1;

  v_is_part := v_uid IN (v_m.player1_id, v_m.player2_id);
  v_is_staff := EXISTS (SELECT 1 FROM public.profiles
                         WHERE id = v_uid
                           AND role IN ('superadmin', 'super_admin', 'coa_employee', 'employee'));

  -- A hidden study pack stays hidden from non-participants even after the
  -- question is closed, so an early match cannot be used to read the set.
  IF v_bracket.tid IS NOT NULL AND NOT v_is_part AND NOT v_is_staff THEN
    SELECT EXISTS (
      SELECT 1 FROM public.quiz_tournaments t
      JOIN public.quiz_question_sets s ON s.id = t.question_set_id
      WHERE t.id = v_bracket.tid AND NOT s.study_pack_open
    ) INTO v_hidden;
  END IF;

  -- A question is CLOSED when both players have moved past it, both answered
  -- it, or the match is over. Only closed questions are revealed.
  SELECT max(question_index) INTO v_max1 FROM public.pvp_answers
   WHERE match_id = v_m.id AND player_id = v_m.player1_id;
  SELECT max(question_index) INTO v_max2 FROM public.pvp_answers
   WHERE match_id = v_m.id AND player_id = v_m.player2_id;

  IF NOT v_hidden THEN
    SELECT COALESCE(jsonb_agg(x.obj ORDER BY x.idx), '[]'::jsonb) INTO v_questions
      FROM (
        SELECT q.question_index AS idx,
               jsonb_build_object(
                 'question_index', q.question_index,
                 'prompt', qq.question,
                 'scripture_reference', qq.scripture_reference,
                 'options', qq.options,
                 'correct_answer', qq.correct_answer,
                 'explanation', qq.explanation,
                 'answers', COALESCE((
                   SELECT jsonb_agg(jsonb_build_object(
                            'player_id', a.player_id,
                            'is_correct', a.is_correct,
                            'response_time_ms', a.response_time_ms))
                     FROM public.pvp_answers a
                    WHERE a.match_id = v_m.id AND a.question_index = q.question_index), '[]'::jsonb)
               ) AS obj
          FROM (SELECT DISTINCT question_index, question_id
                  FROM public.pvp_answers WHERE match_id = v_m.id) q
          JOIN public.quiz_questions qq ON qq.id = q.question_id
         WHERE v_m.status = 'completed'
            OR q.question_index < LEAST(COALESCE(v_max1, -1), COALESCE(v_max2, -1))
            OR (SELECT count(DISTINCT a2.player_id)
                  FROM public.pvp_answers a2
                 WHERE a2.match_id = v_m.id AND a2.question_index = q.question_index) >= 2
      ) x;
  END IF;

  RETURN jsonb_build_object(
    'match_id', v_m.id,
    'status', v_m.status,
    'question_count', v_m.question_count,
    'time_per_question', v_m.time_per_question,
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
        'church', (SELECT name FROM public.tenants WHERE id::text = v_t1),
        'country', (SELECT public.quiz_country_code(country) FROM public.tenants WHERE id::text = v_t1),
        'score', v_m.player1_score, 'correct', v_m.player1_correct),
      jsonb_build_object(
        'id', v_m.player2_id, 'slot', 2,
        'name', (SELECT full_name FROM public.profiles WHERE id = v_m.player2_id),
        'church', (SELECT name FROM public.tenants WHERE id::text = v_t2),
        'country', (SELECT public.quiz_country_code(country) FROM public.tenants WHERE id::text = v_t2),
        'score', v_m.player2_score, 'correct', v_m.player2_correct)),
    'answers', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
               'question_index', a.question_index,
               'player_id', a.player_id,
               'is_correct', a.is_correct,
               'response_time_ms', a.response_time_ms,
               'at', a.created_at) ORDER BY a.created_at)
        FROM public.pvp_answers a WHERE a.match_id = v_m.id), '[]'::jsonb),
    'questions', v_questions,
    'questions_hidden', v_hidden,
    'viewers', (SELECT count(*) FROM public.pvp_match_viewers
                 WHERE match_id = v_m.id AND last_seen > now() - interval '45 seconds'),
    'reactions', COALESCE((
      SELECT jsonb_object_agg(emoji, n)
        FROM (SELECT emoji, count(*) AS n FROM public.pvp_match_reactions
               WHERE match_id = v_m.id GROUP BY emoji) r), '{}'::jsonb),
    'my_prediction', (
      SELECT jsonb_build_object('winner_id', predicted_winner_id,
                                'is_correct', is_correct,
                                'settled', settled_at IS NOT NULL)
        FROM public.pvp_match_predictions
       WHERE match_id = v_m.id AND user_id = v_uid),
    'my_stats', (
      SELECT jsonb_build_object('points', points, 'streak', streak,
                                'best_streak', best_streak,
                                'correct', correct_predictions,
                                'total', total_predictions)
        FROM public.pvp_spectator_stats WHERE user_id = v_uid)
  );
END;
$$;

REVOKE EXECUTE ON FUNCTION public.get_quiz_match_live_state(uuid) FROM anon;
REVOKE EXECUTE ON FUNCTION public.get_quiz_match_live_state(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_quiz_match_live_state(uuid) TO authenticated;
