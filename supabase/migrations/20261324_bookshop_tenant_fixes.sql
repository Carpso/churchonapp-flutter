-- ============================================================================
-- 20261324_bookshop_tenant_fixes.sql
-- Fixes found while exercising a bookshop tenant end to end.
--
-- 1. ROLE-CHANGE AUDIT BLOCKED THE ROLE CHANGE.--    log_role_change_trigger() inserted admin_audit_log.admin_id = auth.uid().
--    Under the service role (which is what the `create-bookshop` Edge Function
--    uses) auth.uid() is NULL, admin_id is NOT NULL, so the whole profile UPDATE
--    failed - and the function ignores the returned error, so the bookshop
--    owner silently kept their church role/tenant. The audit now records a
--    SYSTEM actor (the affected user, marked actor=system) and can never abort
--    the role change itself.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.log_role_change_trigger()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth
AS $$
BEGIN
  IF NEW.role IS DISTINCT FROM OLD.role THEN
    BEGIN
      INSERT INTO public.admin_audit_log (
        admin_id,
        admin_email,
        action,
        entity_type,
        entity_id,
        details
      ) VALUES (
        -- Service-role changes have no signed-in actor: attribute the row to
        -- the affected user and say so in the details.
        COALESCE(auth.uid(), NEW.id),
        COALESCE((SELECT email FROM auth.users WHERE id = auth.uid()), 'system'),
        'role_change',
        'profile',
        NEW.id,
        jsonb_build_object(
          'old_role', OLD.role,
          'new_role', NEW.role,
          'target_email', NEW.email,
          'actor', CASE WHEN auth.uid() IS NULL THEN 'system' ELSE 'user' END
        )
      );
    EXCEPTION WHEN OTHERS THEN
      -- Auditing is best effort: it must never block the role change.
      RAISE WARNING 'role change audit failed: %', SQLERRM;
    END;
  END IF;
  RETURN NEW;
END;
$$;

-- ── 2. Switching into a BOOKSHOP tenant ────────────────────────────────────
-- set_active_tenant wrote `church_id = COALESCE(v_church, p_tenant_id)`. A
-- bookshop has no `churches` row, so it stored the bookshop tenant id in
-- `profiles.church_id`, which references churches(id) -> FK violation -> the
-- whole switch failed and a bookshop owner could not enter their own shop.
CREATE OR REPLACE FUNCTION public.set_active_tenant(p_tenant_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid(); v_role text; v_platform text; v_church uuid;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'sign_in_required'; END IF;
  IF NOT EXISTS (SELECT 1 FROM public.tenants t WHERE t.id = p_tenant_id) THEN
    RAISE EXCEPTION 'tenant_not_found';
  END IF;
  SELECT p.role INTO v_platform FROM public.profiles p WHERE p.id = v_uid;
  IF v_platform IN ('superadmin','super_admin','coa_employee','employee') THEN
    v_role := v_platform;
  ELSE
    SELECT ra.role_name INTO v_role FROM public.role_assignments ra
     WHERE ra.user_id = v_uid AND ra.tenant_id = p_tenant_id AND ra.status='approved'
     ORDER BY ra.approved_at DESC NULLS LAST, ra.created_at DESC NULLS LAST LIMIT 1;
    v_role := COALESCE(v_role, 'member');
  END IF;
  SELECT c.id INTO v_church FROM public.churches c
   WHERE c.tenant_id = p_tenant_id ORDER BY (c.id = p_tenant_id) DESC, c.id LIMIT 1;
  -- NULL for a bookshop tenant: church_id references churches(id), and a
  -- bookshop is not a church.
  UPDATE public.profiles
     SET tenant_id = p_tenant_id::text,
         church_id = v_church,
         role = v_role
   WHERE id = v_uid;
  RETURN jsonb_build_object('success', true, 'tenant_id', p_tenant_id,
                            'role', v_role, 'church_id', v_church);
END;
$$;

-- The tenancy sync trigger only ever ASSIGNED church_id, so a member moving to
-- a bookshop kept their old church id forever. Clear it when the tenant has no
-- church row (bookshop).
CREATE OR REPLACE FUNCTION public.sync_profile_tenancy()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE v_tenant_church uuid; v_church_tenant text;
BEGIN
  BEGIN
    IF NEW.tenant_id IS NOT NULL AND NEW.tenant_id <> '' THEN
      SELECT c.id INTO v_tenant_church FROM public.churches c
       WHERE c.tenant_id::text = NEW.tenant_id LIMIT 1;
      IF v_tenant_church IS NOT NULL THEN
        IF NEW.church_id IS NULL THEN
          NEW.church_id := v_tenant_church;
        ELSE
          SELECT c.tenant_id::text INTO v_church_tenant FROM public.churches c
           WHERE c.id = NEW.church_id;
          IF v_church_tenant IS NOT NULL AND v_church_tenant <> NEW.tenant_id THEN
            NEW.church_id := v_tenant_church;
          END IF;
        END IF;
      ELSE
        -- Bookshop (or any non-church tenancy): there is no church to point at.
        NEW.church_id := NULL;
      END IF;
    ELSIF NEW.church_id IS NOT NULL THEN
      SELECT c.tenant_id::text INTO NEW.tenant_id FROM public.churches c
       WHERE c.id = NEW.church_id;
    END IF;
  EXCEPTION WHEN OTHERS THEN NULL;
  END;
  RETURN NEW;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.set_active_tenant(uuid) FROM anon;
REVOKE EXECUTE ON FUNCTION public.set_active_tenant(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.set_active_tenant(uuid) TO authenticated;
