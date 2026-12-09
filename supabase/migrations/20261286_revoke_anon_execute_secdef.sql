-- 20261286: close anon EXECUTE on SECURITY DEFINER functions in `public`.
--
-- Postgres grants EXECUTE on every new function to PUBLIC by default, and the
-- anon role inherits it. Over 100 SECURITY DEFINER functions were therefore
-- callable with only the public anon key, which produced the 401/42501 noise
-- in the web console and widened the attack surface. Most bodies do check
-- auth.uid(), but defence-in-depth says anon should never reach them.
--
-- Anon keeps EXECUTE only on the few functions the public (signed-out) web
-- pages call: the church website view counter, public event ticket inventory,
-- the public marketplace bookshop list and the lyric view counter.
--
-- Trigger functions are unaffected (triggers do not check EXECUTE), and cron
-- jobs run as postgres. authenticated and service_role keep access.

DO $$
DECLARE
  r record;
  allow_anon constant text[] := ARRAY[
    'increment_website_view',
    'get_event_ticket_inventory',
    'get_marketplace_bookshop_tenants',
    'increment_lyric_view'
  ];
BEGIN
  FOR r IN
    SELECT p.oid::regprocedure AS fn, p.proname
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public'
      AND p.prosecdef
  LOOP
    IF r.proname = ANY (allow_anon) THEN
      CONTINUE;
    END IF;
    EXECUTE format('REVOKE EXECUTE ON FUNCTION %s FROM PUBLIC', r.fn);
    EXECUTE format('REVOKE EXECUTE ON FUNCTION %s FROM anon', r.fn);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO authenticated', r.fn);
    EXECUTE format('GRANT EXECUTE ON FUNCTION %s TO service_role', r.fn);
  END LOOP;
END $$;
