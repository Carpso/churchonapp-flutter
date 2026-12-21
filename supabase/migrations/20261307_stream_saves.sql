-- 20261307_stream_saves.sql
--
-- A member's saved services: the archive becomes a library instead of a scroll.

CREATE TABLE IF NOT EXISTS public.stream_saves (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL,
  stream_id uuid NOT NULL REFERENCES public.live_streams(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (user_id, stream_id)
);

CREATE INDEX IF NOT EXISTS idx_stream_saves_user
  ON public.stream_saves(user_id, created_at DESC);

ALTER TABLE public.stream_saves ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS stream_saves_own ON public.stream_saves;
CREATE POLICY stream_saves_own ON public.stream_saves
  FOR ALL TO authenticated
  USING (user_id = auth.uid())
  WITH CHECK (user_id = auth.uid());

-- A bookmark can never become a way to peek at another church's broadcast:
-- saving first requires stream_watch_access to allow the stream.
CREATE OR REPLACE FUNCTION public.toggle_stream_save(p_stream_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_exists boolean;
  v_access jsonb;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;

  v_access := public.stream_watch_access(p_stream_id);
  IF NOT COALESCE((v_access ->> 'allowed')::boolean, false) THEN
    RAISE EXCEPTION 'watch_not_allowed:%', v_access ->> 'reason';
  END IF;

  SELECT EXISTS (
    SELECT 1 FROM public.stream_saves
     WHERE user_id = auth.uid() AND stream_id = p_stream_id
  ) INTO v_exists;

  IF v_exists THEN
    DELETE FROM public.stream_saves
     WHERE user_id = auth.uid() AND stream_id = p_stream_id;
    RETURN false;
  END IF;

  INSERT INTO public.stream_saves (user_id, stream_id)
  VALUES (auth.uid(), p_stream_id)
  ON CONFLICT DO NOTHING;
  RETURN true;
END;
$$;

REVOKE ALL ON FUNCTION public.toggle_stream_save(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.toggle_stream_save(uuid) TO authenticated, service_role;
