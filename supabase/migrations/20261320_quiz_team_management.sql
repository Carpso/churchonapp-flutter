-- ============================================================================
-- 20261320_quiz_team_management.sql
-- Lets a team be built from the HOSTING screen (previously a team could only
-- be created from the bracket's standings tab, and a host could not add the
-- members - join_quiz_team always joins the CALLER).
--
--   * add_quiz_team_member(team, user) - host adds anyone, a player adds
--     themselves; respects team_size, the tournament state, and stamps the
--     member's own church/country (not the host's).
--   * remove_quiz_team_member(team, user) - host removes anyone, a player
--     leaves; blocked once the tournament has played a match.
--   * delete_quiz_team(team) - host only, before any match is played.
--
-- Team attribution stays the captain's church (20261314), so "Church A team"
-- vs "Church B team" remains correct in an international field.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.add_quiz_team_member(
  p_team_id uuid,
  p_user_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid   uuid := auth.uid();
  v_tid   text;
  v_team  public.quiz_tournament_teams%ROWTYPE;
  v_t     public.quiz_tournaments%ROWTYPE;
  v_cnt   int;
  v_cc    text;
  v_reg   text;
  v_mtid  text;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'not authenticated'; END IF;
  SELECT tenant_id INTO v_tid FROM public.profiles WHERE id = v_uid;

  SELECT * INTO v_team FROM public.quiz_tournament_teams WHERE id = p_team_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_found');
  END IF;
  SELECT * INTO v_t FROM public.quiz_tournaments WHERE id = v_team.tournament_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'tournament_not_found');
  END IF;

  -- A host may add anybody; everybody else may only add themselves.
  IF v_t.host_tenant_id <> v_tid AND p_user_id <> v_uid THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_allowed');
  END IF;
  IF v_t.status NOT IN ('draft', 'scheduled', 'live') THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'closed');
  END IF;
  IF EXISTS (SELECT 1 FROM public.quiz_tournament_matches
              WHERE tournament_id = v_t.id AND status = 'completed') THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'tournament_started');
  END IF;

  SELECT count(*) INTO v_cnt
    FROM public.quiz_tournament_participants
   WHERE tournament_id = v_t.id AND team_id = p_team_id;
  IF v_cnt >= GREATEST(COALESCE(v_t.team_size, 6), 1) THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'team_full',
                              'team_size', v_t.team_size);
  END IF;

  SELECT tenant_id INTO v_mtid FROM public.profiles WHERE id = p_user_id;
  IF v_mtid IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'user_has_no_church');
  END IF;
  SELECT country INTO v_cc FROM public.tenants WHERE id::text = v_mtid;
  v_reg := public.quiz_region_for_country(public.quiz_country_code(v_cc));

  INSERT INTO public.quiz_tournament_participants
    (tournament_id, user_id, tenant_id, team_id, team_name, is_host_side,
     country_code, region)
  VALUES
    (v_t.id, p_user_id, v_mtid, p_team_id, v_team.name,
     v_t.host_tenant_id = v_mtid,
     public.quiz_country_code(v_cc), v_reg)
  ON CONFLICT (tournament_id, user_id) DO UPDATE
    SET team_id = EXCLUDED.team_id,
        team_name = EXCLUDED.team_name,
        tenant_id = EXCLUDED.tenant_id,
        country_code = COALESCE(EXCLUDED.country_code, quiz_tournament_participants.country_code),
        region = COALESCE(EXCLUDED.region, quiz_tournament_participants.region);

  RETURN jsonb_build_object('ok', true, 'team_id', p_team_id,
                            'members', v_cnt + 1);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.add_quiz_team_member(uuid, uuid) FROM anon;
REVOKE EXECUTE ON FUNCTION public.add_quiz_team_member(uuid, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.add_quiz_team_member(uuid, uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.remove_quiz_team_member(
  p_team_id uuid,
  p_user_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid  uuid := auth.uid();
  v_tid  text;
  v_team public.quiz_tournament_teams%ROWTYPE;
  v_t    public.quiz_tournaments%ROWTYPE;
  v_next uuid;
  v_n    int;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'not authenticated'; END IF;
  SELECT tenant_id INTO v_tid FROM public.profiles WHERE id = v_uid;

  SELECT * INTO v_team FROM public.quiz_tournament_teams WHERE id = p_team_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_found');
  END IF;
  SELECT * INTO v_t FROM public.quiz_tournaments WHERE id = v_team.tournament_id;

  IF v_t.host_tenant_id <> v_tid AND p_user_id <> v_uid THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_allowed');
  END IF;
  IF EXISTS (SELECT 1 FROM public.quiz_tournament_matches
              WHERE tournament_id = v_t.id AND status = 'completed') THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'tournament_started');
  END IF;

  DELETE FROM public.quiz_tournament_participants
   WHERE tournament_id = v_t.id AND team_id = p_team_id AND user_id = p_user_id;
  GET DIAGNOSTICS v_n = ROW_COUNT;

  -- Never leave a team captained by somebody who is no longer on it.
  IF v_team.captain_user_id = p_user_id THEN
    SELECT user_id INTO v_next
      FROM public.quiz_tournament_participants
     WHERE tournament_id = v_t.id AND team_id = p_team_id
     ORDER BY created_at LIMIT 1;
    UPDATE public.quiz_tournament_teams
       SET captain_user_id = v_next
     WHERE id = p_team_id;
  END IF;

  RETURN jsonb_build_object('ok', v_n > 0, 'removed', v_n);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.remove_quiz_team_member(uuid, uuid) FROM anon;
REVOKE EXECUTE ON FUNCTION public.remove_quiz_team_member(uuid, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.remove_quiz_team_member(uuid, uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.delete_quiz_team(p_team_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid  uuid := auth.uid();
  v_tid  text;
  v_team public.quiz_tournament_teams%ROWTYPE;
  v_t    public.quiz_tournaments%ROWTYPE;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'not authenticated'; END IF;
  SELECT tenant_id INTO v_tid FROM public.profiles WHERE id = v_uid;

  SELECT * INTO v_team FROM public.quiz_tournament_teams WHERE id = p_team_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_found');
  END IF;
  SELECT * INTO v_t FROM public.quiz_tournaments WHERE id = v_team.tournament_id;
  IF v_t.host_tenant_id <> v_tid THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_host');
  END IF;
  IF EXISTS (SELECT 1 FROM public.quiz_tournament_matches
              WHERE tournament_id = v_t.id AND status = 'completed') THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'tournament_started');
  END IF;

  DELETE FROM public.quiz_tournament_participants
   WHERE tournament_id = v_t.id AND team_id = p_team_id;
  DELETE FROM public.quiz_tournament_teams WHERE id = p_team_id;

  RETURN jsonb_build_object('ok', true);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.delete_quiz_team(uuid) FROM anon;
REVOKE EXECUTE ON FUNCTION public.delete_quiz_team(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.delete_quiz_team(uuid) TO authenticated;
