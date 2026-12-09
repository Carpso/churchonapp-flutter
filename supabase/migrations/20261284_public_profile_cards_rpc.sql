-- Public profile card lookup for social/feed surfaces.
-- Returns ONLY non-sensitive display fields. Safe to call for any authenticated
-- user so social posts/comments can show real names even when row-level profile
-- SELECT is tenant-scoped.
CREATE OR REPLACE FUNCTION public.get_public_profile_cards(p_user_ids uuid[])
RETURNS TABLE (
  id uuid,
  full_name text,
  avatar_url text,
  role text
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT p.id, p.full_name, p.avatar_url, p.role
  FROM public.profiles p
  WHERE p.id = ANY (p_user_ids);
$$;

REVOKE EXECUTE ON FUNCTION public.get_public_profile_cards(uuid[]) FROM anon, public;
GRANT EXECUTE ON FUNCTION public.get_public_profile_cards(uuid[]) TO authenticated;
