-- ============================================================================
-- 20261295_streaming_plan_allowances.sql
--
-- Streaming allowance follows the CHURCH'S SUBSCRIPTION PLAN, not a per-church
-- "buy minutes" pool.
--
--   silver  = trial grant only (60 min, platform_settings.streaming_trial_minutes)
--   gold    = paid plan: streaming_gold_minutes_per_week (default 900 / week)
--   platinum= paid plan: streaming_platinum_minutes_per_week (default 3000 / week)
--
-- How Cloudflare Stream scales for a multi-tenant church app:
--   * Every church is one Cloudflare Stream live input on the platform account.
--     Ingress/encoding is free; delivery is metered per 1,000 minutes watched
--     and STORAGE is prepaid. Total CF usage therefore grows with TOTAL tenant
--     streaming (more churches on Gold/Platinum = more minutes = more usage),
--     which is billed at the PLATFORM level, not sold to tenants as minutes.
--   * Recordings are archived to R2 (choa-sermons-vault) and the CF copy is
--     deleted, so Stream storage stays close to zero: only live delivery is
--     metered. R2 is the long-term media store; Stream is the live pipe.
--   * The per-church weekly allowance is derived here from the plan so a
--     tenant that upgrades to Gold/Platinum simply streams more (no minute
--     purchase flow). COA can still pin an explicit override per church
--     (`plan_managed = false`, `set_streaming_plan`) or grant trial top-ups
--     (`grant_streaming_minutes`, ledgered).
-- ============================================================================

-- 1. Which source owns the allowance: the plan (default) or an explicit pin
ALTER TABLE public.church_stream_config
  ADD COLUMN IF NOT EXISTS plan_managed boolean NOT NULL DEFAULT true;

-- 2. Remote-configurable per-plan allowances (seeded once; editable in the
--    Subscription Pricing admin screen, ON CONFLICT keeps tuned values)
INSERT INTO public.platform_settings (key, value) VALUES
  ('streaming_silver_minutes_per_week', '0'),
  ('streaming_gold_minutes_per_week', '900'),
  ('streaming_platinum_minutes_per_week', '3000'),
  ('streaming_silver_max_viewers', '100'),
  ('streaming_gold_max_viewers', '1000'),
  ('streaming_platinum_max_viewers', '5000'),
  ('streaming_silver_retention_days', '7'),
  ('streaming_gold_retention_days', '90'),
  ('streaming_platinum_retention_days', '180'),
  ('streaming_silver_max_quality', '360'),
  ('streaming_gold_max_quality', '720'),
  ('streaming_platinum_max_quality', '1080')
ON CONFLICT (key) DO NOTHING;

-- 3. Typed platform_settings readers (never throw on a hand-edited value)
CREATE OR REPLACE FUNCTION private.stream_setting_int(p_key text, p_default integer)
RETURNS integer
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $fn$
  SELECT COALESCE(
    (SELECT CASE WHEN btrim(value) ~ '^-?[0-9]+$' THEN btrim(value)::integer END
       FROM public.platform_settings
      WHERE key = p_key
      LIMIT 1),
    p_default);
$fn$;

CREATE OR REPLACE FUNCTION private.stream_setting_numeric(p_key text, p_default numeric)
RETURNS numeric
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $fn$
  SELECT COALESCE(
    (SELECT CASE WHEN btrim(value) ~ '^-?[0-9]+(\.[0-9]+)?$' THEN btrim(value)::numeric END
       FROM public.platform_settings
      WHERE key = p_key
      LIMIT 1),
    p_default);
$fn$;

REVOKE ALL ON FUNCTION private.stream_setting_int(text, integer) FROM PUBLIC;
REVOKE ALL ON FUNCTION private.stream_setting_int(text, integer) FROM anon, authenticated;
GRANT EXECUTE ON FUNCTION private.stream_setting_int(text, integer) TO service_role;
REVOKE ALL ON FUNCTION private.stream_setting_numeric(text, numeric) FROM PUBLIC;
REVOKE ALL ON FUNCTION private.stream_setting_numeric(text, numeric) FROM anon, authenticated;
GRANT EXECUTE ON FUNCTION private.stream_setting_numeric(text, numeric) TO service_role;

-- 4. Plan -> allowance. Reads the church's plan from `churches` (tenancy id
--    or churches.id both resolve). A paid plan lapses only after its billed
--    window (+7 days renewal grace); NULL subscription_ends_at = managed.
CREATE OR REPLACE FUNCTION private.stream_plan_allowance(p_tenancy uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $fn$
DECLARE
  v_billed    text := 'silver';
  v_plan      text;
  v_ends      timestamptz;
  v_active    boolean;
  v_paid      boolean;
  v_weekly    integer;
  v_viewers   integer;
  v_retention integer;
  v_quality   integer;
BEGIN
  SELECT lower(COALESCE(NULLIF(btrim(c.plan), ''), 'silver')),
         c.subscription_ends_at
    INTO v_billed, v_ends
    FROM public.churches c
   WHERE c.tenant_id = p_tenancy OR c.id = p_tenancy
   ORDER BY (c.tenant_id = p_tenancy) DESC
   LIMIT 1;

  IF v_billed NOT IN ('silver', 'gold', 'platinum') THEN
    v_billed := 'silver';
  END IF;

  v_active := (v_ends IS NULL OR v_ends >= now() - interval '7 days');
  v_paid := v_billed IN ('gold', 'platinum') AND v_active;
  v_plan := CASE WHEN v_paid THEN v_billed ELSE 'silver' END;

  v_weekly := private.stream_setting_int(
    'streaming_' || v_plan || '_minutes_per_week',
    CASE v_plan WHEN 'platinum' THEN 3000 WHEN 'gold' THEN 900 ELSE 0 END);
  v_viewers := private.stream_setting_int(
    'streaming_' || v_plan || '_max_viewers',
    CASE v_plan WHEN 'platinum' THEN 5000 WHEN 'gold' THEN 1000 ELSE 100 END);
  v_retention := private.stream_setting_int(
    'streaming_' || v_plan || '_retention_days',
    CASE v_plan WHEN 'platinum' THEN 180 WHEN 'gold' THEN 90 ELSE 7 END);
  v_quality := private.stream_setting_int(
    'streaming_' || v_plan || '_max_quality',
    CASE v_plan WHEN 'platinum' THEN 1080 WHEN 'gold' THEN 720 ELSE 360 END);

  RETURN jsonb_build_object(
    'plan', v_plan,
    'billed_plan', v_billed,
    'plan_active', v_active,
    'is_paid', v_paid,
    'weekly_minutes', GREATEST(0, LEAST(10080, v_weekly)),
    'max_viewers', GREATEST(0, LEAST(100000, v_viewers)),
    'retention_days', GREATEST(1, LEAST(365, v_retention)),
    'max_quality', CASE WHEN v_quality IN (360, 480, 720, 1080) THEN v_quality ELSE 360 END);
END;
$fn$;

REVOKE ALL ON FUNCTION private.stream_plan_allowance(uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION private.stream_plan_allowance(uuid) FROM anon, authenticated;
GRANT EXECUTE ON FUNCTION private.stream_plan_allowance(uuid) TO service_role;

-- 5. Central entitlement resolver: plan allowance + trial/bonus + weekly use.
--    Every gate and RPC reads THIS, so the plan is authoritative everywhere.
CREATE OR REPLACE FUNCTION private.stream_entitlement_core(p_church_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $fn$
DECLARE
  v_tenancy    uuid;
  c            public.church_stream_config%ROWTYPE;
  v_plan       jsonb;
  v_bonus      integer;
  v_effective  integer;
  v_week_use   integer := 0;
  v_is_paid    boolean;
  v_weekly_max integer;
  v_viewers    integer;
  v_retention  integer;
  v_quality    integer;
  v_plan_label text;
  v_source     text;
  v_can_stream boolean;
BEGIN
  v_tenancy := private.resolve_stream_tenancy_id(p_church_id);
  IF v_tenancy IS NULL THEN RETURN NULL; END IF;
  v_tenancy := private.ensure_stream_config(v_tenancy);
  SELECT * INTO c FROM public.church_stream_config WHERE church_id = v_tenancy;
  IF NOT FOUND THEN RETURN NULL; END IF;

  v_plan := private.stream_plan_allowance(v_tenancy);

  IF COALESCE(c.plan_managed, true) THEN
    v_is_paid    := COALESCE((v_plan->>'is_paid')::boolean, false);
    v_weekly_max := COALESCE((v_plan->>'weekly_minutes')::int, 0);
    v_viewers    := COALESCE((v_plan->>'max_viewers')::int, 0);
    v_retention  := COALESCE((v_plan->>'retention_days')::int, 7);
    v_quality    := COALESCE((v_plan->>'max_quality')::int, 360);
    v_plan_label := v_plan->>'plan';
    v_source     := 'plan';
  ELSE
    v_is_paid    := COALESCE(c.is_paid, false);
    v_weekly_max := COALESCE(c.max_minutes_per_week, 0);
    v_viewers    := COALESCE(c.max_viewers, 0);
    v_retention  := COALESCE(c.retention_days, 7);
    v_quality    := COALESCE(c.max_quality, 360);
    v_plan_label := 'custom';
    v_source     := 'config';
  END IF;

  v_bonus := COALESCE(c.bonus_minutes, 0);
  v_effective := GREATEST(0, COALESCE(c.trial_minutes_total, 0) + v_bonus);

  SELECT COALESCE(SUM(minutes_used), 0)::int INTO v_week_use
    FROM public.streaming_usage
   WHERE church_id = v_tenancy
     AND week_start = date_trunc('week', now())::date;

  v_can_stream := CASE
    WHEN v_is_paid THEN (v_weekly_max = 0 OR v_week_use < v_weekly_max)
    ELSE COALESCE(c.trial_minutes_used, 0) < v_effective
  END;

  RETURN jsonb_build_object(
    'configured', true,
    'church_id', v_tenancy,
    'is_paid', v_is_paid,
    'plan', v_plan_label,
    'billed_plan', v_plan->>'billed_plan',
    'plan_active', COALESCE((v_plan->>'plan_active')::boolean, true),
    'plan_managed', COALESCE(c.plan_managed, true),
    'allowance_source', v_source,
    'trial_total', COALESCE(c.trial_minutes_total, 0),
    'bonus_minutes', v_bonus,
    'trial_total_effective', v_effective,
    'trial_used', COALESCE(c.trial_minutes_used, 0),
    'trial_remaining', GREATEST(0, v_effective - COALESCE(c.trial_minutes_used, 0)),
    'can_stream', v_can_stream,
    'can_upload', v_is_paid OR COALESCE(c.trial_minutes_used, 0) < v_effective,
    'can_hd', v_is_paid,
    'weekly_used', v_week_use,
    'weekly_max', v_weekly_max,
    'weekly_remaining', CASE WHEN v_is_paid AND v_weekly_max > 0
                             THEN GREATEST(0, v_weekly_max - v_week_use)
                             ELSE NULL END,
    'max_viewers', v_viewers,
    'retention_days', v_retention,
    'max_quality', v_quality,
    'unlimited_weekly', v_is_paid AND v_weekly_max = 0);
END;
$fn$;

REVOKE ALL ON FUNCTION private.stream_entitlement_core(uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION private.stream_entitlement_core(uuid) FROM anon, authenticated;
GRANT EXECUTE ON FUNCTION private.stream_entitlement_core(uuid) TO service_role;

-- 6. Public entitlement RPC (same signature, plan-aware payload + scope check)
CREATE OR REPLACE FUNCTION public.get_streaming_entitlement(p_church_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $fn$
DECLARE
  v_caller  text;
  v_tenancy uuid;
  v_core    jsonb;
BEGIN
  v_tenancy := private.resolve_stream_tenancy_id(p_church_id);

  IF auth.uid() IS NOT NULL AND NOT COALESCE(public.is_platform_staff(), false) THEN
    SELECT p.tenant_id INTO v_caller FROM public.profiles p WHERE p.id = auth.uid();
    IF v_caller IS NULL
       OR NOT (
         v_caller = p_church_id::text
         OR (v_tenancy IS NOT NULL AND v_caller = v_tenancy::text)
       ) THEN
      RAISE EXCEPTION 'not_your_church';
    END IF;
  END IF;

  v_core := private.stream_entitlement_core(p_church_id);
  IF v_core IS NULL THEN
    RETURN jsonb_build_object(
      'configured', false, 'is_paid', false,
      'plan', 'silver', 'billed_plan', 'silver', 'plan_active', false,
      'plan_managed', true, 'allowance_source', 'plan',
      'trial_total', 0, 'trial_used', 0, 'trial_remaining', 0,
      'bonus_minutes', 0, 'trial_total_effective', 0,
      'can_stream', false, 'can_upload', false, 'can_hd', false,
      'weekly_used', 0, 'weekly_max', 0, 'weekly_remaining', 0,
      'max_viewers', 0, 'retention_days', 7, 'max_quality', 360,
      'unlimited_weekly', false,
      'church_id', v_tenancy);
  END IF;
  RETURN v_core;
END;
$fn$;

REVOKE EXECUTE ON FUNCTION public.get_streaming_entitlement(uuid) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION public.get_streaming_entitlement(uuid) FROM anon;
GRANT EXECUTE ON FUNCTION public.get_streaming_entitlement(uuid) TO authenticated, service_role;

-- 7. Stream-creation gate -> central resolver
CREATE OR REPLACE FUNCTION private.gate_stream_creation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $fn$
DECLARE
  v_core jsonb;
BEGIN
  IF auth.uid() IS NULL THEN RETURN NEW; END IF;
  IF NEW.status NOT IN ('live', 'scheduled') THEN RETURN NEW; END IF;
  IF COALESCE(public.is_platform_staff(), false) THEN RETURN NEW; END IF;

  IF private.resolve_stream_tenancy_id(NEW.church_id) IS NULL THEN
    RAISE EXCEPTION 'church_not_found';
  END IF;

  v_core := private.stream_entitlement_core(NEW.church_id);
  IF v_core IS NULL THEN
    RAISE EXCEPTION 'streaming_not_configured';
  END IF;

  IF NOT COALESCE((v_core->>'can_stream')::boolean, false) THEN
    IF COALESCE((v_core->>'is_paid')::boolean, false) THEN
      RAISE EXCEPTION 'weekly_minutes_exhausted';
    ELSE
      RAISE EXCEPTION 'trial_minutes_exhausted';
    END IF;
  END IF;
  RETURN NEW;
END;
$fn$;

-- 8. Replay-upload gate -> central resolver (broadcast-exemption preserved)
CREATE OR REPLACE FUNCTION private.gate_recording_upload()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $fn$
DECLARE
  v_tenancy uuid;
  v_core    jsonb;
BEGIN
  IF auth.uid() IS NULL THEN RETURN NEW; END IF;
  IF COALESCE(public.is_platform_staff(), false) THEN RETURN NEW; END IF;

  -- Only gate the moment a recording URL is FIRST attached.
  IF NEW.archive_url IS NULL OR btrim(NEW.archive_url) = '' THEN
    RETURN NEW;
  END IF;
  IF TG_OP = 'UPDATE' THEN
    IF NEW.archive_url IS NOT DISTINCT FROM OLD.archive_url THEN
      RETURN NEW;
    END IF;
  END IF;

  -- A stream that actually broadcast already drew its minutes down: its
  -- replay must always be publishable.
  IF COALESCE(NEW.minutes_consumed, false) OR NEW.broadcast_started_at IS NOT NULL THEN
    RETURN NEW;
  END IF;

  v_tenancy := private.resolve_stream_tenancy_id(NEW.church_id);
  IF v_tenancy IS NULL THEN RETURN NEW; END IF;

  v_core := private.stream_entitlement_core(v_tenancy);
  IF v_core IS NULL THEN RETURN NEW; END IF;

  IF NOT COALESCE((v_core->>'is_paid')::boolean, false)
     AND NOT COALESCE((v_core->>'can_upload')::boolean, true) THEN
    RAISE EXCEPTION 'upload_requires_plan';
  END IF;
  RETURN NEW;
END;
$fn$;

-- 9. Weekly usage RPC -> same effective limit the gate enforces.
--    Paid plans: this week's minutes vs the plan allowance.
--    Trial plan: trial+bonus minutes used vs the grant.
CREATE OR REPLACE FUNCTION public.get_streaming_usage(p_church_id uuid)
RETURNS TABLE(minutes_used bigint, minutes_limit bigint, minutes_remaining bigint, can_stream boolean, week_start date)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $fn$
DECLARE
  v_week_start DATE := date_trunc('week', now())::date;
  v_used BIGINT := 0;
  v_limit BIGINT := 0;
  v_can BOOLEAN := false;
  v_uid UUID := auth.uid();
  v_tenancy uuid;
  v_core jsonb;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;

  v_tenancy := COALESCE(private.resolve_stream_tenancy_id(p_church_id), p_church_id);

  IF NOT (
    is_admin_or_employee()
    OR EXISTS (
      SELECT 1 FROM public.profiles
       WHERE id = v_uid
         AND (tenant_id = p_church_id::text OR tenant_id = v_tenancy::text)
    )
  ) THEN
    RAISE EXCEPTION 'Not authorized';
  END IF;

  v_core := private.stream_entitlement_core(p_church_id);
  IF v_core IS NOT NULL THEN
    v_can := COALESCE((v_core->>'can_stream')::boolean, false);
    IF COALESCE((v_core->>'is_paid')::boolean, false) THEN
      SELECT COALESCE(SUM(su.minutes_used), 0) INTO v_used
        FROM public.streaming_usage su
       WHERE su.church_id = v_tenancy AND su.week_start = v_week_start;
      v_limit := COALESCE((v_core->>'weekly_max')::bigint, 0);
    ELSE
      v_used := COALESCE((v_core->>'trial_used')::bigint, 0);
      v_limit := COALESCE((v_core->>'trial_total_effective')::bigint, 0);
    END IF;
  END IF;

  RETURN QUERY SELECT
    v_used,
    v_limit,
    CASE WHEN v_limit > 0 THEN GREATEST(v_limit - v_used, 0) ELSE 0 END,
    v_can,
    v_week_start;
END;
$fn$;

-- 10. `set_streaming_plan` is now an explicit override (plan_managed = false)
CREATE OR REPLACE FUNCTION public.set_streaming_plan(p_church_id uuid, p_is_paid boolean, p_weekly_minutes integer, p_max_viewers integer, p_retention_days integer, p_max_quality integer)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $fn$
DECLARE
  v_tenancy uuid;
BEGIN
  IF NOT COALESCE(public.is_platform_staff(), false) THEN
    RAISE EXCEPTION 'platform_staff_only';
  END IF;
  IF p_is_paid IS NULL
     OR p_weekly_minutes IS NULL OR p_max_viewers IS NULL
     OR p_retention_days IS NULL OR p_max_quality IS NULL THEN
    RAISE EXCEPTION 'invalid_plan_values';
  END IF;
  IF p_weekly_minutes < 0 OR p_weekly_minutes > 10080
     OR p_max_viewers < 0 OR p_max_viewers > 100000
     OR p_retention_days < 1 OR p_retention_days > 365
     OR p_max_quality NOT IN (360, 480, 720, 1080) THEN
    RAISE EXCEPTION 'invalid_plan_values';
  END IF;

  v_tenancy := private.ensure_stream_config(p_church_id);
  IF v_tenancy IS NULL THEN
    RAISE EXCEPTION 'church_not_found';
  END IF;

  UPDATE public.church_stream_config
     SET is_paid = p_is_paid,
         max_minutes_per_week = p_weekly_minutes,
         max_viewers = p_max_viewers,
         retention_days = p_retention_days,
         max_quality = p_max_quality,
         plan_managed = false,
         updated_at = now()
   WHERE church_id = v_tenancy;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'streaming_not_configured';
  END IF;

  RETURN jsonb_build_object(
    'church_id', v_tenancy, 'is_paid', p_is_paid,
    'weekly_minutes', p_weekly_minutes, 'max_viewers', p_max_viewers,
    'retention_days', p_retention_days, 'max_quality', p_max_quality,
    'plan_managed', false);
END;
$fn$;

-- 11. Flip a church between plan-driven (default) and a pinned override.
--     Plan-driven syncs the display columns so the admin list shows the real
--     plan numbers; un-managing preserves whatever was in effect right now.
CREATE OR REPLACE FUNCTION public.set_streaming_plan_managed(p_church_id uuid, p_managed boolean)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $fn$
DECLARE
  v_tenancy uuid;
  v_before  jsonb;
  v_plan    jsonb;
BEGIN
  IF NOT COALESCE(public.is_platform_staff(), false) THEN
    RAISE EXCEPTION 'platform_staff_only';
  END IF;
  IF p_managed IS NULL THEN
    RAISE EXCEPTION 'invalid_plan_values';
  END IF;

  v_tenancy := private.ensure_stream_config(p_church_id);
  IF v_tenancy IS NULL THEN
    RAISE EXCEPTION 'church_not_found';
  END IF;

  IF p_managed THEN
    v_plan := private.stream_plan_allowance(v_tenancy);
    UPDATE public.church_stream_config
       SET plan_managed = true,
           is_paid = COALESCE((v_plan->>'is_paid')::boolean, false),
           max_minutes_per_week = COALESCE((v_plan->>'weekly_minutes')::int, 0),
           max_viewers = COALESCE((v_plan->>'max_viewers')::int, 0),
           retention_days = COALESCE((v_plan->>'retention_days')::int, 7),
           max_quality = COALESCE((v_plan->>'max_quality')::int, 360),
           updated_at = now()
     WHERE church_id = v_tenancy;
  ELSE
    v_before := private.stream_entitlement_core(p_church_id);
    UPDATE public.church_stream_config
       SET plan_managed = false,
           is_paid = COALESCE((v_before->>'is_paid')::boolean, false),
           max_minutes_per_week = COALESCE((v_before->>'weekly_max')::int, 0),
           max_viewers = COALESCE((v_before->>'max_viewers')::int, 0),
           retention_days = COALESCE((v_before->>'retention_days')::int, 7),
           max_quality = COALESCE((v_before->>'max_quality')::int, 360),
           updated_at = now()
     WHERE church_id = v_tenancy;
  END IF;

  RETURN COALESCE(private.stream_entitlement_core(p_church_id),
                  jsonb_build_object('configured', false));
END;
$fn$;

-- 12. Platform streaming usage (COA): how much of the shared CF account the
--     tenant base is using, by plan, with the delivery cost estimate.
CREATE OR REPLACE FUNCTION public.get_streaming_platform_usage(p_days integer DEFAULT 30)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $fn$
DECLARE
  v_days        integer := GREATEST(1, LEAST(90, COALESCE(p_days, 30)));
  v_since       date := (now() - (GREATEST(1, LEAST(90, COALESCE(p_days, 30))) || ' days')::interval)::date;
  v_week_start  date := date_trunc('week', now())::date;
  v_week_used   bigint := 0;
  v_window_used bigint := 0;
  v_streams     bigint := 0;
  v_recordings  bigint := 0;
  v_churches    integer := 0;
  v_plan_counts jsonb := '{}'::jsonb;
  v_paid        integer := 0;
  v_capacity    bigint := 0;
  v_rate        numeric;
  v_zmw         numeric;
  v_top         jsonb := '[]'::jsonb;
BEGIN
  IF NOT COALESCE(public.is_platform_staff(), false) THEN
    RAISE EXCEPTION 'platform_staff_only';
  END IF;

  SELECT COUNT(*)::int INTO v_churches FROM public.churches;
  SELECT COALESCE(jsonb_object_agg(plan, n), '{}'::jsonb) INTO v_plan_counts
    FROM (
      SELECT COALESCE(NULLIF(lower(btrim(plan)), ''), 'silver') AS plan, COUNT(*)::int AS n
        FROM public.churches
       GROUP BY 1
    ) p;
  v_paid := COALESCE((v_plan_counts->>'gold')::int, 0)
          + COALESCE((v_plan_counts->>'platinum')::int, 0);
  v_capacity := COALESCE((v_plan_counts->>'gold')::bigint, 0)
                  * private.stream_setting_int('streaming_gold_minutes_per_week', 900)
              + COALESCE((v_plan_counts->>'platinum')::bigint, 0)
                  * private.stream_setting_int('streaming_platinum_minutes_per_week', 3000);

  SELECT COALESCE(SUM(su.minutes_used), 0) INTO v_week_used
    FROM public.streaming_usage su
   WHERE su.week_start = v_week_start;

  SELECT COALESCE(SUM(su.minutes_used), 0) INTO v_window_used
    FROM public.streaming_usage su
   WHERE su.week_start >= v_since;

  SELECT COUNT(*) INTO v_streams
    FROM public.live_streams ls
   WHERE ls.created_at >= v_since::timestamptz;

  SELECT COUNT(*) INTO v_recordings
    FROM public.live_streams ls
   WHERE ls.created_at >= v_since::timestamptz
     AND ls.archive_url IS NOT NULL AND btrim(ls.archive_url) <> '';

  SELECT COALESCE(jsonb_agg(row_to_json(t)), '[]'::jsonb) INTO v_top
    FROM (
      SELECT ch.name AS church,
             COALESCE(NULLIF(lower(btrim(ch.plan)), ''), 'silver') AS plan,
             COALESCE(SUM(su.minutes_used), 0)::bigint AS minutes
        FROM public.streaming_usage su
        JOIN public.churches ch
          ON ch.tenant_id = su.church_id OR ch.id = su.church_id
       WHERE su.week_start >= v_since
       GROUP BY ch.name, ch.plan
       ORDER BY minutes DESC
       LIMIT 12
    ) t;

  v_rate := private.stream_setting_numeric('cf_stream_delivery_usd_per_1000_min', 1.0);
  v_zmw := private.stream_setting_numeric('cf_stream_usd_to_zmw', 18.0);

  RETURN jsonb_build_object(
    'generated_at', now(),
    'window_days', v_days,
    'churches', v_churches,
    'paid_churches', v_paid,
    'trial_churches', GREATEST(0, v_churches - v_paid),
    'plan_counts', v_plan_counts,
    'weekly_capacity_minutes', v_capacity,
    'weekly_used_minutes', v_week_used,
    'window_used_minutes', v_window_used,
    'window_streams', v_streams,
    'window_recordings', v_recordings,
    'estimated_delivery_usd', round((v_window_used::numeric / 1000.0) * v_rate, 2),
    'estimated_delivery_zmw', round((v_window_used::numeric / 1000.0) * v_rate * v_zmw, 2),
    'top_churches', v_top,
    'archive_model', 'Recordings are archived to R2 and removed from Cloudflare Stream; Stream is live delivery only.');
END;
$fn$;

-- 13. Protect plan_managed from tenant writes like the other platform columns
CREATE OR REPLACE FUNCTION public.guard_church_stream_config_platform_cols()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $fn$
DECLARE
  v_role text;
BEGIN
  IF auth.uid() IS NULL THEN RETURN NEW; END IF;
  IF current_setting('coa.stream_provisioning', true) = 'on' THEN RETURN NEW; END IF;
  IF pg_trigger_depth() > 1 THEN RETURN NEW; END IF;
  SELECT role INTO v_role FROM public.profiles WHERE id = auth.uid();
  IF v_role IN ('superadmin', 'super_admin', 'coa_employee', 'employee') THEN RETURN NEW; END IF;
  IF TG_OP = 'INSERT' THEN
    NEW.is_paid := true; NEW.max_minutes_per_week := 480; NEW.max_viewers := 1000;
    NEW.retention_days := 90; NEW.max_storage_gb := 10.0; NEW.max_stream_duration_sec := 14400;
    NEW.max_quality := 1080; NEW.cloudflare_account_id := NULL; NEW.cloudflare_api_token := NULL;
    NEW.trial_minutes_total := 0; NEW.trial_minutes_used := 0; NEW.bonus_minutes := 0;
    NEW.plan_managed := true;
  ELSE
    NEW.is_paid := OLD.is_paid; NEW.max_minutes_per_week := OLD.max_minutes_per_week;
    NEW.max_viewers := OLD.max_viewers; NEW.retention_days := OLD.retention_days;
    NEW.max_storage_gb := OLD.max_storage_gb; NEW.max_stream_duration_sec := OLD.max_stream_duration_sec;
    NEW.max_quality := OLD.max_quality; NEW.cloudflare_account_id := OLD.cloudflare_account_id;
    NEW.cloudflare_api_token := OLD.cloudflare_api_token;
    NEW.trial_minutes_total := OLD.trial_minutes_total;
    NEW.trial_minutes_used := OLD.trial_minutes_used;
    NEW.bonus_minutes := OLD.bonus_minutes;
    NEW.plan_managed := OLD.plan_managed;
  END IF;
  RETURN NEW;
END;
$fn$;

-- 14. Grants for the new RPCs
REVOKE EXECUTE ON FUNCTION public.set_streaming_plan_managed(uuid, boolean) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION public.set_streaming_plan_managed(uuid, boolean) FROM anon;
GRANT EXECUTE ON FUNCTION public.set_streaming_plan_managed(uuid, boolean) TO authenticated, service_role;

REVOKE EXECUTE ON FUNCTION public.get_streaming_platform_usage(integer) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION public.get_streaming_platform_usage(integer) FROM anon;
GRANT EXECUTE ON FUNCTION public.get_streaming_platform_usage(integer) TO authenticated, service_role;
