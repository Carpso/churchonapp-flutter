-- ============================================================================
-- quiz_tournament_formats_test.sql
--
-- Functional test for the international tournament engine (migration
-- 20261314). Runs against the LINKED database inside a transaction that
-- ROLLBACKs, so it never leaves data behind.
--
--   supabase db query --linked --file supabase/tests/quiz_tournament_formats_test.sql
--
-- The final result set is the assertion table: every `ok` must be true.
-- Lives in supabase/tests/ (NOT supabase/migrations/) so deploy.ps1 never runs it.
-- ============================================================================
BEGIN;

CREATE TEMP TABLE _a (name text, expected text, actual text, ok boolean) ON COMMIT DROP;

-- Fixed ids so the script is readable.
--   host church : Rock Of Ages Chapel Kabulonga (a7d7ef90-...)
--   host user   : its pastor
--   outsider    : Matero Pentecost pastor (60dbce8b-...)
-- All tournaments/participants created below are rolled back.

-- ── 1. Knockout (5 players -> size 8, 3 byes auto-advance) ─────────────────
INSERT INTO public.quiz_tournaments
  (id, host_tenant_id, host_user_id, title, format, event_kind, max_participants)
VALUES
  ('11111111-1111-1111-1111-111111111111', 'a7d7ef90-5555-4444-9999-d8c9735d4b53',
   '6fbd2f98-3520-480e-b35f-5e1ce39ed4b2', 'KO Test', 'knockout', 'individual', 32);

INSERT INTO public.quiz_tournament_participants
  (tournament_id, user_id, tenant_id, seed, country_code, region)
SELECT '11111111-1111-1111-1111-111111111111', u, 'a7d7ef90-5555-4444-9999-d8c9735d4b53',
       ord, 'ZM', 'Southern Africa'
FROM (VALUES
  ('446bd7c1-70d9-4bac-bca6-77e582e86c9d'::uuid, 1),
  ('18dbaf98-ff37-4a0d-8fd4-bf3d592c40da', 2),
  ('b8f624ca-d6ae-438f-a2d5-a49859c4904c', 3),
  ('c0f27bc3-3741-4a9a-8398-cfe10b21d9f6', 4),
  ('68ae4f09-84e1-47dc-84c1-8f6eee58db99', 5)
) AS v(u, ord);

SET LOCAL request.jwt.claims = '{"sub":"6fbd2f98-3520-480e-b35f-5e1ce39ed4b2","role":"authenticated"}';

SELECT public.generate_quiz_bracket('11111111-1111-1111-1111-111111111111');

INSERT INTO _a
SELECT 'ko_rounds', '3', count(DISTINCT round)::text, count(DISTINCT round) = 3
  FROM public.quiz_tournament_matches WHERE tournament_id = '11111111-1111-1111-1111-111111111111';

INSERT INTO _a
SELECT 'ko_round1_matches', '4', count(*)::text, count(*) = 4
  FROM public.quiz_tournament_matches
 WHERE tournament_id = '11111111-1111-1111-1111-111111111111' AND round = 1;

INSERT INTO _a
SELECT 'ko_byes', '3', count(*)::text,
       count(*) = 3
  FROM public.quiz_tournament_matches
 WHERE tournament_id = '11111111-1111-1111-1111-111111111111' AND round = 1
   AND (home_user_id IS NULL OR away_user_id IS NULL);

-- Seed 1 is a bye, so it must already occupy round 2 slot 1 home.
INSERT INTO _a
SELECT 'ko_bye_seed1_advanced', '446bd7c1-70d9-4bac-bca6-77e582e86c9d',
       home_user_id::text,
       home_user_id = '446bd7c1-70d9-4bac-bca6-77e582e86c9d'
  FROM public.quiz_tournament_matches
 WHERE tournament_id = '11111111-1111-1111-1111-111111111111' AND round = 2 AND slot = 1;

-- Play round 1 slot 2 (seed 4 vs seed 5) and check the winner fills round 2.
SELECT public.record_quiz_match_result(
  (SELECT id FROM public.quiz_tournament_matches
    WHERE tournament_id = '11111111-1111-1111-1111-111111111111' AND round = 1 AND slot = 2),
  10, 4);

INSERT INTO _a
SELECT 'ko_winner_advanced', 'true',
       (away_user_id IS NOT NULL)::text,
       away_user_id IS NOT NULL
  FROM public.quiz_tournament_matches
 WHERE tournament_id = '11111111-1111-1111-1111-111111111111' AND round = 2 AND slot = 1;

INSERT INTO _a
SELECT 'ko_round2_playable', 'pending', status, status = 'pending'
  FROM public.quiz_tournament_matches
 WHERE tournament_id = '11111111-1111-1111-1111-111111111111' AND round = 2 AND slot = 1;

INSERT INTO _a
SELECT 'ko_participant_win_recorded', '1', wins::text, wins = 1
  FROM public.quiz_tournament_participants
 WHERE tournament_id = '11111111-1111-1111-1111-111111111111'
   AND user_id = 'c0f27bc3-3741-4a9a-8398-cfe10b21d9f6';

-- ── 2. Round robin (5 players -> every pair once = 10 matches) ────────────
INSERT INTO public.quiz_tournaments
  (id, host_tenant_id, host_user_id, title, format, event_kind, max_participants)
VALUES
  ('22222222-2222-2222-2222-222222222222', 'a7d7ef90-5555-4444-9999-d8c9735d4b53',
   '6fbd2f98-3520-480e-b35f-5e1ce39ed4b2', 'RR Test', 'round_robin', 'individual', 32);

INSERT INTO public.quiz_tournament_participants
  (tournament_id, user_id, tenant_id, seed)
SELECT '22222222-2222-2222-2222-222222222222', u, 'a7d7ef90-5555-4444-9999-d8c9735d4b53',
       ord
FROM (VALUES
  ('446bd7c1-70d9-4bac-bca6-77e582e86c9d'::uuid, 1),
  ('18dbaf98-ff37-4a0d-8fd4-bf3d592c40da', 2),
  ('b8f624ca-d6ae-438f-a2d5-a49859c4904c', 3),
  ('c0f27bc3-3741-4a9a-8398-cfe10b21d9f6', 4),
  ('68ae4f09-84e1-47dc-84c1-8f6eee58db99', 5)
) AS v(u, ord);

SELECT public.generate_quiz_bracket('22222222-2222-2222-2222-222222222222');

INSERT INTO _a
SELECT 'rr_matches', '10', count(*)::text, count(*) = 10
  FROM public.quiz_tournament_matches
 WHERE tournament_id = '22222222-2222-2222-2222-222222222222';

INSERT INTO _a
SELECT 'rr_unique_pairs', '0', count(*)::text, count(*) = 0
  FROM (
    SELECT 1
      FROM public.quiz_tournament_matches
     WHERE tournament_id = '22222222-2222-2222-2222-222222222222'
     GROUP BY LEAST(home_user_id, away_user_id), GREATEST(home_user_id, away_user_id)
    HAVING count(*) > 1
  ) dup;

-- ── 3. Swiss (6 players, 3 rounds, no repeated pairing) ───────────────────
INSERT INTO public.quiz_tournaments
  (id, host_tenant_id, host_user_id, title, format, event_kind, max_participants, swiss_rounds)
VALUES
  ('33333333-3333-3333-3333-333333333333', 'a7d7ef90-5555-4444-9999-d8c9735d4b53',
   '6fbd2f98-3520-480e-b35f-5e1ce39ed4b2', 'Swiss Test', 'swiss', 'individual', 32, 3);

INSERT INTO public.quiz_tournament_participants
  (tournament_id, user_id, tenant_id, seed)
SELECT '33333333-3333-3333-3333-333333333333', u, 'a7d7ef90-5555-4444-9999-d8c9735d4b53',
       ord
FROM (VALUES
  ('446bd7c1-70d9-4bac-bca6-77e582e86c9d'::uuid, 1),
  ('18dbaf98-ff37-4a0d-8fd4-bf3d592c40da', 2),
  ('b8f624ca-d6ae-438f-a2d5-a49859c4904c', 3),
  ('c0f27bc3-3741-4a9a-8398-cfe10b21d9f6', 4),
  ('68ae4f09-84e1-47dc-84c1-8f6eee58db99', 5),
  ('631f28da-9c7f-4b1d-96bc-f299022b1740', 6)
) AS v(u, ord);

SELECT public.generate_quiz_bracket('33333333-3333-3333-3333-333333333333');

DO $$
DECLARE r record;
BEGIN
  FOR r IN SELECT id, slot FROM public.quiz_tournament_matches
            WHERE tournament_id = '33333333-3333-3333-3333-333333333333' AND round = 1
  LOOP
    PERFORM public.record_quiz_match_result(r.id, 10 - r.slot, r.slot);
  END LOOP;
END $$;

SELECT public.generate_next_quiz_round('33333333-3333-3333-3333-333333333333');

INSERT INTO _a
SELECT 'swiss_round2', '3', count(*)::text, count(*) = 3
  FROM public.quiz_tournament_matches
 WHERE tournament_id = '33333333-3333-3333-3333-333333333333' AND round = 2;

INSERT INTO _a
SELECT 'swiss_no_rematch', '0', count(*)::text, count(*) = 0
  FROM (
    SELECT 1
      FROM public.quiz_tournament_matches
     WHERE tournament_id = '33333333-3333-3333-3333-333333333333'
       AND home_user_id IS NOT NULL AND away_user_id IS NOT NULL
     GROUP BY LEAST(home_user_id, away_user_id), GREATEST(home_user_id, away_user_id)
    HAVING count(*) > 1
  ) dup;

-- ── 4. Groups + playoffs (6 players, 2 groups, top 2 advance) ─────────────
INSERT INTO public.quiz_tournaments
  (id, host_tenant_id, host_user_id, title, format, event_kind, max_participants,
   group_count, advance_per_group)
VALUES
  ('44444444-4444-4444-4444-444444444444', 'a7d7ef90-5555-4444-9999-d8c9735d4b53',
   '6fbd2f98-3520-480e-b35f-5e1ce39ed4b2', 'Groups Test', 'groups_playoffs',
   'individual', 32, 2, 2);

INSERT INTO public.quiz_tournament_participants
  (tournament_id, user_id, tenant_id, seed, country_code)
SELECT '44444444-4444-4444-4444-444444444444', u, 'a7d7ef90-5555-4444-9999-d8c9735d4b53',
       ord, c
FROM (VALUES
  ('446bd7c1-70d9-4bac-bca6-77e582e86c9d'::uuid, 'ZM', 1),
  ('18dbaf98-ff37-4a0d-8fd4-bf3d592c40da', 'ZM', 2),
  ('b8f624ca-d6ae-438f-a2d5-a49859c4904c', 'ZW', 3),
  ('c0f27bc3-3741-4a9a-8398-cfe10b21d9f6', 'ZM', 4),
  ('68ae4f09-84e1-47dc-84c1-8f6eee58db99', 'ZW', 5),
  ('631f28da-9c7f-4b1d-96bc-f299022b1740', 'ZM', 6)
) AS v(u, c, ord);

SELECT public.generate_quiz_bracket('44444444-4444-4444-4444-444444444444');

INSERT INTO _a
SELECT 'groups_even_split', '2', count(DISTINCT group_label)::text,
       count(DISTINCT group_label) = 2
  FROM public.quiz_tournament_participants
 WHERE tournament_id = '44444444-4444-4444-4444-444444444444';

INSERT INTO _a
SELECT 'groups_3_per_group', '3', min(c)::text || '..' || max(c)::text,
       min(c) >= 3 AND max(c) >= 3
  FROM (
    SELECT count(*) c FROM public.quiz_tournament_participants
     WHERE tournament_id = '44444444-4444-4444-4444-444444444444'
     GROUP BY group_label
  ) g;

INSERT INTO _a
SELECT 'groups_match_count', '6', count(*)::text, count(*) = 6
  FROM public.quiz_tournament_matches
 WHERE tournament_id = '44444444-4444-4444-4444-444444444444' AND stage = 'group';

-- Complete every group match, then advance.
DO $$
DECLARE r record; n int := 0;
BEGIN
  FOR r IN SELECT id FROM public.quiz_tournament_matches
            WHERE tournament_id = '44444444-4444-4444-4444-444444444444'
              AND stage = 'group' AND status = 'pending'
  LOOP
    n := n + 1;
    PERFORM public.record_quiz_match_result(r.id, 10, 10 - n);
  END LOOP;
END $$;

SELECT public.advance_quiz_group_stage('44444444-4444-4444-4444-444444444444');

INSERT INTO _a
SELECT 'groups_playoff_created', 'true',
       (count(*) > 0)::text,
       count(*) > 0
  FROM public.quiz_tournament_matches
 WHERE tournament_id = '44444444-4444-4444-4444-444444444444' AND stage = 'playoff';

INSERT INTO _a
SELECT 'groups_qualifiers', '2', count(*)::text, count(*) = 2
  FROM public.quiz_tournament_matches
 WHERE tournament_id = '44444444-4444-4444-4444-444444444444'
   AND stage = 'playoff' AND round = 1;

-- ── 5. Cross-tenant match (two churches in one bracket slot) ───────────────
INSERT INTO public.quiz_tournaments
  (id, host_tenant_id, host_user_id, title, format, event_kind, max_participants)
VALUES
  ('55555555-5555-5555-5555-555555555555', 'a7d7ef90-5555-4444-9999-d8c9735d4b53',
   '6fbd2f98-3520-480e-b35f-5e1ce39ed4b2', 'Intl Test', 'knockout', 'individual', 32);

INSERT INTO public.quiz_tournament_participants
  (tournament_id, user_id, tenant_id, seed, country_code)
VALUES
  ('55555555-5555-5555-5555-555555555555', '446bd7c1-70d9-4bac-bca6-77e582e86c9d',
   'a7d7ef90-5555-4444-9999-d8c9735d4b53', 1, 'ZM'),
  ('55555555-5555-5555-5555-555555555555', '60dbce8b-3872-4dab-baab-769d9de5f65e',
   'c882e91e-ca67-4163-9f07-5aa83ab1d470', 2, 'ZM');

SELECT public.generate_quiz_bracket('55555555-5555-5555-5555-555555555555');

SELECT public.start_bracket_match(
  (SELECT id FROM public.quiz_tournament_matches
    WHERE tournament_id = '55555555-5555-5555-5555-555555555555' AND round = 1 AND slot = 1));

INSERT INTO _a
SELECT 'cross_tenant_flagged', 'true', is_cross_tenant::text, is_cross_tenant
  FROM public.quiz_tournament_matches
 WHERE tournament_id = '55555555-5555-5555-5555-555555555555' AND round = 1 AND slot = 1;

INSERT INTO _a
SELECT 'cross_tenant_both_churches', '2', count(DISTINCT tid)::text, count(DISTINCT tid) = 2
  FROM (
    SELECT home_tenant_id tid FROM public.quiz_tournament_matches
     WHERE tournament_id = '55555555-5555-5555-5555-555555555555' AND round = 1 AND slot = 1
    UNION ALL
    SELECT away_tenant_id FROM public.quiz_tournament_matches
     WHERE tournament_id = '55555555-5555-5555-5555-555555555555' AND round = 1 AND slot = 1
  ) x WHERE tid IS NOT NULL;

INSERT INTO _a
SELECT 'pvp_cross_tenant', 'true', COALESCE(pm.cross_tenant, false)::text,
       COALESCE(pm.cross_tenant, false)
  FROM public.pvp_matches pm
  JOIN public.quiz_tournament_matches m ON m.match_id = pm.id
 WHERE m.tournament_id = '55555555-5555-5555-5555-555555555555';

-- ── 6. Standings + verified record ────────────────────────────────────────
INSERT INTO _a
SELECT 'standings_rows', '5', count(*)::text, count(*) = 5
  FROM public.get_quiz_tournament_standings('11111111-1111-1111-1111-111111111111');

INSERT INTO _a
SELECT 'standings_rank1', 'true',
       (SELECT rank || '/' || wins FROM public.get_quiz_tournament_standings('11111111-1111-1111-1111-111111111111') WHERE rank = 1),
       (SELECT wins FROM public.get_quiz_tournament_standings('11111111-1111-1111-1111-111111111111') WHERE rank = 1)
         = (SELECT max(wins) FROM public.get_quiz_tournament_standings('11111111-1111-1111-1111-111111111111'));

INSERT INTO _a
SELECT 'player_record_wins', '1',
       (public.get_quiz_player_record('c0f27bc3-3741-4a9a-8398-cfe10b21d9f6') ->> 'wins'),
       (public.get_quiz_player_record('c0f27bc3-3741-4a9a-8398-cfe10b21d9f6') ->> 'wins')::int >= 1;

SELECT public.verify_quiz_participant(
  (SELECT id FROM public.quiz_tournament_participants
    WHERE tournament_id = '11111111-1111-1111-1111-111111111111'
      AND user_id = 'c0f27bc3-3741-4a9a-8398-cfe10b21d9f6'), true);

INSERT INTO _a
SELECT 'verify_stamped', 'true', verified::text, verified
  FROM public.quiz_tournament_participants
 WHERE tournament_id = '11111111-1111-1111-1111-111111111111'
   AND user_id = 'c0f27bc3-3741-4a9a-8398-cfe10b21d9f6';

-- ── 7. Host configuration (what the client calls after create) ────────────
INSERT INTO public.quiz_tournaments
  (id, host_tenant_id, host_user_id, title, status)
VALUES
  ('66666666-6666-6666-6666-666666666666', 'a7d7ef90-5555-4444-9999-d8c9735d4b53',
   '6fbd2f98-3520-480e-b35f-5e1ce39ed4b2', 'Config Test', 'draft');

SELECT public.set_quiz_tournament_config(
  '66666666-6666-6666-6666-666666666666',
  p_format := 'swiss', p_division := 'junior', p_swiss_rounds := 7);

INSERT INTO _a
SELECT 'config_format_normalised', 'swiss', format, format = 'swiss'
  FROM public.quiz_tournaments WHERE id = '66666666-6666-6666-6666-666666666666';

INSERT INTO _a
SELECT 'config_country_from_church', 'ZM', country_code, country_code = 'ZM'
  FROM public.quiz_tournaments WHERE id = '66666666-6666-6666-6666-666666666666';

INSERT INTO _a
SELECT 'config_region', 'Southern Africa', region, region = 'Southern Africa'
  FROM public.quiz_tournaments WHERE id = '66666666-6666-6666-6666-666666666666';

INSERT INTO _a
SELECT 'config_division_and_rounds', 'junior/7',
       division || '/' || swiss_rounds::text,
       division = 'junior' AND swiss_rounds = 7
  FROM public.quiz_tournaments WHERE id = '66666666-6666-6666-6666-666666666666';

-- ── 8. Team vs team (Church A team vs Church B team) ─────────────────────
INSERT INTO public.quiz_tournaments
  (id, host_tenant_id, host_user_id, title, format, event_kind,
   max_participants, team_size, visibility)
VALUES
  ('77777777-7777-7777-7777-777777777777', 'a7d7ef90-5555-4444-9999-d8c9735d4b53',
   '6fbd2f98-3520-480e-b35f-5e1ce39ed4b2', 'Team Cup', 'knockout', 'team', 8, 6,
   'public');

-- Church A's team (Rock Of Ages): captain + 3 members = 4.
SELECT public.create_quiz_team('77777777-7777-7777-7777-777777777777', 'Rock A',
                               '446bd7c1-70d9-4bac-bca6-77e582e86c9d');
-- A member joins as HIMSELF (join_quiz_team always joins the caller).
SET LOCAL request.jwt.claims = '{"sub":"18dbaf98-ff37-4a0d-8fd4-bf3d592c40da","role":"authenticated"}';
SELECT public.join_quiz_team((SELECT id FROM public.quiz_tournament_teams
                               WHERE tournament_id = '77777777-7777-7777-7777-777777777777'
                                 AND name = 'Rock A'));
SET LOCAL request.jwt.claims = '{"sub":"b8f624ca-d6ae-438f-a2d5-a49859c4904c","role":"authenticated"}';
SELECT public.join_quiz_team((SELECT id FROM public.quiz_tournament_teams
                               WHERE tournament_id = '77777777-7777-7777-7777-777777777777'
                                 AND name = 'Rock A'));
SET LOCAL request.jwt.claims = '{"sub":"c0f27bc3-3741-4a9a-8398-cfe10b21d9f6","role":"authenticated"}';
SELECT public.join_quiz_team((SELECT id FROM public.quiz_tournament_teams
                               WHERE tournament_id = '77777777-7777-7777-7777-777777777777'
                                 AND name = 'Rock A'));

-- Church B's team (Matero Pentecost): captain + 3 members from other churches.
SET LOCAL request.jwt.claims = '{"sub":"6fbd2f98-3520-480e-b35f-5e1ce39ed4b2","role":"authenticated"}';
SELECT public.create_quiz_team('77777777-7777-7777-7777-777777777777', 'Matero B',
                               '60dbce8b-3872-4dab-baab-769d9de5f65e');
SET LOCAL request.jwt.claims = '{"sub":"92077754-7525-4956-bf89-1e819f8db375","role":"authenticated"}';
SELECT public.join_quiz_team((SELECT id FROM public.quiz_tournament_teams
                               WHERE tournament_id = '77777777-7777-7777-7777-777777777777'
                                 AND name = 'Matero B'));
SET LOCAL request.jwt.claims = '{"sub":"1b21ffa9-82b0-4691-98dd-42fd53c2e8c1","role":"authenticated"}';
SELECT public.join_quiz_team((SELECT id FROM public.quiz_tournament_teams
                               WHERE tournament_id = '77777777-7777-7777-7777-777777777777'
                                 AND name = 'Matero B'));
SET LOCAL request.jwt.claims = '{"sub":"45aff76a-0a0a-48b9-ba25-2a9086315f4e","role":"authenticated"}';
SELECT public.join_quiz_team((SELECT id FROM public.quiz_tournament_teams
                               WHERE tournament_id = '77777777-7777-7777-7777-777777777777'
                                 AND name = 'Matero B'));

-- Back to the host for hosting actions.
SET LOCAL request.jwt.claims = '{"sub":"6fbd2f98-3520-480e-b35f-5e1ce39ed4b2","role":"authenticated"}';

INSERT INTO _a
SELECT 'team_two_churches', '2', count(DISTINCT tenant_id)::text,
       count(DISTINCT tenant_id) = 2
  FROM public.quiz_tournament_teams
 WHERE tournament_id = '77777777-7777-7777-7777-777777777777';

SELECT public.generate_quiz_bracket('77777777-7777-7777-7777-777777777777');

INSERT INTO _a
SELECT 'team_bracket_pairing', 'true',
       (home_team_id IS NOT NULL AND away_team_id IS NOT NULL)::text,
       home_team_id IS NOT NULL AND away_team_id IS NOT NULL
  FROM public.quiz_tournament_matches
 WHERE tournament_id = '77777777-7777-7777-7777-777777777777' AND round = 1 AND slot = 1;

SELECT public.start_bracket_match(
  (SELECT id FROM public.quiz_tournament_matches
    WHERE tournament_id = '77777777-7777-7777-7777-777777777777' AND round = 1 AND slot = 1));

INSERT INTO _a
SELECT 'team_legs_created', '4', count(*)::text, count(*) = 4
  FROM public.quiz_tournament_match_legs l
  JOIN public.quiz_tournament_matches m ON m.id = l.match_id
 WHERE m.tournament_id = '77777777-7777-7777-7777-777777777777';

INSERT INTO _a
SELECT 'team_legs_cross_church', '4', count(*)::text,
       bool_and(pm.cross_tenant) AND count(*) = 4
  FROM public.quiz_tournament_match_legs l
  JOIN public.quiz_tournament_matches m ON m.id = l.match_id
  JOIN public.pvp_matches pm ON pm.id = l.pvp_match_id
 WHERE m.tournament_id = '77777777-7777-7777-7777-777777777777';

-- Leg 1 played in the arena: 10 - 5.
UPDATE public.pvp_matches pm
   SET status = 'completed', player1_score = 10, player2_score = 5
  FROM public.quiz_tournament_match_legs l
  JOIN public.quiz_tournament_matches m ON m.id = l.match_id
 WHERE pm.id = l.pvp_match_id
   AND m.tournament_id = '77777777-7777-7777-7777-777777777777'
   AND l.leg_no = 1;

INSERT INTO _a
SELECT 'team_leg1_recorded', '10-5', l.home_score || '-' || l.away_score,
       l.home_score = 10 AND l.away_score = 5
  FROM public.quiz_tournament_match_legs l
  JOIN public.quiz_tournament_matches m ON m.id = l.match_id
 WHERE m.tournament_id = '77777777-7777-7777-7777-777777777777' AND l.leg_no = 1;

INSERT INTO _a
SELECT 'team_fixture_open_after_leg1', 'playing', status, status = 'playing'
  FROM public.quiz_tournament_matches
 WHERE tournament_id = '77777777-7777-7777-7777-777777777777' AND round = 1 AND slot = 1;

-- Legs 2-4 played in the arena (7-8, 6-6, 9-2).
DO $$
DECLARE
  r   record;
  hs  int[] := ARRAY[7, 6, 9];
  as_ int[] := ARRAY[8, 6, 2];
  i   int := 0;
BEGIN
  FOR r IN
    SELECT l.pvp_match_id
      FROM public.quiz_tournament_match_legs l
      JOIN public.quiz_tournament_matches m ON m.id = l.match_id
     WHERE m.tournament_id = '77777777-7777-7777-7777-777777777777'
       AND l.leg_no > 1
     ORDER BY l.leg_no
  LOOP
    i := i + 1;
    UPDATE public.pvp_matches
       SET status = 'completed', player1_score = hs[i], player2_score = as_[i]
     WHERE id = r.pvp_match_id;
  END LOOP;
END $$;

INSERT INTO _a
SELECT 'team_aggregate', '32-21', home_score || '-' || away_score,
       home_score = 32 AND away_score = 21
  FROM public.quiz_tournament_matches
 WHERE tournament_id = '77777777-7777-7777-7777-777777777777' AND round = 1 AND slot = 1;

INSERT INTO _a
SELECT 'team_fixture_completed', 'completed', status, status = 'completed'
  FROM public.quiz_tournament_matches
 WHERE tournament_id = '77777777-7777-7777-7777-777777777777' AND round = 1 AND slot = 1;

INSERT INTO _a
SELECT 'team_winner', '446bd7c1-70d9-4bac-bca6-77e582e86c9d',
       winner_user_id::text,
       winner_user_id = '446bd7c1-70d9-4bac-bca6-77e582e86c9d'
  FROM public.quiz_tournament_matches
 WHERE tournament_id = '77777777-7777-7777-7777-777777777777' AND round = 1 AND slot = 1;

INSERT INTO _a
SELECT 'team_a_record', '1-0', wins || '-' || losses, wins = 1 AND losses = 0
  FROM public.get_quiz_team_standings('77777777-7777-7777-7777-777777777777')
 WHERE team_name = 'Rock A';

INSERT INTO _a
SELECT 'team_b_record', '0-1', wins || '-' || losses, wins = 0 AND losses = 1
  FROM public.get_quiz_team_standings('77777777-7777-7777-7777-777777777777')
 WHERE team_name = 'Matero B';

INSERT INTO _a
SELECT 'team_roster_rows', '8', count(*)::text, count(*) = 8
  FROM public.get_quiz_team_rosters('77777777-7777-7777-7777-777777777777');

SELECT name, ok, expected, actual FROM _a ORDER BY name;

ROLLBACK;
