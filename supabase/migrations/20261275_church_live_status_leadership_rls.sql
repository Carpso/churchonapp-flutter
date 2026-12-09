-- ============================================================================
-- 20261275_church_live_status_leadership_rls.sql
--
-- HARDENING: `church_live_status` (the "is this church LIVE?" indicator that
-- every member's home screen and the LIVE pill read) could be upserted by ANY
-- member of the church: the "Leaders can upsert live status" /
-- "Leaders update live status" policies only checked
-- `church_id IN (SELECT tenant_id FROM profiles WHERE id = auth.uid())`, with
-- no role predicate at all. A rank-and-file member could therefore mark the
-- church live (or clear a real broadcast) with a single PostgREST call.
--
-- The new policies allow writes only from:
--   * platform staff (superadmin / COA employee),
--   * the tenant's OWNER TIER (pastor, bishop, apostle, prophet, general
--     secretary/treasurer, treasurer) or an active owner-tier delegate,
--   * leadership roles that can actually run a broadcast (the same set the
--     studio and `live_streams_manage` accept).
--
-- Reads are unchanged: every authenticated user may still see live status.
-- The sync trigger and the Cloudflare detection cron write as service role /
-- the leader, so they keep working.
-- ============================================================================

DROP POLICY IF EXISTS "Church admins can update live status" ON public.church_live_status;
DROP POLICY IF EXISTS "Leaders can update live status" ON public.church_live_status;
DROP POLICY IF EXISTS "Leaders can upsert live status" ON public.church_live_status;
DROP POLICY IF EXISTS "church_live_status_leadership_insert" ON public.church_live_status;
DROP POLICY IF EXISTS "church_live_status_leadership_update" ON public.church_live_status;

CREATE POLICY "church_live_status_leadership_insert"
  ON public.church_live_status FOR INSERT TO authenticated
  WITH CHECK (
    public.is_platform_staff()
    OR public.is_tenant_owner(church_id::text)
    OR EXISTS (
      SELECT 1 FROM public.profiles p
       WHERE p.id = auth.uid()
         AND p.tenant_id = church_live_status.church_id::text
         AND p.role IN (
           'pastor', 'bishop', 'apostle', 'prophet', 'general_secretary',
           'general_treasurer', 'treasurer', 'admin', 'leader',
           'department_leader', 'worship_leader', 'praise_team_leader',
           'assistant_pastor', 'assistant_bishop'
         )
    )
  );

CREATE POLICY "church_live_status_leadership_update"
  ON public.church_live_status FOR UPDATE TO authenticated
  USING (
    public.is_platform_staff()
    OR public.is_tenant_owner(church_id::text)
    OR EXISTS (
      SELECT 1 FROM public.profiles p
       WHERE p.id = auth.uid()
         AND p.tenant_id = church_live_status.church_id::text
         AND p.role IN (
           'pastor', 'bishop', 'apostle', 'prophet', 'general_secretary',
           'general_treasurer', 'treasurer', 'admin', 'leader',
           'department_leader', 'worship_leader', 'praise_team_leader',
           'assistant_pastor', 'assistant_bishop'
         )
    )
  )
  WITH CHECK (
    public.is_platform_staff()
    OR public.is_tenant_owner(church_id::text)
    OR EXISTS (
      SELECT 1 FROM public.profiles p
       WHERE p.id = auth.uid()
         AND p.tenant_id = church_live_status.church_id::text
         AND p.role IN (
           'pastor', 'bishop', 'apostle', 'prophet', 'general_secretary',
           'general_treasurer', 'treasurer', 'admin', 'leader',
           'department_leader', 'worship_leader', 'praise_team_leader',
           'assistant_pastor', 'assistant_bishop'
         )
    )
  );
