-- 20261301_stream_cohosts_visibility.sql
--
-- Co-hosts and plan-gated stream visibility.
--
-- REALITY CHECK on "multi-host": one Cloudflare live input has ONE ingest and
-- Cloudflare offers no SFU/mixer, so a co-host is CO-CONTROL (start/stop,
-- overlays, moderation, camera handoff) - not a second video feed mixed in.

CREATE TABLE IF NOT EXISTS public.stream_cohosts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  stream_id uuid NOT NULL REFERENCES public.live_streams(id) ON DELETE CASCADE,
  user_id uuid NOT NULL,
  role text NOT NULL DEFAULT 'cohost',
  added_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (stream_id, user_id),
  CONSTRAINT stream_cohosts_role_check CHECK (role IN ('cohost', 'moderator'))
);

ALTER TABLE public.stream_cohosts ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS stream_cohosts_select ON public.stream_cohosts;
CREATE POLICY stream_cohosts_select ON public.stream_cohosts
  FOR SELECT TO authenticated
  USING (
    user_id = auth.uid()
    OR EXISTS (
      SELECT 1 FROM public.live_streams ls
       WHERE ls.id = stream_id
         AND private.can_broadcast_stream(
               private.resolve_stream_tenancy_id(ls.church_id), auth.uid()))
    OR public.is_platform_staff()
  );

DROP POLICY IF EXISTS stream_cohosts_own_delete ON public.stream_cohosts;
CREATE POLICY stream_cohosts_own_delete ON public.stream_cohosts
  FOR DELETE TO authenticated
  USING (user_id = auth.uid());

CREATE OR REPLACE FUNCTION public.add_stream_cohost(
  p_stream_id uuid,
  p_user_id uuid,
  p_role text DEFAULT 'cohost'
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_church  uuid;
  v_tenancy uuid;
  v_max     integer;
  v_count   integer;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  SELECT church_id INTO v_church FROM public.live_streams WHERE id = p_stream_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'stream_not_found'; END IF;
  v_tenancy := private.resolve_stream_tenancy_id(v_church);

  IF NOT (private.can_broadcast_stream(v_tenancy, auth.uid()) OR public.is_platform_staff()) THEN
    RAISE EXCEPTION 'not_authorized';
  END IF;
  IF NOT private.is_stream_member(v_tenancy, p_user_id) THEN
    RAISE EXCEPTION 'cohost_not_a_member';
  END IF;

  v_max := COALESCE((private.stream_capabilities(v_tenancy) ->> 'cohosts_max')::int, 0);
  IF v_max <= 0 THEN RAISE EXCEPTION 'cohosts_requires_plan'; END IF;

  SELECT count(*) INTO v_count FROM public.stream_cohosts WHERE stream_id = p_stream_id;
  IF v_count >= v_max THEN RAISE EXCEPTION 'cohosts_limit_reached'; END IF;

  INSERT INTO public.stream_cohosts (stream_id, user_id, role, added_by)
  VALUES (p_stream_id, p_user_id,
          CASE WHEN p_role = 'moderator' THEN 'moderator' ELSE 'cohost' END,
          auth.uid())
  ON CONFLICT (stream_id, user_id) DO NOTHING;

  RETURN jsonb_build_object('added', p_user_id, 'used', v_count + 1, 'max', v_max);
END;
$$;

REVOKE ALL ON FUNCTION public.add_stream_cohost(uuid, uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.add_stream_cohost(uuid, uuid, text) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.remove_stream_cohost(p_stream_id uuid, p_user_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_church  uuid;
  v_tenancy uuid;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  SELECT church_id INTO v_church FROM public.live_streams WHERE id = p_stream_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'stream_not_found'; END IF;
  v_tenancy := private.resolve_stream_tenancy_id(v_church);
  IF NOT (private.can_broadcast_stream(v_tenancy, auth.uid())
          OR public.is_platform_staff()
          OR p_user_id = auth.uid()) THEN
    RAISE EXCEPTION 'not_authorized';
  END IF;
  DELETE FROM public.stream_cohosts
   WHERE stream_id = p_stream_id AND user_id = p_user_id;
  RETURN true;
END;
$$;

REVOKE ALL ON FUNCTION public.remove_stream_cohost(uuid, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.remove_stream_cohost(uuid, uuid) TO authenticated, service_role;

-- Visibility is validated by private.validate_stream_visibility (plan ceiling).
CREATE OR REPLACE FUNCTION public.set_stream_visibility(
  p_stream_id uuid,
  p_visibility text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_church  uuid;
  v_tenancy uuid;
  v_row     public.live_streams%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  SELECT church_id INTO v_church FROM public.live_streams WHERE id = p_stream_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'stream_not_found'; END IF;
  v_tenancy := private.resolve_stream_tenancy_id(v_church);

  IF NOT (private.can_broadcast_stream(v_tenancy, auth.uid()) OR public.is_platform_staff()) THEN
    RAISE EXCEPTION 'not_authorized';
  END IF;
  IF p_visibility NOT IN ('members', 'public', 'unlisted') THEN
    RAISE EXCEPTION 'invalid_visibility';
  END IF;

  UPDATE public.live_streams
     SET visibility = p_visibility
   WHERE id = p_stream_id
  RETURNING * INTO v_row;

  RETURN jsonb_build_object('visibility', v_row.visibility);
END;
$$;

REVOKE ALL ON FUNCTION public.set_stream_visibility(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_stream_visibility(uuid, text) TO authenticated, service_role;
