-- 20261308_communities_ministries_marketplace_hardening.sql
-- End-to-end audit fixes for churches' communities/groups, ministries and the
-- marketplace:
--   * revoke anonymous table access on tenant-scoped social/ministry data
--   * remove null-tenant demo seeds, repair member tenancy + recompute counts
--   * stamp tenant/church on membership inserts, fix auto-join count drift
--   * replace leaky / legacy-role RLS with tenant-aligned policies
--   * dedupe marketplace review + item policies, include coa_employee staff

-- ---------------------------------------------------------------------------
-- 1) Grants: no anonymous access to tenant/social data
-- ---------------------------------------------------------------------------
REVOKE ALL ON TABLE
  public.community_communities,
  public.community_groups,
  public.community_group_members,
  public.community_events,
  public.ministries,
  public.ministry_members,
  public.ministry_schedules,
  public.marketplace_items,
  public.marketplace_reviews
FROM anon;

REVOKE TRUNCATE, REFERENCES, TRIGGER ON TABLE
  public.community_communities,
  public.community_groups,
  public.community_group_members,
  public.community_events,
  public.ministries,
  public.ministry_members,
  public.ministry_schedules,
  public.marketplace_items,
  public.marketplace_reviews
FROM authenticated;

-- ---------------------------------------------------------------------------
-- 2) Data repair: remove null-tenant demo seeds and backfill membership
-- ---------------------------------------------------------------------------
DELETE FROM public.community_group_members m
USING public.community_groups g
WHERE m.group_id = g.id AND g.tenant_id IS NULL;

DELETE FROM public.community_groups WHERE tenant_id IS NULL;
DELETE FROM public.community_communities WHERE tenant_id IS NULL;

UPDATE public.community_group_members m
SET tenant_id = g.tenant_id,
    church_id = COALESCE(m.church_id, g.church_id)
FROM public.community_groups g
WHERE m.group_id = g.id
  AND (
    m.tenant_id IS DISTINCT FROM g.tenant_id
    OR (m.church_id IS NULL AND g.church_id IS NOT NULL)
  );

UPDATE public.community_groups g
SET member_count = (
  SELECT count(*) FROM public.community_group_members m WHERE m.group_id = g.id
);

UPDATE public.ministry_members mm
SET tenant_id = m.tenant_id,
    church_id = COALESCE(mm.church_id, m.church_id)
FROM public.ministries m
WHERE mm.ministry_id = m.id
  AND (
    mm.tenant_id IS DISTINCT FROM m.tenant_id
    OR (mm.church_id IS NULL AND m.church_id IS NOT NULL)
  );

-- ---------------------------------------------------------------------------
-- 3) Triggers: stamp tenancy from parent, recompute member counts (no drift)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.stamp_community_group_member_tenancy()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  SELECT g.tenant_id, g.church_id
  INTO NEW.tenant_id, NEW.church_id
  FROM public.community_groups g
  WHERE g.id = NEW.group_id;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_community_group_members_stamp ON public.community_group_members;
CREATE TRIGGER trg_community_group_members_stamp
BEFORE INSERT ON public.community_group_members
FOR EACH ROW EXECUTE FUNCTION public.stamp_community_group_member_tenancy();

CREATE OR REPLACE FUNCTION public.stamp_ministry_member_tenancy()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  SELECT m.tenant_id, m.church_id
  INTO NEW.tenant_id, NEW.church_id
  FROM public.ministries m
  WHERE m.id = NEW.ministry_id;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_ministry_members_stamp ON public.ministry_members;
CREATE TRIGGER trg_ministry_members_stamp
BEFORE INSERT ON public.ministry_members
FOR EACH ROW EXECUTE FUNCTION public.stamp_ministry_member_tenancy();

CREATE OR REPLACE FUNCTION public.sync_community_group_member_count()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_group_id uuid;
BEGIN
  v_group_id := COALESCE(NEW.group_id, OLD.group_id);
  IF v_group_id IS NOT NULL THEN
    UPDATE public.community_groups g
    SET member_count = (
      SELECT count(*) FROM public.community_group_members m WHERE m.group_id = g.id
    )
    WHERE g.id = v_group_id;
  END IF;
  RETURN NULL;
END;
$$;

-- auto_join_community_group previously compared uuid = text (profiles.tenant_id
-- is text) and inserted member rows without tenancy stamps.
CREATE OR REPLACE FUNCTION public.auto_join_community_group()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_group public.community_groups%ROWTYPE;
BEGIN
  SELECT *
  INTO v_group
  FROM public.community_groups cg
  WHERE cg.tenant_id::text = NEW.tenant_id::text
    AND cg.group_identifier = 'general'
  LIMIT 1;

  IF v_group.id IS NOT NULL THEN
    INSERT INTO public.community_group_members (group_id, user_id, tenant_id, church_id)
    VALUES (v_group.id, NEW.id, v_group.tenant_id, v_group.church_id)
    ON CONFLICT (group_id, user_id) DO NOTHING;
  END IF;

  RETURN NEW;
END;
$$;

-- The client no longer calls bump_group_member_count (the trigger owns the
-- count, recomputed from actual rows). Close the RPC to non-service roles.
REVOKE EXECUTE ON FUNCTION public.bump_group_member_count(uuid, integer)
  FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 4) RLS: communities + church groups (tenant-aligned)
-- ---------------------------------------------------------------------------
DROP POLICY IF EXISTS community_communities_select ON public.community_communities;
DROP POLICY IF EXISTS community_communities_insert ON public.community_communities;
DROP POLICY IF EXISTS community_communities_update ON public.community_communities;
DROP POLICY IF EXISTS community_communities_delete ON public.community_communities;

CREATE POLICY community_communities_select ON public.community_communities
FOR SELECT TO authenticated
USING (
  (tenant_id)::text = get_my_tenant_id()
  OR is_admin_or_employee()
);

CREATE POLICY community_communities_insert ON public.community_communities
FOR INSERT TO authenticated
WITH CHECK (
  created_by = auth.uid()
  AND (
    (tenant_id)::text = get_my_tenant_id()
    OR is_admin_or_employee()
  )
);

CREATE POLICY community_communities_update ON public.community_communities
FOR UPDATE TO authenticated
USING (
  created_by = auth.uid()
  OR (
    (tenant_id)::text = get_my_tenant_id()
    AND EXISTS (
      SELECT 1 FROM public.profiles p
      WHERE p.id = auth.uid()
        AND p.role = ANY (ARRAY[
          'superadmin','super_admin','coa_employee','employee','admin',
          'pastor','assistant_pastor','bishop','apostle','prophet',
          'general_secretary','general_treasurer','treasurer','leader',
          'department_leader'
        ])
    )
  )
  OR is_admin_or_employee()
)
WITH CHECK (
  (tenant_id)::text = get_my_tenant_id()
  OR is_admin_or_employee()
);

CREATE POLICY community_communities_delete ON public.community_communities
FOR DELETE TO authenticated
USING (
  created_by = auth.uid()
  OR (
    (tenant_id)::text = get_my_tenant_id()
    AND EXISTS (
      SELECT 1 FROM public.profiles p
      WHERE p.id = auth.uid()
        AND p.role = ANY (ARRAY[
          'superadmin','super_admin','coa_employee','employee','admin',
          'pastor','assistant_pastor','bishop','apostle','prophet',
          'general_secretary','general_treasurer','treasurer','leader',
          'department_leader'
        ])
    )
  )
  OR is_admin_or_employee()
);

DROP POLICY IF EXISTS community_groups_select ON public.community_groups;
DROP POLICY IF EXISTS community_groups_insert ON public.community_groups;
DROP POLICY IF EXISTS community_groups_update ON public.community_groups;
DROP POLICY IF EXISTS community_groups_delete ON public.community_groups;

CREATE POLICY community_groups_select ON public.community_groups
FOR SELECT TO authenticated
USING (
  (tenant_id)::text = get_my_tenant_id()
  OR is_admin_or_employee()
);

CREATE POLICY community_groups_insert ON public.community_groups
FOR INSERT TO authenticated
WITH CHECK (
  created_by = auth.uid()
  AND (
    (tenant_id)::text = get_my_tenant_id()
    OR is_admin_or_employee()
  )
);

CREATE POLICY community_groups_update ON public.community_groups
FOR UPDATE TO authenticated
USING (
  created_by = auth.uid()
  OR (
    (tenant_id)::text = get_my_tenant_id()
    AND EXISTS (
      SELECT 1 FROM public.profiles p
      WHERE p.id = auth.uid()
        AND p.role = ANY (ARRAY[
          'superadmin','super_admin','coa_employee','employee','admin',
          'pastor','assistant_pastor','bishop','apostle','prophet',
          'general_secretary','general_treasurer','treasurer','leader',
          'department_leader'
        ])
    )
  )
  OR is_admin_or_employee()
)
WITH CHECK (
  (tenant_id)::text = get_my_tenant_id()
  OR is_admin_or_employee()
);

CREATE POLICY community_groups_delete ON public.community_groups
FOR DELETE TO authenticated
USING (
  created_by = auth.uid()
  OR (
    (tenant_id)::text = get_my_tenant_id()
    AND EXISTS (
      SELECT 1 FROM public.profiles p
      WHERE p.id = auth.uid()
        AND p.role = ANY (ARRAY[
          'superadmin','super_admin','coa_employee','employee','admin',
          'pastor','assistant_pastor','bishop','apostle','prophet',
          'general_secretary','general_treasurer','treasurer','leader',
          'department_leader'
        ])
    )
  )
  OR is_admin_or_employee()
);

DROP POLICY IF EXISTS "Users can join community groups" ON public.community_group_members;
DROP POLICY IF EXISTS "Users can leave community groups" ON public.community_group_members;
DROP POLICY IF EXISTS "Users can view community group members" ON public.community_group_members;

CREATE POLICY community_group_members_select ON public.community_group_members
FOR SELECT TO authenticated
USING (
  user_id = auth.uid()
  OR EXISTS (
    SELECT 1 FROM public.community_groups g
    WHERE g.id = group_id
      AND (
        (g.tenant_id)::text = get_my_tenant_id()
        OR is_admin_or_employee()
      )
  )
);

CREATE POLICY community_group_members_insert ON public.community_group_members
FOR INSERT TO authenticated
WITH CHECK (
  user_id = auth.uid()
  AND EXISTS (
    SELECT 1 FROM public.community_groups g
    WHERE g.id = group_id
      AND (g.tenant_id)::text = get_my_tenant_id()
  )
);

CREATE POLICY community_group_members_delete ON public.community_group_members
FOR DELETE TO authenticated
USING (user_id = auth.uid());

-- ---------------------------------------------------------------------------
-- 5) RLS: ministries + members + schedules (tenant-aligned, staff roles)
-- ---------------------------------------------------------------------------
DROP POLICY IF EXISTS "Anyone can view ministries" ON public.ministries;
DROP POLICY IF EXISTS "Tenant admins can manage ministries" ON public.ministries;

CREATE POLICY ministries_select ON public.ministries
FOR SELECT TO authenticated
USING (
  (tenant_id)::text = get_my_tenant_id()
  OR is_admin_or_employee()
);

CREATE POLICY ministries_insert ON public.ministries
FOR INSERT TO authenticated
WITH CHECK (
  (
    (tenant_id)::text = get_my_tenant_id()
    AND EXISTS (
      SELECT 1 FROM public.profiles p
      WHERE p.id = auth.uid()
        AND p.role = ANY (ARRAY[
          'superadmin','super_admin','coa_employee','employee','admin',
          'pastor','assistant_pastor','bishop','apostle','prophet',
          'general_secretary','general_treasurer','treasurer','leader',
          'department_leader'
        ])
    )
  )
  OR is_admin_or_employee()
);

CREATE POLICY ministries_update ON public.ministries
FOR UPDATE TO authenticated
USING (
  (
    (tenant_id)::text = get_my_tenant_id()
    AND EXISTS (
      SELECT 1 FROM public.profiles p
      WHERE p.id = auth.uid()
        AND p.role = ANY (ARRAY[
          'superadmin','super_admin','coa_employee','employee','admin',
          'pastor','assistant_pastor','bishop','apostle','prophet',
          'general_secretary','general_treasurer','treasurer','leader',
          'department_leader'
        ])
    )
  )
  OR is_admin_or_employee()
)
WITH CHECK (
  (tenant_id)::text = get_my_tenant_id()
  OR is_admin_or_employee()
);

CREATE POLICY ministries_delete ON public.ministries
FOR DELETE TO authenticated
USING (
  (
    (tenant_id)::text = get_my_tenant_id()
    AND EXISTS (
      SELECT 1 FROM public.profiles p
      WHERE p.id = auth.uid()
        AND p.role = ANY (ARRAY[
          'superadmin','super_admin','coa_employee','employee','admin',
          'pastor','assistant_pastor','bishop','apostle','prophet',
          'general_secretary','general_treasurer','treasurer','leader',
          'department_leader'
        ])
    )
  )
  OR is_admin_or_employee()
);

DROP POLICY IF EXISTS "Anyone can view ministry members" ON public.ministry_members;
DROP POLICY IF EXISTS "Ministry leaders can manage members" ON public.ministry_members;
DROP POLICY IF EXISTS "Users can join ministries" ON public.ministry_members;
DROP POLICY IF EXISTS "Users can leave ministries" ON public.ministry_members;

CREATE POLICY ministry_members_select ON public.ministry_members
FOR SELECT TO authenticated
USING (
  profile_id = auth.uid()
  OR EXISTS (
    SELECT 1 FROM public.ministries m
    WHERE m.id = ministry_id
      AND (
        (m.tenant_id)::text = get_my_tenant_id()
        OR is_admin_or_employee()
      )
  )
);

CREATE POLICY ministry_members_insert ON public.ministry_members
FOR INSERT TO authenticated
WITH CHECK (
  (
    profile_id = auth.uid()
    AND EXISTS (
      SELECT 1 FROM public.ministries m
      WHERE m.id = ministry_id
        AND (m.tenant_id)::text = get_my_tenant_id()
    )
  )
  OR EXISTS (
    SELECT 1 FROM public.ministries m
    WHERE m.id = ministry_id
      AND (
        m.leader_id = auth.uid()
        OR (
          (m.tenant_id)::text = get_my_tenant_id()
          AND EXISTS (
            SELECT 1 FROM public.profiles p
            WHERE p.id = auth.uid()
              AND p.role = ANY (ARRAY[
                'superadmin','super_admin','coa_employee','employee','admin',
                'pastor','assistant_pastor','bishop','apostle','prophet',
                'general_secretary','general_treasurer','treasurer','leader',
                'department_leader'
              ])
          )
        )
      )
  )
  OR is_admin_or_employee()
);

CREATE POLICY ministry_members_update ON public.ministry_members
FOR UPDATE TO authenticated
USING (
  EXISTS (
    SELECT 1 FROM public.ministries m
    WHERE m.id = ministry_id
      AND (
        m.leader_id = auth.uid()
        OR (
          (m.tenant_id)::text = get_my_tenant_id()
          AND EXISTS (
            SELECT 1 FROM public.profiles p
            WHERE p.id = auth.uid()
              AND p.role = ANY (ARRAY[
                'superadmin','super_admin','coa_employee','employee','admin',
                'pastor','assistant_pastor','bishop','apostle','prophet',
                'general_secretary','general_treasurer','treasurer','leader',
                'department_leader'
              ])
          )
        )
      )
  )
  OR is_admin_or_employee()
)
WITH CHECK (
  EXISTS (
    SELECT 1 FROM public.ministries m
    WHERE m.id = ministry_id
      AND (
        (m.tenant_id)::text = get_my_tenant_id()
        OR is_admin_or_employee()
      )
  )
);

CREATE POLICY ministry_members_delete ON public.ministry_members
FOR DELETE TO authenticated
USING (
  profile_id = auth.uid()
  OR EXISTS (
    SELECT 1 FROM public.ministries m
    WHERE m.id = ministry_id
      AND (
        m.leader_id = auth.uid()
        OR (
          (m.tenant_id)::text = get_my_tenant_id()
          AND EXISTS (
            SELECT 1 FROM public.profiles p
            WHERE p.id = auth.uid()
              AND p.role = ANY (ARRAY[
                'superadmin','super_admin','coa_employee','employee','admin',
                'pastor','assistant_pastor','bishop','apostle','prophet',
                'general_secretary','general_treasurer','treasurer','leader',
                'department_leader'
              ])
          )
        )
      )
  )
  OR is_admin_or_employee()
);

DROP POLICY IF EXISTS "ministry_schedules: tenants see own schedules" ON public.ministry_schedules;

CREATE POLICY ministry_schedules_select_own ON public.ministry_schedules
FOR SELECT TO authenticated
USING (
  (tenant_id)::text = get_my_tenant_id()
  OR is_admin_or_employee()
);

CREATE POLICY ministry_schedules_insert ON public.ministry_schedules
FOR INSERT TO authenticated
WITH CHECK (
  created_by = auth.uid()
  AND (
    (
      (tenant_id)::text = get_my_tenant_id()
      AND EXISTS (
        SELECT 1 FROM public.profiles p
        WHERE p.id = auth.uid()
          AND p.role = ANY (ARRAY[
            'superadmin','super_admin','coa_employee','employee','admin',
            'pastor','assistant_pastor','bishop','apostle','prophet',
            'general_secretary','general_treasurer','treasurer','leader',
            'department_leader'
          ])
      )
    )
    OR is_admin_or_employee()
  )
);

CREATE POLICY ministry_schedules_update ON public.ministry_schedules
FOR UPDATE TO authenticated
USING (
  (
    (tenant_id)::text = get_my_tenant_id()
    AND EXISTS (
      SELECT 1 FROM public.profiles p
      WHERE p.id = auth.uid()
        AND p.role = ANY (ARRAY[
          'superadmin','super_admin','coa_employee','employee','admin',
          'pastor','assistant_pastor','bishop','apostle','prophet',
          'general_secretary','general_treasurer','treasurer','leader',
          'department_leader'
        ])
    )
  )
  OR is_admin_or_employee()
)
WITH CHECK (
  (tenant_id)::text = get_my_tenant_id()
  OR is_admin_or_employee()
);

CREATE POLICY ministry_schedules_delete ON public.ministry_schedules
FOR DELETE TO authenticated
USING (
  (
    (tenant_id)::text = get_my_tenant_id()
    AND EXISTS (
      SELECT 1 FROM public.profiles p
      WHERE p.id = auth.uid()
        AND p.role = ANY (ARRAY[
          'superadmin','super_admin','coa_employee','employee','admin',
          'pastor','assistant_pastor','bishop','apostle','prophet',
          'general_secretary','general_treasurer','treasurer','leader',
          'department_leader'
        ])
    )
  )
  OR is_admin_or_employee()
);

-- ---------------------------------------------------------------------------
-- 6) RLS: marketplace items + reviews cleanup
-- ---------------------------------------------------------------------------
DROP POLICY IF EXISTS "Superadmins can manage all items" ON public.marketplace_items;
DROP POLICY IF EXISTS "Vendors can create items" ON public.marketplace_items;

CREATE POLICY marketplace_items_staff_manage ON public.marketplace_items
FOR ALL TO authenticated
USING (is_admin_or_employee())
WITH CHECK (is_admin_or_employee());

DROP POLICY IF EXISTS "Anyone can read marketplace reviews" ON public.marketplace_reviews;
DROP POLICY IF EXISTS "Buyers can insert marketplace reviews" ON public.marketplace_reviews;
DROP POLICY IF EXISTS "Buyers can update their own marketplace reviews" ON public.marketplace_reviews;
DROP POLICY IF EXISTS marketplace_reviews_insert_own ON public.marketplace_reviews;
DROP POLICY IF EXISTS marketplace_reviews_read_auth ON public.marketplace_reviews;
DROP POLICY IF EXISTS marketplace_reviews_update_own ON public.marketplace_reviews;

CREATE POLICY marketplace_reviews_select ON public.marketplace_reviews
FOR SELECT TO authenticated
USING (auth.uid() IS NOT NULL);

CREATE POLICY marketplace_reviews_insert_own ON public.marketplace_reviews
FOR INSERT TO authenticated
WITH CHECK (auth.uid() = reviewer_id);

CREATE POLICY marketplace_reviews_update_own ON public.marketplace_reviews
FOR UPDATE TO authenticated
USING (auth.uid() = reviewer_id)
WITH CHECK (auth.uid() = reviewer_id);

NOTIFY pgrst, 'reload schema';
