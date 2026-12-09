-- 20261287_staff_moderate_social_posts.sql
--
-- COA staff (superadmin / coa_employee) must be able to delete ANY user's
-- Church Social post, in any tenant (owner request 2026-12-09).
--
-- Root cause found live: the existing moderation policy
-- "Superadmins can moderate all posts" gated on role IN
-- ('superadmin', 'employee') — but 'employee' was renamed to 'coa_employee'
-- in migration 20260848, so COA staff were silently refused. Same bug class
-- as the role_assignments RLS fix (20260912).
--
-- Recreates the staff policy with the current role names (keeping the legacy
-- spellings for safety) and extends the same moderation right to the post's
-- comments/likes so staff cleanup is complete, not just the post row.
-- RLS stays ON; no USING(true)/WITH CHECK(true) anywhere.

DROP POLICY IF EXISTS "Superadmins can moderate all posts" ON public.social_posts;
DROP POLICY IF EXISTS "Staff can moderate all posts" ON public.social_posts;
CREATE POLICY "Staff can moderate all posts"
  ON public.social_posts
  FOR ALL
  USING (
    EXISTS (
      SELECT 1 FROM public.profiles p
      WHERE p.id = auth.uid()
        AND p.role = ANY (ARRAY['superadmin', 'super_admin', 'coa_employee', 'employee'])
    )
  );

DROP POLICY IF EXISTS "Staff can moderate post comments" ON public.social_comments;
CREATE POLICY "Staff can moderate post comments"
  ON public.social_comments
  FOR DELETE
  USING (
    EXISTS (
      SELECT 1 FROM public.profiles p
      WHERE p.id = auth.uid()
        AND p.role = ANY (ARRAY['superadmin', 'super_admin', 'coa_employee', 'employee'])
    )
  );

DROP POLICY IF EXISTS "Staff can moderate post likes" ON public.social_likes;
CREATE POLICY "Staff can moderate post likes"
  ON public.social_likes
  FOR DELETE
  USING (
    EXISTS (
      SELECT 1 FROM public.profiles p
      WHERE p.id = auth.uid()
        AND p.role = ANY (ARRAY['superadmin', 'super_admin', 'coa_employee', 'employee'])
    )
  );
