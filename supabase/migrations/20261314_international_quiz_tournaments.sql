-- ============================================================================
-- 20261314_international_quiz_tournaments.sql
-- Turns the church-hosted quiz tournaments into an international-standard
-- tournament engine.
--
-- GAPS CLOSED (audit of 20261131/20261135/20261263):
--   1. Groups were not a participant type: only one flat list of users/tenants.
--      -> teams (`quiz_tournament_teams`), group labels, country/region per
--         participant, organisation attribution.
--   2. Match pairing was tenant-scoped by default: `start_bracket_match` wrote
--      the STARTER's tenant on the PvP row and never set `cross_tenant`, so a
--         two-church match was mislabelled and any tenant-scoped downstream
--         logic (analytics, moderation, payout of prizes) saw one church.
--      -> the bracket now records both tenants and flags cross-tenant matches
--         explicitly; the PvP row is owned by the HOST and marked cross_tenant.
--   3. No country/region metadata anywhere.
--      -> tournaments + participants + teams carry `country_code`/`region`,
--         defaulted from the tenant's country and normalised to ISO-2.
--   4. Only a knockout format existed (and its byes never advanced, while the
--      "record result" path tried to create the next round by counting rows).
--      -> Swiss, round-robin and groups+playoffs generators, plus a FIXED
--         knockout tree (all rounds created up front, winners propagate by
--         slot, byes auto-advance).
--   5. No team events, no standings, no verification of a player's standing
--      across organisations.
--      -> team events, `get_quiz_tournament_standings`,
--         `get_quiz_player_record` (cross-organisation verified record),
--         `verify_quiz_participant` (host confirms identity/standing).
--
-- DESIGN NOTES
--   * Nothing here trusts the client: every mutation is a SECURITY DEFINER RPC
--     with its own authorisation check; tables stay RPC-write only.
--   * The match table stays the single source of truth for results, and the
--     participant/team record columns are a projection of it, maintained by
--     `private.apply_bracket_result` (so a hand-entered result and an arena
--     result go through exactly the same path).
--   * Formats are normalised through `quiz_normalize_format`, which keeps the
--     legacy values ('roundRobin', 'single') working.
-- ============================================================================

-- ── 0. Helpers ──────────────────────────────────────────────────────────────

CREATE OR REPLACE FUNCTION public.quiz_normalize_format(p_format text)
RETURNS text
LANGUAGE sql
IMMUTABLE
AS $$
  SELECT CASE lower(btrim(coalesce(p_format, 'knockout')))
    WHEN 'knockout'          THEN 'knockout'
    WHEN 'single'            THEN 'knockout'
    WHEN 'single_elimination' THEN 'knockout'
    WHEN 'single-elimination' THEN 'knockout'
    WHEN 'elimination'       THEN 'knockout'
    WHEN 'roundrobin'        THEN 'round_robin'
    WHEN 'round_robin'       THEN 'round_robin'
    WHEN 'round-robin'       THEN 'round_robin'
    WHEN 'league'            THEN 'round_robin'
    WHEN 'swiss'             THEN 'swiss'
    WHEN 'groups_playoffs'   THEN 'groups_playoffs'
    WHEN 'group_playoffs'    THEN 'groups_playoffs'
    WHEN 'groups'            THEN 'groups_playoffs'
    ELSE 'knockout'
  END;
$$;

CREATE OR REPLACE FUNCTION public.quiz_country_code(p_country text)
RETURNS text
LANGUAGE sql
IMMUTABLE
AS $$
  SELECT CASE
    WHEN p_country IS NULL OR btrim(p_country) = '' THEN NULL
    WHEN p_country ~ '^[A-Za-z]{2}$' THEN upper(p_country)
    ELSE CASE lower(btrim(p_country))
      WHEN 'zambia'          THEN 'ZM'
      WHEN 'zimbabwe'        THEN 'ZW'
      WHEN 'malawi'          THEN 'MW'
      WHEN 'mozambique'      THEN 'MZ'
      WHEN 'kenya'           THEN 'KE'
      WHEN 'tanzania'        THEN 'TZ'
      WHEN 'uganda'          THEN 'UG'
      WHEN 'nigeria'         THEN 'NG'
      WHEN 'ghana'           THEN 'GH'
      WHEN 'south africa'    THEN 'ZA'
      WHEN 'botswana'        THEN 'BW'
      WHEN 'namibia'         THEN 'NA'
      WHEN 'rwanda'          THEN 'RW'
      WHEN 'dr congo'        THEN 'CD'
      WHEN 'democratic republic of the congo' THEN 'CD'
      WHEN 'ethiopia'        THEN 'ET'
      WHEN 'united states'   THEN 'US'
      WHEN 'usa'             THEN 'US'
      WHEN 'united kingdom'  THEN 'GB'
      WHEN 'england'         THEN 'GB'
      WHEN 'canada'          THEN 'CA'
      WHEN 'australia'       THEN 'AU'
      WHEN 'india'           THEN 'IN'
      ELSE upper(left(btrim(p_country), 2))
    END
  END;
$$;

CREATE OR REPLACE FUNCTION public.quiz_region_for_country(p_country_code text)
RETURNS text
LANGUAGE sql
IMMUTABLE
AS $$
  SELECT CASE upper(coalesce(p_country_code, ''))
    WHEN 'ZM' THEN 'Southern Africa'
    WHEN 'ZW' THEN 'Southern Africa'
    WHEN 'MW' THEN 'Southern Africa'
    WHEN 'MZ' THEN 'Southern Africa'
    WHEN 'ZA' THEN 'Southern Africa'
    WHEN 'BW' THEN 'Southern Africa'
    WHEN 'NA' THEN 'Southern Africa'
    WHEN 'KE' THEN 'East Africa'
    WHEN 'TZ' THEN 'East Africa'
    WHEN 'UG' THEN 'East Africa'
    WHEN 'RW' THEN 'East Africa'
    WHEN 'ET' THEN 'East Africa'
    WHEN 'NG' THEN 'West Africa'
    WHEN 'GH' THEN 'West Africa'
    WHEN 'CD' THEN 'Central Africa'
    WHEN 'US' THEN 'North America'
    WHEN 'CA' THEN 'North America'
    WHEN 'GB' THEN 'Europe'
    WHEN 'AU' THEN 'Oceania'
    WHEN 'IN' THEN 'Asia'
    ELSE 'International'
  END;
$$;

-- Can the caller see this tournament? Mirrors the `quiz_tournaments_read`
-- policy, but is usable inside SECURITY DEFINER functions (where RLS is
-- bypassed) and inside policies on the new child tables.
CREATE OR REPLACE FUNCTION public.can_view_quiz_tournament(p_tournament_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.quiz_tournaments t
    WHERE t.id = p_tournament_id
      AND (
        t.visibility = 'public'
        OR t.host_tenant_id = (SELECT p.tenant_id FROM public.profiles p WHERE p.id = auth.uid())
        OR EXISTS (
          SELECT 1 FROM public.quiz_tournament_invites i
          WHERE i.tournament_id = t.id
            AND i.tenant_id = (SELECT p.tenant_id FROM public.profiles p WHERE p.id = auth.uid())
        )
        OR EXISTS (
          SELECT 1 FROM public.quiz_tournament_participants tp
          WHERE tp.tournament_id = t.id AND tp.user_id = auth.uid()
        )
        OR EXISTS (
          SELECT 1 FROM public.profiles p
          WHERE p.id = auth.uid()
            AND p.role IN ('superadmin', 'super_admin', 'coa_employee', 'employee')
        )
      )
  );
$$;

REVOKE EXECUTE ON FUNCTION public.can_view_quiz_tournament(uuid) FROM anon;
REVOKE EXECUTE ON FUNCTION public.can_view_quiz_tournament(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.can_view_quiz_tournament(uuid) TO authenticated;

-- Internal: standard seeded bracket order for a power-of-two size.
-- size 8 -> [1,8,4,5,2,7,3,6] (1 plays 8, 4 plays 5, ...).
CREATE OR REPLACE FUNCTION private.quiz_bracket_order(p_size int)
RETURNS int[]
LANGUAGE plpgsql
IMMUTABLE
AS $$
DECLARE
  v_order int[] := ARRAY[1, 2];
  v_size  int := 2;
  v_new   int[];
  v_x     int;
BEGIN
  IF p_size < 2 THEN
    RETURN ARRAY[]::int[];
  END IF;
  WHILE v_size < p_size LOOP
    v_new := ARRAY[]::int[];
    FOREACH v_x IN ARRAY v_order LOOP
      v_new := v_new || v_x || (2 * v_size + 1 - v_x);
    END LOOP;
    v_order := v_new;
    v_size  := v_size * 2;
  END LOOP;
  RETURN v_order;
END;
$$;

-- ── 1. Schema: country / region / format / teams ───────────────────────────

ALTER TABLE public.quiz_tournaments
  ADD COLUMN IF NOT EXISTS country_code      text,
  ADD COLUMN IF NOT EXISTS region            text,
  ADD COLUMN IF NOT EXISTS division          text NOT NULL DEFAULT 'open',   -- open|junior|teen|kids
  ADD COLUMN IF NOT EXISTS event_kind        text NOT NULL DEFAULT 'individual', -- individual|team
  ADD COLUMN IF NOT EXISTS team_size         int  NOT NULL DEFAULT 6,
  ADD COLUMN IF NOT EXISTS swiss_rounds      int  NOT NULL DEFAULT 5,
  ADD COLUMN IF NOT EXISTS group_count       int  NOT NULL DEFAULT 4,
  ADD COLUMN IF NOT EXISTS advance_per_group int  NOT NULL DEFAULT 2,
  ADD COLUMN IF NOT EXISTS current_round     int  NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS stage             text NOT NULL DEFAULT 'setup';   -- setup|group|swiss|league|playoff|completed

-- Teams are meant to be big (4-6+ players). `ADD COLUMN IF NOT EXISTS` above
-- does not touch an existing column's default, so set it explicitly.
ALTER TABLE public.quiz_tournaments ALTER COLUMN team_size SET DEFAULT 6;

CREATE TABLE IF NOT EXISTS public.quiz_tournament_teams (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tournament_id   uuid NOT NULL REFERENCES public.quiz_tournaments(id) ON DELETE CASCADE,
  name            text NOT NULL,
  tenant_id       text,
  country_code    text,
  region          text,
  captain_user_id uuid,
  seed            int,
  group_label     text,
  wins            int NOT NULL DEFAULT 0,
  losses          int NOT NULL DEFAULT 0,
  draws           int NOT NULL DEFAULT 0,
  points_for      int NOT NULL DEFAULT 0,
  points_against  int NOT NULL DEFAULT 0,
  buchholz        numeric NOT NULL DEFAULT 0,
  created_by      uuid,
  created_at      timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tournament_id, name)
);

CREATE INDEX IF NOT EXISTS idx_quiz_teams_tournament
  ON public.quiz_tournament_teams (tournament_id, seed);

ALTER TABLE public.quiz_tournament_participants
  ADD COLUMN IF NOT EXISTS country_code   text,
  ADD COLUMN IF NOT EXISTS region         text,
  ADD COLUMN IF NOT EXISTS group_label    text,
  ADD COLUMN IF NOT EXISTS team_id        uuid REFERENCES public.quiz_tournament_teams(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS organization_id uuid,
  ADD COLUMN IF NOT EXISTS played        int NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS wins          int NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS losses        int NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS draws         int NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS points_for    int NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS points_against int NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS buchholz      numeric NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS verified      boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS verified_by   uuid,
  ADD COLUMN IF NOT EXISTS verified_at   timestamptz;

ALTER TABLE public.quiz_tournament_matches
  ADD COLUMN IF NOT EXISTS stage            text NOT NULL DEFAULT 'playoff', -- group|swiss|league|playoff|final
  ADD COLUMN IF NOT EXISTS group_label      text,
  ADD COLUMN IF NOT EXISTS home_tenant_id   text,
  ADD COLUMN IF NOT EXISTS away_tenant_id   text,
  ADD COLUMN IF NOT EXISTS home_team_id     uuid REFERENCES public.quiz_tournament_teams(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS away_team_id     uuid REFERENCES public.quiz_tournament_teams(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS is_cross_tenant  boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS table_no         int,
  ADD COLUMN IF NOT EXISTS judge_user_id    uuid;

CREATE INDEX IF NOT EXISTS idx_quiz_tmatches_stage
  ON public.quiz_tournament_matches (tournament_id, stage, round, slot);

-- Teams RLS: readable whenever the tournament is, writable by the host only
-- (the RPCs below are the normal path).
ALTER TABLE public.quiz_tournament_teams ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "quiz_tournament_teams_read" ON public.quiz_tournament_teams;
CREATE POLICY "quiz_tournament_teams_read"
  ON public.quiz_tournament_teams FOR SELECT TO authenticated
  USING (public.can_view_quiz_tournament(tournament_id));

DROP POLICY IF EXISTS "quiz_tournament_teams_host_write" ON public.quiz_tournament_teams;
CREATE POLICY "quiz_tournament_teams_host_write"
  ON public.quiz_tournament_teams FOR ALL TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.quiz_tournaments t
      WHERE t.id = quiz_tournament_teams.tournament_id
        AND t.host_tenant_id = (SELECT p.tenant_id FROM public.profiles p WHERE p.id = auth.uid())
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM public.quiz_tournaments t
      WHERE t.id = quiz_tournament_teams.tournament_id
        AND t.host_tenant_id = (SELECT p.tenant_id FROM public.profiles p WHERE p.id = auth.uid())
    )
  );

-- ── 2. Record keeping: results project onto participants and teams ─────────

CREATE OR REPLACE FUNCTION private.quiz_apply_participant_result(
  p_tournament_id uuid,
  p_user_id       uuid,
  p_for           int,
  p_against       int
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_for     int := COALESCE(p_for, 0);
  v_against int := COALESCE(p_against, 0);
BEGIN
  IF p_user_id IS NULL THEN RETURN; END IF;
  UPDATE public.quiz_tournament_participants
     SET played          = played + 1,
         wins            = wins   + CASE WHEN v_for >  v_against THEN 1 ELSE 0 END,
         losses          = losses + CASE WHEN v_for <  v_against THEN 1 ELSE 0 END,
         draws           = draws  + CASE WHEN v_for =  v_against THEN 1 ELSE 0 END,
         points_for      = points_for + v_for,
         points_against  = points_against + v_against,
         score           = points_for + v_for
   WHERE tournament_id = p_tournament_id AND user_id = p_user_id;
END;
$$;

-- Buchholz (Swiss tie-break) = sum of the wins of every opponent faced.
CREATE OR REPLACE FUNCTION private.quiz_recompute_buchholz(p_tournament_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  UPDATE public.quiz_tournament_participants p
     SET buchholz = COALESCE((
       SELECT SUM(o.wins)
         FROM (
           SELECT m.away_user_id AS opponent
             FROM public.quiz_tournament_matches m
            WHERE m.tournament_id = p_tournament_id
              AND m.home_user_id = p.user_id
              AND m.away_user_id IS NOT NULL
           UNION ALL
           SELECT m.home_user_id
             FROM public.quiz_tournament_matches m
            WHERE m.tournament_id = p_tournament_id
              AND m.away_user_id = p.user_id
              AND m.home_user_id IS NOT NULL
         ) opp
         JOIN public.quiz_tournament_participants o
           ON o.tournament_id = p_tournament_id AND o.user_id = opp.opponent
     ), 0)
   WHERE p.tournament_id = p_tournament_id;
END;
$$;

CREATE OR REPLACE FUNCTION private.quiz_apply_team_result(
  p_tournament_id uuid,
  p_team_id       uuid,
  p_for           int,
  p_against       int
)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_for     int := COALESCE(p_for, 0);
  v_against int := COALESCE(p_against, 0);
BEGIN
  IF p_team_id IS NULL THEN RETURN; END IF;
  UPDATE public.quiz_tournament_teams
     SET wins           = wins   + CASE WHEN v_for >  v_against THEN 1 ELSE 0 END,
         losses         = losses + CASE WHEN v_for <  v_against THEN 1 ELSE 0 END,
         draws          = draws  + CASE WHEN v_for =  v_against THEN 1 ELSE 0 END,
         points_for     = points_for + v_for,
         points_against = points_against + v_against
   WHERE tournament_id = p_tournament_id AND id = p_team_id;
END;
$$;

-- One result, every format. The match row is the source of truth; this
-- projects it onto records and advances the knockout tree by SLOT.
CREATE OR REPLACE FUNCTION private.apply_bracket_result(
  p_bracket_match_id uuid,
  p_home_score       integer,
  p_away_score       integer
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_m          public.quiz_tournament_matches%ROWTYPE;
  v_format     text;
  v_winner     uuid;
  v_next       public.quiz_tournament_matches%ROWTYPE;
  v_next_slot  int;
BEGIN
  SELECT * INTO v_m
    FROM public.quiz_tournament_matches
   WHERE id = p_bracket_match_id
   FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('applied', false, 'reason', 'not_found');
  END IF;
  IF v_m.status = 'completed' THEN
    RETURN jsonb_build_object('applied', false, 'reason', 'already_completed');
  END IF;

  -- A bye has one NULL side: the present player always wins, otherwise the
  -- higher score does (a tie goes to the home slot, as before).
  v_winner := CASE
    WHEN v_m.home_user_id IS NULL THEN v_m.away_user_id
    WHEN v_m.away_user_id IS NULL THEN v_m.home_user_id
    WHEN COALESCE(p_home_score, 0) >= COALESCE(p_away_score, 0) THEN v_m.home_user_id
    ELSE v_m.away_user_id
  END;

  UPDATE public.quiz_tournament_matches
     SET home_score     = COALESCE(p_home_score, 0),
         away_score     = COALESCE(p_away_score, 0),
         winner_user_id = v_winner,
         status         = 'completed',
         completed_at   = now()
   WHERE id = p_bracket_match_id;

  IF v_m.home_user_id IS NOT NULL AND v_m.away_user_id IS NOT NULL THEN
    PERFORM private.quiz_apply_participant_result(
      v_m.tournament_id, v_m.home_user_id, p_home_score, p_away_score);
    PERFORM private.quiz_apply_participant_result(
      v_m.tournament_id, v_m.away_user_id, p_away_score, p_home_score);
    PERFORM private.quiz_recompute_buchholz(v_m.tournament_id);
  END IF;

  PERFORM private.quiz_apply_team_result(
    v_m.tournament_id, v_m.home_team_id, p_home_score, p_away_score);
  PERFORM private.quiz_apply_team_result(
    v_m.tournament_id, v_m.away_team_id, p_away_score, p_home_score);

  SELECT public.quiz_normalize_format(t.format) INTO v_format
    FROM public.quiz_tournaments t WHERE t.id = v_m.tournament_id;

  -- Knockout / playoff: the full tree already exists, so the winner simply
  -- fills the parent slot (slot n plays into round+1 / slot ceil(n/2)).
  IF v_m.stage IN ('playoff', 'final') OR v_format = 'knockout' THEN
    v_next_slot := (v_m.slot + 1) / 2;
    SELECT * INTO v_next
      FROM public.quiz_tournament_matches
     WHERE tournament_id = v_m.tournament_id
       AND round = v_m.round + 1
       AND slot  = v_next_slot
     FOR UPDATE;

    IF FOUND THEN
      IF v_m.slot % 2 = 1 THEN
        UPDATE public.quiz_tournament_matches
           SET home_user_id = v_winner,
               home_team_id = CASE WHEN v_winner = v_m.home_user_id
                                   THEN v_m.home_team_id ELSE v_m.away_team_id END
         WHERE id = v_next.id;
      ELSE
        UPDATE public.quiz_tournament_matches
           SET away_user_id = v_winner,
               away_team_id = CASE WHEN v_winner = v_m.home_user_id
                                   THEN v_m.home_team_id ELSE v_m.away_team_id END
         WHERE id = v_next.id;
      END IF;

      -- Both sides known -> the match becomes playable.
      UPDATE public.quiz_tournament_matches
         SET status = 'pending'
       WHERE id = v_next.id
         AND status = 'awaiting'
         AND home_user_id IS NOT NULL
         AND away_user_id IS NOT NULL;

      -- A lone bye/winner still has to advance: recurse once.
      SELECT * INTO v_next FROM public.quiz_tournament_matches WHERE id = v_next.id;
      IF v_next.status = 'bye' THEN
        PERFORM private.apply_bracket_result(
          v_next.id, 1, 0);
      END IF;
    ELSE
      -- There is no parent: this was the final.
      UPDATE public.quiz_tournaments
         SET status = 'completed',
             stage  = 'completed',
             ends_at = COALESCE(ends_at, now()),
             updated_at = now()
       WHERE id = v_m.tournament_id;
      UPDATE public.quiz_tournament_participants
         SET status = 'winner'
       WHERE tournament_id = v_m.tournament_id AND user_id = v_winner;
    END IF;
  END IF;

  RETURN jsonb_build_object('applied', true, 'winner_user_id', v_winner,
                            'stage', v_m.stage);
END;
$$;

-- ── 3. Public result entry goes through the same path ─────────────────────

CREATE OR REPLACE FUNCTION public.record_quiz_match_result(
  p_match_id   uuid,
  p_home_score int,
  p_away_score int
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_tid text;
  v_m   public.quiz_tournament_matches%ROWTYPE;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'not authenticated'; END IF;
  SELECT tenant_id INTO v_tid FROM public.profiles WHERE id = v_uid;

  SELECT * INTO v_m FROM public.quiz_tournament_matches WHERE id = p_match_id;
  IF NOT FOUND THEN RETURN jsonb_build_object('recorded', false, 'reason', 'not_found'); END IF;

  IF NOT EXISTS (
    SELECT 1 FROM public.quiz_tournaments t
    WHERE t.id = v_m.tournament_id AND t.host_tenant_id = v_tid
  ) THEN
    RETURN jsonb_build_object('recorded', false, 'reason', 'not_host');
  END IF;

  RETURN private.apply_bracket_result(p_match_id, p_home_score, p_away_score);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.record_quiz_match_result(uuid, int, int) FROM anon;
REVOKE EXECUTE ON FUNCTION public.record_quiz_match_result(uuid, int, int) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.record_quiz_match_result(uuid, int, int) TO authenticated;

-- ── 4. Generators ──────────────────────────────────────────────────────────

-- Dispatches on `quiz_tournaments.format`:
--   knockout        -> full single-elimination tree (byes auto-advance)
--   round_robin     -> circle-method league, every pair once
--   swiss           -> round 1 only (see generate_next_quiz_round)
--   groups_playoffs -> snake-seeded groups (country-spread) + group round robin
CREATE OR REPLACE FUNCTION public.generate_quiz_bracket(p_tournament_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid      uuid := auth.uid();
  v_tid      text;
  v_t        public.quiz_tournaments%ROWTYPE;
  v_format   text;
  v_ids      uuid[];
  v_team_ids uuid[];
  v_n        int;
  v_target   int;
  v_order    int[];
  v_r        int;
  v_slot     int;
  v_bm       uuid;
  v_pos      int;
  v_home     uuid;
  v_away     uuid;
  v_home_t   uuid;
  v_away_t   uuid;
  v_home_tid text;
  v_away_tid text;
  v_count    int := 0;
  v_byes     int := 0;
  v_groups   int;
  v_gi       int;
  v_label    text;
  v_members  uuid[];
  v_arr      uuid[];
  v_tmp      uuid;
  v_last     uuid;
  v_i        int;
  v_j        int;
  v_rounds   int;
  v_mcount   int;
  v_existing int;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'not authenticated'; END IF;
  SELECT tenant_id INTO v_tid FROM public.profiles WHERE id = v_uid;

  SELECT * INTO v_t FROM public.quiz_tournaments WHERE id = p_tournament_id FOR UPDATE;
  IF NOT FOUND OR v_t.host_tenant_id <> v_tid THEN
    RETURN jsonb_build_object('generated', false, 'reason', 'not_host');
  END IF;

  -- Never wipe played results.
  SELECT count(*) INTO v_existing
    FROM public.quiz_tournament_matches
   WHERE tournament_id = p_tournament_id AND status = 'completed';
  IF v_existing > 0 THEN
    RETURN jsonb_build_object('generated', false, 'reason', 'already_started');
  END IF;

  DELETE FROM public.quiz_tournament_matches WHERE tournament_id = p_tournament_id;

  v_format := public.quiz_normalize_format(v_t.format);

  -- Team events currently run as knockout or league: Swiss pairing and group
  -- assignment are individual-player algorithms and would need a team-level
  -- rewrite, so they are refused rather than silently mis-paired.
  IF v_t.event_kind = 'team' AND v_format IN ('swiss', 'groups_playoffs') THEN
    RETURN jsonb_build_object('generated', false,
                              'reason', 'team_event_requires_knockout_or_round_robin');
  END IF;

  IF v_t.event_kind = 'team' THEN
    SELECT array_agg(id ORDER BY seed NULLS LAST, created_at),
           array_agg(captain_user_id ORDER BY seed NULLS LAST, created_at)
      INTO v_team_ids, v_ids
      FROM public.quiz_tournament_teams
     WHERE tournament_id = p_tournament_id;
  ELSE
    v_ids := NULL;
    SELECT array_agg(user_id ORDER BY seed NULLS LAST, score DESC, created_at)
      INTO v_ids
      FROM public.quiz_tournament_participants
     WHERE tournament_id = p_tournament_id AND status <> 'withdrawn';
    v_team_ids := NULL;
  END IF;

  v_n := COALESCE(array_length(v_ids, 1), 0);
  IF v_n < 2 THEN
    RETURN jsonb_build_object('generated', false, 'reason', 'need_two_players');
  END IF;

  -- ── Knockout ────────────────────────────────────────────────────────────
  IF v_format = 'knockout' THEN
    v_target := 2;
    WHILE v_target < v_n LOOP v_target := v_target * 2; END LOOP;
    v_order := private.quiz_bracket_order(v_target);

    -- Placeholder tree for every later round (rounds 2..log2(size)).
    v_r := 2;
    WHILE (1 << v_r) <= v_target LOOP
      FOR v_slot IN 1..(v_target / (1 << v_r)) LOOP
        INSERT INTO public.quiz_tournament_matches
          (tournament_id, round, slot, status, stage)
        VALUES (p_tournament_id, v_r, v_slot, 'awaiting', 'playoff');
      END LOOP;
      v_r := v_r + 1;
    END LOOP;

    v_slot := 1;
    v_pos  := 1;
    WHILE v_pos <= v_target LOOP
      v_home := CASE WHEN v_order[v_pos]     <= v_n THEN v_ids[v_order[v_pos]]     END;
      v_away := CASE WHEN v_order[v_pos + 1] <= v_n THEN v_ids[v_order[v_pos + 1]] END;
      v_home_t := CASE WHEN v_order[v_pos]     <= v_n AND v_team_ids IS NOT NULL THEN v_team_ids[v_order[v_pos]]     END;
      v_away_t := CASE WHEN v_order[v_pos + 1] <= v_n AND v_team_ids IS NOT NULL THEN v_team_ids[v_order[v_pos + 1]] END;

      IF v_home IS NOT NULL OR v_away IS NOT NULL THEN
        INSERT INTO public.quiz_tournament_matches
          (tournament_id, round, slot, home_user_id, away_user_id,
           home_team_id, away_team_id, stage,
           status, winner_user_id)
        VALUES (
          p_tournament_id, 1, v_slot, v_home, v_away, v_home_t, v_away_t, 'playoff',
          CASE WHEN v_home IS NULL OR v_away IS NULL THEN 'bye' ELSE 'pending' END,
          CASE WHEN v_home IS NULL THEN v_away WHEN v_away IS NULL THEN v_home END
        );
        v_count := v_count + 1;
        IF v_home IS NULL OR v_away IS NULL THEN v_byes := v_byes + 1; END IF;
      END IF;
      v_pos  := v_pos + 2;
      v_slot := v_slot + 1;
    END LOOP;

    -- Byes advance immediately into the placeholder tree.
    FOR v_bm IN SELECT id FROM public.quiz_tournament_matches
                WHERE tournament_id = p_tournament_id AND round = 1 AND status = 'bye'
    LOOP
      PERFORM private.apply_bracket_result(v_bm, 1, 0);
    END LOOP;

    UPDATE public.quiz_tournaments
       SET stage = 'playoff', current_round = 1, updated_at = now()
     WHERE id = p_tournament_id;

    RETURN jsonb_build_object('generated', true, 'format', v_format,
                              'round1_matches', v_count, 'byes', v_byes,
                              'bracket_size', v_target);
  END IF;

  -- ── Round robin (league) ────────────────────────────────────────────────
  IF v_format = 'round_robin' THEN
    v_arr := v_ids;
    IF v_n % 2 = 1 THEN
      v_arr := v_arr || NULL::uuid;
    END IF;
    v_mcount := COALESCE(array_length(v_arr, 1), 0);
    v_rounds := v_mcount - 1;

    FOR v_r IN 1..v_rounds LOOP
      FOR v_i IN 1..(v_mcount / 2) LOOP
        v_home := v_arr[v_i];
        v_away := v_arr[v_mcount - v_i + 1];
        IF v_home IS NOT NULL AND v_away IS NOT NULL THEN
          INSERT INTO public.quiz_tournament_matches
            (tournament_id, round, slot, home_user_id, away_user_id, stage, status)
          VALUES (p_tournament_id, v_r, v_i, v_home, v_away, 'league', 'pending');
          v_count := v_count + 1;
        END IF;
      END LOOP;
      -- Rotate all but the first position.
      v_last := v_arr[v_mcount];
      v_arr  := v_arr[1:1] || v_last || v_arr[2:v_mcount - 1];
    END LOOP;

    UPDATE public.quiz_tournaments
       SET stage = 'league', current_round = 1, updated_at = now()
     WHERE id = p_tournament_id;

    RETURN jsonb_build_object('generated', true, 'format', v_format,
                              'rounds', v_rounds, 'matches', v_count);
  END IF;

  -- ── Swiss: round 1 only ─────────────────────────────────────────────────
  IF v_format = 'swiss' THEN
    -- Top half versus bottom half, so round 1 is not seed-vs-seed.
    v_arr := v_ids;
    v_mcount := v_n;
    v_slot := 1;
    FOR v_i IN 1..(v_n / 2) LOOP
      INSERT INTO public.quiz_tournament_matches
        (tournament_id, round, slot, home_user_id, away_user_id, stage, status)
      VALUES (p_tournament_id, 1, v_slot, v_arr[v_i], v_arr[v_i + (v_n / 2)], 'swiss', 'pending');
      v_slot := v_slot + 1;
      v_count := v_count + 1;
    END LOOP;
    IF v_n % 2 = 1 THEN
      INSERT INTO public.quiz_tournament_matches
        (tournament_id, round, slot, home_user_id, stage, status, winner_user_id)
      VALUES (p_tournament_id, 1, v_slot, v_arr[v_n], 'swiss', 'bye', v_arr[v_n]);
      PERFORM private.quiz_apply_participant_result(p_tournament_id, v_arr[v_n], 1, 0);
      v_count := v_count + 1;
    END IF;

    UPDATE public.quiz_tournaments
       SET stage = 'swiss', current_round = 1, updated_at = now()
     WHERE id = p_tournament_id;

    RETURN jsonb_build_object('generated', true, 'format', v_format,
                              'matches', v_count, 'swiss_rounds', v_t.swiss_rounds);
  END IF;

  -- ── Groups + playoffs ───────────────────────────────────────────────────
  v_groups := GREATEST(LEAST(COALESCE(v_t.group_count, 4), v_n, 26), 1);

  FOR v_i IN 1..v_n LOOP
    -- Snake seeding (1,2,3,4,4,3,2,1,...) so groups are balanced by seed.
    v_gi := (v_i - 1) % v_groups;
    IF (((v_i - 1) / v_groups) % 2) = 1 THEN
      v_gi := v_groups - 1 - v_gi;
    END IF;

    -- Spread countries: skip to the next group that has no player of the
    -- same country yet (bounded to one lap, so it always terminates).
    FOR v_j IN 1..v_groups LOOP
      EXIT WHEN NOT EXISTS (
        SELECT 1
          FROM public.quiz_tournament_participants p
          JOIN public.quiz_tournament_participants q
            ON q.tournament_id = p_tournament_id AND q.group_label = chr(65 + v_gi)
         WHERE p.tournament_id = p_tournament_id AND p.user_id = v_ids[v_i]
           AND COALESCE(p.country_code, '?') = COALESCE(q.country_code, '?')
      );
      v_gi := (v_gi + 1) % v_groups;
    END LOOP;

    UPDATE public.quiz_tournament_participants
       SET group_label = chr(65 + v_gi)
     WHERE tournament_id = p_tournament_id AND user_id = v_ids[v_i];
  END LOOP;

  FOR v_gi IN 0..(v_groups - 1) LOOP
    v_label := chr(65 + v_gi);
    SELECT array_agg(user_id ORDER BY seed NULLS LAST, created_at)
      INTO v_members
      FROM public.quiz_tournament_participants
     WHERE tournament_id = p_tournament_id AND group_label = v_label;

    IF COALESCE(array_length(v_members, 1), 0) >= 2 THEN
      v_arr := v_members;
      IF array_length(v_arr, 1) % 2 = 1 THEN
        v_arr := v_arr || NULL::uuid;
      END IF;
      v_mcount := array_length(v_arr, 1);
      FOR v_r IN 1..(v_mcount - 1) LOOP
        FOR v_i IN 1..(v_mcount / 2) LOOP
          v_home := v_arr[v_i];
          v_away := v_arr[v_mcount - v_i + 1];
          IF v_home IS NOT NULL AND v_away IS NOT NULL THEN
            INSERT INTO public.quiz_tournament_matches
              (tournament_id, round, slot, home_user_id, away_user_id,
               stage, group_label, status)
            VALUES (p_tournament_id,
                    (v_gi + 1) * 100 + v_r,          -- group rounds never collide
                    (v_gi * 1000) + v_i,             -- nor do their slots
                    v_home, v_away, 'group', v_label, 'pending');
            v_count := v_count + 1;
          END IF;
        END LOOP;
        v_last := v_arr[v_mcount];
        v_arr  := v_arr[1:1] || v_last || v_arr[2:v_mcount - 1];
      END LOOP;
    END IF;
  END LOOP;

  UPDATE public.quiz_tournaments
     SET stage = 'group', current_round = 1, updated_at = now()
   WHERE id = p_tournament_id;

  RETURN jsonb_build_object('generated', true, 'format', v_format,
                            'groups', v_groups, 'matches', v_count);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.generate_quiz_bracket(uuid) FROM anon;
REVOKE EXECUTE ON FUNCTION public.generate_quiz_bracket(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.generate_quiz_bracket(uuid) TO authenticated;

-- Next Swiss round: pair by record, never repeat an opponent when avoidable,
-- give the bye to the lowest-ranked player who has not had one.
CREATE OR REPLACE FUNCTION public.generate_next_quiz_round(p_tournament_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid     uuid := auth.uid();
  v_tid     text;
  v_t       public.quiz_tournaments%ROWTYPE;
  v_round   int;
  v_open    int;
  v_ids     uuid[];
  v_n       int;
  v_paired  boolean[];
  v_i       int;
  v_j       int;
  v_k       int;
  v_slot    int := 1;
  v_bye     uuid;
  v_inserted int := 0;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'not authenticated'; END IF;
  SELECT tenant_id INTO v_tid FROM public.profiles WHERE id = v_uid;

  SELECT * INTO v_t FROM public.quiz_tournaments WHERE id = p_tournament_id FOR UPDATE;
  IF NOT FOUND OR v_t.host_tenant_id <> v_tid THEN
    RETURN jsonb_build_object('generated', false, 'reason', 'not_host');
  END IF;
  IF public.quiz_normalize_format(v_t.format) <> 'swiss' THEN
    RETURN jsonb_build_object('generated', false, 'reason', 'not_swiss');
  END IF;

  SELECT COALESCE(max(round), 0) INTO v_round
    FROM public.quiz_tournament_matches
   WHERE tournament_id = p_tournament_id AND stage = 'swiss';

  SELECT count(*) INTO v_open
    FROM public.quiz_tournament_matches
   WHERE tournament_id = p_tournament_id AND stage = 'swiss'
     AND round = v_round AND status IN ('pending', 'playing');

  IF v_open > 0 THEN
    RETURN jsonb_build_object('generated', false, 'reason', 'round_in_progress');
  END IF;

  IF v_round >= v_t.swiss_rounds THEN
    UPDATE public.quiz_tournaments
       SET status = 'completed', stage = 'completed',
           ends_at = COALESCE(ends_at, now()), updated_at = now()
     WHERE id = p_tournament_id;
    RETURN jsonb_build_object('generated', false, 'reason', 'tournament_complete');
  END IF;

  SELECT array_agg(user_id ORDER BY wins DESC, buchholz DESC, points_for DESC,
                                   points_against ASC, seed NULLS LAST)
    INTO v_ids
    FROM public.quiz_tournament_participants
   WHERE tournament_id = p_tournament_id AND status <> 'withdrawn';

  v_n := COALESCE(array_length(v_ids, 1), 0);
  IF v_n < 2 THEN
    RETURN jsonb_build_object('generated', false, 'reason', 'need_two_players');
  END IF;

  v_paired := array_fill(false, ARRAY[v_n]);

  IF v_n % 2 = 1 THEN
    -- Bye to the last player without one.
    FOR v_i IN REVERSE v_n..1 LOOP
      IF NOT EXISTS (
        SELECT 1 FROM public.quiz_tournament_matches
         WHERE tournament_id = p_tournament_id AND stage = 'swiss'
           AND status = 'bye' AND home_user_id = v_ids[v_i]
      ) THEN
        v_bye := v_ids[v_i];
        v_paired[v_i] := true;
        EXIT;
      END IF;
    END LOOP;
  END IF;

  FOR v_i IN 1..v_n LOOP
    IF v_paired[v_i] THEN CONTINUE; END IF;
    IF v_i >= v_n THEN CONTINUE; END IF;

    -- NOTE: a FOR loop's variable is local to the loop, so the search uses
    -- v_k and copies the found opponent into v_j.
    v_j := NULL;
    FOR v_k IN v_i + 1..v_n LOOP
      IF v_paired[v_k] THEN CONTINUE; END IF;
      IF EXISTS (
        SELECT 1 FROM public.quiz_tournament_matches m
         WHERE m.tournament_id = p_tournament_id
           AND ((m.home_user_id = v_ids[v_i] AND m.away_user_id = v_ids[v_k])
             OR (m.home_user_id = v_ids[v_k] AND m.away_user_id = v_ids[v_i]))
      ) THEN CONTINUE; END IF;
      v_j := v_k;
      EXIT;
    END LOOP;

    IF v_j IS NULL THEN
      -- Fallback: any unpaired player (a rematch beats an unplayed round).
      FOR v_k IN v_i + 1..v_n LOOP
        IF NOT v_paired[v_k] THEN
          v_j := v_k;
          EXIT;
        END IF;
      END LOOP;
    END IF;

    IF v_j IS NULL THEN CONTINUE; END IF;

    INSERT INTO public.quiz_tournament_matches
      (tournament_id, round, slot, home_user_id, away_user_id, stage, status)
    VALUES (p_tournament_id, v_round + 1, v_slot, v_ids[v_i], v_ids[v_j], 'swiss', 'pending');
    v_paired[v_i] := true;
    v_paired[v_j] := true;
    v_slot := v_slot + 1;
    v_inserted := v_inserted + 1;
  END LOOP;

  IF v_bye IS NOT NULL THEN
    INSERT INTO public.quiz_tournament_matches
      (tournament_id, round, slot, home_user_id, stage, status, winner_user_id)
    VALUES (p_tournament_id, v_round + 1, v_slot, v_bye, 'swiss', 'bye', v_bye);
    PERFORM private.quiz_apply_participant_result(p_tournament_id, v_bye, 1, 0);
    v_inserted := v_inserted + 1;
  END IF;

  UPDATE public.quiz_tournaments
     SET current_round = v_round + 1, updated_at = now()
   WHERE id = p_tournament_id;

  RETURN jsonb_build_object('generated', true, 'round', v_round + 1,
                            'matches', v_inserted);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.generate_next_quiz_round(uuid) FROM anon;
REVOKE EXECUTE ON FUNCTION public.generate_next_quiz_round(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.generate_next_quiz_round(uuid) TO authenticated;

-- Groups -> playoff: top N of every group seeded into a knockout tree.
CREATE OR REPLACE FUNCTION public.advance_quiz_group_stage(p_tournament_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid     uuid := auth.uid();
  v_tid     text;
  v_t       public.quiz_tournaments%ROWTYPE;
  v_open    int;
  v_seeds   uuid[];
  v_n       int;
  v_target  int;
  v_order   int[];
  v_pos     int := 1;
  v_slot    int := 1;
  v_r       int;
  v_mid     uuid;
  v_home    uuid;
  v_away    uuid;
  v_count   int := 0;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'not authenticated'; END IF;
  SELECT tenant_id INTO v_tid FROM public.profiles WHERE id = v_uid;

  SELECT * INTO v_t FROM public.quiz_tournaments WHERE id = p_tournament_id FOR UPDATE;
  IF NOT FOUND OR v_t.host_tenant_id <> v_tid THEN
    RETURN jsonb_build_object('advanced', false, 'reason', 'not_host');
  END IF;
  IF public.quiz_normalize_format(v_t.format) <> 'groups_playoffs' THEN
    RETURN jsonb_build_object('advanced', false, 'reason', 'not_groups');
  END IF;

  SELECT count(*) INTO v_open
    FROM public.quiz_tournament_matches
   WHERE tournament_id = p_tournament_id AND stage = 'group' AND status IN ('pending', 'playing');
  IF v_open > 0 THEN
    RETURN jsonb_build_object('advanced', false, 'reason', 'group_matches_pending',
                              'remaining', v_open);
  END IF;

  IF EXISTS (SELECT 1 FROM public.quiz_tournament_matches
              WHERE tournament_id = p_tournament_id AND stage = 'playoff') THEN
    RETURN jsonb_build_object('advanced', false, 'reason', 'already_advanced');
  END IF;

  -- Per group: rank by wins, then points, then buchholz. Take the top N and
  -- interleave them (every rank-1 before any rank-2) so the seeded bracket
  -- never pairs two players from the same group in round 1.
  WITH ranked AS (
    SELECT p.user_id,
           p.group_label,
           row_number() OVER (
             PARTITION BY p.group_label
             ORDER BY p.wins DESC, p.points_for DESC, p.buchholz DESC,
                      p.points_against ASC, p.seed NULLS LAST
           ) AS gr
      FROM public.quiz_tournament_participants p
     WHERE p.tournament_id = p_tournament_id
       AND p.status <> 'withdrawn'
  )
  SELECT array_agg(user_id ORDER BY gr, group_label) INTO v_seeds
    FROM ranked WHERE gr <= GREATEST(COALESCE(v_t.advance_per_group, 2), 1);

  v_n := COALESCE(array_length(v_seeds, 1), 0);
  IF v_n < 2 THEN
    RETURN jsonb_build_object('advanced', false, 'reason', 'need_two_qualifiers');
  END IF;

  v_target := 2;
  WHILE v_target < v_n LOOP v_target := v_target * 2; END LOOP;
  v_order := private.quiz_bracket_order(v_target);

  FOR v_r IN 2..32 LOOP
    EXIT WHEN (1 << v_r) > v_target;
    FOR v_slot IN 1..(v_target / (1 << v_r)) LOOP
      INSERT INTO public.quiz_tournament_matches
        (tournament_id, round, slot, status, stage)
      VALUES (p_tournament_id, v_r, v_slot, 'awaiting', 'playoff');
    END LOOP;
  END LOOP;

  v_slot := 1;
  WHILE v_pos <= v_target LOOP
    v_home := CASE WHEN v_order[v_pos]     <= v_n THEN v_seeds[v_order[v_pos]]     END;
    v_away := CASE WHEN v_order[v_pos + 1] <= v_n THEN v_seeds[v_order[v_pos + 1]] END;
    IF v_home IS NOT NULL OR v_away IS NOT NULL THEN
      INSERT INTO public.quiz_tournament_matches
        (tournament_id, round, slot, home_user_id, away_user_id, stage, status, winner_user_id)
      VALUES (p_tournament_id, 1, v_slot, v_home, v_away, 'playoff',
              CASE WHEN v_home IS NULL OR v_away IS NULL THEN 'bye' ELSE 'pending' END,
              CASE WHEN v_home IS NULL THEN v_away WHEN v_away IS NULL THEN v_home END);
      v_count := v_count + 1;
    END IF;
    v_pos  := v_pos + 2;
    v_slot := v_slot + 1;
  END LOOP;

  FOR v_mid IN SELECT id FROM public.quiz_tournament_matches
                WHERE tournament_id = p_tournament_id
                  AND stage = 'playoff' AND round = 1 AND status = 'bye'
  LOOP
    PERFORM private.apply_bracket_result(v_mid, 1, 0);
  END LOOP;

  UPDATE public.quiz_tournaments
     SET stage = 'playoff', current_round = 1, updated_at = now()
   WHERE id = p_tournament_id;

  RETURN jsonb_build_object('advanced', true, 'qualifiers', v_n,
                            'matches', v_count);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.advance_quiz_group_stage(uuid) FROM anon;
REVOKE EXECUTE ON FUNCTION public.advance_quiz_group_stage(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.advance_quiz_group_stage(uuid) TO authenticated;

-- ── 5. Cross-tenant match creation ────────────────────────────────────────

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
  v_opp      uuid;
  v_home_tid text;
  v_away_tid text;
  v_cross    boolean;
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

  IF v_uid NOT IN (v_m.home_user_id, v_m.away_user_id)
     AND v_t.host_tenant_id <> v_tid THEN
    RETURN jsonb_build_object('error', 'Only the two players or the host can start this match');
  END IF;

  v_opp := CASE WHEN v_uid = v_m.home_user_id THEN v_m.away_user_id ELSE v_m.home_user_id END;

  -- Both churches are recorded: an international match is normal, never an
  -- error, but it must be VISIBLE as cross-tenant everywhere downstream.
  SELECT tenant_id INTO v_home_tid FROM public.profiles WHERE id = v_m.home_user_id;
  SELECT tenant_id INTO v_away_tid FROM public.profiles WHERE id = v_m.away_user_id;
  v_cross := v_home_tid IS DISTINCT FROM v_away_tid;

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
                            'cross_tenant', v_cross);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.start_bracket_match(uuid) FROM anon;
REVOKE EXECUTE ON FUNCTION public.start_bracket_match(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.start_bracket_match(uuid) TO authenticated;

-- ── 6. Tournament configuration (host, before start) ──────────────────────

CREATE OR REPLACE FUNCTION public.set_quiz_tournament_config(
  p_tournament_id    uuid,
  p_format           text DEFAULT NULL,
  p_country_code     text DEFAULT NULL,
  p_region           text DEFAULT NULL,
  p_division         text DEFAULT NULL,
  p_event_kind       text DEFAULT NULL,
  p_team_size        int  DEFAULT NULL,
  p_swiss_rounds     int  DEFAULT NULL,
  p_group_count      int  DEFAULT NULL,
  p_advance_per_group int DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_tid text;
  v_t   public.quiz_tournaments%ROWTYPE;
  v_cc  text;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'not authenticated'; END IF;
  SELECT tenant_id INTO v_tid FROM public.profiles WHERE id = v_uid;

  SELECT * INTO v_t FROM public.quiz_tournaments WHERE id = p_tournament_id FOR UPDATE;
  IF NOT FOUND OR v_t.host_tenant_id <> v_tid THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_host');
  END IF;
  IF v_t.status NOT IN ('draft', 'scheduled') THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'tournament_started');
  END IF;

  -- Explicit value wins; otherwise keep what is stored; otherwise derive from
  -- the host church's country so an international event is never country-less.
  v_cc := COALESCE(
    public.quiz_country_code(p_country_code),
    v_t.country_code,
    (SELECT public.quiz_country_code(tn.country)
       FROM public.tenants tn WHERE tn.id::text = v_tid));

  UPDATE public.quiz_tournaments
     SET format            = CASE WHEN p_format IS NULL THEN format
                                  ELSE public.quiz_normalize_format(p_format) END,
         country_code      = COALESCE(v_cc, country_code),
         region            = COALESCE(p_region,
                                      public.quiz_region_for_country(COALESCE(v_cc, country_code)),
                                      region),
         division          = COALESCE(p_division, division),
         event_kind        = CASE WHEN p_event_kind IN ('individual', 'team')
                                  THEN p_event_kind ELSE event_kind END,
         team_size         = GREATEST(LEAST(COALESCE(p_team_size, team_size), 20), 1),
         swiss_rounds      = GREATEST(LEAST(COALESCE(p_swiss_rounds, swiss_rounds), 15), 1),
         group_count       = GREATEST(LEAST(COALESCE(p_group_count, group_count), 32), 1),
         advance_per_group = GREATEST(LEAST(COALESCE(p_advance_per_group, advance_per_group), 16), 1),
         updated_at        = now()
   WHERE id = p_tournament_id;

  RETURN jsonb_build_object('ok', true);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.set_quiz_tournament_config(uuid, text, text, text, text, text, int, int, int, int) FROM anon;
REVOKE EXECUTE ON FUNCTION public.set_quiz_tournament_config(uuid, text, text, text, text, text, int, int, int, int) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.set_quiz_tournament_config(uuid, text, text, text, text, text, int, int, int, int) TO authenticated;

-- ── 7. Teams ──────────────────────────────────────────────────────────────

CREATE OR REPLACE FUNCTION public.create_quiz_team(
  p_tournament_id uuid,
  p_name          text,
  p_captain_id    uuid DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid   uuid := auth.uid();
  v_tid   text;
  v_t     public.quiz_tournaments%ROWTYPE;
  v_cap   uuid;
  v_id    uuid;
  v_count int;
  v_cc    text;
  v_reg   text;
  v_cap_tid text;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'not authenticated'; END IF;
  IF btrim(COALESCE(p_name, '')) = '' THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'name_required');
  END IF;
  SELECT tenant_id INTO v_tid FROM public.profiles WHERE id = v_uid;

  SELECT * INTO v_t FROM public.quiz_tournaments WHERE id = p_tournament_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_found');
  END IF;
  IF v_t.event_kind <> 'team' THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_a_team_event');
  END IF;

  v_cap := COALESCE(p_captain_id, v_uid);
  -- Only the host may nominate someone else as captain.
  IF v_cap <> v_uid AND v_t.host_tenant_id <> v_tid THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_host');
  END IF;

  SELECT count(*) INTO v_count
    FROM public.quiz_tournament_teams WHERE tournament_id = p_tournament_id;
  IF v_count >= v_t.max_participants THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'full');
  END IF;

  -- The team belongs to the CAPTAIN's church, not the creator's: an
  -- international host often creates a team on behalf of a visiting church,
  -- and the team must still be attributed to that church (country included).
  SELECT tenant_id INTO v_cap_tid FROM public.profiles WHERE id = v_cap;
  v_cap_tid := COALESCE(v_cap_tid, v_tid);
  SELECT country INTO v_cc FROM public.tenants WHERE id::text = v_cap_tid;
  v_reg := public.quiz_region_for_country(public.quiz_country_code(v_cc));

  INSERT INTO public.quiz_tournament_teams
    (tournament_id, name, tenant_id, country_code, region, captain_user_id,
     seed, created_by)
  VALUES (p_tournament_id, btrim(p_name), v_cap_tid,
          public.quiz_country_code(v_cc), v_reg, v_cap,
          v_count + 1, v_uid)
  RETURNING id INTO v_id;

  -- The captain competes for the team.
  INSERT INTO public.quiz_tournament_participants
    (tournament_id, user_id, tenant_id, team_id, team_name, is_host_side,
     country_code, region)
  VALUES (p_tournament_id, v_cap, v_cap_tid, v_id,
          (SELECT name FROM public.quiz_tournament_teams WHERE id = v_id),
          v_t.host_tenant_id = v_cap_tid,
          public.quiz_country_code(v_cc), v_reg)
  ON CONFLICT (tournament_id, user_id)
  DO UPDATE SET team_id = EXCLUDED.team_id, team_name = EXCLUDED.team_name;

  RETURN jsonb_build_object('ok', true, 'team_id', v_id);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.create_quiz_team(uuid, text, uuid) FROM anon;
REVOKE EXECUTE ON FUNCTION public.create_quiz_team(uuid, text, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.create_quiz_team(uuid, text, uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.join_quiz_team(p_team_id uuid)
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
  v_count int;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'not authenticated'; END IF;
  SELECT tenant_id INTO v_tid FROM public.profiles WHERE id = v_uid;

  SELECT * INTO v_team FROM public.quiz_tournament_teams WHERE id = p_team_id;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'reason', 'not_found'); END IF;

  SELECT * INTO v_t FROM public.quiz_tournaments WHERE id = v_team.tournament_id;
  IF v_t.status NOT IN ('draft', 'scheduled', 'live') THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'closed');
  END IF;

  -- Same audience rule as join_quiz_tournament: a team id must not become a
  -- way into a private tournament.
  IF NOT (v_t.visibility = 'public'
          OR v_t.host_tenant_id = v_tid
          OR EXISTS (
            SELECT 1 FROM public.quiz_tournament_invites i
            WHERE i.tournament_id = v_t.id AND i.tenant_id = v_tid
              AND i.status <> 'declined')) THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_invited');
  END IF;

  SELECT count(*) INTO v_count FROM public.quiz_tournament_participants
   WHERE tournament_id = v_t.id AND team_id = p_team_id;
  IF v_count >= GREATEST(COALESCE(v_t.team_size, 3), 1) THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'team_full');
  END IF;

  INSERT INTO public.quiz_tournament_participants
    (tournament_id, user_id, tenant_id, team_id, team_name, is_host_side,
     country_code, region)
  VALUES (v_t.id, v_uid, v_tid, p_team_id, v_team.name,
          v_t.host_tenant_id = v_tid, v_team.country_code, v_team.region)
  ON CONFLICT (tournament_id, user_id)
  DO UPDATE SET team_id = EXCLUDED.team_id, team_name = EXCLUDED.team_name;

  RETURN jsonb_build_object('ok', true, 'team_id', p_team_id);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.join_quiz_team(uuid) FROM anon;
REVOKE EXECUTE ON FUNCTION public.join_quiz_team(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.join_quiz_team(uuid) TO authenticated;

-- ─8. Standings + verified player record ───────────────────────────────────

CREATE OR REPLACE FUNCTION public.get_quiz_tournament_standings(p_tournament_id uuid)
RETURNS TABLE (
  rank            int,
  participant_id  uuid,
  user_id         uuid,
  full_name       text,
  tenant_id       text,
  church_name     text,
  country_code    text,
  group_label     text,
  team_name       text,
  played          int,
  wins            int,
  losses          int,
  draws           int,
  points_for      int,
  points_against  int,
  buchholz        numeric,
  seed            int,
  status          text
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT (row_number() OVER (
            ORDER BY p.wins DESC, p.points_for DESC, p.buchholz DESC,
                     p.points_against ASC, p.seed NULLS LAST))::int,
         p.id,
         p.user_id,
         pr.full_name,
         p.tenant_id,
         tn.name,
         COALESCE(p.country_code, public.quiz_country_code(tn.country)),
         p.group_label,
         p.team_name,
         p.played, p.wins, p.losses, p.draws,
         p.points_for, p.points_against, p.buchholz, p.seed, p.status
    FROM public.quiz_tournament_participants p
    LEFT JOIN public.profiles pr ON pr.id = p.user_id
    LEFT JOIN public.tenants  tn ON tn.id::text = p.tenant_id
   WHERE p.tournament_id = p_tournament_id
     AND public.can_view_quiz_tournament(p_tournament_id)
   ORDER BY 1;
$$;

REVOKE EXECUTE ON FUNCTION public.get_quiz_tournament_standings(uuid) FROM anon;
REVOKE EXECUTE ON FUNCTION public.get_quiz_tournament_standings(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_quiz_tournament_standings(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.get_quiz_team_standings(p_tournament_id uuid)
RETURNS TABLE (
  rank         int,
  team_id      uuid,
  team_name    text,
  tenant_id    text,
  church_name  text,
  country_code text,
  group_label  text,
  members      int,
  wins         int,
  losses       int,
  draws        int,
  points_for   int,
  points_against int
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT (row_number() OVER (
            ORDER BY t.wins DESC, t.points_for DESC, t.points_against ASC))::int,
         t.id, t.name, t.tenant_id, tn.name,
         COALESCE(t.country_code, public.quiz_country_code(tn.country)),
         t.group_label,
         (SELECT count(*)::int FROM public.quiz_tournament_participants p
           WHERE p.tournament_id = t.tournament_id AND p.team_id = t.id),
         t.wins, t.losses, t.draws, t.points_for, t.points_against
    FROM public.quiz_tournament_teams t
    LEFT JOIN public.tenants tn ON tn.id::text = t.tenant_id
   WHERE t.tournament_id = p_tournament_id
     AND public.can_view_quiz_tournament(p_tournament_id)
   ORDER BY 1;
$$;

REVOKE EXECUTE ON FUNCTION public.get_quiz_team_standings(uuid) FROM anon;
REVOKE EXECUTE ON FUNCTION public.get_quiz_team_standings(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_quiz_team_standings(uuid) TO authenticated;

-- A player's standing across EVERY organisation that hosted them. Only the
-- host-verified results count as `verified_*`, so a church cannot inflate a
-- player's record.
CREATE OR REPLACE FUNCTION public.get_quiz_player_record(p_user_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_caller_tid text;
  v_target_tid text;
  v_role text;
  v_out jsonb;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'not authenticated'; END IF;

  SELECT tenant_id, role INTO v_caller_tid, v_role FROM public.profiles WHERE id = v_uid;
  SELECT tenant_id INTO v_target_tid FROM public.profiles WHERE id = p_user_id;

  IF p_user_id <> v_uid
     AND v_role NOT IN ('superadmin', 'super_admin', 'coa_employee', 'employee')
     AND v_target_tid IS DISTINCT FROM v_caller_tid THEN
    RETURN jsonb_build_object('error', 'not_allowed');
  END IF;

  SELECT jsonb_build_object(
    'user_id', p_user_id,
    'tournaments', count(DISTINCT tp.tournament_id),
    'verified_tournaments', count(DISTINCT tp.tournament_id) FILTER (WHERE tp.verified),
    'wins', COALESCE(SUM(tp.wins), 0),
    'losses', COALESCE(SUM(tp.losses), 0),
    'draws', COALESCE(SUM(tp.draws), 0),
    'points', COALESCE(SUM(tp.points_for), 0),
    'titles', count(*) FILTER (WHERE tp.status = 'winner'),
    'organisations', count(DISTINCT ch.organization_id),
    'churches', count(DISTINCT tp.tenant_id),
    'countries', count(DISTINCT COALESCE(tp.country_code, public.quiz_country_code(tn.country))),
    'country_codes', to_jsonb(ARRAY(
      SELECT DISTINCT COALESCE(tp.country_code, public.quiz_country_code(tn.country))
        FROM public.quiz_tournament_participants tp
        LEFT JOIN public.tenants tn ON tn.id::text = tp.tenant_id
       WHERE tp.user_id = p_user_id
         AND COALESCE(tp.country_code, public.quiz_country_code(tn.country)) IS NOT NULL))
  )
  INTO v_out
  FROM public.quiz_tournament_participants tp
  LEFT JOIN public.churches ch ON ch.tenant_id::text = tp.tenant_id
  LEFT JOIN public.tenants  tn ON tn.id::text = tp.tenant_id
  WHERE tp.user_id = p_user_id;

  RETURN COALESCE(v_out, jsonb_build_object('user_id', p_user_id, 'tournaments', 0));
END;
$$;

REVOKE EXECUTE ON FUNCTION public.get_quiz_player_record(uuid) FROM anon;
REVOKE EXECUTE ON FUNCTION public.get_quiz_player_record(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_quiz_player_record(uuid) TO authenticated;

-- Host confirms a participant's identity/standing (national ID, organisation
-- letter, in-person check). Only a verified entry counts as a verified record.
CREATE OR REPLACE FUNCTION public.verify_quiz_participant(
  p_participant_id uuid,
  p_verified       boolean DEFAULT true
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_tid text;
  v_p   public.quiz_tournament_participants%ROWTYPE;
  v_t   public.quiz_tournaments%ROWTYPE;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'not authenticated'; END IF;
  SELECT tenant_id INTO v_tid FROM public.profiles WHERE id = v_uid;

  SELECT * INTO v_p FROM public.quiz_tournament_participants WHERE id = p_participant_id;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'reason', 'not_found'); END IF;
  SELECT * INTO v_t FROM public.quiz_tournaments WHERE id = v_p.tournament_id;
  IF v_t.host_tenant_id <> v_tid THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_host');
  END IF;

  UPDATE public.quiz_tournament_participants
     SET verified    = COALESCE(p_verified, true),
         verified_by = CASE WHEN COALESCE(p_verified, true) THEN v_uid END,
         verified_at = CASE WHEN COALESCE(p_verified, true) THEN now() END
   WHERE id = p_participant_id;

  RETURN jsonb_build_object('ok', true, 'verified', COALESCE(p_verified, true));
END;
$$;

REVOKE EXECUTE ON FUNCTION public.verify_quiz_participant(uuid, boolean) FROM anon;
REVOKE EXECUTE ON FUNCTION public.verify_quiz_participant(uuid, boolean) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.verify_quiz_participant(uuid, boolean) TO authenticated;

-- ── 9. Registration carries the international identity ────────────────────

CREATE OR REPLACE FUNCTION public.join_quiz_tournament(p_tournament_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid   uuid := auth.uid();
  v_tid   text;
  v_t     public.quiz_tournaments%ROWTYPE;
  v_ok    boolean := false;
  v_cnt   int;
  v_cc    text;
  v_reg   text;
  v_org   uuid;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not authenticated';
  END IF;

  SELECT tenant_id INTO v_tid FROM public.profiles WHERE id = v_uid;

  SELECT * INTO v_t FROM public.quiz_tournaments
   WHERE id = p_tournament_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('joined', false, 'reason', 'not_found');
  END IF;

  IF v_t.status NOT IN ('draft', 'scheduled', 'live') THEN
    RETURN jsonb_build_object('joined', false, 'reason', 'closed');
  END IF;

  v_ok := v_t.visibility = 'public'
       OR v_t.host_tenant_id = v_tid
       OR EXISTS (
            SELECT 1 FROM public.quiz_tournament_invites i
            WHERE i.tournament_id = v_t.id AND i.tenant_id = v_tid
              AND i.status <> 'declined');

  IF NOT v_ok THEN
    RETURN jsonb_build_object('joined', false, 'reason', 'not_invited');
  END IF;

  SELECT count(*) INTO v_cnt FROM public.quiz_tournament_participants
   WHERE tournament_id = v_t.id;
  IF v_cnt >= v_t.max_participants THEN
    RETURN jsonb_build_object('joined', false, 'reason', 'full');
  END IF;

  SELECT country INTO v_cc FROM public.tenants WHERE id::text = v_tid;
  v_reg := public.quiz_region_for_country(public.quiz_country_code(v_cc));
  SELECT organization_id INTO v_org FROM public.churches WHERE tenant_id::text = v_tid LIMIT 1;

  INSERT INTO public.quiz_tournament_participants
    (tournament_id, user_id, tenant_id, is_host_side, country_code, region,
     organization_id)
  VALUES (v_t.id, v_uid, v_tid, v_t.host_tenant_id = v_tid,
          public.quiz_country_code(v_cc), v_reg, v_org)
  ON CONFLICT (tournament_id, user_id) DO NOTHING;

  RETURN jsonb_build_object('joined', true, 'tournament_id', v_t.id);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.join_quiz_tournament(uuid) FROM anon;
REVOKE EXECUTE ON FUNCTION public.join_quiz_tournament(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.join_quiz_tournament(uuid) TO authenticated;

-- ── 10. Backfill ─────────────────────────────────────────────────────────

UPDATE public.quiz_tournaments t
   SET country_code = COALESCE(t.country_code, public.quiz_country_code(tn.country)),
       region       = COALESCE(t.region, public.quiz_region_for_country(
                                  public.quiz_country_code(tn.country)))
  FROM public.tenants tn
 WHERE tn.id::text = t.host_tenant_id
   AND (t.country_code IS NULL OR t.region IS NULL);

UPDATE public.quiz_tournament_participants p
   SET country_code = COALESCE(p.country_code, public.quiz_country_code(tn.country)),
       region       = COALESCE(p.region, public.quiz_region_for_country(
                                     public.quiz_country_code(tn.country)))
  FROM public.tenants tn
 WHERE tn.id::text = p.tenant_id
   AND (p.country_code IS NULL OR p.region IS NULL);

-- Existing tournaments keep their legacy format value; normalise the two
-- spellings the generators cannot dispatch on.
UPDATE public.quiz_tournaments
   SET format = public.quiz_normalize_format(format)
 WHERE format NOT IN ('knockout', 'round_robin', 'swiss', 'groups_playoffs');
