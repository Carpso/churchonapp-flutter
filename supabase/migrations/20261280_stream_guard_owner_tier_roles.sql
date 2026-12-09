-- 20261280: align one-live-stream-per-church guard with owner-tier + broadcast
-- leadership roles (matches church_live_status hardening). Also makes the
-- not_authorized case explicit for legitimate leaders that were missing from the
-- original 20261231 role list (treasurer, worship_leader, praise_team_leader,
-- assistant_pastor, assistant_bishop) and allows tenant owner-tier.

CREATE OR REPLACE FUNCTION public.stop_other_streams(p_church_id uuid, p_keep_id uuid DEFAULT NULL)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
DECLARE
  v_role TEXT;
  v_own_tenant TEXT;
  v_staff BOOLEAN;
  v_owner BOOLEAN;
  v_stopped jsonb;
BEGIN
  IF p_church_id IS NULL THEN
    RAISE EXCEPTION 'church_required';
  END IF;

  SELECT role, tenant_id::text
    INTO v_role, v_own_tenant
  FROM public.profiles
  WHERE id = auth.uid();

  v_staff := public.is_platform_staff();
  v_owner := COALESCE(public.is_tenant_owner(p_church_id::text), false);

  -- Authorized: platform staff, tenant owner-tier, OR a broadcast-capable leader
  -- of this same church (tenant). Keep in sync with church_live_status policy.
  IF NOT (
    v_staff
    OR (v_owner AND v_own_tenant IS NOT NULL AND v_own_tenant = p_church_id::text)
    OR (
      v_own_tenant IS NOT NULL
      AND v_own_tenant = p_church_id::text
      AND v_role IN (
        'pastor', 'bishop', 'apostle', 'prophet',
        'general_secretary', 'general_treasurer', 'treasurer',
        'admin', 'leader', 'department_leader',
        'worship_leader', 'praise_team_leader',
        'assistant_pastor', 'assistant_bishop'
      )
    )
  ) THEN
    RAISE EXCEPTION 'not_authorized';
  END IF;

  WITH upd AS (
    UPDATE public.live_streams
    SET status = 'ended',
        ended_at = COALESCE(ended_at, now())
    WHERE church_id = p_church_id
      AND status = 'live'
      AND (p_keep_id IS NULL OR id <> p_keep_id)
    RETURNING id, cloudflare_stream_id
  )
  SELECT COALESCE(
           jsonb_agg(
             jsonb_build_object(
               'id', id,
               'cloudflare_stream_id', cloudflare_stream_id
             )
           ),
           '[]'::jsonb
         )
  INTO v_stopped
  FROM upd;

  RETURN jsonb_build_object(
    'success', true,
    'stopped', v_stopped,
    'stopped_count', jsonb_array_length(v_stopped)
  );
END;
$function$;

-- Keep start_stream_guard as a thin wrapper (signature unchanged).
CREATE OR REPLACE FUNCTION public.start_stream_guard(p_church_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
BEGIN
  RETURN public.stop_other_streams(p_church_id, NULL);
END;
$function$;

REVOKE EXECUTE ON FUNCTION public.stop_other_streams(uuid, uuid) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.start_stream_guard(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.stop_other_streams(uuid, uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.start_stream_guard(uuid) TO authenticated;
