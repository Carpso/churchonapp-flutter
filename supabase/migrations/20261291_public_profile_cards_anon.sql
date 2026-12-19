-- 20261291_public_profile_cards_anon.sql
--
-- `get_public_profile_cards` returns PUBLIC card data (display name, avatar,
-- role) used to render author names on the public website. Migration
-- 20261286 revoked anon EXECUTE from every SECURITY DEFINER function and kept
-- only 4 anon-safe ones, so an anonymous visitor now gets a 401 for this RPC
-- (seen in the browser console) and social names fall back to placeholders.
--
-- Re-grant anon EXECUTE for this one function. It is read-only and only
-- exposes what any visitor already sees on a public post.

GRANT EXECUTE ON FUNCTION public.get_public_profile_cards(uuid[]) TO anon;
