-- 20261313 - Enforce the plan caps the app advertises.
--
-- Until now `maxMembers`, `eventsPerMonth`, `marketplaceListingsPerMonth` and
-- `kaelAiQueriesPerMonth` were DISPLAY-ONLY: nothing checked them, so a free
-- Silver church had exactly the same limits as a paid Platinum one and a plan
-- bought nothing beyond streaming. The app now advertises only enforced
-- capabilities; this migration makes the non-streaming caps real.
--
-- Design rules:
--   * Caps live in `platform_settings` (editable from Subscription Pricing),
--     never hardcoded here.
--   * `-1` means unlimited.
--   * Only INSERTs that would GROW usage are checked; updates, deletes and
--     platform staff / service-role writes are never blocked.
--   * A blocked write raises `plan_<cap>_reached` with SQLSTATE P0001 and a
--     human message the client maps to an upgrade prompt.
--
-- NOT APPLIED in the session that wrote it (no DB access) - run deploy.ps1.

-- ── Cap values (seeded from the current PlanLimits) ─────────────────────────
INSERT INTO public.platform_settings (key, value) VALUES
  ('plan_silver_max_members', '100'),
  ('plan_gold_max_members', '500'),
  ('plan_platinum_max_members', '-1'),
  ('plan_silver_events_per_month', '10'),
  ('plan_gold_events_per_month', '50'),
  ('plan_platinum_events_per_month', '-1'),
  ('plan_silver_marketplace_listings_per_month', '5'),
  ('plan_gold_marketplace_listings_per_month', '50'),
  ('plan_platinum_marketplace_listings_per_month', '-1')
ON CONFLICT (key) DO NOTHING;

-- ── Resolver: the plan a tenancy is actually entitled to ────────────────────
-- Mirrors Tenant.effectivePlan / private.stream_entitlement_core: a paid plan
-- only lasts while it is paid (7-day grace), otherwise the church is Silver.
CREATE OR REPLACE FUNCTION public.tenant_effective_plan(p_tenant_id text)
RETURNS text
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COALESCE((
    SELECT CASE
      WHEN c.plan IN ('gold', 'platinum')
           AND c.subscription_ends_at IS NOT NULL
           AND c.subscription_ends_at < now() - interval '7 days'
        THEN 'silver'
      ELSE COALESCE(c.plan, 'silver')
    END
    FROM public.churches c
    WHERE c.tenant_id::text = p_tenant_id OR c.id::text = p_tenant_id
    ORDER BY (c.tenant_id::text = p_tenant_id) DESC
    LIMIT 1
  ), 'silver');
$$;

CREATE OR REPLACE FUNCTION public.plan_cap(p_tenant_id text, p_cap text)
RETURNS integer
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_plan text;
  v_key  text;
  v_val  text;
BEGIN
  IF p_tenant_id IS NULL OR p_tenant_id = '' THEN
    RETURN -1; -- no tenancy: nothing to enforce
  END IF;
  v_plan := public.tenant_effective_plan(p_tenant_id);
  IF v_plan NOT IN ('silver', 'gold', 'platinum') THEN
    v_plan := 'silver';
  END IF;
  v_key := 'plan_' || v_plan || '_' || p_cap;
  SELECT value INTO v_val FROM public.platform_settings WHERE key = v_key LIMIT 1;
  IF v_val IS NULL THEN
    RETURN -1;
  END IF;
  RETURN COALESCE(NULLIF(v_val, '')::integer, -1);
EXCEPTION WHEN OTHERS THEN
  -- A misconfigured cap must never block a write.
  RETURN -1;
END;
$$;

REVOKE ALL ON FUNCTION public.tenant_effective_plan(text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.plan_cap(text, text) FROM PUBLIC;

-- ── Member cap: joining a church (profiles.tenant_id write) ────────────────
CREATE OR REPLACE FUNCTION public.enforce_plan_member_cap()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_cap   integer;
  v_count integer;
BEGIN
  IF NEW.tenant_id IS NULL OR NEW.tenant_id = '' THEN
    RETURN NEW;
  END IF;
  IF TG_OP = 'UPDATE' AND NEW.tenant_id IS NOT DISTINCT FROM OLD.tenant_id THEN
    RETURN NEW;
  END IF;
  -- Only real end users are capped (service role / staff bypass).
  IF current_setting('role', true) = 'service_role'
     OR auth.uid() IS NULL
     OR EXISTS (
       SELECT 1 FROM public.profiles p
       WHERE p.id = auth.uid()
         AND p.role IN ('superadmin', 'super_admin', 'coa_employee', 'employee')
     ) THEN
    RETURN NEW;
  END IF;

  v_cap := public.plan_cap(NEW.tenant_id, 'max_members');
  IF v_cap < 0 THEN
    RETURN NEW;
  END IF;

  SELECT count(*) INTO v_count
  FROM public.profiles p
  WHERE p.tenant_id = NEW.tenant_id
    AND p.id <> NEW.id;

  IF v_count >= v_cap THEN
    RAISE EXCEPTION 'plan_member_cap_reached'
      USING DETAIL = format('This church reached its plan limit of %s members. The church can upgrade its plan to add more.', v_cap),
            HINT = 'Ask the church leadership to upgrade, or join another church.';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_enforce_plan_member_cap ON public.profiles;
CREATE TRIGGER trg_enforce_plan_member_cap
  BEFORE INSERT OR UPDATE OF tenant_id ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION public.enforce_plan_member_cap();

-- ── Event cap: events created per month per tenancy ────────────────────────
CREATE OR REPLACE FUNCTION public.enforce_plan_event_cap()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_tenant text := COALESCE(NEW.tenant_id::text, '');
  v_cap    integer;
  v_count  integer;
BEGIN
  IF v_tenant = '' THEN
    RETURN NEW;
  END IF;
  IF current_setting('role', true) = 'service_role' THEN
    RETURN NEW;
  END IF;
  v_cap := public.plan_cap(v_tenant, 'events_per_month');
  IF v_cap < 0 THEN
    RETURN NEW;
  END IF;
  SELECT count(*) INTO v_count
  FROM public.events e
  WHERE e.tenant_id::text = v_tenant
    AND e.created_at >= date_trunc('month', now());
  IF v_count >= v_cap THEN
    RAISE EXCEPTION 'plan_event_cap_reached'
      USING DETAIL = format('This church reached its plan limit of %s events this month.', v_cap);
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_enforce_plan_event_cap ON public.events;
CREATE TRIGGER trg_enforce_plan_event_cap
  BEFORE INSERT ON public.events
  FOR EACH ROW EXECUTE FUNCTION public.enforce_plan_event_cap();

-- ── Marketplace listing cap ────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.enforce_plan_listing_cap()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_tenant text := COALESCE(NEW.tenant_id::text, '');
  v_cap    integer;
  v_count  integer;
BEGIN
  IF v_tenant = '' THEN
    RETURN NEW; -- global COA listings are not a church's quota
  END IF;
  IF current_setting('role', true) = 'service_role' THEN
    RETURN NEW;
  END IF;
  v_cap := public.plan_cap(v_tenant, 'marketplace_listings_per_month');
  IF v_cap < 0 THEN
    RETURN NEW;
  END IF;
  SELECT count(*) INTO v_count
  FROM public.marketplace_items m
  WHERE m.tenant_id::text = v_tenant
    AND m.created_at >= date_trunc('month', now());
  IF v_count >= v_cap THEN
    RAISE EXCEPTION 'plan_listing_cap_reached'
      USING DETAIL = format('This church reached its plan limit of %s marketplace listings this month.', v_cap);
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_enforce_plan_listing_cap ON public.marketplace_items;
CREATE TRIGGER trg_enforce_plan_listing_cap
  BEFORE INSERT ON public.marketplace_items
  FOR EACH ROW EXECUTE FUNCTION public.enforce_plan_listing_cap();

-- NOTE: kaelAiQueriesPerMonth is intentionally NOT enforced here. Kael calls
-- go through the Edge functions (no per-tenant counter table), so enforcing it
-- needs a usage counter written by `_shared/ai.ts` plus a monthly reset - a
-- separate change that must be deployed together with the functions.
