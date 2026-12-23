-- ============================================================================
-- 20261325_bookshop_sales_cut.sql
-- Bookshops are FREE forever: no onboarding fee, no subscription, no plan caps.
-- The platform earns only a SALES CUT, and this makes that cut real.
--
-- BEFORE: the buyer's checkout called enqueue_payout_task(source 'order',
-- payment_ref '<paymentRef>-<vendorId>', gross = the full item total). That
-- task could never settle:
--   * `source 'order'` has no case in the settlement engine -> unknown_source
--     -> the task was marked failed,
--   * the SUFFIXED payment ref matches no coa_payments row, so the payment
--     could never be verified,
--   * no commission was applied anywhere, and the fallback "seller phone" was
--     the COA treasury number.
-- So a bookshop was paid nothing, and the platform kept everything.
--
-- NOW: one server-side ledger per paid order.
--   * gross      = order merchandise (total - delivery fee, which belongs to
--                  the courier)
--   * commission = gross x platform_settings.bookshop_commission_percent
--   * net        = what the bookshop receives via a payout task
-- The client only ASKS for settlement (it never states an amount), and the
-- payout task is anchored to the REAL payment reference so the settlement
-- engine can verify the money before paying.
-- ============================================================================

INSERT INTO public.platform_settings (key, value)
VALUES ('bookshop_commission_percent', '0.10')
ON CONFLICT (key) DO NOTHING;

-- Zambian MSISDN normaliser (there is no SQL one in the schema): 09xxxxxxxx,
-- 9xxxxxxxx or +260... -> 260xxxxxxxxx; anything else -> NULL.
CREATE OR REPLACE FUNCTION private.normalize_zm_phone(p text)
RETURNS text
LANGUAGE sql
IMMUTABLE
AS $$
  WITH digits AS (SELECT regexp_replace(COALESCE(p, ''), '[^0-9]', '', 'g') AS d)
  SELECT CASE
    WHEN d ~ '^260[0-9]{9}$' THEN d
    WHEN d ~ '^0[0-9]{9}$'   THEN '260' || substr(d, 2)
    WHEN d ~ '^[0-9]{9}$'    THEN '260' || d
    ELSE NULL
  END FROM digits;
$$;

CREATE TABLE IF NOT EXISTS public.bookshop_sales (
  id                 uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  order_id           uuid NOT NULL UNIQUE,
  bookshop_tenant_id uuid NOT NULL,
  owner_id           uuid,
  payment_ref        text,
  gross              numeric NOT NULL DEFAULT 0,
  commission         numeric NOT NULL DEFAULT 0,
  net                numeric NOT NULL DEFAULT 0,
  payout_task_id     uuid,
  status             text NOT NULL DEFAULT 'pending', -- pending|paid|failed
  created_at         timestamptz NOT NULL DEFAULT now(),
  updated_at         timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_bookshop_sales_tenant
  ON public.bookshop_sales (bookshop_tenant_id, created_at DESC);

ALTER TABLE public.bookshop_sales ENABLE ROW LEVEL SECURITY;

-- The shop sees its own sales. The COA team sees everything.
DROP POLICY IF EXISTS "bookshop_sales_read" ON public.bookshop_sales;
CREATE POLICY "bookshop_sales_read"
  ON public.bookshop_sales FOR SELECT TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.profiles p
      WHERE p.id = auth.uid()
        AND (
          p.tenant_id::uuid = bookshop_sales.bookshop_tenant_id
          OR p.role IN ('superadmin', 'super_admin', 'coa_employee', 'employee')
        )
    )
  );

-- ── Server-side settlement of one paid order ─────────────────────────────
CREATE OR REPLACE FUNCTION public.settle_bookshop_sale(p_order_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid      uuid := auth.uid();
  v_order    public.orders%ROWTYPE;
  v_shop     public.bookshops%ROWTYPE;
  v_pct      numeric := 0.10;
  v_gross    numeric;
  v_comm     numeric;
  v_net      numeric;
  v_sale_id  uuid;
  v_task_id  uuid;
  v_phone    text;
  v_existing public.bookshop_sales%ROWTYPE;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'not authenticated'; END IF;

  SELECT * INTO v_order FROM public.orders WHERE id = p_order_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'order_not_found');
  END IF;

  SELECT * INTO v_shop FROM public.bookshops
   WHERE tenant_id = v_order.tenant_id LIMIT 1;

  -- Only the buyer, the shop's people, or platform staff may trigger this.
  IF v_uid <> v_order.user_id
     AND NOT EXISTS (
       SELECT 1 FROM public.profiles p
       WHERE p.id = v_uid
         AND (p.tenant_id::uuid = v_order.tenant_id
              OR p.role IN ('superadmin', 'super_admin', 'coa_employee', 'employee')))
  THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_allowed');
  END IF;

  IF COALESCE(v_order.payment_status, '') <> 'paid'
     OR COALESCE(v_order.payment_reference, '') = '' THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'order_not_paid');
  END IF;

  SELECT * INTO v_existing FROM public.bookshop_sales WHERE order_id = p_order_id;
  IF FOUND THEN
    RETURN jsonb_build_object('ok', true, 'already_settled', true,
                              'sale_id', v_existing.id,
                              'net', v_existing.net,
                              'commission', v_existing.commission);
  END IF;

  SELECT COALESCE((SELECT value::numeric FROM public.platform_settings
                    WHERE key = 'bookshop_commission_percent' LIMIT 1), 0.10)
    INTO v_pct;
  v_pct := GREATEST(LEAST(v_pct, 0.9), 0);

  -- The delivery fee is the courier's, not merchandise revenue.
  v_gross := GREATEST(COALESCE(v_order.total_amount, 0)
                      - COALESCE(v_order.delivery_fee, 0), 0);
  IF v_gross <= 0 THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'nothing_to_settle');
  END IF;
  v_comm := round(v_gross * v_pct, 2);
  v_net  := v_gross - v_comm;

  INSERT INTO public.bookshop_sales
    (order_id, bookshop_tenant_id, owner_id, payment_ref, gross, commission, net)
  VALUES
    (p_order_id, v_order.tenant_id, v_shop.owner_id, v_order.payment_reference,
     v_gross, v_comm, v_net)
  ON CONFLICT (order_id) DO NOTHING
  RETURNING id INTO v_sale_id;

  IF v_sale_id IS NULL THEN
    SELECT * INTO v_existing FROM public.bookshop_sales WHERE order_id = p_order_id;
    RETURN jsonb_build_object('ok', true, 'already_settled', true,
                              'sale_id', v_existing.id, 'net', v_existing.net);
  END IF;

  -- Recipient phone: the shop's contact if it is a phone, else the owner's.
  v_phone := private.normalize_zm_phone(v_shop.contact);
  IF v_phone IS NULL THEN
    SELECT private.normalize_zm_phone(phone_number) INTO v_phone
      FROM public.profiles WHERE id = v_shop.owner_id;
  END IF;

  INSERT INTO public.payout_tasks
    (user_id, source, source_ref, payment_ref, recipient_user_id,
     recipient_phone, gross_amount, status, tenant_id)
  VALUES
    (v_shop.owner_id, 'order', v_sale_id::text, v_order.payment_reference,
     v_shop.owner_id, v_phone, v_net, 'pending', v_order.tenant_id::text)
  RETURNING id INTO v_task_id;

  UPDATE public.bookshop_sales
     SET payout_task_id = v_task_id, updated_at = now()
   WHERE id = v_sale_id;

  RETURN jsonb_build_object('ok', true, 'sale_id', v_sale_id,
                            'payout_task_id', v_task_id,
                            'gross', v_gross, 'commission', v_comm,
                            'net', v_net, 'recipient_phone', v_phone,
                            'commission_percent', v_pct);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.settle_bookshop_sale(uuid) FROM anon;
REVOKE EXECUTE ON FUNCTION public.settle_bookshop_sale(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.settle_bookshop_sale(uuid) TO authenticated;

-- Keep the ledger honest when the task is paid or failed.
CREATE OR REPLACE FUNCTION private.sync_bookshop_sale_status()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF NEW.status NOT IN ('paid', 'failed', 'cancelled') THEN RETURN NEW; END IF;
  UPDATE public.bookshop_sales
     SET status = CASE WHEN NEW.status = 'paid' THEN 'paid' ELSE 'failed' END,
         updated_at = now()
   WHERE payout_task_id = NEW.id;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_sync_bookshop_sale_status ON public.payout_tasks;
CREATE TRIGGER trg_sync_bookshop_sale_status
  AFTER UPDATE OF status ON public.payout_tasks
  FOR EACH ROW EXECUTE FUNCTION private.sync_bookshop_sale_status();
