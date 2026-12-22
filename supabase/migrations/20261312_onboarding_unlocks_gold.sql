-- 20261312 - The onboarding fee unlocks ONE MONTH OF GOLD (not Platinum),
-- then the church falls back to free Silver unless a plan is paid.
--
-- WHY: Platinum includes 3,000 broadcast minutes/week at 1080p. The bill that
-- actually hurts is Cloudflare Stream DELIVERY (viewers x minutes, $1 per
-- 1,000 delivered minutes) - a big Platinum audience can cost real money that
-- a one-time K500 never covers. Gold (900 min/week, 720p, 1,000 viewers) keeps
-- the onboarding month useful without handing out the top streaming tier.
--
-- The grant happens exactly ONCE per church (`onboarding_gold_granted_at`),
-- so a later lapse back to Silver can never re-trigger it.

ALTER TABLE public.churches
  ADD COLUMN IF NOT EXISTS onboarding_gold_granted_at timestamptz;

CREATE OR REPLACE FUNCTION public.sync_church_onboarding_fee(p_tenant_id text DEFAULT NULL::text)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_fee   numeric;
  v_row   record;
  v_paid  numeric;
  v_bal   numeric;
  v_n     int := 0;
BEGIN
  -- The price is server-derived and can never fall below K500.
  SELECT GREATEST(
           COALESCE(
             (SELECT NULLIF(value, '')::numeric
                FROM public.platform_settings
               WHERE key = 'onboarding_fee'
               LIMIT 1),
             500),
           500)
    INTO v_fee;

  FOR v_row IN
    SELECT id, tenant_id
      FROM public.churches
     WHERE tenant_id IS NOT NULL
       AND (p_tenant_id IS NULL OR tenant_id::text = p_tenant_id)
  LOOP
    -- Explicitly tagged onboarding payments (installments included).
    SELECT COALESCE(SUM(amount), 0)
      INTO v_paid
      FROM public.coa_payments
     WHERE status IN ('approved', 'completed', 'confirmed', 'settled')
       AND metadata->>'tenant_id' = v_row.tenant_id::text
       AND (metadata->>'service_type' = 'onboarding_fee'
            OR metadata->>'category' = 'onboarding_fee');

    -- Legacy fallback: a single untagged payment that covers the full fee. Kept
    -- so payments started before tagging existed still reconcile - but ordinary
    -- giving (which is tagged with its own category) can never satisfy it.
    IF v_paid <= 0 THEN
      SELECT COALESCE(SUM(amount), 0)
        INTO v_paid
        FROM public.coa_payments
       WHERE status IN ('approved', 'completed', 'confirmed', 'settled')
         AND metadata->>'tenant_id' = v_row.tenant_id::text
         AND amount >= v_fee
         AND COALESCE(metadata->>'service_type', '') = ''
         AND COALESCE(metadata->>'category', '') = '';
    END IF;

    v_bal := GREATEST(v_fee - v_paid, 0);

    IF v_paid >= v_fee THEN
      UPDATE public.churches
         SET onboarding_fee_paid = true,
             onboarding_fee_paid_at = COALESCE(onboarding_fee_paid_at, now()),
             onboarding_fee_ref = COALESCE(onboarding_fee_ref, v_row.tenant_id::text),
             subscription_status = 'active',
             onboarding_balance_due = 0
       WHERE id = v_row.id
         AND COALESCE(onboarding_fee_paid, false) = false;

      IF FOUND THEN
        v_n := v_n + 1;
      END IF;

      -- ONE month of Gold, granted once. A church that already paid for a
      -- better plan is never downgraded by this.
      UPDATE public.churches
         SET plan = 'gold',
             subscription_status = 'active',
             subscription_ends_at =
               GREATEST(COALESCE(subscription_ends_at, now()), now()) + interval '30 days',
             onboarding_gold_granted_at = now()
       WHERE id = v_row.id
         AND onboarding_gold_granted_at IS NULL
         AND COALESCE(plan, 'silver') = 'silver';
    ELSE
      UPDATE public.churches
         SET onboarding_balance_due = v_bal
       WHERE id = v_row.id
         AND onboarding_balance_due IS DISTINCT FROM v_bal;
    END IF;
  END LOOP;

  RETURN v_n;
END;
$function$;

CREATE OR REPLACE FUNCTION public.expire_church_trials()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_n int := 0;
BEGIN
  UPDATE public.churches
     SET subscription_status = 'expired'
   WHERE subscription_ends_at IS NOT NULL
     AND subscription_ends_at < now()
     AND COALESCE(subscription_status, 'trial') NOT IN ('expired', 'cancelled', 'suspended');

  GET DIAGNOSTICS v_n = ROW_COUNT;

  -- A lapsed paid plan falls back to free Silver after a 7-day grace (the
  -- same grace private.stream_entitlement_core uses). The onboarding Gold
  -- month is one-off and never re-granted, so this cannot loop.
  UPDATE public.churches
     SET plan = 'silver'
   WHERE plan IN ('gold', 'platinum')
     AND subscription_ends_at IS NOT NULL
     AND subscription_ends_at < now() - interval '7 days';

  RETURN v_n;
END;
$function$;
