-- Marketplace order atomicity + RLS hardening
-- Fixes:
-- - order_items missing INSERT RLS (buyer order creation failed under RLS)
-- - non-atomic post-payment order creation
-- - buyer-side stock decrement blocked by vendor-only RPC contract

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname='public' AND tablename='order_items' AND policyname='Users can insert own order items'
  ) THEN
    CREATE POLICY "Users can insert own order items" ON public.order_items
      FOR INSERT TO authenticated
      WITH CHECK (
        EXISTS (
          SELECT 1 FROM public.orders o
          WHERE o.id = order_items.order_id AND o.user_id = auth.uid()
        )
      );
  END IF;

  IF NOT EXISTS (
    SELECT 1 FROM pg_policies
    WHERE schemaname='public' AND tablename='order_items' AND policyname='Superadmins and employees can manage order items'
  ) THEN
    CREATE POLICY "Superadmins and employees can manage order items" ON public.order_items
      FOR ALL TO authenticated
      USING (
        EXISTS (
          SELECT 1 FROM public.profiles
          WHERE id = auth.uid() AND role IN ('superadmin','super_admin','coa_employee','employee')
        )
      )
      WITH CHECK (
        EXISTS (
          SELECT 1 FROM public.profiles
          WHERE id = auth.uid() AND role IN ('superadmin','super_admin','coa_employee','employee')
        )
      );
  END IF;
END $$;

CREATE OR REPLACE FUNCTION public.create_marketplace_order(
  p_items jsonb,
  p_delivery_fee double precision DEFAULT 0,
  p_platform_fee double precision DEFAULT 0,
  p_payment_reference text DEFAULT NULL,
  p_shipping_address text DEFAULT NULL,
  p_contact_phone text DEFAULT NULL,
  p_notes text DEFAULT NULL,
  p_tenant_id uuid DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_user_id uuid := auth.uid();
  v_order_id uuid;
  v_item jsonb;
  v_item_id uuid;
  v_qty integer;
  v_product record;
  v_total double precision := 0;
  v_line_total double precision;
  v_has_user_purchases_tenant boolean;
  v_has_order_items_tenant boolean;
  v_has_order_items_church boolean;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'Order items are required';
  END IF;
  IF p_delivery_fee < 0 OR p_platform_fee < 0 THEN
    RAISE EXCEPTION 'Invalid fees';
  END IF;

  -- Idempotency: a confirmed payment reference must create at most one order.
  IF p_payment_reference IS NOT NULL AND btrim(p_payment_reference) <> '' THEN
    PERFORM pg_advisory_xact_lock(hashtext('marketplace_order:' || p_payment_reference));
    SELECT id INTO v_order_id
      FROM public.orders
     WHERE payment_reference = p_payment_reference
       AND user_id = v_user_id
     ORDER BY created_at DESC
     LIMIT 1;
    IF v_order_id IS NOT NULL THEN
      RETURN v_order_id;
    END IF;
  END IF;

  SELECT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='user_purchases' AND column_name='tenant_id'
  ) INTO v_has_user_purchases_tenant;
  SELECT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='order_items' AND column_name='tenant_id'
  ) INTO v_has_order_items_tenant;
  SELECT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema='public' AND table_name='order_items' AND column_name='church_id'
  ) INTO v_has_order_items_church;

  -- Validate items and compute total from DB prices.
  FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
  LOOP
    v_item_id := NULLIF(v_item->>'item_id', '')::uuid;
    v_qty := COALESCE((v_item->>'quantity')::integer, 0);
    IF v_item_id IS NULL OR v_qty <= 0 THEN
      RAISE EXCEPTION 'Invalid order item';
    END IF;

    SELECT id, name, price, status, stock, vendor_id, download_url, category
      INTO v_product
      FROM public.marketplace_items
     WHERE id = v_item_id
     FOR UPDATE;

    IF NOT FOUND THEN
      RAISE EXCEPTION 'Item not found: %', v_item_id;
    END IF;
    IF COALESCE(v_product.status, 'active') <> 'active' THEN
      RAISE EXCEPTION 'Item not available: %', v_product.name;
    END IF;
    -- stock NULL => not tracked. Digital books (download_url) are not stock-limited.
    IF v_product.stock IS NOT NULL AND COALESCE(v_product.download_url, '') = '' THEN
      IF v_product.stock <= 0 THEN
        RAISE EXCEPTION 'Out of stock: %', v_product.name;
      END IF;
      IF v_product.stock < v_qty THEN
        RAISE EXCEPTION 'Insufficient stock for %', v_product.name;
      END IF;
    END IF;

    v_line_total := COALESCE(v_product.price, 0) * v_qty;
    v_total := v_total + v_line_total;
  END LOOP;

  INSERT INTO public.orders (
    user_id, tenant_id, total_amount, delivery_fee, platform_fee,
    payment_reference, payment_status, shipping_address, contact_phone, notes
  ) VALUES (
    v_user_id, p_tenant_id, v_total, p_delivery_fee, p_platform_fee,
    p_payment_reference, CASE WHEN p_payment_reference IS NOT NULL THEN 'paid' ELSE 'pending' END,
    p_shipping_address, p_contact_phone, p_notes
  ) RETURNING id INTO v_order_id;

  FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
  LOOP
    v_item_id := NULLIF(v_item->>'item_id', '')::uuid;
    v_qty := COALESCE((v_item->>'quantity')::integer, 0);

    SELECT id, name, price, status, stock, vendor_id, download_url, category
      INTO v_product
      FROM public.marketplace_items
     WHERE id = v_item_id
     FOR UPDATE;

    v_line_total := COALESCE(v_product.price, 0) * v_qty;

    IF v_has_order_items_tenant AND v_has_order_items_church THEN
      INSERT INTO public.order_items (
        order_id, item_id, item_name, quantity, unit_price, total_price, vendor_id, tenant_id, church_id
      ) VALUES (
        v_order_id, v_item_id, v_product.name, v_qty, COALESCE(v_product.price, 0), v_line_total, v_product.vendor_id, p_tenant_id, p_tenant_id
      );
    ELSIF v_has_order_items_tenant THEN
      INSERT INTO public.order_items (
        order_id, item_id, item_name, quantity, unit_price, total_price, vendor_id, tenant_id
      ) VALUES (
        v_order_id, v_item_id, v_product.name, v_qty, COALESCE(v_product.price, 0), v_line_total, v_product.vendor_id, p_tenant_id
      );
    ELSE
      INSERT INTO public.order_items (
        order_id, item_id, item_name, quantity, unit_price, total_price, vendor_id
      ) VALUES (
        v_order_id, v_item_id, v_product.name, v_qty, COALESCE(v_product.price, 0), v_line_total, v_product.vendor_id
      );
    END IF;

    -- Decrement stock atomically when stock tracking is used (>0).
    UPDATE public.marketplace_items
       SET stock = GREATEST(0, stock - v_qty)
     WHERE id = v_item_id AND COALESCE(stock, 0) > 0;

    IF v_has_user_purchases_tenant THEN
      INSERT INTO public.user_purchases (user_id, item_id, order_id, price, quantity, tenant_id)
      VALUES (v_user_id, v_item_id, v_order_id, v_line_total, v_qty, p_tenant_id);
    ELSE
      INSERT INTO public.user_purchases (user_id, item_id, order_id, price, quantity)
      VALUES (v_user_id, v_item_id, v_order_id, v_line_total, v_qty);
    END IF;
  END LOOP;

  RETURN v_order_id;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.create_marketplace_order(jsonb, double precision, double precision, text, text, text, text, uuid) FROM public, anon;
GRANT EXECUTE ON FUNCTION public.create_marketplace_order(jsonb, double precision, double precision, text, text, text, text, uuid) TO authenticated, service_role;
