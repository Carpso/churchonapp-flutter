-- 20261305_retention_samples.sql
--
-- Per-viewer retention curve: one sample per viewer per MINUTE, written by the
-- heartbeat itself (a viewer cannot forge it) and readable only by the church's
-- leaders / platform staff.
--
-- Why it matters: delivered minutes tell you the bill, retention tells you WHY
-- - when the congregation actually leaves.

CREATE TABLE IF NOT EXISTS public.stream_view_samples (
  id bigserial PRIMARY KEY,
  stream_id uuid NOT NULL REFERENCES public.live_streams(id) ON DELETE CASCADE,
  session_id uuid,
  user_id uuid,
  at_seconds integer NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_stream_view_samples_stream
  ON public.stream_view_samples(stream_id, at_seconds);

-- Makes a 45 s heartbeat idempotent within a minute (no inflated curve).
CREATE UNIQUE INDEX IF NOT EXISTS ux_stream_view_samples_minute
  ON public.stream_view_samples(session_id, (at_seconds / 60))
  WHERE session_id IS NOT NULL;

ALTER TABLE public.stream_view_samples ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS stream_view_samples_read ON public.stream_view_samples;
CREATE POLICY stream_view_samples_read ON public.stream_view_samples
  FOR SELECT TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.live_streams ls
       WHERE ls.id = stream_id
         AND private.can_broadcast_stream(
               private.resolve_stream_tenancy_id(ls.church_id), auth.uid()))
    OR public.is_platform_staff()
  );

-- No client INSERT policy: only this SECURITY DEFINER function writes samples.

CREATE OR REPLACE FUNCTION public.stream_viewer_heartbeat(p_session_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_stream uuid;
  v_start  timestamptz;
  v_at     integer;
BEGIN
  UPDATE public.stream_view_sessions
     SET last_seen_at = now()
   WHERE id = p_session_id
     AND user_id = auth.uid()
     AND left_at IS NULL
  RETURNING stream_id INTO v_stream;

  IF v_stream IS NULL THEN RETURN; END IF;

  SELECT broadcast_started_at INTO v_start
    FROM public.live_streams WHERE id = v_stream;
  v_at := GREATEST(0, EXTRACT(EPOCH FROM (now() - COALESCE(v_start, now())))::int);

  INSERT INTO public.stream_view_samples (stream_id, session_id, user_id, at_seconds)
  VALUES (v_stream, p_session_id, auth.uid(), v_at)
  ON CONFLICT DO NOTHING;
END;
$$;

CREATE OR REPLACE FUNCTION public.get_stream_retention(p_stream_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_church  uuid;
  v_tenancy uuid;
  v_result  jsonb;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  SELECT church_id INTO v_church FROM public.live_streams WHERE id = p_stream_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'stream_not_found'; END IF;
  v_tenancy := private.resolve_stream_tenancy_id(v_church);
  IF NOT (private.can_broadcast_stream(v_tenancy, auth.uid())
          OR public.is_platform_staff()
          OR private.is_stream_member(v_tenancy, auth.uid())) THEN
    RAISE EXCEPTION 'not_authorized';
  END IF;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
           'minute', minute,
           'viewers', viewers,
           'pct', CASE WHEN peak > 0 THEN round(viewers::numeric / peak, 3) ELSE 0 END)
         ORDER BY minute), '[]'::jsonb)
    INTO v_result
    FROM (
      SELECT minute, viewers, max(viewers) OVER () AS peak
        FROM (
          SELECT (at_seconds / 60) AS minute, count(DISTINCT session_id) AS viewers
            FROM public.stream_view_samples
           WHERE stream_id = p_stream_id
           GROUP BY 1
        ) m
    ) x;

  RETURN v_result;
END;
$$;

REVOKE ALL ON FUNCTION public.get_stream_retention(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_stream_retention(uuid) TO authenticated, service_role;
