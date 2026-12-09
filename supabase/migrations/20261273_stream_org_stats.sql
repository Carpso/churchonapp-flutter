-- ============================================================================
-- 20261273_stream_org_stats.sql
--
-- get_organization_stats() counted active streams with
-- `JOIN churches c ON c.id = ls.church_id`. Streaming rows are keyed by the
-- TENANCY id (20261270), so for a church whose tenants.id differs from its
-- churches.id the join dropped the row and the bishop dashboard undercounted
-- (or showed 0) active streams. Match on either id.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.get_organization_stats(p_org_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
    v_member_count BIGINT;
    v_branch_count BIGINT;
    v_total_giving NUMERIC;
    v_active_streams BIGINT;
BEGIN
    IF NOT public.is_org_owner(p_org_id) THEN
        RAISE EXCEPTION 'Not authorized';
    END IF;
    SELECT COUNT(*) INTO v_member_count
      FROM public.profiles p
      JOIN public.churches c ON c.tenant_id::text = p.tenant_id
     WHERE c.organization_id = p_org_id;
    SELECT COUNT(*) INTO v_branch_count
      FROM public.churches WHERE organization_id = p_org_id;
    SELECT COALESCE(SUM(amount), 0) INTO v_total_giving
      FROM public.transactions t
      JOIN public.churches c ON c.tenant_id = t.tenant_id
     WHERE c.organization_id = p_org_id
       AND t.status IN ('completed','settled')
       AND t.created_at >= date_trunc('month', now());
    SELECT COUNT(*) INTO v_active_streams
      FROM public.live_streams ls
      JOIN public.churches c ON c.id = ls.church_id OR c.tenant_id = ls.church_id
     WHERE c.organization_id = p_org_id AND ls.status = 'live';
    RETURN jsonb_build_object(
      'members', v_member_count,
      'branches', v_branch_count,
      'monthly_giving', v_total_giving,
      'active_streams', v_active_streams
    );
END;
$function$;
