-- 20261293_verse_timestamps.sql
--
-- Read-along data for the RECORDED chapter audio.
--
-- WHY: the TTS player is synced by the engine itself, but the R2 recordings are
-- plain MP3s (and one file spans a RANGE of chapters), so highlighting the
-- verse being heard needs a timestamp map per verse. Maps are produced by the
-- `verse-align` Edge Function (Whisper on Workers AI -> verse matching) and
-- cached here so a chapter is aligned once, not on every listen.
--
-- Writes are service-role only (RLS has a read policy, no write policy). The
-- data is scripture metadata, so every signed-in member may read it.

CREATE TABLE IF NOT EXISTS public.verse_timestamps (
  id               uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  translation_code text NOT NULL DEFAULT 'kjv',
  book_name        text NOT NULL,
  chapter          integer NOT NULL,
  verse            integer NOT NULL,
  start_ms         integer NOT NULL,
  end_ms           integer NOT NULL,
  method           text NOT NULL DEFAULT 'whisper',
  confidence       numeric,
  audio_url        text,
  created_at       timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT verse_timestamps_unique UNIQUE (translation_code, book_name, chapter, verse),
  CONSTRAINT verse_timestamps_order CHECK (end_ms >= start_ms)
);

CREATE INDEX IF NOT EXISTS idx_verse_timestamps_lookup
  ON public.verse_timestamps (translation_code, book_name, chapter, start_ms);

ALTER TABLE public.verse_timestamps ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS verse_timestamps_read ON public.verse_timestamps;
CREATE POLICY verse_timestamps_read ON public.verse_timestamps
  FOR SELECT TO authenticated
  USING (true);

GRANT SELECT ON public.verse_timestamps TO authenticated;
REVOKE ALL ON public.verse_timestamps FROM anon;

-- Convenience reader used by the client: the ordered timeline of one chapter.
CREATE OR REPLACE FUNCTION public.get_verse_timestamps(
  p_translation_code text,
  p_book_name text,
  p_chapter integer
)
RETURNS TABLE (verse integer, start_ms integer, end_ms integer, method text)
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = public
AS $fn$
  SELECT t.verse, t.start_ms, t.end_ms, t.method
    FROM public.verse_timestamps t
   WHERE t.translation_code = COALESCE(p_translation_code, 'kjv')
     AND lower(t.book_name) = lower(p_book_name)
     AND t.chapter = p_chapter
   ORDER BY t.start_ms;
$fn$;

REVOKE EXECUTE ON FUNCTION public.get_verse_timestamps(text, text, integer) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION public.get_verse_timestamps(text, text, integer) FROM anon;
GRANT EXECUTE ON FUNCTION public.get_verse_timestamps(text, text, integer) TO authenticated, service_role;
