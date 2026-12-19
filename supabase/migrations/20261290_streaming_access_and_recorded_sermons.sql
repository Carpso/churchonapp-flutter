-- 20261290_streaming_access_and_recorded_sermons.sql
--
-- Production fixes (2026-12-19) for three reported problems:
--
--  1. "After streaming, the recorded service is not in the Sermons tab."
--     `private.gate_recording_upload()` ignored COA bonus minutes and blocked
--     the replay upload as soon as the trial grant was spent -- including for
--     the very stream that spent the LAST minute. The broadcast already paid
--     for its minutes, so a confirmed broadcast may always publish its replay.
--
--  2. "COA must be able to award streaming access even after trial minutes end."
--     `grant_streaming_minutes` / `set_streaming_plan` only did
--     `UPDATE church_stream_config WHERE church_id = ...` and raised
--     `streaming_not_configured` when the church had no row. They also assumed
--     `churches.id`, while every streaming table is keyed by the TENANCY id
--     (`church_stream_config.church_id` FK -> tenants(id)); for 5 churches the
--     two ids differ. The admin console now resolves the tenancy id and the
--     RPCs create a baseline config when one is missing.
--
--  3. Hardening of the same surfaces: a tenant client could forge
--     `live_streams.minutes_consumed` (bypassing the upload gate) and
--     `church_stream_config.bonus_minutes` / `trial_minutes_used` (bypassing
--     every allowance). Both are now clamped for non-staff writers.
--
-- Canonical streaming identifier = tenants.id (== churches.tenant_id).
-- This migration is idempotent (CREATE OR REPLACE / DROP TRIGGER IF EXISTS).

-- ---------------------------------------------------------------------------
-- 1. Resolve any church/tenancy id to the canonical streaming tenancy id
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.resolve_stream_tenancy_id(p_id uuid)
RETURNS uuid
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $fn$
  SELECT COALESCE(
    -- already a tenancy id
    (SELECT t.id FROM public.tenants t WHERE t.id = p_id LIMIT 1),
    -- a churches.id -> its tenancy
    (SELECT c.tenant_id FROM public.churches c WHERE c.id = p_id LIMIT 1),
    -- a tenancy id that also exists as a church tenant_id
    (SELECT c.tenant_id FROM public.churches c WHERE c.tenant_id = p_id LIMIT 1)
  );
$fn$;

REVOKE ALL ON FUNCTION private.resolve_stream_tenancy_id(uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION private.resolve_stream_tenancy_id(uuid) FROM anon, authenticated;
GRANT EXECUTE ON FUNCTION private.resolve_stream_tenancy_id(uuid) TO service_role;

-- ---------------------------------------------------------------------------
-- 2. Ensure a church has a baseline streaming config row
--    (called from the gates + the COA RPCs; safe to call repeatedly)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.ensure_stream_config(p_church_id uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $fn$
DECLARE
  v_tenancy uuid;
BEGIN
  v_tenancy := private.resolve_stream_tenancy_id(p_church_id);
  IF v_tenancy IS NULL THEN
    RETURN NULL;
  END IF;
  IF EXISTS (SELECT 1 FROM public.church_stream_config WHERE church_id = v_tenancy) THEN
    RETURN v_tenancy;
  END IF;

  -- church_stream_config is guarded against tenant writes of platform
  -- columns; provisioning is an internal, transaction-scoped exception.
  PERFORM set_config('coa.stream_provisioning', 'on', true);
  BEGIN
    INSERT INTO public.church_stream_config
      (church_id, is_paid, max_minutes_per_week, max_viewers, retention_days,
       max_storage_gb, max_stream_duration_sec, max_quality)
    VALUES (v_tenancy, false, 480, 1000, 90, 10.0, 14400, 1080)
    ON CONFLICT (church_id) DO NOTHING;
  EXCEPTION WHEN OTHERS THEN
    PERFORM set_config('coa.stream_provisioning', 'off', true);
    RAISE;
  END;
  PERFORM set_config('coa.stream_provisioning', 'off', true);
  RETURN v_tenancy;
END;
$fn$;

REVOKE ALL ON FUNCTION private.ensure_stream_config(uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION private.ensure_stream_config(uuid) FROM anon, authenticated;
GRANT EXECUTE ON FUNCTION private.ensure_stream_config(uuid) TO service_role;

-- ---------------------------------------------------------------------------
-- 3. Replay-upload gate: honour bonus minutes, never block a real broadcast
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.gate_recording_upload()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $fn$
DECLARE
  v_cfg     record;
  v_tenancy uuid;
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
  -- replay must always be publishable. Without this, the stream that used the
  -- last trial minute was exactly the one whose recording could never upload.
  IF COALESCE(NEW.minutes_consumed, false) OR NEW.broadcast_started_at IS NOT NULL THEN
    RETURN NEW;
  END IF;

  v_tenancy := private.resolve_stream_tenancy_id(NEW.church_id);
  IF v_tenancy IS NULL THEN RETURN NEW; END IF;

  SELECT COALESCE(is_paid, false)        AS is_paid,
         COALESCE(trial_minutes_total, 0) AS total,
         COALESCE(trial_minutes_used, 0)  AS used,
         COALESCE(bonus_minutes, 0)       AS bonus
    INTO v_cfg
    FROM public.church_stream_config
   WHERE church_id = v_tenancy;
  IF FOUND AND NOT v_cfg.is_paid AND v_cfg.used >= v_cfg.total + v_cfg.bonus THEN
    RAISE EXCEPTION 'upload_requires_plan';
  END IF;
  RETURN NEW;
END;
$fn$;

-- Also gate on INSERT so a row can never be created with a replay URL that
-- skipped the check (record-only rows are inserted with archive_url NULL).
DROP TRIGGER IF EXISTS trg_live_streams_gate_upload ON public.live_streams;
CREATE TRIGGER trg_live_streams_gate_upload
  BEFORE INSERT OR UPDATE OF archive_url ON public.live_streams
  FOR EACH ROW EXECUTE FUNCTION private.gate_recording_upload();

-- ---------------------------------------------------------------------------
-- 4. Stream-creation gate: resolve the tenancy and provision if needed
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.gate_stream_creation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $fn$
DECLARE
  v_cfg     record;
  v_week    int;
  v_tenancy uuid;
BEGIN
  IF auth.uid() IS NULL THEN RETURN NEW; END IF;
  IF NEW.status NOT IN ('live', 'scheduled') THEN RETURN NEW; END IF;
  IF COALESCE(public.is_platform_staff(), false) THEN RETURN NEW; END IF;

  v_tenancy := private.ensure_stream_config(NEW.church_id);
  IF v_tenancy IS NULL THEN
    RAISE EXCEPTION 'church_not_found';
  END IF;

  SELECT COALESCE(is_paid, false)          AS is_paid,
         COALESCE(trial_minutes_total, 0)  AS total,
         COALESCE(bonus_minutes, 0)        AS bonus,
         COALESCE(trial_minutes_used, 0)   AS used,
         COALESCE(max_minutes_per_week, 0) AS weekly_max
    INTO v_cfg
    FROM public.church_stream_config
   WHERE church_id = v_tenancy;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'streaming_not_configured';
  END IF;

  IF NOT v_cfg.is_paid THEN
    IF v_cfg.used >= v_cfg.total + v_cfg.bonus THEN
      RAISE EXCEPTION 'trial_minutes_exhausted';
    END IF;
  ELSIF v_cfg.weekly_max > 0 THEN
    SELECT COALESCE(SUM(minutes_used), 0)::int INTO v_week
      FROM public.streaming_usage
     WHERE church_id = v_tenancy
       AND week_start = date_trunc('week', now())::date;
    IF v_week >= v_cfg.weekly_max THEN
      RAISE EXCEPTION 'weekly_minutes_exhausted';
    END IF;
  END IF;
  RETURN NEW;
END;
$fn$;

-- ---------------------------------------------------------------------------
-- 5. Hardening: clients may not forge consumption / allowance columns
-- ---------------------------------------------------------------------------

-- live_streams.minutes_consumed is INSERT+UPDATE granted to `authenticated`.
-- A leader could set it true to walk past the replay gate. The legitimate
-- writer is trg_live_streams_consume_minutes (runs AFTER this trigger).
CREATE OR REPLACE FUNCTION private.guard_minutes_consumed_flag()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $fn$
BEGIN
  IF auth.uid() IS NULL THEN RETURN NEW; END IF;
  IF COALESCE(public.is_platform_staff(), false) THEN RETURN NEW; END IF;
  IF TG_OP = 'UPDATE' THEN
    NEW.minutes_consumed := OLD.minutes_consumed;
  ELSE
    NEW.minutes_consumed := false;
  END IF;
  RETURN NEW;
END;
$fn$;

DROP TRIGGER IF EXISTS trg_live_streams_consume_guard ON public.live_streams;
CREATE TRIGGER trg_live_streams_consume_guard
  BEFORE INSERT OR UPDATE OF minutes_consumed ON public.live_streams
  FOR EACH ROW EXECUTE FUNCTION private.guard_minutes_consumed_flag();

-- church_stream_config: the existing platform-column guard did not protect
-- the allowance columns. Keep them server-owned (nested trigger writes from
-- consume_stream_minutes pass because pg_trigger_depth() > 1).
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
  -- Writes made BY another trigger (e.g. consuming trial minutes from
  -- trg_live_streams_consume_minutes) are server logic, not client input.
  IF pg_trigger_depth() > 1 THEN RETURN NEW; END IF;
  SELECT role INTO v_role FROM public.profiles WHERE id = auth.uid();
  IF v_role IN ('superadmin', 'super_admin', 'coa_employee', 'employee') THEN RETURN NEW; END IF;
  IF TG_OP = 'INSERT' THEN
    NEW.is_paid := true; NEW.max_minutes_per_week := 480; NEW.max_viewers := 1000;
    NEW.retention_days := 90; NEW.max_storage_gb := 10.0; NEW.max_stream_duration_sec := 14400;
    NEW.max_quality := 1080; NEW.cloudflare_account_id := NULL; NEW.cloudflare_api_token := NULL;
    NEW.trial_minutes_total := 0; NEW.trial_minutes_used := 0; NEW.bonus_minutes := 0;
  ELSE
    NEW.is_paid := OLD.is_paid; NEW.max_minutes_per_week := OLD.max_minutes_per_week;
    NEW.max_viewers := OLD.max_viewers; NEW.retention_days := OLD.retention_days;
    NEW.max_storage_gb := OLD.max_storage_gb; NEW.max_stream_duration_sec := OLD.max_stream_duration_sec;
    NEW.max_quality := OLD.max_quality; NEW.cloudflare_account_id := OLD.cloudflare_account_id;
    NEW.cloudflare_api_token := OLD.cloudflare_api_token;
    NEW.trial_minutes_total := OLD.trial_minutes_total;
    NEW.trial_minutes_used := OLD.trial_minutes_used;
    NEW.bonus_minutes := OLD.bonus_minutes;
  END IF;
  RETURN NEW;
END;
$fn$;

-- ---------------------------------------------------------------------------
-- 6. Entitlement: resolve the tenancy, provision if needed, expose church_id
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_streaming_entitlement(p_church_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $fn$
DECLARE
  c           public.church_stream_config%ROWTYPE;
  v_caller    text;
  v_tenancy   uuid;
  v_week_use  integer := 0;
  v_bonus     integer := 0;
  v_effective integer := 0;
  v_unconfigured jsonb;
BEGIN
  v_tenancy := private.resolve_stream_tenancy_id(p_church_id);

  -- Caller scope: a member/staff may only read their own tenancy (the
  -- pre-resolution id is accepted too, so churches.id keeps working).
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

  v_unconfigured := jsonb_build_object(
    'configured', false, 'is_paid', false,
    'trial_total', 0, 'trial_used', 0, 'trial_remaining', 0,
    'bonus_minutes', 0, 'trial_total_effective', 0,
    'can_stream', false, 'can_upload', false, 'can_hd', false,
    'weekly_used', 0, 'weekly_max', 0, 'weekly_remaining', 0,
    'church_id', v_tenancy);

  IF v_tenancy IS NULL THEN
    RETURN v_unconfigured;
  END IF;

  v_tenancy := private.ensure_stream_config(v_tenancy);

  SELECT * INTO c FROM public.church_stream_config WHERE church_id = v_tenancy;
  IF NOT FOUND THEN
    RETURN v_unconfigured;
  END IF;

  v_bonus := COALESCE(c.bonus_minutes, 0);
  v_effective := GREATEST(0, COALESCE(c.trial_minutes_total, 0) + v_bonus);

  SELECT COALESCE(SUM(minutes_used), 0)::int INTO v_week_use
    FROM public.streaming_usage
   WHERE church_id = v_tenancy
     AND week_start = date_trunc('week', now())::date;

  RETURN jsonb_build_object(
    'configured', true,
    'church_id', v_tenancy,
    'is_paid', c.is_paid,
    'trial_total', COALESCE(c.trial_minutes_total, 0),
    'bonus_minutes', v_bonus,
    'trial_total_effective', v_effective,
    'trial_used', COALESCE(c.trial_minutes_used, 0),
    'trial_remaining', GREATEST(0, v_effective - COALESCE(c.trial_minutes_used, 0)),
    'can_stream', CASE WHEN c.is_paid
                       THEN (COALESCE(c.max_minutes_per_week, 0) = 0 OR v_week_use < c.max_minutes_per_week)
                       ELSE COALESCE(c.trial_minutes_used, 0) < v_effective END,
    'can_upload', c.is_paid OR COALESCE(c.trial_minutes_used, 0) < v_effective,
    'can_hd', c.is_paid,
    'weekly_used', v_week_use,
    'weekly_max', c.max_minutes_per_week,
    'weekly_remaining', CASE WHEN COALESCE(c.max_minutes_per_week, 0) > 0
                             THEN GREATEST(0, c.max_minutes_per_week - v_week_use)
                             ELSE NULL END);
END;
$fn$;

-- ---------------------------------------------------------------------------
-- 7. COA grant / plan RPCs: work for ANY church (tenancy-resolved)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.grant_streaming_minutes(p_church_id uuid, p_minutes integer, p_note text DEFAULT NULL::text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $fn$
DECLARE
  v_tenancy uuid;
  v_bonus   int;
  v_total   int;
  v_new     int;
  v_applied int;
BEGIN
  IF NOT COALESCE(public.is_platform_staff(), false) THEN
    RAISE EXCEPTION 'platform_staff_only';
  END IF;
  IF p_minutes IS NULL OR p_minutes = 0 OR abs(p_minutes) > 100000 THEN
    RAISE EXCEPTION 'invalid_minutes';
  END IF;

  v_tenancy := private.ensure_stream_config(p_church_id);
  IF v_tenancy IS NULL THEN
    RAISE EXCEPTION 'church_not_found';
  END IF;

  SELECT COALESCE(bonus_minutes, 0), COALESCE(trial_minutes_total, 0)
    INTO v_bonus, v_total
    FROM public.church_stream_config
   WHERE church_id = v_tenancy
   FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'streaming_not_configured';
  END IF;

  v_new := GREATEST(0, v_bonus + p_minutes);
  v_applied := v_new - v_bonus;

  UPDATE public.church_stream_config
     SET bonus_minutes = v_new,
         updated_at = now()
   WHERE church_id = v_tenancy;

  IF v_applied <> 0 THEN
    INSERT INTO public.streaming_minute_grants (church_id, minutes, note, granted_by)
    VALUES (v_tenancy, v_applied, p_note, auth.uid());
  END IF;

  RETURN jsonb_build_object(
    'church_id', v_tenancy,
    'granted_minutes', v_applied,
    'requested_minutes', p_minutes,
    'bonus_minutes', v_new,
    'trial_total_effective', GREATEST(0, v_total + v_new));
END;
$fn$;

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
         updated_at = now()
   WHERE church_id = v_tenancy;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'streaming_not_configured';
  END IF;

  RETURN jsonb_build_object(
    'church_id', v_tenancy, 'is_paid', p_is_paid,
    'weekly_minutes', p_weekly_minutes, 'max_viewers', p_max_viewers,
    'retention_days', p_retention_days, 'max_quality', p_max_quality);
END;
$fn$;

-- Exact identity arg lists (a DEFAULTED parameter does not make the empty
-- form resolve).
REVOKE EXECUTE ON FUNCTION public.get_streaming_entitlement(uuid) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION public.get_streaming_entitlement(uuid) FROM anon;
GRANT EXECUTE ON FUNCTION public.get_streaming_entitlement(uuid) TO authenticated, service_role;

REVOKE EXECUTE ON FUNCTION public.grant_streaming_minutes(uuid, integer, text) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION public.grant_streaming_minutes(uuid, integer, text) FROM anon;
GRANT EXECUTE ON FUNCTION public.grant_streaming_minutes(uuid, integer, text) TO authenticated, service_role;

REVOKE EXECUTE ON FUNCTION public.set_streaming_plan(uuid, boolean, integer, integer, integer, integer) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION public.set_streaming_plan(uuid, boolean, integer, integer, integer, integer) FROM anon;
GRANT EXECUTE ON FUNCTION public.set_streaming_plan(uuid, boolean, integer, integer, integer, integer) TO authenticated, service_role;
