-- 20261294_verse_align_jobs.sql
--
-- Resume state for the recorded-audio read-along pipeline.
--
-- WHY: the R2 recordings are NOT per chapter. `bible_audio_r2.dart` maps a
-- RANGE of chapters to one file (Exodus 1-10 -> bible_006.mp3), and the
-- dramatized files are ~60 MB each (roughly an hour of audio). A Supabase Edge
-- Function cannot transcribe an hour inside its wall-clock budget, so
-- `verse-align` works in byte ranges and needs somewhere to remember where it
-- stopped. This table is that cursor.
--
-- Service role only (no client policies): it is pipeline state, not user data.

CREATE TABLE IF NOT EXISTS public.verse_align_jobs (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  translation_code text NOT NULL DEFAULT 'kjv',
  book_name        text NOT NULL,
  chapter          integer NOT NULL,
  audio_url        text NOT NULL,
  total_bytes      bigint,
  byte_offset      bigint NOT NULL DEFAULT 0,
  seconds_offset   numeric NOT NULL DEFAULT 0,
  bytes_per_second numeric,
  last_verse       integer NOT NULL DEFAULT 0,
  status           text NOT NULL DEFAULT 'running'
                     CHECK (status IN ('running', 'done', 'failed')),
  last_error       text,
  created_at       timestamptz NOT NULL DEFAULT now(),
  updated_at       timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT verse_align_jobs_unique
    UNIQUE (translation_code, book_name, chapter, audio_url)
);

CREATE INDEX IF NOT EXISTS idx_verse_align_jobs_status
  ON public.verse_align_jobs (status);

ALTER TABLE public.verse_align_jobs ENABLE ROW LEVEL SECURITY;

-- Platform staff may watch progress; nobody else reads it, and no client
-- writes it at all (the Edge Function uses the service role).
DROP POLICY IF EXISTS verse_align_jobs_staff_read ON public.verse_align_jobs;
CREATE POLICY verse_align_jobs_staff_read ON public.verse_align_jobs
  FOR SELECT TO authenticated
  USING (public.is_platform_staff());

REVOKE ALL ON public.verse_align_jobs FROM anon;
GRANT SELECT ON public.verse_align_jobs TO authenticated;

-- Recomputes end_ms from the ordered start_ms values of one chapter, so the
-- last aligned chunk of a file leaves a coherent timeline behind.
CREATE OR REPLACE FUNCTION public.finalize_verse_timestamps(
  p_translation_code text,
  p_book_name text,
  p_chapter integer
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $fn$
DECLARE
  v_rows integer := 0;
BEGIN
  WITH ordered AS (
    SELECT t.id,
           t.start_ms,
           LEAD(t.start_ms) OVER (ORDER BY t.start_ms) AS next_start
      FROM public.verse_timestamps t
     WHERE t.translation_code = COALESCE(p_translation_code, 'kjv')
       AND lower(t.book_name) = lower(p_book_name)
       AND t.chapter = p_chapter
  )
  UPDATE public.verse_timestamps t
     SET end_ms = GREATEST(o.start_ms, COALESCE(o.next_start, o.start_ms + 5000))
    FROM ordered o
   WHERE t.id = o.id
     AND t.end_ms IS DISTINCT FROM GREATEST(o.start_ms, COALESCE(o.next_start, o.start_ms + 5000));
  GET DIAGNOSTICS v_rows = ROW_COUNT;
  RETURN v_rows;
END;
$fn$;

REVOKE EXECUTE ON FUNCTION public.finalize_verse_timestamps(text, text, integer) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION public.finalize_verse_timestamps(text, text, integer) FROM anon;
REVOKE EXECUTE ON FUNCTION public.finalize_verse_timestamps(text, text, integer) FROM authenticated;
GRANT EXECUTE ON FUNCTION public.finalize_verse_timestamps(text, text, integer) TO service_role;
