-- 20261309 — AI health monitoring (DropOff pattern) + profile tenancy sync +
-- lps-settle cron moved to the canonical lenco-settle function.
--
-- 1. profiles tenancy sync: `tenant_id` (text, → tenants.id) and `church_id`
--    (uuid, → churches.id) drifted apart in production (3 mismatched rows,
--    members invisible in tenant-scoped lists). A BEFORE trigger now keeps
--    them consistent: tenant_id is authoritative; church_id is derived from
--    it (and tenant_id from church_id when only church_id is set).
--
-- 2. ai_health_checks: the `ai-health-check` Edge Function probes Workers AI
--    (primary, free tier via our own Worker bridge) and the HuggingFace
--    fallback every 5 minutes via pg_cron, records one row per provider plus
--    a summary row, and alerts staff on the first failure and every 6th
--    consecutive failure (same cadence as DropOff's uptime monitor).
--
-- 3. The settlement cron now calls `lenco-settle` (the canonical name; the
--    identical `lipila-settle` stays deployed for older app builds). The
--    settlement engine itself already routes disbursements to Lenco whenever
--    it is configured (`_shared/settlement.ts`), so this is a rename of the
--    entrypoint, not a behaviour change.

-- ── 1. Profile tenancy sync ─────────────────────────────────────────────────

CREATE OR REPLACE FUNCTION public.sync_profile_tenancy()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
  v_tenant_church uuid;
  v_church_tenant text;
BEGIN
  BEGIN
    IF NEW.tenant_id IS NOT NULL AND NEW.tenant_id <> '' THEN
      -- The church that belongs to this tenant (1:1 in this schema; seeded
      -- churches share the tenant uuid, production churches link via FK).
      SELECT c.id INTO v_tenant_church
      FROM public.churches c
      WHERE c.tenant_id::text = NEW.tenant_id
      LIMIT 1;

      IF v_tenant_church IS NOT NULL THEN
        IF NEW.church_id IS NULL THEN
          NEW.church_id := v_tenant_church;
        ELSE
          SELECT c.tenant_id::text INTO v_church_tenant
          FROM public.churches c
          WHERE c.id = NEW.church_id;

          IF v_church_tenant IS NOT NULL AND v_church_tenant <> NEW.tenant_id THEN
            NEW.church_id := v_tenant_church;
          END IF;
        END IF;
      END IF;
    ELSIF NEW.church_id IS NOT NULL THEN
      SELECT c.tenant_id::text INTO NEW.tenant_id
      FROM public.churches c
      WHERE c.id = NEW.church_id;
    END IF;
  EXCEPTION WHEN OTHERS THEN
    -- Tenancy bookkeeping must never break a profile write.
    NULL;
  END;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_sync_profile_tenancy ON public.profiles;
CREATE TRIGGER trg_sync_profile_tenancy
  BEFORE INSERT OR UPDATE OF tenant_id, church_id ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION public.sync_profile_tenancy();

-- Backfill (the trigger also fires on these UPDATEs and converges each row).
-- a) tenant set, church missing → derive church from tenant.
UPDATE public.profiles p
SET church_id = c.id
FROM public.churches c
WHERE p.church_id IS NULL
  AND p.tenant_id IS NOT NULL AND p.tenant_id <> ''
  AND c.tenant_id::text = p.tenant_id;

-- b) church set, tenant missing → derive tenant from church.
UPDATE public.profiles p
SET tenant_id = c.tenant_id::text
FROM public.churches c
WHERE (p.tenant_id IS NULL OR p.tenant_id = '')
  AND p.church_id IS NOT NULL
  AND c.tenant_id IS NOT NULL
  AND c.id = p.church_id;

-- c) both set but inconsistent → tenant_id wins (all app queries scope on it).
UPDATE public.profiles p
SET church_id = tc.id
FROM public.churches tc, public.churches cc
WHERE p.church_id IS NOT NULL
  AND p.tenant_id IS NOT NULL AND p.tenant_id <> ''
  AND cc.id = p.church_id
  AND cc.tenant_id IS NOT NULL
  AND cc.tenant_id::text <> p.tenant_id
  AND tc.tenant_id::text = p.tenant_id
  AND tc.id = (
    SELECT c2.id FROM public.churches c2
    WHERE c2.tenant_id::text = p.tenant_id
    ORDER BY c2.id LIMIT 1
  );

-- ── 2. AI health checks ─────────────────────────────────────────────────────

CREATE TABLE IF NOT EXISTS public.ai_health_checks (
  id              uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  provider        text NOT NULL,             -- 'workers-ai' | 'huggingface' | 'summary'
  ok              boolean NOT NULL,
  latency_ms      integer,
  detail          text,
  active_provider text,
  created_at      timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_ai_health_checks_created
  ON public.ai_health_checks (created_at DESC);

ALTER TABLE public.ai_health_checks ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS ai_health_checks_select_staff ON public.ai_health_checks;
CREATE POLICY ai_health_checks_select_staff
  ON public.ai_health_checks FOR SELECT
  TO authenticated
  USING (public.is_admin_or_employee());

-- Latest row per provider (summary + each configured provider).
CREATE OR REPLACE FUNCTION public.get_ai_health_latest()
RETURNS TABLE (
  provider text,
  ok boolean,
  latency_ms integer,
  detail text,
  active_provider text,
  created_at timestamptz
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT public.is_admin_or_employee() THEN
    RETURN;
  END IF;
  RETURN QUERY
  SELECT DISTINCT ON (h.provider)
    h.provider, h.ok, h.latency_ms, h.detail, h.active_provider, h.created_at
  FROM public.ai_health_checks h
  ORDER BY h.provider, h.created_at DESC;
END;
$$;

-- Summary history for the COA console chart (one row per probe run).
CREATE OR REPLACE FUNCTION public.get_ai_health_history(p_days integer DEFAULT 7)
RETURNS TABLE (
  ok boolean,
  latency_ms integer,
  detail text,
  active_provider text,
  created_at timestamptz
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NOT public.is_admin_or_employee() THEN
    RETURN;
  END IF;
  RETURN QUERY
  SELECT h.ok, h.latency_ms, h.detail, h.active_provider, h.created_at
  FROM public.ai_health_checks h
  WHERE h.provider = 'summary'
    AND h.created_at >= now() - make_interval(days => GREATEST(p_days, 1))
  ORDER BY h.created_at DESC
  LIMIT 2000;
END;
$$;

REVOKE ALL ON FUNCTION public.get_ai_health_latest() FROM PUBLIC;
REVOKE ALL ON FUNCTION public.get_ai_health_history(integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_ai_health_latest() TO authenticated;
GRANT EXECUTE ON FUNCTION public.get_ai_health_history(integer) TO authenticated;

-- ── 3. Cron: lps-settle → lenco-settle, plus the AI probe ───────────────────

DO $$
DECLARE
  v_secret text;
  v_cmd text;
BEGIN
  BEGIN
    v_secret := private.get_cron_secret();
  EXCEPTION WHEN OTHERS THEN
    v_secret := NULL;
  END;

  IF v_secret IS NULL THEN
    RAISE WARNING 'ai/member-sync migration: cron secret not found, cron jobs not rescheduled';
    RETURN;
  END IF;

  -- Settlement entrypoint: canonical Lenco name (identical handler).
  v_cmd := format(
    $cmd$SELECT net.http_post(url := 'https://daboihiudmglwhdfvsku.supabase.co/functions/v1/lenco-settle', headers := %L::jsonb, body := '{"action":"settle"}'::jsonb)$cmd$,
    jsonb_build_object('x-cron-secret', v_secret, 'Content-Type', 'application/json')::text
  );
  BEGIN
    PERFORM cron.unschedule('lps-settle');
  EXCEPTION WHEN OTHERS THEN
    NULL;
  END;
  PERFORM cron.schedule('lps-settle', '*/5 * * * *', v_cmd);

  -- AI health probe every 5 minutes (DropOff uptime-monitor cadence).
  v_cmd := format(
    $cmd$SELECT net.http_post(url := 'https://daboihiudmglwhdfvsku.supabase.co/functions/v1/ai-health-check', headers := %L::jsonb, body := '{"action":"probe"}'::jsonb)$cmd$,
    jsonb_build_object('x-cron-secret', v_secret, 'Content-Type', 'application/json')::text
  );
  BEGIN
    PERFORM cron.unschedule('ai-health-probe');
  EXCEPTION WHEN OTHERS THEN
    NULL;
  END;
  PERFORM cron.schedule('ai-health-probe', '*/5 * * * *', v_cmd);

  RAISE NOTICE 'lps-settle now calls lenco-settle; ai-health-probe scheduled every 5 min';
END $$;
