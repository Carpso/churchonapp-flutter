-- 20261304_lower_thirds.sql
--
-- Lower-thirds and lyric slides: what the congregation sees on the projector
-- while the service runs. Exactly ONE slide is `live` at a time - promoting one
-- demotes the previous in the same statement.

CREATE TABLE IF NOT EXISTS public.stream_lower_thirds (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  stream_id uuid NOT NULL REFERENCES public.live_streams(id) ON DELETE CASCADE,
  tenant_id uuid,
  kind text NOT NULL DEFAULT 'text',
  title text,
  subtitle text,
  body text,
  style text NOT NULL DEFAULT 'lower_third',
  duration_seconds integer NOT NULL DEFAULT 8,
  sort_order integer NOT NULL DEFAULT 0,
  status text NOT NULL DEFAULT 'queued',
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  started_at timestamptz,
  ended_at timestamptz,
  CONSTRAINT stream_lower_thirds_kind CHECK (kind IN ('text', 'lyric')),
  CONSTRAINT stream_lower_thirds_style CHECK (style IN ('lower_third', 'full_screen')),
  CONSTRAINT stream_lower_thirds_status CHECK (status IN ('queued', 'live', 'done')),
  CONSTRAINT stream_lower_thirds_duration CHECK (duration_seconds BETWEEN 3 AND 300)
);

CREATE INDEX IF NOT EXISTS idx_stream_lower_thirds_stream
  ON public.stream_lower_thirds(stream_id, sort_order);

ALTER TABLE public.stream_lower_thirds ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS stream_lower_thirds_read ON public.stream_lower_thirds;
CREATE POLICY stream_lower_thirds_read ON public.stream_lower_thirds
  FOR SELECT TO authenticated
  USING (private.is_stream_member(tenant_id, auth.uid()) OR public.is_platform_staff());

DROP POLICY IF EXISTS stream_lower_thirds_manage ON public.stream_lower_thirds;
CREATE POLICY stream_lower_thirds_manage ON public.stream_lower_thirds
  FOR ALL TO authenticated
  USING (private.can_broadcast_stream(tenant_id, auth.uid()) OR public.is_platform_staff())
  WITH CHECK (private.can_broadcast_stream(tenant_id, auth.uid()) OR public.is_platform_staff());

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime')
     AND NOT EXISTS (SELECT 1 FROM pg_publication_tables
                      WHERE pubname = 'supabase_realtime'
                        AND schemaname = 'public'
                        AND tablename = 'stream_lower_thirds') THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE public.stream_lower_thirds;
  END IF;
END $$;

CREATE OR REPLACE FUNCTION public.enqueue_lower_third(
  p_stream_id uuid,
  p_kind text DEFAULT 'text',
  p_title text DEFAULT NULL,
  p_subtitle text DEFAULT NULL,
  p_body text DEFAULT NULL,
  p_style text DEFAULT 'lower_third',
  p_duration integer DEFAULT 8
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_church  uuid;
  v_tenancy uuid;
  v_order   integer;
  v_id      uuid;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  SELECT church_id INTO v_church FROM public.live_streams WHERE id = p_stream_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'stream_not_found'; END IF;
  v_tenancy := private.resolve_stream_tenancy_id(v_church);

  IF NOT (private.can_broadcast_stream(v_tenancy, auth.uid()) OR public.is_platform_staff()) THEN
    RAISE EXCEPTION 'not_authorized';
  END IF;
  IF p_kind NOT IN ('text', 'lyric') THEN RAISE EXCEPTION 'invalid_kind'; END IF;
  IF COALESCE(p_title, '') = '' AND COALESCE(p_body, '') = '' THEN
    RAISE EXCEPTION 'empty_lower_third';
  END IF;

  SELECT COALESCE(max(sort_order), 0) + 1 INTO v_order
    FROM public.stream_lower_thirds WHERE stream_id = p_stream_id;

  INSERT INTO public.stream_lower_thirds
    (stream_id, tenant_id, kind, title, subtitle, body, style, duration_seconds, sort_order, created_by)
  VALUES
    (p_stream_id, v_tenancy, p_kind, p_title, p_subtitle, p_body,
     CASE WHEN p_style = 'full_screen' THEN 'full_screen' ELSE 'lower_third' END,
     GREATEST(3, LEAST(300, COALESCE(p_duration, 8))), v_order, auth.uid())
  RETURNING id INTO v_id;

  RETURN v_id;
END;
$$;

REVOKE ALL ON FUNCTION public.enqueue_lower_third(uuid, text, text, text, text, text, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.enqueue_lower_third(uuid, text, text, text, text, text, integer) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.enqueue_lyric_slides(
  p_stream_id uuid,
  p_slides text[],
  p_style text DEFAULT 'full_screen',
  p_duration integer DEFAULT 10
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_slide text;
  v_n     integer := 0;
BEGIN
  FOREACH v_slide IN ARRAY COALESCE(p_slides, ARRAY[]::text[]) LOOP
    IF btrim(v_slide) = '' THEN CONTINUE; END IF;
    PERFORM public.enqueue_lower_third(
      p_stream_id, 'lyric', NULL, NULL, btrim(v_slide), p_style, p_duration);
    v_n := v_n + 1;
  END LOOP;
  RETURN v_n;
END;
$$;

REVOKE ALL ON FUNCTION public.enqueue_lyric_slides(uuid, text[], text, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.enqueue_lyric_slides(uuid, text[], text, integer) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.set_lower_third_status(p_id uuid, p_status text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_row public.stream_lower_thirds%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  IF p_status NOT IN ('queued', 'live', 'done') THEN RAISE EXCEPTION 'invalid_status'; END IF;

  SELECT * INTO v_row FROM public.stream_lower_thirds WHERE id = p_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'lower_third_not_found'; END IF;
  IF NOT (private.can_broadcast_stream(v_row.tenant_id, auth.uid()) OR public.is_platform_staff()) THEN
    RAISE EXCEPTION 'not_authorized';
  END IF;

  IF p_status = 'live' THEN
    UPDATE public.stream_lower_thirds
       SET status = 'done', ended_at = now()
     WHERE stream_id = v_row.stream_id AND status = 'live' AND id <> p_id;
    UPDATE public.stream_lower_thirds
       SET status = 'live', started_at = now(), ended_at = NULL
     WHERE id = p_id;
  ELSE
    UPDATE public.stream_lower_thirds
       SET status = p_status,
           ended_at = CASE WHEN p_status = 'done' THEN now() ELSE NULL END
     WHERE id = p_id;
  END IF;

  RETURN jsonb_build_object('id', p_id, 'status', p_status);
END;
$$;

REVOKE ALL ON FUNCTION public.set_lower_third_status(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_lower_third_status(uuid, text) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.clear_lower_thirds(p_stream_id uuid)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_church  uuid;
  v_tenancy uuid;
  v_n       integer;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  SELECT church_id INTO v_church FROM public.live_streams WHERE id = p_stream_id;
  v_tenancy := private.resolve_stream_tenancy_id(v_church);
  IF NOT (private.can_broadcast_stream(v_tenancy, auth.uid()) OR public.is_platform_staff()) THEN
    RAISE EXCEPTION 'not_authorized';
  END IF;
  DELETE FROM public.stream_lower_thirds
   WHERE stream_id = p_stream_id AND status <> 'live';
  GET DIAGNOSTICS v_n = ROW_COUNT;
  RETURN v_n;
END;
$$;

REVOKE ALL ON FUNCTION public.clear_lower_thirds(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.clear_lower_thirds(uuid) TO authenticated, service_role;
