-- 20261299_stream_hls_archive.sql
--
-- R2-first clipping source.
--
-- Cloudflare can clip a video only while it stores it, and Stream storage is a
-- finite prepaid resource. R2 is storage (it cannot run ffmpeg), so the cheap
-- no-transcode route is to archive the recording's HLS rendition as segments:
-- a clip is then "init + a contiguous run of segments", assembled by plain
-- reads and one PUT (Edge `cloudflare-stream` action `archive_hls`).
--
-- Resumable by design: each Edge call copies a bounded batch (120 segments) and
-- the cron `stream-hls-archive` (every 10 min) drives it to completion. The
-- Cloudflare copy of the recording is deleted only once the archive is ready
-- (see `archiveHls`), so Stream storage is still released - just slightly later
-- than before.

CREATE TABLE IF NOT EXISTS public.stream_hls_archive (
  stream_id uuid PRIMARY KEY REFERENCES public.live_streams(id) ON DELETE CASCADE,
  playlist_url text,
  init_uri text,
  init_r2_key text,
  status text NOT NULL DEFAULT 'pending',
  total_segments integer NOT NULL DEFAULT 0,
  archived_segments integer NOT NULL DEFAULT 0,
  error text,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT stream_hls_archive_status_check
    CHECK (status IN ('pending', 'archiving', 'ready', 'failed'))
);

CREATE TABLE IF NOT EXISTS public.stream_hls_segments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  stream_id uuid NOT NULL REFERENCES public.live_streams(id) ON DELETE CASCADE,
  idx integer NOT NULL,
  uri text NOT NULL,
  duration_seconds numeric NOT NULL DEFAULT 0,
  start_seconds numeric NOT NULL DEFAULT 0,
  r2_key text,
  archived boolean NOT NULL DEFAULT false,
  UNIQUE (stream_id, idx)
);

CREATE INDEX IF NOT EXISTS idx_stream_hls_segments_pending
  ON public.stream_hls_segments(stream_id, idx) WHERE archived = false;

ALTER TABLE public.stream_hls_archive ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.stream_hls_segments ENABLE ROW LEVEL SECURITY;
-- Deliberately NO client policies: RLS with zero policies is deny-all for
-- anon/authenticated. Only the Edge function (service role) touches these.

ALTER TABLE public.live_streams ADD COLUMN IF NOT EXISTS hls_archive_status text;

-- Drives the resumable archive: posts one bounded Edge call per pending stream.
CREATE OR REPLACE FUNCTION public.queue_hls_archives(p_limit integer DEFAULT 2)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_rec record;
  v_n integer := 0;
BEGIN
  FOR v_rec IN
    SELECT id FROM public.live_streams
     WHERE hls_archive_status IN ('pending', 'archiving')
       AND status IN ('ended', 'archived')
     ORDER BY COALESCE(ended_at, started_at) DESC NULLS LAST
     LIMIT GREATEST(1, LEAST(5, COALESCE(p_limit, 2)))
  LOOP
    PERFORM net.http_post(
      url     := 'https://daboihiudmglwhdfvsku.supabase.co/functions/v1/cloudflare-stream',
      headers := jsonb_build_object(
                   'Content-Type', 'application/json',
                   'x-cron-secret', private.get_cron_secret()),
      body    := jsonb_build_object('action', 'archive_hls', 'stream_id', v_rec.id));
    v_n := v_n + 1;
  END LOOP;
  RETURN v_n;
END;
$$;

REVOKE ALL ON FUNCTION public.queue_hls_archives(integer) FROM PUBLIC, anon, authenticated;

-- Scheduled in the project (cron.job 'stream-hls-archive', every 10 minutes):
--   SELECT cron.schedule('stream-hls-archive', '*/10 * * * *',
--                        'SELECT public.queue_hls_archives(2);');
