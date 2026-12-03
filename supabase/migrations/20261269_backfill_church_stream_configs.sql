-- 20261269_backfill_church_stream_configs.sql
--
-- Creates the missing `church_stream_config` rows for verified churches.
--
-- WHY: `UnifiedStreamService.checkStreamGate()` / `getStreamingEntitlement()`
-- treat "no config row" as no streaming entitlement, so a verified church with
-- no config could not broadcast at all — the studio showed the gate card and
-- every start attempt failed. Two verified churches were affected:
--
--   9d47746e-d6b2-4515-a599-bee9f72e0805  LIFE IN HIM
--   6d315366-2085-4d42-a40c-4dc46234a26a  Chamba Valley Centre 2
--
-- SCOPE: config rows only. `is_paid` stays false (the trial model from
-- 20261260/20261261 governs), and the trial grant is seeded by the existing
-- BEFORE INSERT trigger `trg_stream_config_trial_default` from
-- `platform_settings.streaming_trial_minutes` (currently 60).
--
-- The tier limits are copied from the existing rows (20261006 paid unlock) so a
-- newly provisioned church is not silently throttled to the legacy trial caps
-- (10 min/week, 25 viewers) the moment COA flips `is_paid = true`.
--
-- Idempotent: `ON CONFLICT (church_id) DO NOTHING`.

BEGIN;

-- 1. Only provable gaps: verified churches that have no config row at all.
INSERT INTO public.church_stream_config (
  church_id,
  backend,
  auto_record,
  enable_chat,
  enable_prayer_requests,
  max_concurrent_streams,
  is_paid,
  max_minutes_per_week,
  max_viewers,
  retention_days,
  max_storage_gb,
  max_stream_duration_sec,
  max_quality
)
SELECT
  c.id,
  'cloudflare',
  true,
  true,
  true,
  1,
  false,
  480,          -- minutes/week once is_paid = true
  1000,         -- viewers
  90,           -- retention days
  10.00,        -- storage GB
  14400,        -- max stream duration (4 h)
  1080          -- max quality
FROM public.churches c
LEFT JOIN public.church_stream_config s ON s.church_id = c.id
WHERE s.church_id IS NULL
  AND c.is_verified = true
ON CONFLICT (church_id) DO NOTHING;

-- 2. Backstop for any row the trigger left NULL (e.g. created while the
--    platform setting was missing). Never touches an explicit grant.
UPDATE public.church_stream_config s
SET trial_minutes_total = COALESCE(
  (SELECT COALESCE(NULLIF(ps.value, '')::numeric, 60)::int
     FROM public.platform_settings ps
    WHERE ps.key = 'streaming_trial_minutes'),
  60
)
WHERE s.trial_minutes_total IS NULL;

COMMIT;

-- Verification (run separately):
--   SELECT count(*) FROM churches c
--     LEFT JOIN church_stream_config s ON s.church_id = c.id
--    WHERE c.is_verified AND s.church_id IS NULL;          -- expect 0
