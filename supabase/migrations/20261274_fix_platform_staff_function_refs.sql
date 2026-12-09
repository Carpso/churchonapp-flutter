-- ============================================================================
-- 20261274_fix_platform_staff_function_refs.sql
--
-- CRITICAL: three SECURITY DEFINER functions called
-- `private.is_platform_staff()`, but that function has only ever existed as
-- `public.is_platform_staff()`. PostgreSQL therefore raised
--    42883: function private.is_platform_staff() does not exist
-- for every AUTHENTICATED caller (the `auth.uid() IS NULL` service path returns
-- before reaching it, which is why cron/migrations never noticed):
--
--   * private.gate_stream_creation()  -> EVERY leader's INSERT into
--     live_streams (status live/scheduled) failed. This is the hard stop
--     behind "stream never starts".
--   * private.gate_recording_upload() -> attaching a replay failed.
--   * public.get_streaming_entitlement() -> the studio's entitlement fetch
--     failed (silently, because it fails open).
--
-- The rewrite is done from the live definitions so nothing else in those long
-- functions can drift: only the exact token is replaced.
-- ============================================================================

DO $$
DECLARE
  r record;
  def text;
  n int := 0;
BEGIN
  FOR r IN
    SELECT p.oid
      FROM pg_proc p
      JOIN pg_namespace ns ON ns.oid = p.pronamespace
     WHERE p.prosrc ILIKE '%private.is_platform_staff%'
  LOOP
    def := pg_get_functiondef(r.oid);
    EXECUTE replace(def, 'private.is_platform_staff()', 'public.is_platform_staff()');
    n := n + 1;
  END LOOP;
  RAISE NOTICE 'rewrote % function(s)', n;
END;
$$;
