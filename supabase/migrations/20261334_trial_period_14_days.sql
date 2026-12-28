-- Trial period reduced from 30 days to 14 days (2 weeks). App + web copy updated.
-- Idempotent: safe to re-run.

-- 1) Update the remote-config default so new environments get 14 days.
UPDATE public.platform_settings
   SET value = '14', updated_at = now()
 WHERE key = 'subscription_trial_days'
   AND value = '30';

-- 2) Make register_church grant a 14-day trial (replace the hardcoded 30 days).
--    Only the interval literal inside register_church is replaced; other
--    functions/values named 30 days (admin extensions, etc.) are not trials.
DO $$
DECLARE
  fn text;
BEGIN
  SELECT pg_get_functiondef(p.oid) INTO fn
  FROM pg_proc p
  JOIN pg_namespace n ON n.oid = p.pronamespace
  WHERE n.nspname = 'public' AND p.proname = 'register_church'
  LIMIT 1;

  IF fn IS NULL THEN
    RAISE NOTICE 'register_church not found; skipping function rewrite';
    RETURN;
  END IF;

  IF position('interval ''30 days''' in fn) = 0 AND position('interval ''14 days''' in fn) > 0 THEN
    RAISE NOTICE 'register_church already uses 14 day trial';
    RETURN;
  END IF;

  fn := replace(fn, 'now() + interval ''30 days''', 'now() + interval ''14 days''');
  EXECUTE fn;
  RAISE NOTICE 'register_church trial updated to 14 days';
END $$;
