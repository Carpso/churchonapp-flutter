-- Allow public/anon reads for safe RPCs used on landing/home before sign-in.
GRANT EXECUTE ON FUNCTION public.get_verse_of_the_day(date) TO anon, authenticated;
GRANT EXECUTE ON FUNCTION public.is_system_locked() TO anon, authenticated;

-- am_i_tenant_owner() remains authenticated-only (user-specific).
REVOKE EXECUTE ON FUNCTION public.am_i_tenant_owner() FROM anon;
GRANT EXECUTE ON FUNCTION public.am_i_tenant_owner() TO authenticated;
