-- 20261310 - Church registration flow (server-authoritative).
--
-- WHY: the client used to create the tenant + church row, then try to grant
-- itself the pastor/bishop role. Two things silently failed:
--   * role_assignments INSERT is RLS-gated on the caller ALREADY being
--     superadmin/coa_employee/pastor/bishop, so a brand-new registrant was
--     denied (the client swallowed the error) -> no approved assignment;
--   * profile role derivation (profile_provider.dart) then demotes anyone
--     without an approved assignment for the current tenant back to 'member'.
-- Net effect: whoever created a church ended up a plain member instead of the
-- pastor (and a bishop ended up with no organisation to oversee).
--
-- register_church() makes the whole thing ONE transaction: tenant, church,
-- creator role (pastor by default, bishop when chosen), the APPROVED
-- role assignment that keeps it, and an organisation for a bishop.
-- The duplicate-name check is here too, so two devices cannot race past it.

CREATE OR REPLACE FUNCTION public.register_church(
  p_name text,
  p_address text DEFAULT NULL,
  p_country text DEFAULT 'Zambia',
  p_lat double precision DEFAULT NULL,
  p_lng double precision DEFAULT NULL,
  p_phone text DEFAULT NULL,
  p_role text DEFAULT 'pastor'
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid      uuid := auth.uid();
  v_name     text := btrim(coalesce(p_name, ''));
  v_role     text := lower(btrim(coalesce(p_role, 'pastor')));
  v_country  text := coalesce(nullif(btrim(coalesce(p_country, '')), ''), 'Zambia');
  v_phone    text := nullif(btrim(coalesce(p_phone, '')), '');
  v_address  text := nullif(btrim(coalesce(p_address, '')), '');
  v_slug     text;
  v_tenant   uuid;
  v_org      uuid;
  v_dupe     uuid;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'sign_in_required';
  END IF;

  IF length(v_name) < 2 THEN
    RAISE EXCEPTION 'church_name_too_short';
  END IF;
  IF length(v_name) > 120 THEN
    RAISE EXCEPTION 'church_name_too_long';
  END IF;
  IF v_role NOT IN ('pastor', 'bishop') THEN
    v_role := 'pastor';
  END IF;

  -- Case-insensitive, whitespace-insensitive duplicate check.
  SELECT t.id INTO v_dupe
  FROM public.tenants t
  WHERE lower(btrim(t.name)) = lower(v_name)
  LIMIT 1;
  IF v_dupe IS NOT NULL THEN
    RAISE EXCEPTION 'church_name_taken';
  END IF;

  v_slug := btrim(regexp_replace(lower(v_name), '[^a-z0-9]+', '-', 'g'), '-');
  IF v_slug = '' THEN
    v_slug := 'church';
  END IF;
  IF EXISTS (SELECT 1 FROM public.churches c WHERE c.slug = v_slug) THEN
    v_slug := v_slug || '-' || substr(replace(gen_random_uuid()::text, '-', ''), 1, 6);
  END IF;

  INSERT INTO public.tenants (name, type, country)
  VALUES (v_name, 'church', v_country)
  RETURNING id INTO v_tenant;

  INSERT INTO public.churches (
    id, tenant_id, name, slug, address, country, latitude, longitude,
    contact_phone, treasurer_phone, is_verified, subscription_ends_at
  ) VALUES (
    v_tenant, v_tenant, v_name, v_slug, v_address, v_country,
    p_lat, p_lng, v_phone, v_phone, false, now() + interval '30 days'
  );

  -- A bishop oversees an organisation; reuse theirs or create one so the
  -- bishop dashboard has something to resolve.
  IF v_role = 'bishop' THEN
    SELECT o.id INTO v_org
    FROM public.organizations o
    WHERE o.bishop_id = v_uid
    ORDER BY o.created_at NULLS LAST
    LIMIT 1;

    IF v_org IS NULL THEN
      INSERT INTO public.organizations (name, bishop_id, code)
      VALUES (
        v_name || ' Organisation',
        v_uid,
        'ORG-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 8))
      )
      RETURNING id INTO v_org;
    END IF;

    UPDATE public.churches
    SET organization_id = v_org
    WHERE id = v_tenant;
  END IF;

  -- The creator leads the church they just registered.
  -- tenant_id is text (-> tenants), church_id is uuid (-> churches).
  UPDATE public.profiles
  SET tenant_id = v_tenant::text,
      church_id = v_tenant,
      role      = v_role
  WHERE id = v_uid;

  -- APPROVED assignment: profile_provider derives the per-tenant role from
  -- this, so without it the creator is demoted to 'member' on the next fetch.
  INSERT INTO public.role_assignments (
    user_id, role_name, tenant_id, church_id, assigned_by, status,
    approved_at, created_at
  ) VALUES (
    v_uid, v_role, v_tenant, v_tenant, v_uid, 'approved', now(), now()
  );

  RETURN jsonb_build_object(
    'success', true,
    'tenant_id', v_tenant,
    'slug', v_slug,
    'role', v_role,
    'organization_id', v_org
  );
END;
$$;

REVOKE ALL ON FUNCTION public.register_church(text, text, text, double precision, double precision, text, text) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.register_church(text, text, text, double precision, double precision, text, text) FROM anon;
GRANT EXECUTE ON FUNCTION public.register_church(text, text, text, double precision, double precision, text, text) TO authenticated;
