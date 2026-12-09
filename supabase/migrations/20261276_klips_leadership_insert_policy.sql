-- ============================================================================
-- 20261276_klips_leadership_insert_policy.sql
--
-- The app states Klips are for church leaders (the Create Klip screen refuses
-- everyone else and the empty state says "Church leaders can upload
-- short-form videos"), and `Church leaders can create klips` enforces it.
-- But two older permissive INSERT policies were never dropped:
--
--   * "Authenticated users can create klips"  WITH CHECK (auth.uid() = user_id)
--   * "Users can create klips"                WITH CHECK (auth.uid() = user_id
--                                                        OR user_id IS NULL)
--
-- Permissive policies are OR'd, so ANY signed-in member could post a Klip
-- (or one with a NULL author) through the API, bypassing the stated rule.
-- Dropping them leaves the leadership policy as the single gate.
-- ============================================================================

DROP POLICY IF EXISTS "Authenticated users can create klips" ON public.klips;
DROP POLICY IF EXISTS "Users can create klips" ON public.klips;
