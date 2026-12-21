-- 20261297_stream_clips.sql
--
-- Clips: cut a short highlight out of a finished service and reuse it
-- everywhere (share link, Klips, social). This is the "leaves something
-- behind" half of a Facebook-style live experience.
--
-- Pipeline:
--   create_stream_clip()  -> row 'pending' (quota + plan checked here)
--   Edge `cloudflare-stream` action create_clip -> cuts with Cloudflare:
--        source is the stream's Cloudflare video when it still exists,
--        otherwise the R2 master is re-ingested (POST /stream/copy),
--        clipped, and the temporary copy deleted.
--   row becomes 'ready' with clip_url/thumbnail_url.
--
-- Viewing rule (owner decision): clips are for MEMBERS of the tenant. The
-- platform staff can always read.

-- ---------------------------------------------------------------------------
-- Membership / broadcaster predicates (members-only viewing in ONE place)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.is_stream_member(p_church_id uuid, p_user uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT p_user IS NOT NULL AND EXISTS (
    SELECT 1
      FROM public.profiles pr
     WHERE pr.id = p_user
       AND pr.tenant_id IS NOT NULL
       AND pr.tenant_id::text = COALESCE(
             (SELECT t.id::text        FROM public.tenants  t WHERE t.id = p_church_id),
             (SELECT c.tenant_id::text FROM public.churches c WHERE c.id = p_church_id),
             p_church_id::text)
  );
$$;

CREATE OR REPLACE FUNCTION private.can_broadcast_stream(p_tenancy uuid, p_user uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT p_user IS NOT NULL AND EXISTS (
    SELECT 1
      FROM public.profiles pr
     WHERE pr.id = p_user
       AND pr.tenant_id::text = p_tenancy::text
       AND lower(pr.role) IN (
         'superadmin', 'coa_employee', 'pastor', 'bishop', 'apostle', 'prophet',
         'general_secretary', 'general_treasurer', 'treasurer', 'admin',
         'leader', 'department_leader', 'worship_leader', 'praise_team_leader')
  );
$$;

-- ---------------------------------------------------------------------------
-- Table
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.stream_clips (
  id             uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  stream_id      uuid NOT NULL REFERENCES public.live_streams(id) ON DELETE CASCADE,
  tenant_id      uuid,
  created_by     uuid NOT NULL,
  title          text,
  caption        text,
  start_seconds  integer NOT NULL,
  end_seconds    integer NOT NULL,
  status         text NOT NULL DEFAULT 'pending',
  source_kind    text,
  source_video_uid text,
  temp_copy_uid  text,
  clip_video_uid text,
  clip_url       text,
  thumbnail_url  text,
  klip_id        uuid,
  error          text,
  created_at     timestamptz NOT NULL DEFAULT now(),
  updated_at     timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT stream_clips_range_check CHECK (end_seconds > start_seconds),
  CONSTRAINT stream_clips_length_check CHECK (end_seconds - start_seconds BETWEEN 5 AND 120),
  CONSTRAINT stream_clips_status_check CHECK (status IN ('pending', 'processing', 'ready', 'failed'))
);

CREATE INDEX IF NOT EXISTS idx_stream_clips_stream ON public.stream_clips(stream_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_stream_clips_tenant_month ON public.stream_clips(tenant_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_stream_clips_pending ON public.stream_clips(status) WHERE status IN ('pending', 'processing');

ALTER TABLE public.stream_clips ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS stream_clips_select ON public.stream_clips;
CREATE POLICY stream_clips_select ON public.stream_clips
  FOR SELECT TO authenticated
  USING (
    created_by = auth.uid()
    OR private.is_stream_member(tenant_id, auth.uid())
    OR public.is_platform_staff()
  );

DROP POLICY IF EXISTS stream_clips_delete ON public.stream_clips;
CREATE POLICY stream_clips_delete ON public.stream_clips
  FOR DELETE TO authenticated
  USING (
    created_by = auth.uid()
    OR private.can_broadcast_stream(tenant_id, auth.uid())
    OR public.is_platform_staff()
  );

-- INSERT/UPDATE are RPC + service-role only (the Edge function writes status).

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime')
     AND NOT EXISTS (
       SELECT 1 FROM pg_publication_tables
        WHERE pubname = 'supabase_realtime' AND schemaname = 'public' AND tablename = 'stream_clips') THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE public.stream_clips;
  END IF;
END $$;

-- ---------------------------------------------------------------------------
-- Quota read
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_stream_clip_quota(p_church_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_tenancy uuid;
  v_caps    jsonb;
  v_max     integer;
  v_used    integer;
BEGIN
  v_tenancy := private.resolve_stream_tenancy_id(p_church_id);
  IF v_tenancy IS NULL THEN RETURN jsonb_build_object('error', 'unknown_church'); END IF;

  IF auth.uid() IS NOT NULL
     AND NOT public.is_platform_staff()
     AND NOT private.is_stream_member(v_tenancy, auth.uid()) THEN
    RAISE EXCEPTION 'not_your_church';
  END IF;

  v_caps := private.stream_capabilities(v_tenancy);
  v_max  := COALESCE((v_caps ->> 'clips_per_month')::int, 0);
  SELECT count(*) INTO v_used
    FROM public.stream_clips
   WHERE tenant_id = v_tenancy
     AND created_at >= date_trunc('month', now());

  RETURN jsonb_build_object(
    'church_id', v_tenancy,
    'used', v_used,
    'max', v_max,
    'remaining', GREATEST(0, v_max - v_used),
    'can_clip', v_max > 0,
    'plan', v_caps ->> 'cap_plan');
END;
$$;

REVOKE ALL ON FUNCTION public.get_stream_clip_quota(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_stream_clip_quota(uuid) TO authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Create a clip (plan quota + real source checked before anything is cut)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.create_stream_clip(
  p_stream_id uuid,
  p_start integer,
  p_end integer,
  p_title text DEFAULT NULL,
  p_caption text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_stream  public.live_streams%ROWTYPE;
  v_tenancy uuid;
  v_caps    jsonb;
  v_max     integer;
  v_used    integer;
  v_dur     integer;
  v_id      uuid;
  v_source  text;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;

  SELECT * INTO v_stream FROM public.live_streams WHERE id = p_stream_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'stream_not_found'; END IF;

  v_tenancy := private.resolve_stream_tenancy_id(v_stream.church_id);
  IF NOT (public.is_platform_staff()
          OR private.can_broadcast_stream(v_tenancy, auth.uid())) THEN
    RAISE EXCEPTION 'not_authorized';
  END IF;

  v_dur := COALESCE(p_end, 0) - COALESCE(p_start, 0);
  IF p_start IS NULL OR p_start < 0 OR v_dur < 5 OR v_dur > 120 THEN
    RAISE EXCEPTION 'invalid_clip_range';
  END IF;

  -- A clip needs a real recording to cut from.
  IF COALESCE(v_stream.archive_url, '') = ''
     AND COALESCE(v_stream.cloudflare_video_id, '') = ''
     AND COALESCE(v_stream.recording_hls_url, '') = '' THEN
    RAISE EXCEPTION 'clip_source_unavailable';
  END IF;

  v_caps := private.stream_capabilities(v_tenancy);
  v_max  := COALESCE((v_caps ->> 'clips_per_month')::int, 0);
  IF v_max <= 0 THEN RAISE EXCEPTION 'clips_requires_plan'; END IF;

  SELECT count(*) INTO v_used
    FROM public.stream_clips
   WHERE tenant_id = v_tenancy
     AND created_at >= date_trunc('month', now());
  IF v_used >= v_max THEN RAISE EXCEPTION 'clips_quota_exceeded'; END IF;

  v_source := CASE
    WHEN COALESCE(v_stream.cloudflare_video_id, '') <> '' THEN 'cloudflare'
    ELSE 'r2'
  END;

  INSERT INTO public.stream_clips (
    stream_id, tenant_id, created_by, title, caption,
    start_seconds, end_seconds, status, source_kind, source_video_uid)
  VALUES (
    p_stream_id, v_tenancy, auth.uid(), p_title, p_caption,
    p_start, p_end, 'pending', v_source, v_stream.cloudflare_video_id)
  RETURNING id INTO v_id;

  RETURN jsonb_build_object(
    'clip_id', v_id,
    'status', 'pending',
    'source_kind', v_source,
    'quota_used', v_used + 1,
    'quota_max', v_max,
    'quota_remaining', GREATEST(0, v_max - v_used - 1));
END;
$$;

REVOKE ALL ON FUNCTION public.create_stream_clip(uuid, integer, integer, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.create_stream_clip(uuid, integer, integer, text, text) TO authenticated, service_role;
