-- ============================================================================
-- 20261326_entity_payout_momo_and_seller_verification.sql
--
-- Four production gaps, fixed together because they share one root cause:
-- THE ENTITY THAT SELLS IS NOT THE ENTITY THAT GETS PAID, AND THE ENTITY THAT
-- WRITES IS NOT THE ENTITY THAT SELLS.
--
-- 1. PER-ENTITY PAYOUT MONEY.
--    Only churches had a payout number (`churches.treasurer_phone`). A bookshop
--    was paid to `bookshops.contact` (often the church office) or to the
--    owner's personal number, and an individual marketplace seller had nothing
--    of their own. Now:
--      * `profiles.payout_momo_number` / `payout_network`  -> the seller,
--      * `bookshops.payout_momo_number` / `payout_network` -> the shop.
--    A church/COA number is NEVER a seller fallback.
--
-- 2. THE SETTLEMENT PAID THE WRONG PERSON.
--    `settle_bookshop_sale` looked the shop up by `orders.tenant_id`, which is
--    the BUYER's church (checkout stamps the buyer's current tenant), so a sale
--    made by another church's bookshop was attributed to the buyer's church -
--    or to nobody at all. It also made ONE ledger row per order, so a cart with
--    items from two sellers paid only one of them.
--    Now the seller is resolved from `order_items.vendor_id` (per seller) and
--    each seller gets their own ledger row + payout task.
--
-- 3. WRITER APPROVAL OVERWROTE THE SELLER ROLE.
--    `notify_writer_approved()` did `UPDATE profiles SET role='writer'`, so an
--    approved writer LOST `vendor`/`merchant`/`bookshop_owner` and with it the
--    seller dashboard. Writer status is already recorded in
--    `writer_applications` (see `verified_writer_ids()`), so the role write is
--    removed - here and in the Dart client.
--
-- 4. SELLER VERIFICATION HAD NO PUBLIC SIGNAL.
--    `verified_writer_ids()` exists for writers; there was no equivalent for
--    sellers, so the UI could only badge by `profiles.role`. Added
--    `verified_seller_ids()` (verified identity + a seller role/listing, or a
--    verified bookshop owner).
--
-- Also guarded: `profiles.is_verified` / `kyc_status` could be written by the
-- member themselves through `profiles_update_own` (a member could self-verify).
-- ============================================================================

-- ── 1. Per-entity payout numbers ────────────────────────────────────────────
ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS payout_momo_number text,
  ADD COLUMN IF NOT EXISTS payout_network     text;

ALTER TABLE public.bookshops
  ADD COLUMN IF NOT EXISTS payout_momo_number text,
  ADD COLUMN IF NOT EXISTS payout_network     text;

COMMENT ON COLUMN public.profiles.payout_momo_number IS
  'The seller''s own mobile-money number for marketplace/bookshop payouts. Never a church or COA treasury number.';
COMMENT ON COLUMN public.bookshops.payout_momo_number IS
  'The bookshop''s own mobile-money number for payouts - separate from any church number.';

-- Safe text -> uuid (profiles.tenant_id is TEXT, most ids are UUID).
CREATE OR REPLACE FUNCTION private.try_uuid(p text)
RETURNS uuid
LANGUAGE plpgsql
IMMUTABLE
AS $$
BEGIN
  RETURN p::uuid;
EXCEPTION WHEN others THEN
  RETURN NULL;
END;
$$;

-- ── 2. Verification columns are staff-owned ────────────────────────────────
-- `profiles_update_own` lets a member update their own row, which included
-- `is_verified`. A member could therefore verify themselves and render a
-- "VERIFIED SELLER" badge. Staff (KYC review) and the service role still write.
CREATE OR REPLACE FUNCTION public.guard_profile_verification()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF (NEW.is_verified IS DISTINCT FROM OLD.is_verified
      OR NEW.kyc_status  IS DISTINCT FROM OLD.kyc_status
      OR NEW.verified_at IS DISTINCT FROM OLD.verified_at
      OR NEW.verified_by IS DISTINCT FROM OLD.verified_by)
     AND auth.uid() IS NOT NULL
     AND COALESCE(current_setting('role', true), '') <> 'service_role'
     AND NOT public.is_platform_staff()
  THEN
    NEW.is_verified := OLD.is_verified;
    NEW.kyc_status  := OLD.kyc_status;
    NEW.verified_at := OLD.verified_at;
    NEW.verified_by := OLD.verified_by;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_guard_profile_verification ON public.profiles;
CREATE TRIGGER trg_guard_profile_verification
  BEFORE UPDATE ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION public.guard_profile_verification();

-- ── 3. Writer approval no longer rewrites the role ────────────────────────
CREATE OR REPLACE FUNCTION public.notify_writer_approved()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $function$
BEGIN
    IF NEW.status = 'approved' AND (OLD IS NULL OR OLD.status != 'approved') THEN
        -- NOTE: this used to do `UPDATE profiles SET role = 'writer'`, which
        -- destroyed a seller's vendor/merchant/bookshop_owner role. Writer
        -- status lives in writer_applications (see verified_writer_ids()).
        INSERT INTO public.notifications (user_id, title, body, type, reference_id)
        VALUES (
            NEW.user_id,
            'Writer Status Approved',
            'Congratulations! Your writer application has been approved. You can now publish articles.',
            'writer_approved',
            NEW.id::text
        );
        PERFORM private.push_to_users(
            ARRAY[NEW.user_id], 'Writer Status Approved',
            'Congratulations! Your writer application has been approved.',
            'writer_approved', 'coa_announcements', NEW.id::text);
    ELSIF NEW.status = 'rejected' AND (OLD IS NULL OR OLD.status != 'rejected') THEN
        INSERT INTO public.notifications (user_id, title, body, type, reference_id)
        VALUES (
            NEW.user_id,
            'Writer Application Update',
            'Your writer application was not approved. Reason: ' || COALESCE(NEW.rejection_reason, 'Not specified'),
            'writer_rejected',
            NEW.id::text
        );
        PERFORM private.push_to_users(
            ARRAY[NEW.user_id], 'Writer Application Update',
            'Your writer application was not approved.',
            'writer_approved', 'coa_announcements', NEW.id::text);
    END IF;
    RETURN NEW;
END;
$function$;

-- ── 4. Verified sellers (the seller counterpart of verified_writer_ids) ────
CREATE OR REPLACE FUNCTION public.verified_seller_ids()
RETURNS TABLE(user_id uuid)
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path = public
AS $$
  SELECT DISTINCT s.seller_id FROM (
    -- Individually verified people who actually sell.
    SELECT p.id AS seller_id
      FROM public.profiles p
     WHERE p.is_verified IS TRUE
       AND (p.role IN ('vendor', 'merchant', 'bookshop_owner', 'store_manager',
                       'assistant', 'cashier')
            OR EXISTS (SELECT 1 FROM public.marketplace_items mi
                        WHERE mi.vendor_id = p.id))
    UNION
    -- Owners of verified bookshops.
    SELECT b.owner_id
      FROM public.bookshops b
     WHERE b.is_verified IS TRUE AND b.owner_id IS NOT NULL
  ) s;
$$;

REVOKE EXECUTE ON FUNCTION public.verified_seller_ids() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION public.verified_seller_ids() FROM anon;
GRANT EXECUTE ON FUNCTION public.verified_seller_ids() TO authenticated;

-- ── 5. One ledger row (and one payout) PER SELLER ─────────────────────────
-- `order_id` was globally unique, so a multi-seller cart could settle once.
ALTER TABLE public.bookshop_sales
  DROP CONSTRAINT IF EXISTS bookshop_sales_order_id_key;
DROP INDEX IF EXISTS public.bookshop_sales_order_id_key;
CREATE UNIQUE INDEX IF NOT EXISTS ux_bookshop_sales_order_owner
  ON public.bookshop_sales (order_id, owner_id);

-- Ledger read policy: `p.tenant_id::uuid` throws for a non-uuid tenant id,
-- which made the whole list error for such members. Compare as text.
DROP POLICY IF EXISTS "bookshop_sales_read" ON public.bookshop_sales;
CREATE POLICY "bookshop_sales_read"
  ON public.bookshop_sales FOR SELECT TO authenticated
  USING (
    owner_id = auth.uid()
    OR EXISTS (
      SELECT 1 FROM public.profiles p
      WHERE p.id = auth.uid()
        AND (
          p.tenant_id = bookshop_sales.bookshop_tenant_id::text
          OR p.role IN ('superadmin', 'super_admin', 'coa_employee', 'employee')
        )
    )
  );

CREATE OR REPLACE FUNCTION public.settle_bookshop_sale(p_order_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid        uuid := auth.uid();
  v_order      public.orders%ROWTYPE;
  v_pct        numeric := 0.10;
  v_shop       public.bookshops%ROWTYPE;
  v_shop_found boolean := false;
  v_profile    public.profiles%ROWTYPE;
  v_gross      numeric;
  v_comm       numeric;
  v_net        numeric;
  v_sale_id    uuid;
  v_task_id    uuid;
  v_phone      text;
  v_existing   public.bookshop_sales%ROWTYPE;
  v_seller     record;
  v_sales      jsonb := '[]'::jsonb;
  v_unassigned numeric := 0;
  v_tenant     uuid;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'not authenticated'; END IF;

  SELECT * INTO v_order FROM public.orders WHERE id = p_order_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'order_not_found');
  END IF;

  -- Buyer, a seller on this order, or platform staff may trigger settlement.
  IF v_uid <> v_order.user_id
     AND NOT public.is_platform_staff()
     AND NOT EXISTS (SELECT 1 FROM public.order_items oi
                      WHERE oi.order_id = p_order_id AND oi.vendor_id = v_uid)
  THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_allowed');
  END IF;

  IF COALESCE(v_order.payment_status, '') <> 'paid'
     OR COALESCE(v_order.payment_reference, '') = '' THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'order_not_paid');
  END IF;

  SELECT COALESCE((SELECT value::numeric FROM public.platform_settings
                    WHERE key = 'bookshop_commission_percent' LIMIT 1), 0.10)
    INTO v_pct;
  v_pct := GREATEST(LEAST(v_pct, 0.9), 0);

  -- One pass per SELLER on the order (the poster of the listing), never the
  -- buyer's church.
  FOR v_seller IN
    SELECT COALESCE(oi.vendor_id, mi.vendor_id) AS seller_id,
           SUM(COALESCE(oi.total_price,
                        COALESCE(oi.unit_price, 0) * COALESCE(oi.quantity, 1)))::numeric AS merchandise
      FROM public.order_items oi
      LEFT JOIN public.marketplace_items mi ON mi.id = oi.item_id
     WHERE oi.order_id = p_order_id
     GROUP BY 1
  LOOP
    v_gross := ROUND(COALESCE(v_seller.merchandise, 0), 2);
    IF v_gross <= 0 THEN CONTINUE; END IF;

    IF v_seller.seller_id IS NULL THEN
      v_unassigned := v_unassigned + v_gross;
      CONTINUE;
    END IF;

    SELECT * INTO v_profile FROM public.profiles WHERE id = v_seller.seller_id;
    IF NOT FOUND THEN
      v_unassigned := v_unassigned + v_gross;
      CONTINUE;
    END IF;

    -- The seller's own shop, only when they belong to a bookshop tenancy.
    v_shop_found := false;
    IF v_profile.tenant_id IS NOT NULL THEN
      SELECT * INTO v_shop FROM public.bookshops b
       WHERE b.tenant_id::text = v_profile.tenant_id
       LIMIT 1;
      v_shop_found := FOUND;
    END IF;
    IF NOT v_shop_found THEN
      -- An owner/staff member whose profile tenancy is not the shop's.
      SELECT * INTO v_shop FROM public.bookshops b
       WHERE b.owner_id = v_profile.id
       LIMIT 1;
      v_shop_found := FOUND;
    END IF;

    SELECT * INTO v_existing FROM public.bookshop_sales
     WHERE order_id = p_order_id AND owner_id = v_profile.id;
    IF FOUND THEN
      v_sales := v_sales || jsonb_build_object(
        'sale_id', v_existing.id, 'already_settled', true, 'net', v_existing.net);
      CONTINUE;
    END IF;

    -- Commission is the platform's cut on BOOKSHOP sales. An individual
    -- seller keeps their merchandise money (COA already charged the buyer a
    -- platform fee at checkout).
    IF v_shop_found THEN
      v_comm := ROUND(v_gross * v_pct, 2);
    ELSE
      v_comm := 0;
    END IF;
    v_net := v_gross - v_comm;

    v_tenant := COALESCE(
      CASE WHEN v_shop_found THEN v_shop.tenant_id END,
      private.try_uuid(v_profile.tenant_id),
      v_order.tenant_id);

    INSERT INTO public.bookshop_sales
      (order_id, bookshop_tenant_id, owner_id, payment_ref, gross, commission, net)
    VALUES
      (p_order_id, v_tenant, v_profile.id, v_order.payment_reference,
       v_gross, v_comm, v_net)
    ON CONFLICT (order_id, owner_id) DO NOTHING
    RETURNING id INTO v_sale_id;

    IF v_sale_id IS NULL THEN
      SELECT * INTO v_existing FROM public.bookshop_sales
       WHERE order_id = p_order_id AND owner_id = v_profile.id;
      v_sales := v_sales || jsonb_build_object(
        'sale_id', v_existing.id, 'already_settled', true, 'net', v_existing.net);
      CONTINUE;
    END IF;

    -- Recipient: THE POSTER'S OWN number. Never a church/COA treasury number.
    v_phone := private.normalize_zm_phone(v_profile.payout_momo_number);
    IF v_phone IS NULL AND v_shop_found THEN
      v_phone := private.normalize_zm_phone(v_shop.payout_momo_number);
    END IF;
    IF v_phone IS NULL THEN
      v_phone := private.normalize_zm_phone(v_profile.phone_number);
    END IF;
    IF v_phone IS NULL AND v_shop_found THEN
      v_phone := private.normalize_zm_phone(v_shop.contact);
    END IF;

    IF v_phone IS NULL THEN
      -- No payee number on record. Keep the sale visible for the seller to
      -- fix, but create NO task (a task with no recipient fails forever).
      UPDATE public.bookshop_sales
         SET status = 'no_recipient', updated_at = now()
       WHERE id = v_sale_id;
      v_sales := v_sales || jsonb_build_object(
        'sale_id', v_sale_id, 'net', v_net, 'recipient_phone', NULL,
        'reason', 'no_recipient');
      CONTINUE;
    END IF;

    INSERT INTO public.payout_tasks
      (user_id, source, source_ref, payment_ref, recipient_user_id,
       recipient_phone, gross_amount, status, tenant_id)
    VALUES
      (v_profile.id, 'order', v_sale_id::text, v_order.payment_reference,
       v_profile.id, v_phone, v_net, 'pending', v_tenant::text)
    RETURNING id INTO v_task_id;

    UPDATE public.bookshop_sales
       SET payout_task_id = v_task_id, updated_at = now()
     WHERE id = v_sale_id;

    v_sales := v_sales || jsonb_build_object(
      'sale_id', v_sale_id, 'payout_task_id', v_task_id,
      'gross', v_gross, 'commission', v_comm, 'net', v_net,
      'recipient_phone', v_phone);
  END LOOP;

  IF jsonb_array_length(v_sales) = 0 AND v_unassigned = 0 THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'nothing_to_settle');
  END IF;

  RETURN jsonb_build_object('ok', true, 'sales', v_sales,
                            'unassigned_gross', v_unassigned,
                            'commission_percent', v_pct);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.settle_bookshop_sale(uuid) FROM anon;
REVOKE EXECUTE ON FUNCTION public.settle_bookshop_sale(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.settle_bookshop_sale(uuid) TO authenticated;
