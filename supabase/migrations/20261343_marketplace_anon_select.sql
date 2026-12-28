-- ============================================================================
-- 20261343_marketplace_anon_select.sql
--
-- Re-grant the public (anon) read path for marketplace_items that was
-- removed in 20261308. Signed-out visitors (public web site, unauthenticated
-- app requests) must still be able to browse the active marketplace
-- catalogue, with the same visibility rule as the authenticated policy:
--   * status = 'active'
--   * tenant_id IS NULL (church/global items) -> visible
--   * bookshop items -> visible only when the shop opted in via
--     show_in_marketplace (is_bookshop_tenant / bookshop_is_public_listed)
--
-- Column grants are rebuilt dynamically (same pattern as 20261240 for
-- live_streams) so credential-like columns stay denied for anon.
-- ============================================================================

-- Helper functions used by the anon visibility policy (their EXECUTE was
-- revoked from anon in 20261204; the authenticated policy already uses them).
GRANT EXECUTE ON FUNCTION public.is_bookshop_tenant(uuid) TO anon;
GRANT EXECUTE ON FUNCTION public.bookshop_is_public_listed(uuid) TO anon;

-- Column-restricted SELECT for anon (all current columns are
-- non-sensitive; the exclusion list is the established credential denylist).
DO $$
DECLARE
  v_safe_cols text;
BEGIN
  SELECT string_agg(quote_ident(column_name), ', ' ORDER BY column_name)
    INTO v_safe_cols
    FROM information_schema.columns
   WHERE table_schema = 'public'
     AND table_name   = 'marketplace_items'
     AND column_name NOT IN (
       'stream_key', 'rtmp_url', 'whip_url',
       'srt_url', 'srt_stream_key', 'stream_secret', 'srt_passphrase'
     );

  IF v_safe_cols IS NOT NULL THEN
    EXECUTE 'REVOKE ALL ON public.marketplace_items FROM anon';
    EXECUTE format('GRANT SELECT (%s) ON public.marketplace_items TO anon', v_safe_cols);
  END IF;
END $$;

-- Anon SELECT policy (mirrors marketplace_items_select_visible minus the
-- signed-in-only disjuncts: is_bookshop_staff(tenant_id) and
-- get_my_tenant_id() = tenant_id::text can never be true for anon).
DROP POLICY IF EXISTS "marketplace_items_select_anon" ON public.marketplace_items;
CREATE POLICY "marketplace_items_select_anon"
  ON public.marketplace_items FOR SELECT TO anon
  USING (
    status = 'active'
    AND (
      tenant_id IS NULL
      OR NOT is_bookshop_tenant(tenant_id)
      OR bookshop_is_public_listed(tenant_id)
    )
  );
