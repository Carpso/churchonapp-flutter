-- ============================================================================
-- 20261271_streaming_usage_limit.sql
--
-- get_streaming_usage() reported a weekly limit that did not match the one
-- actually enforced. It read `churches.subscription_status = 'paid'` (a value
-- the column's CHECK constraint forbids, and it looked the church up by id while
-- callers pass the tenancy id), so the limit was 120 for everyone - while
-- checkStreamGate() enforces church_stream_config.max_minutes_per_week (480).
-- The studio meter and the admin dashboard therefore showed a cap that did not
-- exist. The limit now comes from the same config the gate uses.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.get_streaming_usage(p_church_id uuid)
RETURNS TABLE(minutes_used bigint, minutes_limit bigint, minutes_remaining bigint, can_stream boolean, week_start date)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_week_start DATE := date_trunc('week', now())::date;
  v_used BIGINT;
  v_limit BIGINT;
  v_uid UUID := auth.uid();
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  IF NOT (
    is_admin_or_employee()
    OR EXISTS (
      SELECT 1 FROM public.profiles
       WHERE id = v_uid AND tenant_id = p_church_id::text
    )
  ) THEN
    RAISE EXCEPTION 'Not authorized';
  END IF;

  SELECT COALESCE(SUM(su.minutes_used), 0) INTO v_used
    FROM streaming_usage su
   WHERE su.church_id = p_church_id AND su.week_start = v_week_start;

  -- Same source as checkStreamGate(): the church's stream config.
  SELECT COALESCE(max_minutes_per_week, 120) INTO v_limit
    FROM church_stream_config WHERE church_id = p_church_id;
  v_limit := COALESCE(v_limit, 120);

  RETURN QUERY SELECT
    v_used,
    v_limit,
    GREATEST(v_limit - v_used, 0),
    (v_used < v_limit),
    v_week_start;
END;
$$;
