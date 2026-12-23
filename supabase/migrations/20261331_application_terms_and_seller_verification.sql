-- ============================================================================
-- 20261331_application_terms_and_seller_verification.sql
--
-- Owner request, three parts:
--
-- 1. TERMS & CONDITIONS on every application (writer, seller, driver/rider)
--    that must be ticked before submitting, and that the COA team can EDIT.
--    -> `platform_terms` (one editable document per application kind, with a
--       version) + `terms_version` / `terms_accepted_at` on each application.
--    The version is stored WITH the acceptance, so a later edit of the terms
--    is visible as "accepted v1, current v2".
--
-- 2. A SELLER APPLICATION - the missing path for "how do sellers become
--    verified?". Before this, a seller was verified only if their identity KYC
--    happened to be approved (or their bookshop was verified); there was no
--    seller-specific application and no review.
--    -> `seller_applications` + `review_seller_application()` which sets
--       `profiles.seller_verified`.
--
-- 3. `verified_seller_ids()` now includes `profiles.seller_verified`.
-- ============================================================================

-- ── 1. Editable terms ──────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.platform_terms (
  key         text PRIMARY KEY,
  title       text NOT NULL,
  body        text NOT NULL,
  version     integer NOT NULL DEFAULT 1,
  is_required boolean NOT NULL DEFAULT true,
  updated_at  timestamptz NOT NULL DEFAULT now(),
  updated_by  uuid
);

ALTER TABLE public.platform_terms ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Anyone signed in reads the terms" ON public.platform_terms;
CREATE POLICY "Anyone signed in reads the terms"
  ON public.platform_terms FOR SELECT TO authenticated
  USING (true);

DROP POLICY IF EXISTS "COA team manages the terms" ON public.platform_terms;
CREATE POLICY "COA team manages the terms"
  ON public.platform_terms FOR ALL TO authenticated
  USING (public.is_platform_staff())
  WITH CHECK (public.is_platform_staff());

INSERT INTO public.platform_terms (key, title, body) VALUES
('writer', 'Writer Application Terms', E'By submitting a writer application you confirm that:\n\n1. The writing samples you share are your own work and you hold the rights to publish them.\n2. You will not submit content that is defamatory, hateful, obscene, plagiarised or unlawful.\n3. Anything you publish on Church On App may be reviewed, edited for layout, or removed by the Church On App team.\n4. Your articles may be shown to members of your church and, where you choose, on public pages of the app.\n5. Approval is at the discretion of Church On App. A rejection does not remove your account, your church role or any seller role you already hold.\n6. You are responsible for the accuracy of what you write; Church On App does not endorse it.'),
('seller', 'Seller Application Terms', E'By submitting a seller application you confirm that:\n\n1. You own, or are authorised to sell, the goods you list.\n2. The payout mobile-money number you give belongs to you or to the business you represent. Church On App never sends your money to a church or COA account.\n3. You will honour every order at the price and description you published.\n4. Church On App keeps a sales commission on bookshop sales (currently 10% of the merchandise value, excluding delivery), and a platform fee is charged to the buyer at checkout.\n5. You will not list prohibited, counterfeit, stolen or unlawful items.\n6. Verification may be refused or withdrawn if you do not honour an order, if the payout number is not yours, or if the details you gave are false.'),
('driver', 'Driver / Rider Application Terms', E'By submitting a driver or rider application you confirm that:\n\n1. You hold a valid licence for the vehicle you will use, and the vehicle is roadworthy and insured.\n2. Every document you upload (licence, national ID, vehicle photo) is genuine and belongs to you.\n3. Your payout mobile-money number is registered in your own name.\n4. You will drive safely, obey the road rules, and treat passengers, parcels and church property with care.\n5. Your earnings are a share of the fare; Church On App may deduct a service fee before payout.\n6. An application may be refused if documents are unreadable, expired or do not match your identity, and your fleet role may be suspended for safety or fraud reasons.')
ON CONFLICT (key) DO NOTHING;

CREATE OR REPLACE FUNCTION public.update_platform_terms(
  p_key text,
  p_title text,
  p_body text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_row public.platform_terms%ROWTYPE;
BEGIN
  IF NOT public.is_platform_staff() THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_allowed');
  END IF;
  IF COALESCE(btrim(p_body), '') = '' THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'body_required');
  END IF;
  UPDATE public.platform_terms
     SET title = COALESCE(NULLIF(btrim(p_title), ''), title),
         body = p_body,
         version = version + 1,
         updated_at = now(),
         updated_by = auth.uid()
   WHERE key = p_key
   RETURNING * INTO v_row;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'unknown_terms');
  END IF;
  RETURN jsonb_build_object('ok', true, 'key', v_row.key, 'version', v_row.version);
END;
$$;
REVOKE EXECUTE ON FUNCTION public.update_platform_terms(text, text, text) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION public.update_platform_terms(text, text, text) FROM anon;
GRANT EXECUTE ON FUNCTION public.update_platform_terms(text, text, text) TO authenticated;

-- Acceptance is recorded on the application itself.
ALTER TABLE public.writer_applications
  ADD COLUMN IF NOT EXISTS terms_version integer,
  ADD COLUMN IF NOT EXISTS terms_accepted_at timestamptz;

ALTER TABLE public.driver_applications
  ADD COLUMN IF NOT EXISTS terms_version integer,
  ADD COLUMN IF NOT EXISTS terms_accepted_at timestamptz;

-- ── 2. Seller applications ────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.seller_applications (
  id                 uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id            uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  tenant_id          uuid,
  business_name      text NOT NULL,
  seller_type        text NOT NULL DEFAULT 'individual',
  phone              text,
  payout_momo_number text,
  payout_network     text,
  id_document_url    text,
  proof_url          text,
  notes              text,
  terms_version      integer,
  terms_accepted_at  timestamptz,
  status             text NOT NULL DEFAULT 'pending',
  reviewed_by        uuid,
  reviewed_at        timestamptz,
  rejection_reason   text,
  created_at         timestamptz NOT NULL DEFAULT now(),
  updated_at         timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.seller_applications ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Sellers read their own application" ON public.seller_applications;
CREATE POLICY "Sellers read their own application"
  ON public.seller_applications FOR SELECT TO authenticated
  USING (auth.uid() = user_id OR public.is_platform_staff());

DROP POLICY IF EXISTS "Sellers file their own application" ON public.seller_applications;
CREATE POLICY "Sellers file their own application"
  ON public.seller_applications FOR INSERT TO authenticated
  WITH CHECK (auth.uid() = user_id AND terms_accepted_at IS NOT NULL);

DROP POLICY IF EXISTS "COA reviews seller applications" ON public.seller_applications;
CREATE POLICY "COA reviews seller applications"
  ON public.seller_applications FOR UPDATE TO authenticated
  USING (public.is_platform_staff())
  WITH CHECK (public.is_platform_staff());

-- One OPEN application per person.
CREATE UNIQUE INDEX IF NOT EXISTS ux_seller_applications_open
  ON public.seller_applications (user_id)
  WHERE status = 'pending';

ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS seller_verified boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS seller_verified_at timestamptz,
  ADD COLUMN IF NOT EXISTS seller_verified_by uuid;

-- seller_verified is staff-owned (the member could otherwise verify
-- themselves through profiles_update_own).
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
      OR NEW.verified_by IS DISTINCT FROM OLD.verified_by
      OR NEW.seller_verified IS DISTINCT FROM OLD.seller_verified
      OR NEW.seller_verified_at IS DISTINCT FROM OLD.seller_verified_at
      OR NEW.seller_verified_by IS DISTINCT FROM OLD.seller_verified_by)
     AND auth.uid() IS NOT NULL
     AND COALESCE(current_setting('role', true), '') <> 'service_role'
     AND NOT public.is_platform_staff()
  THEN
    NEW.is_verified := OLD.is_verified;
    NEW.kyc_status  := OLD.kyc_status;
    NEW.verified_at := OLD.verified_at;
    NEW.verified_by := OLD.verified_by;
    NEW.seller_verified := OLD.seller_verified;
    NEW.seller_verified_at := OLD.seller_verified_at;
    NEW.seller_verified_by := OLD.seller_verified_by;
  END IF;
  RETURN NEW;
END;
$$;

CREATE OR REPLACE FUNCTION public.review_seller_application(
  p_application_id uuid,
  p_approve boolean,
  p_reason text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_app   public.seller_applications%ROWTYPE;
  v_title text;
  v_body  text;
BEGIN
  IF NOT public.is_platform_staff() THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_allowed');
  END IF;
  SELECT * INTO v_app FROM public.seller_applications WHERE id = p_application_id FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'application_not_found');
  END IF;
  IF v_app.status <> 'pending' THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'already_reviewed', 'status', v_app.status);
  END IF;

  UPDATE public.seller_applications
     SET status = CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END,
         reviewed_by = auth.uid(),
         reviewed_at = now(),
         rejection_reason = CASE WHEN p_approve THEN NULL
                                 ELSE COALESCE(NULLIF(btrim(COALESCE(p_reason, '')), ''), 'Details could not be verified') END,
         updated_at = now()
   WHERE id = p_application_id;

  IF p_approve THEN
    UPDATE public.profiles
       SET seller_verified = true,
           seller_verified_at = now(),
           seller_verified_by = auth.uid(),
           -- The applicant's own payout number wins if they gave one.
           payout_momo_number = COALESCE(NULLIF(btrim(COALESCE(v_app.payout_momo_number, '')), ''), payout_momo_number),
           payout_network = COALESCE(NULLIF(btrim(COALESCE(v_app.payout_network, '')), ''), payout_network)
     WHERE id = v_app.user_id;
    v_title := 'Seller Verification Approved';
    v_body := 'You are now a verified seller. Your listings show the verified seller badge.';
  ELSE
    v_title := 'Seller Application Update';
    v_body := 'Your seller application was not approved. You can apply again with corrected details.';
  END IF;

  INSERT INTO public.notifications (user_id, title, body, type, reference_id)
  VALUES (v_app.user_id, v_title, v_body, 'seller_verification', p_application_id::text);

  RETURN jsonb_build_object('ok', true, 'status', CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END);
END;
$$;
REVOKE EXECUTE ON FUNCTION public.review_seller_application(uuid, boolean, text) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION public.review_seller_application(uuid, boolean, text) FROM anon;
GRANT EXECUTE ON FUNCTION public.review_seller_application(uuid, boolean, text) TO authenticated;

-- ── 3. Verified sellers include approved seller applications ───────────────
CREATE OR REPLACE FUNCTION public.verified_seller_ids()
RETURNS TABLE(user_id uuid)
LANGUAGE sql
STABLE SECURITY DEFINER
SET search_path = public
AS $$
  SELECT DISTINCT s.seller_id FROM (
    SELECT p.id AS seller_id
      FROM public.profiles p
     WHERE p.seller_verified IS TRUE
    UNION
    SELECT p.id
      FROM public.profiles p
     WHERE p.is_verified IS TRUE
       AND (p.role IN ('vendor', 'merchant', 'bookshop_owner', 'store_manager',
                       'assistant', 'cashier')
            OR EXISTS (SELECT 1 FROM public.marketplace_items mi
                        WHERE mi.vendor_id = p.id))
    UNION
    SELECT b.owner_id
      FROM public.bookshops b
     WHERE b.is_verified IS TRUE AND b.owner_id IS NOT NULL
  ) s;
$$;
