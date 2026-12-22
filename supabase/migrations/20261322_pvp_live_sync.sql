-- ============================================================================
-- 20261322_pvp_live_sync.sql
-- Live score synchronisation for a head-to-head match.
--
-- PROBLEM: the opponent's score only travelled as a Realtime BROADCAST
-- ('live_score' / 'opponent_answered'), and `pvp_matches.player*_score` was
-- written only at settlement. A missed packet (reconnect, backgrounded app,
-- channel hiccup) left the VS/scoreboard showing a stale opponent, and the
-- results summary could read nulls 500 ms after the match because nothing had
-- persisted the running score.
--
-- FIX: the score is persisted by the player who owns it on every answer
-- (`report_pvp_progress`), and both sides can read the authoritative row
-- (`get_pvp_live_score`). Broadcasts stay as the instant path; the DB row is
-- the reconciliation source, so a lost packet heals within one poll.
--
-- Security: a player may only write THEIR OWN columns of a match they are in
-- (server-side identity, never a client-supplied id), values are clamped, and
-- reads reuse the one watch rule (private.can_watch_match).
-- ============================================================================

CREATE OR REPLACE FUNCTION public.get_pvp_live_score(p_match_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_m   public.pvp_matches%ROWTYPE;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'not authenticated'; END IF;

  SELECT * INTO v_m FROM public.pvp_matches WHERE id = p_match_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('error', 'not_found');
  END IF;
  IF NOT private.can_watch_match(p_match_id, v_uid) THEN
    RETURN jsonb_build_object('error', 'not_allowed');
  END IF;

  RETURN jsonb_build_object(
    'match_id', v_m.id,
    'status', v_m.status,
    'question_count', v_m.question_count,
    'player1', jsonb_build_object(
      'id', v_m.player1_id,
      'score', COALESCE(v_m.player1_score, 0),
      'correct', COALESCE(v_m.player1_correct, 0),
      'last_seen', v_m.player1_last_seen),
    'player2', jsonb_build_object(
      'id', v_m.player2_id,
      'score', COALESCE(v_m.player2_score, 0),
      'correct', COALESCE(v_m.player2_correct, 0),
      'last_seen', v_m.player2_last_seen)
  );
END;
$$;

REVOKE EXECUTE ON FUNCTION public.get_pvp_live_score(uuid) FROM anon;
REVOKE EXECUTE ON FUNCTION public.get_pvp_live_score(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_pvp_live_score(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.report_pvp_progress(
  p_match_id uuid,
  p_score    int,
  p_correct  int
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_m   public.pvp_matches%ROWTYPE;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'not authenticated'; END IF;

  SELECT * INTO v_m FROM public.pvp_matches WHERE id = p_match_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_found');
  END IF;
  IF v_m.status = 'completed' THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'completed');
  END IF;

  -- The caller's identity decides the column: never a client-supplied player id.
  IF v_uid = v_m.player1_id THEN
    UPDATE public.pvp_matches
       SET player1_score    = GREATEST(LEAST(COALESCE(p_score, 0), 1000000), 0),
           player1_correct  = GREATEST(LEAST(COALESCE(p_correct, 0), 1000), 0),
           player1_last_seen = now()
     WHERE id = p_match_id;
  ELSIF v_uid = v_m.player2_id THEN
    UPDATE public.pvp_matches
       SET player2_score    = GREATEST(LEAST(COALESCE(p_score, 0), 1000000), 0),
           player2_correct  = GREATEST(LEAST(COALESCE(p_correct, 0), 1000), 0),
           player2_last_seen = now()
     WHERE id = p_match_id;
  ELSE
    RETURN jsonb_build_object('ok', false, 'reason', 'not_a_player');
  END IF;

  RETURN public.get_pvp_live_score(p_match_id);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.report_pvp_progress(uuid, int, int) FROM anon;
REVOKE EXECUTE ON FUNCTION public.report_pvp_progress(uuid, int, int) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.report_pvp_progress(uuid, int, int) TO authenticated;
