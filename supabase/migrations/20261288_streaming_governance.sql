-- 20261288_streaming_governance.sql
--
-- Professional per-tenant streaming-minutes governance (2026-12-09).
--
-- BEFORE: unpaid churches drew down a fixed trial grant (server-side, hard
-- gate — good), but PAID churches had a `max_minutes_per_week` cap that
-- NOTHING enforced: one tenant could stream unbounded minutes and burn the
-- platform's Cloudflare bill. There was also no way for COA team to grant a
-- struggling church extra minutes without flipping it to a full paid plan.
--
-- NOW:
--  * `bonus_minutes` — COA-granted top-up minutes on top of the trial grant
--    (unpaid) — every grant is ledgered in `streaming_minute_grants`.
--  * Paid-plan weekly cap is ENFORCED at stream creation (server-side):
--    weekly usage >= max_minutes_per_week → 'weekly_minutes_exhausted'.
--  * `grant_streaming_minutes` / `set_streaming_plan` — staff-only RPCs
--    (is_platform_staff() inside; anon revoked) so COA can allow more
--    minutes to a tenant in seconds, with an audit trail.
--  * `get_streaming_entitlement` exposes bonus + effective totals +
--    weekly_remaining for honest client UX (client gates still fail open;
--    these triggers/RPCs are the hard enforcement).
--
-- Honest limit (documented in docs/STREAMING.md §8): the weekly gate is
-- evaluated at stream START; a stream that starts under the cap can overrun
-- it, bounded by max_stream_duration_sec. Viewer-delivered minutes cannot
-- be hard-capped for HLS (viewers just play the manifest).

ALTER TABLE public.church_stream_config
  ADD COLUMN IF NOT EXISTS bonus_minutes INT NOT NULL DEFAULT 0;

CREATE TABLE IF NOT EXISTS public.streaming_minute_grants (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  church_id   UUID NOT NULL,
  minutes     INT  NOT NULL,
  note        TEXT,
  granted_by  UUID REFERENCES auth.users(id) ON DELETE SET NULL,
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
ALTER TABLE public.streaming_minute_grants ENABLE ROW LEVEL SECURITY;
-- No client policies: ledger is written/read only via the SECURITY DEFINER
-- RPCs below (staff-gated inside). RLS-on + no policies = deny-all direct.

-- ── Gate: trial (+bonus) for unpaid, weekly cap for paid ────────────────────
CREATE OR REPLACE FUNCTION private.gate_stream_creation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_cfg record;
  v_week int;
BEGIN
  IF auth.uid() IS NULL THEN RETURN NEW; END IF;
  IF NEW.status NOT IN ('live', 'scheduled') THEN RETURN NEW; END IF;
  IF COALESCE(public.is_platform_staff(), false) THEN RETURN NEW; END IF;

  SELECT COALESCE(is_paid, false) AS is_paid,
         COALESCE(trial_minutes_total, 0) AS total,
         COALESCE(bonus_minutes, 0) AS bonus,
         COALESCE(trial_minutes_used, 0) AS used,
         COALESCE(max_minutes_per_week, 0) AS weekly_max
    INTO v_cfg
    FROM public.church_stream_config
   WHERE church_id = NEW.church_id;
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
     WHERE church_id = NEW.church_id
       AND week_start = date_trunc('week', now())::date;
    IF v_week >= v_cfg.weekly_max THEN
      RAISE EXCEPTION 'weekly_minutes_exhausted';
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

-- ── Consume: draw down trial+bonus headroom (unpaid only, as before) ────────
CREATE OR REPLACE FUNCTION private.consume_stream_minutes()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_start   timestamptz;
  v_end     timestamptz;
  v_minutes integer;
BEGIN
  IF NEW.status NOT IN ('ended', 'archived') OR OLD.status = NEW.status THEN
    RETURN NEW;
  END IF;
  IF NEW.ingest_mode = 'local' THEN RETURN NEW; END IF;
  IF COALESCE(NEW.minutes_consumed, false) THEN RETURN NEW; END IF;

  v_start := NEW.broadcast_started_at;
  IF v_start IS NULL THEN RETURN NEW; END IF;
  v_end := COALESCE(NEW.ended_at, now());
  IF v_end <= v_start THEN RETURN NEW; END IF;
  v_minutes := GREATEST(1, CEIL(EXTRACT(EPOCH FROM (v_end - v_start)) / 60.0)::int);

  BEGIN
    PERFORM public.record_streaming_minutes(NEW.church_id, v_minutes);
  EXCEPTION WHEN OTHERS THEN
    NULL;
  END;

  BEGIN
    UPDATE public.church_stream_config
       SET trial_minutes_used = LEAST(
             COALESCE(trial_minutes_total, 0) + COALESCE(bonus_minutes, 0),
             trial_minutes_used + v_minutes),
           updated_at = now()
     WHERE church_id = NEW.church_id
       AND NOT COALESCE(is_paid, false);
  EXCEPTION WHEN OTHERS THEN
    NULL;
  END;

  NEW.minutes_consumed := true;
  RETURN NEW;
END;
$$;

-- ── Entitlement: expose bonus + effective totals + weekly remaining ─────────
CREATE OR REPLACE FUNCTION public.get_streaming_entitlement(p_church_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  c          public.church_stream_config%ROWTYPE;
  v_caller   text;
  v_week_use integer := 0;
  v_bonus    integer := 0;
  v_effective integer := 0;
BEGIN
  IF auth.uid() IS NOT NULL AND NOT COALESCE(public.is_platform_staff(), false) THEN
    SELECT p.tenant_id INTO v_caller FROM public.profiles p WHERE p.id = auth.uid();
    IF v_caller IS NULL OR v_caller <> p_church_id::text THEN
      RAISE EXCEPTION 'not_your_church';
    END IF;
  END IF;

  SELECT * INTO c FROM public.church_stream_config WHERE church_id = p_church_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object(
      'configured', false, 'is_paid', false,
      'trial_total', 0, 'trial_used', 0, 'trial_remaining', 0,
      'bonus_minutes', 0, 'trial_total_effective', 0,
      'can_stream', false, 'can_upload', false, 'can_hd', false,
      'weekly_used', 0, 'weekly_max', 0, 'weekly_remaining', 0);
  END IF;

  v_bonus := COALESCE(c.bonus_minutes, 0);
  v_effective := GREATEST(0, COALESCE(c.trial_minutes_total, 0) + v_bonus);

  SELECT COALESCE(SUM(minutes_used), 0)::int INTO v_week_use
    FROM public.streaming_usage
   WHERE church_id = p_church_id
     AND week_start = date_trunc('week', now())::date;

  RETURN jsonb_build_object(
    'configured', true,
    'is_paid', c.is_paid,
    'trial_total', COALESCE(c.trial_minutes_total, 0),
    'bonus_minutes', v_bonus,
    'trial_total_effective', v_effective,
    'trial_used', c.trial_minutes_used,
    'trial_remaining', GREATEST(0, v_effective - c.trial_minutes_used),
    'can_stream', CASE WHEN c.is_paid
                       THEN (COALESCE(c.max_minutes_per_week, 0) = 0 OR v_week_use < c.max_minutes_per_week)
                       ELSE c.trial_minutes_used < v_effective END,
    'can_upload', c.is_paid OR c.trial_minutes_used < v_effective,
    'can_hd', c.is_paid,
    'weekly_used', v_week_use,
    'weekly_max', c.max_minutes_per_week,
    'weekly_remaining', CASE WHEN COALESCE(c.max_minutes_per_week, 0) > 0
                             THEN GREATEST(0, c.max_minutes_per_week - v_week_use)
                             ELSE NULL END);
END;
$$;

-- ── Staff RPC: grant/revoke bonus minutes (ledgered) ────────────────────────
CREATE OR REPLACE FUNCTION public.grant_streaming_minutes(
  p_church_id uuid,
  p_minutes int,
  p_note text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_bonus int;
  v_total int;
BEGIN
  IF NOT COALESCE(public.is_platform_staff(), false) THEN
    RAISE EXCEPTION 'platform_staff_only';
  END IF;
  IF p_minutes IS NULL OR p_minutes = 0 OR abs(p_minutes) > 100000 THEN
    RAISE EXCEPTION 'invalid_minutes';
  END IF;

  UPDATE public.church_stream_config
     SET bonus_minutes = COALESCE(bonus_minutes, 0) + p_minutes,
         updated_at = now()
   WHERE church_id = p_church_id
   RETURNING COALESCE(bonus_minutes, 0),
             GREATEST(0, COALESCE(trial_minutes_total, 0) + COALESCE(bonus_minutes, 0))
    INTO v_bonus, v_total;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'streaming_not_configured';
  END IF;

  INSERT INTO public.streaming_minute_grants (church_id, minutes, note, granted_by)
  VALUES (p_church_id, p_minutes, p_note, auth.uid());

  RETURN jsonb_build_object(
    'church_id', p_church_id,
    'granted_minutes', p_minutes,
    'bonus_minutes', v_bonus,
    'trial_total_effective', v_total);
END;
$$;
REVOKE EXECUTE ON FUNCTION public.grant_streaming_minutes(uuid, int, text) FROM anon;
GRANT EXECUTE ON FUNCTION public.grant_streaming_minutes(uuid, int, text) TO authenticated;

-- ── Staff RPC: set a church's streaming plan caps ───────────────────────────
CREATE OR REPLACE FUNCTION public.set_streaming_plan(
  p_church_id uuid,
  p_is_paid boolean,
  p_weekly_minutes int,
  p_max_viewers int,
  p_retention_days int,
  p_max_quality int
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
BEGIN
  IF NOT COALESCE(public.is_platform_staff(), false) THEN
    RAISE EXCEPTION 'platform_staff_only';
  END IF;
  IF p_weekly_minutes < 0 OR p_weekly_minutes > 10080
     OR p_max_viewers < 0 OR p_max_viewers > 100000
     OR p_retention_days < 1 OR p_retention_days > 365
     OR p_max_quality NOT IN (360, 480, 720, 1080) THEN
    RAISE EXCEPTION 'invalid_plan_values';
  END IF;

  UPDATE public.church_stream_config
     SET is_paid = p_is_paid,
         max_minutes_per_week = p_weekly_minutes,
         max_viewers = p_max_viewers,
         retention_days = p_retention_days,
         max_quality = p_max_quality,
         updated_at = now()
   WHERE church_id = p_church_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'streaming_not_configured';
  END IF;

  RETURN jsonb_build_object(
    'church_id', p_church_id, 'is_paid', p_is_paid,
    'weekly_minutes', p_weekly_minutes, 'max_viewers', p_max_viewers,
    'retention_days', p_retention_days, 'max_quality', p_max_quality);
END;
$$;
REVOKE EXECUTE ON FUNCTION public.set_streaming_plan(uuid, boolean, int, int, int, int) FROM anon;
GRANT EXECUTE ON FUNCTION public.set_streaming_plan(uuid, boolean, int, int, int, int) TO authenticated;

-- Staff may read the grants ledger (writes remain RPC-only).
DROP POLICY IF EXISTS "Staff read streaming grants" ON public.streaming_minute_grants;
CREATE POLICY "Staff read streaming grants"
  ON public.streaming_minute_grants
  FOR SELECT
  USING (public.is_platform_staff());
