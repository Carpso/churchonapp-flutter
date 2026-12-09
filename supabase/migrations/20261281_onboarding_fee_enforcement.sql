-- 20261281_onboarding_fee_enforcement.sql
--
-- Makes the one-time church onboarding fee (K500) ENFORCED and auditable, and
-- fixes the client write that was silently rejected.
--
-- Why this exists
-- ---------------
-- 1. `home_subscription_paywall` writes `churches.onboarding_balance_due` after an
--    installment payment. That column NEVER EXISTED, so PostgREST rejected the
--    whole UPDATE (42703): the payment reference and `payment_submitted_at` were
--    never persisted either, and `Tenant.onboardingBalanceDue` always read 0.
-- 2. `sync_church_onboarding_fee` required a SINGLE confirmed row with
--    `amount >= fee`, so the 50/50 installment option could never approve the
--    church (2 x K250 summed to K500 but neither row qualified).
-- 3. The fee was a soft config value: an operator (or a stale remote-config row)
--    could set it below K500, and any confirmed payment >= the fee counted as the
--    onboarding fee, including ordinary giving.
--
-- What this migration does
-- ------------------------
-- A. Adds the missing `onboarding_balance_due` column.
-- B. Enforces a K500 MINIMUM on the `onboarding_fee` setting (trigger).
-- C. Rewrites `sync_church_onboarding_fee` to:
--      - sum every confirmed payment explicitly tagged `onboarding_fee`
--        (so installments work),
--      - keep a legacy fallback for untagged single payments >= the fee,
--      - persist the outstanding balance,
--      - never approve below the fee.
--
-- Safe to re-run.

-- ── A. The column the client already writes ─────────────────────────────────
ALTER TABLE public.churches
  ADD COLUMN IF NOT EXISTS onboarding_balance_due numeric NOT NULL DEFAULT 0;

COMMENT ON COLUMN public.churches.onboarding_balance_due IS
  'Outstanding part of the one-time K500 onboarding fee after installments. 0 = settled.';

-- ── B. K500 floor on the setting ────────────────────────────────────────────
INSERT INTO public.platform_settings (key, value)
VALUES ('onboarding_fee', '500')
ON CONFLICT (key) DO NOTHING;

-- Normalise any existing value below the floor (and any non-numeric value).
UPDATE public.platform_settings
   SET value = '500'
 WHERE key = 'onboarding_fee'
   AND (value !~ '^[0-9]+(\.[0-9]+)?$' OR value::numeric < 500);

CREATE OR REPLACE FUNCTION public.enforce_onboarding_fee_floor()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NEW.key = 'onboarding_fee' THEN
    IF NEW.value !~ '^[0-9]+(\.[0-9]+)?$' THEN
      RAISE EXCEPTION 'onboarding_fee must be a number (got %)', NEW.value;
    END IF;
    IF NEW.value::numeric < 500 THEN
      RAISE EXCEPTION
        'onboarding_fee cannot be below K500 (got %). The onboarding fee is mandatory for every church tenant.',
        NEW.value;
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_onboarding_fee_floor ON public.platform_settings;
CREATE TRIGGER trg_onboarding_fee_floor
  BEFORE INSERT OR UPDATE ON public.platform_settings
  FOR EACH ROW EXECUTE FUNCTION public.enforce_onboarding_fee_floor();

-- ── C. Sum-based, category-aware auto-approval ───────────────────────────────
CREATE OR REPLACE FUNCTION public.sync_church_onboarding_fee(p_tenant_id text DEFAULT NULL)
RETURNS int
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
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
    ELSE
      UPDATE public.churches
         SET onboarding_balance_due = v_bal
       WHERE id = v_row.id
         AND onboarding_balance_due IS DISTINCT FROM v_bal;
    END IF;
  END LOOP;

  RETURN v_n;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.sync_church_onboarding_fee(text) FROM anon;
REVOKE EXECUTE ON FUNCTION public.sync_church_onboarding_fee(text) FROM PUBLIC;

-- Backfill balances for every church that has not settled the fee.
SELECT public.sync_church_onboarding_fee(NULL);
