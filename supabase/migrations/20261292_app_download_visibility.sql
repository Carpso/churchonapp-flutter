-- ============================================================================
-- 20261292_app_download_visibility.sql
--
-- COA on/off switch for the public APK download on the website.
--
-- WHAT IT CONTROLS (the switch is ABSOLUTE)
--   `app_release_config.public_download_enabled` (default true) drives:
--     * the landing page: all "Download Android App" / "Download App" actions
--       hide when false (and an optional `public_download_message` is shown);
--     * the `app-download` Edge Function: while disabled it refuses EVERY
--       download (website and direct alike), so a cached link, an old copy or
--       an in-app update action cannot bypass the switch.
--
--   There is no exemption for any source. When COA wants members to update,
--   they re-announce the release with the push-notification helper on the
--   App Downloads dashboard (`sendApkUpdatePush` → `push-notifications`
--   `apk_update`), which deep-links into the download page.
--
-- WHO CAN FLIP IT
--   Platform staff only (`public.is_platform_staff()`: superadmin + COA
--   employee) through `set_app_download_visibility`. The columns are readable
--   by anon because the unauthenticated landing page must know the state
--   (`app_release_config` already has a public SELECT policy); writes remain
--   service-role / staff-RPC only.
-- ============================================================================

ALTER TABLE public.app_release_config
  ADD COLUMN IF NOT EXISTS public_download_enabled BOOLEAN NOT NULL DEFAULT true,
  ADD COLUMN IF NOT EXISTS public_download_message TEXT;

COMMENT ON COLUMN public.app_release_config.public_download_enabled IS
  'When false, the website hides every APK download action and the download gateway refuses website-originated requests. Toggled by COA staff via set_app_download_visibility().';
COMMENT ON COLUMN public.app_release_config.public_download_message IS
  'Optional note shown on the website while public_download_enabled = false (e.g. "New build coming Friday").';

CREATE OR REPLACE FUNCTION public.set_app_download_visibility(
  p_enabled BOOLEAN,
  p_message TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_row public.app_release_config;
BEGIN
  IF NOT public.is_platform_staff() THEN
    RAISE EXCEPTION 'forbidden' USING ERRCODE = '42501';
  END IF;

  IF p_enabled IS NULL THEN
    RAISE EXCEPTION 'p_enabled is required' USING ERRCODE = '22004';
  END IF;

  UPDATE public.app_release_config
     SET public_download_enabled = p_enabled,
         public_download_message = NULLIF(btrim(COALESCE(p_message, '')), ''),
         updated_at = now(),
         updated_by = COALESCE(auth.uid()::text, 'staff')
   WHERE id = true
  RETURNING * INTO v_row;

  IF v_row.id IS NULL THEN
    INSERT INTO public.app_release_config
      (id, public_download_enabled, public_download_message, updated_at, updated_by)
    VALUES
      (true, p_enabled, NULLIF(btrim(COALESCE(p_message, '')), ''), now(),
       COALESCE(auth.uid()::text, 'staff'))
    RETURNING * INTO v_row;
  END IF;

  RETURN jsonb_build_object(
    'public_download_enabled', v_row.public_download_enabled,
    'public_download_message', v_row.public_download_message,
    'updated_at', v_row.updated_at,
    'updated_by', v_row.updated_by
  );
END;
$$;

REVOKE ALL ON FUNCTION public.set_app_download_visibility(BOOLEAN, TEXT)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_app_download_visibility(BOOLEAN, TEXT)
  TO authenticated, service_role;
