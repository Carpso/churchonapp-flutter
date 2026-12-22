-- 20261311 - Per-church role scoping.
--
-- A person can lead several churches (a pastor of A may simply be a MEMBER of
-- B). `profiles.role` is a single cached column, so it must always describe the
-- ACTIVE tenant:
--   * set_active_tenant(tenant) is the one place a tenant switch happens; it
--     re-derives the role from the APPROVED role_assignments row for that
--     tenant ('member' when there is none) and keeps platform staff global.
--   * check_role_change_permission() now permits a user to adopt exactly the
--     role of their approved assignment for the new tenant (or drop to
--     'member'), and nothing else.
--
-- Without this, switching to church B left the role from church A in place,
-- so a leader of A was still treated as a leader in B by every RLS policy that
-- reads profiles.role.

-- ── 1. Allow a tenant switch to re-scope the role ──────────────────────────
CREATE OR REPLACE FUNCTION public.check_role_change_permission()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'auth'
AS $function$
DECLARE
  superadmin_count INT;
BEGIN
  -- Only guard an ACTUAL role change. Re-sending the same role, or updating
  -- any other self-service column (tenant_id, full_name, avatar_url,
  -- phone_number, ...), must pass untouched.
  IF NEW.role IS DISTINCT FROM OLD.role THEN

    -- Self-service onboarding roles: a user may apply for these on their own
    -- (pastor/bishop = registering a new church; driver/bookshop_owner/vendor
    -- = onboarding).
    IF NEW.role IN ('driver', 'bookshop_owner', 'vendor', 'pastor', 'bishop')
       AND OLD.id = auth.uid() THEN
      RETURN NEW;
    END IF;

    -- Per-church scoping (switching church): the approved assignment for the
    -- NEW tenant is authoritative. A user may adopt exactly that role, or drop
    -- to 'member' when they hold nothing there. Cannot escalate: the role must
    -- match an approved assignment row.
    IF OLD.id = auth.uid() THEN
      IF NEW.role = 'member' THEN
        RETURN NEW;
      END IF;
      IF EXISTS (
        SELECT 1
          FROM public.role_assignments ra
         WHERE ra.user_id = OLD.id
           AND ra.status = 'approved'
           AND ra.role_name = NEW.role
           AND ra.tenant_id::text = NEW.tenant_id::text
      ) THEN
        RETURN NEW;
      END IF;
    END IF;

    -- Server-side assignment (Edge Function / service role): allow the
    -- bookshop_owner role only when the new tenant is actually a bookshop.
    IF NEW.role = 'bookshop_owner'
       AND NEW.tenant_id IS NOT NULL
       AND EXISTS (
         SELECT 1 FROM public.tenants t
         WHERE t.id::text = NEW.tenant_id::text AND t.type = 'bookshop'
       ) THEN
      RETURN NEW;
    END IF;

    -- Actor permission (current role name + legacy alias).
    IF NOT EXISTS (
      SELECT 1 FROM public.profiles
      WHERE id = auth.uid()
        AND role IN ('superadmin', 'super_admin', 'employee', 'coa_employee')
    ) THEN
      RAISE EXCEPTION 'Only superadmins and employees can change roles';
    END IF;

    -- Last-superadmin guard: prevent demoting the only superadmin.
    IF OLD.role = 'superadmin' AND NEW.role != 'superadmin' THEN
      SELECT count(*) INTO superadmin_count
      FROM public.profiles
      WHERE role = 'superadmin';
      IF superadmin_count <= 1 THEN
        RAISE EXCEPTION 'Cannot demote the last superadmin. Promote another user first.';
      END IF;
    END IF;

    -- Self-demotion guard: a user cannot change their own role.
    IF OLD.id = auth.uid() THEN
      RAISE EXCEPTION 'You cannot change your own role.';
    END IF;
  END IF;

  RETURN NEW;
END;
$function$;

-- ── 2. The one tenant-switch entrypoint ─────────────────────────────────────
CREATE OR REPLACE FUNCTION public.set_active_tenant(p_tenant_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE
  v_uid      uuid := auth.uid();
  v_role     text;
  v_platform text;
  v_church   uuid;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'sign_in_required';
  END IF;
  IF NOT EXISTS (SELECT 1 FROM public.tenants t WHERE t.id = p_tenant_id) THEN
    RAISE EXCEPTION 'tenant_not_found';
  END IF;

  SELECT p.role INTO v_platform FROM public.profiles p WHERE p.id = v_uid;

  IF v_platform IN ('superadmin', 'super_admin', 'coa_employee', 'employee') THEN
    -- Platform roles are global and never re-scoped by a tenant switch.
    v_role := v_platform;
  ELSE
    SELECT ra.role_name INTO v_role
      FROM public.role_assignments ra
     WHERE ra.user_id = v_uid
       AND ra.tenant_id = p_tenant_id
       AND ra.status = 'approved'
     ORDER BY ra.approved_at DESC NULLS LAST, ra.created_at DESC NULLS LAST
     LIMIT 1;
    v_role := COALESCE(v_role, 'member');
  END IF;

  -- Prefer the real church row of this tenancy (they normally share the id).
  SELECT c.id INTO v_church
    FROM public.churches c
   WHERE c.tenant_id = p_tenant_id
   ORDER BY (c.id = p_tenant_id) DESC, c.id
   LIMIT 1;

  UPDATE public.profiles
     SET tenant_id = p_tenant_id::text,
         church_id = COALESCE(v_church, p_tenant_id),
         role      = v_role
   WHERE id = v_uid;

  RETURN jsonb_build_object(
    'success', true,
    'tenant_id', p_tenant_id,
    'role', v_role
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.set_active_tenant(uuid) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.set_active_tenant(uuid) FROM anon;
GRANT EXECUTE ON FUNCTION public.set_active_tenant(uuid) TO authenticated;
