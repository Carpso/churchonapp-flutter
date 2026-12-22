-- ============================================================================
-- 20261321_quiz_chat_realtime_gate.sql
-- Decides WHEN spectator chat may use a realtime channel instead of polling.
--
-- Policy (owner): realtime only for a BIG FINAL, and only while the room is
-- under a cap. Everywhere else the 5-second poll wins, because chat in a quiz
-- is not latency-critical and polling costs queries instead of one websocket
-- per viewer (a 10,000-person final would otherwise open 10,000 connections).
--
-- get_quiz_match_chat_mode(match) returns
--   { mode: 'realtime' | 'poll', reason, viewers, cap, is_final }
-- so the decision is made ONCE, server-side, and the client only obeys it.
-- The cap lives in platform_settings.spectator_realtime_cap (editable).
-- ============================================================================

INSERT INTO public.platform_settings (key, value)
VALUES ('spectator_realtime_cap', '200')
ON CONFLICT (key) DO NOTHING;

CREATE OR REPLACE FUNCTION public.get_quiz_match_chat_mode(p_match_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid     uuid := auth.uid();
  v_viewers int;
  v_cap     int := 200;
  v_tid     uuid;
  v_stage   text;
  v_round   int;
  v_max     int;
  v_final   boolean := false;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'not authenticated'; END IF;
  IF NOT private.can_watch_match(p_match_id, v_uid) THEN
    RETURN jsonb_build_object('mode', 'poll', 'reason', 'not_allowed',
                              'viewers', 0, 'cap', v_cap, 'is_final', false);
  END IF;

  SELECT count(*) INTO v_viewers
    FROM public.pvp_match_viewers
   WHERE match_id = p_match_id AND last_seen > now() - interval '45 seconds';

  SELECT COALESCE((SELECT value::int FROM public.platform_settings
                    WHERE key = 'spectator_realtime_cap' LIMIT 1), 200)
    INTO v_cap;

  SELECT bm.tournament_id, bm.stage, bm.round
    INTO v_tid, v_stage, v_round
    FROM public.quiz_tournament_matches bm
   WHERE bm.match_id = p_match_id
      OR EXISTS (SELECT 1 FROM public.quiz_tournament_match_legs l
                  WHERE l.match_id = bm.id AND l.pvp_match_id = p_match_id)
   -- A PvP match belongs to one slot, but be deterministic anyway: the
   -- deepest stage wins (playoff over group, later round over earlier).
   ORDER BY (bm.stage = 'playoff') DESC, bm.round DESC
   LIMIT 1;

  -- "Big final" = the last playoff round of a tournament.
  IF v_tid IS NOT NULL AND v_stage = 'playoff' THEN
    SELECT max(round) INTO v_max
      FROM public.quiz_tournament_matches
     WHERE tournament_id = v_tid AND stage = 'playoff';
    v_final := v_round IS NOT NULL AND v_max IS NOT NULL AND v_round >= v_max;
  END IF;

  RETURN jsonb_build_object(
    'mode', CASE WHEN v_final AND v_cap > 0 AND v_viewers <= v_cap
                 THEN 'realtime' ELSE 'poll' END,
    'viewers', v_viewers,
    'cap', v_cap,
    'is_final', v_final,
    'reason', CASE
      WHEN NOT v_final THEN 'not_final'
      WHEN v_cap <= 0 OR v_viewers > v_cap THEN 'over_cap'
      ELSE 'eligible'
    END);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.get_quiz_match_chat_mode(uuid) FROM anon;
REVOKE EXECUTE ON FUNCTION public.get_quiz_match_chat_mode(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_quiz_match_chat_mode(uuid) TO authenticated;
