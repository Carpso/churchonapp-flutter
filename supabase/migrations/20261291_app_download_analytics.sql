-- ============================================================================
-- 20261291_app_download_analytics.sql
--
-- Production download lane for the Android build (APK/AAB).
--
-- WHY
--   The APK used to sit in the PUBLIC media bucket at a guessable key
--   (`builds/latest/ChurchOnApp.apk`) behind a public r2.dev URL. Anyone could
--   hotlink, mirror or re-host it, and there was no record of how many people
--   actually downloaded the app.
--
--   Now: the build lives in a PRIVATE bucket (`choa-app-builds`, no public
--   domain). The `app-download` Edge Function mints a short-lived (10 min)
--   presigned GET per download, writes one analytics row, then 302s. Links
--   cannot be guessed, shared long-term, mirrored or enumerated; every
--   download is attributable and revocable (rotate the bucket keys).
--
-- TABLE
--   `app_downloads` is write-only from the service role (the Edge Function).
--   No INSERT/SELECT policy is granted to anon/authenticated — clients cannot
--   forge download counts. Staff read through `get_apk_download_stats`.
--
-- PRIVACY
--   Raw IPs are never stored. `ip_hash` is sha256(ip|salt) truncated to 32
--   hex chars, used only to count unique visitors. `country` is the 2-letter
--   Cloudflare edge country (no finer location).
--
-- RETENTION
--   `purge_app_downloads(days)` (service-only) + pg_cron `app-downloads-purge`
--   drops rows older than 400 days.
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.app_downloads (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  -- Which artifact was served.
  kind          TEXT NOT NULL DEFAULT 'apk' CHECK (kind IN ('apk', 'aab')),
  -- Coarse device class derived from the User-Agent (android/ios/desktop/other).
  platform      TEXT NOT NULL DEFAULT 'android',
  -- Release coordinates the artifact was resolved for (from app_release_config).
  version       TEXT,
  build_number  INTEGER,
  -- Where the request came from: landing | update | direct | <page>.
  source        TEXT NOT NULL DEFAULT 'direct',
  -- sha256(ip|salt) first 32 hex chars — unique-visitor counting only.
  ip_hash       TEXT,
  country       TEXT,
  user_agent    TEXT,
  referer       TEXT,
  -- Object size reported by R2, so stats can show bytes served.
  bytes         BIGINT
);

CREATE INDEX IF NOT EXISTS app_downloads_created_at_idx
  ON public.app_downloads (created_at DESC);
CREATE INDEX IF NOT EXISTS app_downloads_kind_created_at_idx
  ON public.app_downloads (kind, created_at DESC);
CREATE INDEX IF NOT EXISTS app_downloads_ip_hash_created_at_idx
  ON public.app_downloads (ip_hash, created_at DESC);

COMMENT ON TABLE public.app_downloads IS
  'One row per app-download gateway hit. Written only by the app-download Edge Function (service role).';
COMMENT ON COLUMN public.app_downloads.ip_hash IS
  'sha256(ip|salt) truncated to 32 hex chars. Raw IPs are never stored.';

ALTER TABLE public.app_downloads ENABLE ROW LEVEL SECURITY;

-- Clients can never write or read download rows directly: counts cannot be
-- forged and individual downloader rows are not exposed.
REVOKE ALL ON public.app_downloads FROM PUBLIC, anon, authenticated;
GRANT ALL ON public.app_downloads TO service_role;

-- Staff may read rows (superadmin / COA employee). RLS keeps everyone else out.
DROP POLICY IF EXISTS app_downloads_staff_read ON public.app_downloads;
CREATE POLICY app_downloads_staff_read ON public.app_downloads
  FOR SELECT TO authenticated
  USING (public.is_platform_staff());

GRANT SELECT ON public.app_downloads TO authenticated;

-- ----------------------------------------------------------------------------
-- get_apk_download_stats(p_days) — one call for the admin dashboard.
-- Staff-only: the function checks the caller itself (SECURITY DEFINER with
-- search_path pinned, REVOKE from anon so an unauthenticated caller cannot
-- even probe).
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_apk_download_stats(p_days INTEGER DEFAULT 30)
RETURNS JSONB
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_days  INTEGER := GREATEST(1, LEAST(COALESCE(p_days, 30), 3650));
  v_since TIMESTAMPTZ := now() - make_interval(days => v_days);
  v_result JSONB;
BEGIN
  IF NOT public.is_platform_staff() THEN
    RAISE EXCEPTION 'forbidden' USING ERRCODE = '42501';
  END IF;

  SELECT jsonb_build_object(
    'window_days', v_days,
    'total', (SELECT count(*) FROM public.app_downloads WHERE created_at >= v_since),
    'unique_visitors', (SELECT count(DISTINCT ip_hash) FROM public.app_downloads
                         WHERE created_at >= v_since AND ip_hash IS NOT NULL),
    'apk', (SELECT count(*) FROM public.app_downloads WHERE created_at >= v_since AND kind = 'apk'),
    'aab', (SELECT count(*) FROM public.app_downloads WHERE created_at >= v_since AND kind = 'aab'),
    'today', (SELECT count(*) FROM public.app_downloads WHERE created_at >= date_trunc('day', now())),
    'all_time', (SELECT count(*) FROM public.app_downloads),
    'bytes_served', (SELECT COALESCE(sum(bytes), 0) FROM public.app_downloads WHERE created_at >= v_since),
    'by_day', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object(
               'day', day, 'count', c, 'unique', u) ORDER BY day), '[]'::jsonb)
      FROM (
        SELECT date_trunc('day', created_at)::date AS day,
               count(*) AS c,
               count(DISTINCT ip_hash) AS u
        FROM public.app_downloads
        WHERE created_at >= v_since
        GROUP BY 1
      ) d
    ),
    'by_source', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object('label', source, 'count', c) ORDER BY c DESC), '[]'::jsonb)
      FROM (
        SELECT COALESCE(NULLIF(source, ''), 'direct') AS source, count(*) AS c
        FROM public.app_downloads WHERE created_at >= v_since
        GROUP BY 1 ORDER BY c DESC LIMIT 12
      ) s
    ),
    'by_platform', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object('label', platform, 'count', c) ORDER BY c DESC), '[]'::jsonb)
      FROM (
        SELECT COALESCE(NULLIF(platform, ''), 'other') AS platform, count(*) AS c
        FROM public.app_downloads WHERE created_at >= v_since
        GROUP BY 1 ORDER BY c DESC LIMIT 12
      ) p
    ),
    'by_version', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object('label', COALESCE(version, 'unknown'), 'count', c) ORDER BY c DESC), '[]'::jsonb)
      FROM (
        SELECT version, count(*) AS c
        FROM public.app_downloads WHERE created_at >= v_since
        GROUP BY 1 ORDER BY c DESC LIMIT 12
      ) v
    ),
    'by_country', (
      SELECT COALESCE(jsonb_agg(jsonb_build_object('label', country, 'count', c) ORDER BY c DESC), '[]'::jsonb)
      FROM (
        SELECT COALESCE(NULLIF(country, ''), '??') AS country, count(*) AS c
        FROM public.app_downloads WHERE created_at >= v_since
        GROUP BY 1 ORDER BY c DESC LIMIT 15
      ) k
    )
  ) INTO v_result;

  RETURN v_result;
END;
$$;

REVOKE ALL ON FUNCTION public.get_apk_download_stats(INTEGER)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_apk_download_stats(INTEGER)
  TO authenticated, service_role;

-- ----------------------------------------------------------------------------
-- purge_app_downloads(p_days) — retention. Service/cron only (no staff gate:
-- callers are pg_cron and the service role).
-- ----------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.purge_app_downloads(p_days INTEGER DEFAULT 400)
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_days   INTEGER := GREATEST(30, COALESCE(p_days, 400));
  v_removed INTEGER;
BEGIN
  DELETE FROM public.app_downloads
  WHERE created_at < now() - make_interval(days => v_days);
  GET DIAGNOSTICS v_removed = ROW_COUNT;
  RETURN v_removed;
END;
$$;

REVOKE ALL ON FUNCTION public.purge_app_downloads(INTEGER)
  FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.purge_app_downloads(INTEGER) TO service_role;

-- Monthly retention sweep (pg_cron if available; safe no-op otherwise).
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'pg_cron') THEN
    PERFORM cron.schedule(
      'app-downloads-purge',
      '17 3 1 * *',
      $cron$ SELECT public.purge_app_downloads(400); $cron$
    );
  END IF;
EXCEPTION WHEN OTHERS THEN
  RAISE NOTICE 'app-downloads-purge not scheduled: %', SQLERRM;
END $$;
