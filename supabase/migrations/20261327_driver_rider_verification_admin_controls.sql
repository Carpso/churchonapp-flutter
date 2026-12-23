-- ============================================================================
-- 20261327_driver_rider_verification_admin_controls.sql
--
-- Audited: the rider/driver onboarding + approval flow and bookshop verification.
--
-- FOUND
--  1. `driver_applications` had NO role column, so the approval screen's
--     `app['role'] ?? app['requested_role']` was ALWAYS null and every approval
--     wrote `driver` - the `rider` role could never be granted by onboarding
--     even though it is first-class everywhere else (ride_registrations has
--     rider rows, the rider dashboard exists).
--  2. Approval was four independent client writes (ride_registrations upsert,
--     application status, profiles.role, notifications). Any one of them could
--     fail (or be denied by RLS) and leave a half-approved driver: a role with
--     no registration, or a registration the applicant was never told about.
--     A client could also approve an application with no server-side check.
--  3. A rejected application was silently rejected: no reason was stored and
--     the applicant was never notified.
--  4. Nothing stopped the same person from filing several open applications.
--  5. There was no way for COA to verify a bookshop from the app
--     (`bookshops.is_verified` is what the seller verification signal reads).
--
-- NOW: one staff-only RPC per decision (application + registration + role +
-- notification in ONE transaction), a role on the application, one open
-- application per person, and a staff-only bookshop verification RPC.
-- ============================================================================

-- ── 1. The application records which fleet role it is for ──────────────────
ALTER TABLE public.driver_applications
  ADD COLUMN IF NOT EXISTS requested_role text;

UPDATE public.driver_applications
   SET requested_role = CASE
         WHEN lower(COALESCE(vehicle_type, '')) IN ('motorbike', 'bicycle') THEN 'rider'
         ELSE 'driver'
       END
 WHERE requested_role IS NULL;

ALTER TABLE public.driver_applications
  ALTER COLUMN requested_role SET DEFAULT 'driver';

-- One OPEN application per person (a rejected one may be re-filed).
CREATE UNIQUE INDEX IF NOT EXISTS ux_driver_applications_open
  ON public.driver_applications (user_id)
  WHERE status = 'pending';

-- ── 2. One staff-only review RPC ────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.review_driver_application(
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
  v_uid     uuid := auth.uid();
  v_app     public.driver_applications%ROWTYPE;
  v_role    text;
  v_status  text;
  v_title   text;
  v_body    text;
  v_tenant  uuid;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'not authenticated'; END IF;

  -- Same audience as the approval screen's RLS (platform staff + church admin).
  IF NOT (public.is_platform_staff() OR EXISTS (
        SELECT 1 FROM public.profiles p
         WHERE p.id = v_uid
           AND p.role IN ('admin', 'pastor', 'bishop', 'apostle', 'prophet',
                          'general_secretary', 'superadmin', 'super_admin',
                          'coa_employee', 'employee')))
  THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_allowed');
  END IF;

  SELECT * INTO v_app
    FROM public.driver_applications
   WHERE id = p_application_id
   FOR UPDATE;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'application_not_found');
  END IF;
  IF v_app.status <> 'pending' THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'already_reviewed',
                              'status', v_app.status);
  END IF;

  v_role := CASE
    WHEN lower(COALESCE(v_app.requested_role, 'driver')) = 'rider' THEN 'rider'
    ELSE 'driver'
  END;

  v_status := CASE WHEN p_approve THEN 'approved' ELSE 'rejected' END;

  UPDATE public.driver_applications
     SET status = v_status,
         reviewed_by = v_uid,
         reviewed_at = now(),
         rejection_reason = CASE
           WHEN p_approve THEN NULL
           ELSE COALESCE(NULLIF(btrim(COALESCE(p_reason, '')), ''), 'Documents could not be verified')
         END,
         updated_at = now()
   WHERE id = p_application_id;

  IF p_approve THEN
    INSERT INTO public.ride_registrations
      (user_id, type, status, approved_by, vehicle_info, updated_at, tenant_id)
    VALUES
      (v_app.user_id, v_role, 'offline', v_uid,
       COALESCE(v_app.vehicle_make_model, ''), now(), v_app.tenant_id)
    ON CONFLICT (user_id) DO UPDATE
      SET type = EXCLUDED.type,
          vehicle_info = EXCLUDED.vehicle_info,
          approved_by = EXCLUDED.approved_by,
          updated_at = now()
    RETURNING tenant_id INTO v_tenant;

    -- Grant the fleet role WITHOUT demoting leadership/seller roles: a pastor
    -- or a vendor who also drives keeps their role. Only a plain member (or an
    -- existing driver/rider) is switched.
    UPDATE public.profiles
       SET role = CASE
             WHEN COALESCE(role, '') IN ('', 'member', 'customer', 'driver', 'rider')
               THEN v_role
             ELSE role
           END,
           driver_status = 'offline'
     WHERE id = v_app.user_id;

    v_title := 'Carpso Application Approved';
    v_body  := 'Congratulations! Your ' || v_role || ' application has been approved. You can now go online and start accepting rides.';
  ELSE
    v_title := 'Carpso Application Update';
    v_body  := 'Your ' || v_role || ' application was not approved. Reason: ' ||
               COALESCE((SELECT rejection_reason FROM public.driver_applications WHERE id = p_application_id), '') ||
               '. You can apply again with corrected documents.';
  END IF;

  INSERT INTO public.notifications (user_id, title, body, type, reference_id)
  VALUES (v_app.user_id, v_title, v_body,
          CASE WHEN p_approve THEN 'driver_approval' ELSE 'driver_rejection' END,
          p_application_id::text);

  PERFORM private.push_to_users(
    ARRAY[v_app.user_id], v_title, v_body,
    'driver_approval', 'coa_rides_v2', p_application_id::text);

  RETURN jsonb_build_object('ok', true, 'status', v_status,
                            'requested_role', v_role,
                            'tenant_id', v_tenant);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.review_driver_application(uuid, boolean, text) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION public.review_driver_application(uuid, boolean, text) FROM anon;
GRANT EXECUTE ON FUNCTION public.review_driver_application(uuid, boolean, text) TO authenticated;

-- ── 3. Staff-only bookshop verification ─────────────────────────────────────
CREATE OR REPLACE FUNCTION public.set_bookshop_verified(
  p_bookshop_id uuid,
  p_verified boolean
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid   uuid := auth.uid();
  v_owner uuid;
  v_name  text;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'not authenticated'; END IF;
  IF NOT public.is_platform_staff() THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_allowed');
  END IF;

  UPDATE public.bookshops
     SET is_verified = p_verified,
         updated_at = now()
   WHERE id = p_bookshop_id
   RETURNING owner_id, name INTO v_owner, v_name;

  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'bookshop_not_found');
  END IF;

  IF p_verified AND v_owner IS NOT NULL THEN
    INSERT INTO public.notifications (user_id, title, body, type, reference_id)
    VALUES (v_owner, 'Bookshop Verified',
            'Your bookshop "' || COALESCE(v_name, '') || '" is now verified by Church On App.',
            'bookshop_verified', p_bookshop_id::text);
  END IF;

  RETURN jsonb_build_object('ok', true, 'is_verified', p_verified);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.set_bookshop_verified(uuid, boolean) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION public.set_bookshop_verified(uuid, boolean) FROM anon;
GRANT EXECUTE ON FUNCTION public.set_bookshop_verified(uuid, boolean) TO authenticated;
