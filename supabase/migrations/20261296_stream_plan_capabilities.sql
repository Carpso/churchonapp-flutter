-- 20261296_stream_plan_capabilities.sql
--
-- Plan-based streaming CAPABILITIES (not just a minutes counter), per-plan
-- concurrency, stream visibility, and delivered-minute accounting.
--
-- Decisions (owner, 2026-12-20):
--   * Viewing is for MEMBERS of the broadcasting tenant (or of the tenant that
--     owns a multi-tenant event). Plans never gate watching or chat.
--   * Plans gate PRODUCTION + CAPACITY only.
--   * Quality: 360p default capture; Silver 360p, Gold 720p, Platinum 1080p.
--
-- Why: `max_viewers`, `max_quality` and retention were display numbers. This
-- migration makes the allowance a single capability object resolved from the
-- church's plan, and adds the delivered-minutes view that is the REAL cost
-- driver ($1 / 1,000 delivered minutes = viewers x minutes).

-- ---------------------------------------------------------------------------
-- 1. Capability settings per plan (editable in Subscription Pricing)
-- ---------------------------------------------------------------------------
INSERT INTO platform_settings (key, value) VALUES
  ('streaming_silver_concurrent_streams', '1'),
  ('streaming_gold_concurrent_streams',   '1'),
  ('streaming_platinum_concurrent_streams', '2'),

  ('streaming_silver_clips_per_month',   '0'),
  ('streaming_gold_clips_per_month',     '10'),
  ('streaming_platinum_clips_per_month', '100'),

  ('streaming_silver_moderation_level',   'basic'),
  ('streaming_gold_moderation_level',     'standard'),
  ('streaming_platinum_moderation_level', 'full'),

  -- members = only the broadcasting church may watch
  -- members_public = church may also publish publicly
  -- all = church may also mark a stream unlisted
  ('streaming_silver_visibility',   'members'),
  ('streaming_gold_visibility',     'members_public'),
  ('streaming_platinum_visibility', 'all'),

  ('streaming_silver_cohosts',   '0'),
  ('streaming_gold_cohosts',     '0'),
  ('streaming_platinum_cohosts', '3'),

  ('streaming_silver_ticketed',   'false'),
  ('streaming_gold_ticketed',     'true'),
  ('streaming_platinum_ticketed', 'true'),

  ('streaming_silver_crosspost',   'false'),
  ('streaming_gold_crosspost',     'true'),
  ('streaming_platinum_crosspost', 'true'),

  -- Default capture quality for every church (owner: 360p by default).
  ('streaming_default_quality', '360')
ON CONFLICT (key) DO NOTHING;

-- ---------------------------------------------------------------------------
-- 2. Capability resolver
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.stream_capabilities(p_tenancy uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_plan      text;
  v_concurrent integer;
  v_clips     integer;
  v_cohosts   integer;
  v_mod       text;
  v_vis       text;
  v_ticketed  boolean;
  v_crosspost boolean;
BEGIN
  -- Same effective plan as the minutes allowance: a lapsed billed plan is
  -- silver, so capabilities can never outlive the allowance.
  v_plan := COALESCE(private.stream_plan_allowance(p_tenancy) ->> 'plan', 'silver');
  IF v_plan NOT IN ('silver', 'gold', 'platinum') THEN
    v_plan := 'silver';
  END IF;

  v_concurrent := private.stream_setting_int(
    'streaming_' || v_plan || '_concurrent_streams',
    CASE WHEN v_plan = 'platinum' THEN 2 ELSE 1 END);

  v_clips := private.stream_setting_int(
    'streaming_' || v_plan || '_clips_per_month',
    CASE v_plan WHEN 'platinum' THEN 100 WHEN 'gold' THEN 10 ELSE 0 END);

  v_cohosts := private.stream_setting_int(
    'streaming_' || v_plan || '_cohosts',
    CASE WHEN v_plan = 'platinum' THEN 3 ELSE 0 END);

  SELECT value INTO v_mod FROM platform_settings
   WHERE key = 'streaming_' || v_plan || '_moderation_level';
  SELECT value INTO v_vis FROM platform_settings
   WHERE key = 'streaming_' || v_plan || '_visibility';
  SELECT value::boolean INTO v_ticketed FROM platform_settings
   WHERE key = 'streaming_' || v_plan || '_ticketed';
  SELECT value::boolean INTO v_crosspost FROM platform_settings
   WHERE key = 'streaming_' || v_plan || '_crosspost';

  RETURN jsonb_build_object(
    'cap_plan',         v_plan,
    'concurrent_streams', GREATEST(1, LEAST(10, v_concurrent)),
    'clips_per_month',  GREATEST(0, LEAST(100000, v_clips)),
    'cohosts_max',      GREATEST(0, LEAST(50, v_cohosts)),
    'moderation_level', CASE WHEN v_mod IN ('basic', 'standard', 'full') THEN v_mod ELSE 'basic' END,
    'visibility_max',   CASE WHEN v_vis IN ('members', 'members_public', 'all') THEN v_vis ELSE 'members' END,
    'can_ticketed',     COALESCE(v_ticketed, false),
    'can_crosspost',    COALESCE(v_crosspost, false));
END;
$$;

-- ---------------------------------------------------------------------------
-- 3. Entitlement exposes the capabilities (single source of truth)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.stream_entitlement_core(p_church_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
    'unlimited_weekly', v_is_paid AND v_weekly_max = 0)
    || private.stream_capabilities(v_tenancy);
END;
$function$;

-- ---------------------------------------------------------------------------
-- 4. live_streams: visibility, ticketing link, chat controls, co-hosting
-- ---------------------------------------------------------------------------
ALTER TABLE public.live_streams ADD COLUMN IF NOT EXISTS visibility text NOT NULL DEFAULT 'members';
ALTER TABLE public.live_streams ADD COLUMN IF NOT EXISTS is_ticketed boolean NOT NULL DEFAULT false;
ALTER TABLE public.live_streams ADD COLUMN IF NOT EXISTS event_id uuid;
ALTER TABLE public.live_streams ADD COLUMN IF NOT EXISTS chat_slow_seconds integer NOT NULL DEFAULT 0;
ALTER TABLE public.live_streams ADD COLUMN IF NOT EXISTS allow_clips boolean NOT NULL DEFAULT true;
ALTER TABLE public.live_streams ADD COLUMN IF NOT EXISTS cohost_enabled boolean NOT NULL DEFAULT false;

DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'live_streams_visibility_check') THEN
    ALTER TABLE public.live_streams
      ADD CONSTRAINT live_streams_visibility_check
      CHECK (visibility IN ('members', 'public', 'unlisted'));
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'live_streams_event_id_fkey') THEN
    ALTER TABLE public.live_streams
      ADD CONSTRAINT live_streams_event_id_fkey
      FOREIGN KEY (event_id) REFERENCES public.events(id) ON DELETE SET NULL;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'live_streams_chat_slow_check') THEN
    ALTER TABLE public.live_streams
      ADD CONSTRAINT live_streams_chat_slow_check
      CHECK (chat_slow_seconds >= 0 AND chat_slow_seconds <= 3600);
  END IF;
END $$;

-- The credential allowlist from 20261240 is dynamic: a NEW column is denied
-- until it is classified. These are all non-credential, member-safe columns.
DO $$
BEGIN
  EXECUTE 'GRANT SELECT (visibility, is_ticketed, event_id, chat_slow_seconds, allow_clips, cohost_enabled) '
       || 'ON public.live_streams TO authenticated';
END $$;

-- Visibility must be within what the church's plan allows.
CREATE OR REPLACE FUNCTION private.validate_stream_visibility()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_max text;
BEGIN
  IF NEW.visibility IS NULL THEN NEW.visibility := 'members'; END IF;
  IF NEW.visibility = 'members' THEN RETURN NEW; END IF;

  v_max := COALESCE(private.stream_capabilities(NEW.church_id) ->> 'visibility_max', 'members');
  IF NEW.visibility = 'public' AND v_max = 'members' THEN
    RAISE EXCEPTION 'visibility_requires_plan';
  END IF;
  IF NEW.visibility = 'unlisted' AND v_max <> 'all' THEN
    RAISE EXCEPTION 'visibility_requires_plan';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_live_streams_validate_visibility ON public.live_streams;
CREATE TRIGGER trg_live_streams_validate_visibility
  BEFORE INSERT OR UPDATE OF visibility, church_id ON public.live_streams
  FOR EACH ROW EXECUTE FUNCTION private.validate_stream_visibility();

-- ---------------------------------------------------------------------------
-- 5. Concurrency follows the PLAN (Platinum may run 2 live streams)
-- ---------------------------------------------------------------------------
-- The old partial unique index hard-coded exactly one live stream per church,
-- which blocked multi-campus / organisation use. It is replaced by a trigger
-- that reads the plan's concurrency and serialises per church with an advisory
-- lock (so two simultaneous starts still cannot both pass).
CREATE OR REPLACE FUNCTION private.enforce_stream_concurrency()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_count integer;
  v_max   integer;
BEGIN
  IF NEW.status <> 'live' THEN RETURN NEW; END IF;
  IF TG_OP = 'UPDATE' AND OLD.status = 'live' THEN RETURN NEW; END IF;

  PERFORM pg_advisory_xact_lock(hashtext('live_streams:' || NEW.church_id::text));

  SELECT count(*) INTO v_count
    FROM public.live_streams
   WHERE church_id = NEW.church_id
     AND status = 'live'
     AND id <> NEW.id;

  v_max := COALESCE((private.stream_capabilities(NEW.church_id) ->> 'concurrent_streams')::int, 1);
  IF v_count >= v_max THEN
    RAISE EXCEPTION 'concurrent_streams_exceeded';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_live_streams_concurrency ON public.live_streams;
CREATE TRIGGER trg_live_streams_concurrency
  BEFORE INSERT OR UPDATE OF status ON public.live_streams
  FOR EACH ROW EXECUTE FUNCTION private.enforce_stream_concurrency();

DROP INDEX IF EXISTS public.ux_live_streams_one_live_per_church;

-- ---------------------------------------------------------------------------
-- 6. Delivered-minute accounting (the real cost driver)
-- ---------------------------------------------------------------------------
-- Cloudflare bills DELIVERED minutes = viewers x minutes. stream_view_sessions
-- already records watched_seconds per viewer, so this is the honest number to
-- show in the COA console and to use for plan fair-use.
CREATE OR REPLACE FUNCTION public.get_tenant_delivery_usage(
  p_church_id uuid,
  p_days integer DEFAULT 30
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_tenancy uuid;
  v_caller  text;
  v_days    integer := GREATEST(1, LEAST(365, COALESCE(p_days, 30)));
  v_since   timestamptz := now() - (GREATEST(1, LEAST(365, COALESCE(p_days, 30))) || ' days')::interval;
  v_delivered numeric := 0;
  v_viewers   integer := 0;
  v_streams   integer := 0;
  v_sessions  integer := 0;
  v_fair_use  integer := 0;
BEGIN
  v_tenancy := private.resolve_stream_tenancy_id(p_church_id);
  IF v_tenancy IS NULL THEN
    RETURN jsonb_build_object('error', 'unknown_church');
  END IF;

  IF auth.uid() IS NOT NULL AND NOT COALESCE(public.is_platform_staff(), false) THEN
    SELECT p.tenant_id INTO v_caller FROM public.profiles p WHERE p.id = auth.uid();
    IF v_caller IS NULL OR v_caller::text <> v_tenancy::text THEN
      RAISE EXCEPTION 'not_your_church';
    END IF;
  END IF;

  SELECT COALESCE(SUM(s.watched_seconds), 0) / 60.0,
         count(DISTINCT s.user_id),
         count(DISTINCT s.stream_id),
         count(*)
    INTO v_delivered, v_viewers, v_streams, v_sessions
    FROM public.stream_view_sessions s
    JOIN public.live_streams ls ON ls.id = s.stream_id
   WHERE ls.church_id = v_tenancy
     AND s.joined_at >= v_since;

  v_fair_use := COALESCE((private.stream_entitlement_core(v_tenancy) ->> 'max_viewers')::int, 0);

  RETURN jsonb_build_object(
    'church_id',       v_tenancy,
    'days',            v_days,
    'delivered_minutes', round(v_delivered, 2),
    'unique_viewers',  v_viewers,
    'streams',         v_streams,
    'sessions',        v_sessions,
    'fair_use_viewers', v_fair_use,
    'estimated_delivery_cost_usd',
      round(v_delivered / 1000.0
            * COALESCE(private.stream_setting_int('cf_stream_delivery_usd_per_1000_min', 1), 1), 2));
END;
$$;

REVOKE ALL ON FUNCTION public.get_tenant_delivery_usage(uuid, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_tenant_delivery_usage(uuid, integer) TO authenticated, service_role;
