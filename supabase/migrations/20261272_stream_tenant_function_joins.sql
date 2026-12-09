-- ============================================================================
-- 20261272_stream_tenant_function_joins.sql
--
-- Follow-up to 20261270 (streaming tables now reference tenants(id)).
-- Two SECURITY DEFINER functions still joined `live_streams.church_id` to
-- `churches.id`:
--
--  * request_transcription(): for a live stream the join produced a NULL
--    tenancy when a church's tenants.id differs from its churches.id, so
--    is_transcript_leader(NULL) was false and the leader got
--    'leadership_required' for their own service.
--  * sync_recorded_service(): the church NAME lookup returned NULL (preacher
--    became the generic 'Church Service'). The tenancy itself already resolved.
--
-- Only those lookups change; the rest of each function is byte-for-byte the
-- deployed body.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.request_transcription(
  p_sermon_id uuid DEFAULT NULL::uuid,
  p_live_stream_id uuid DEFAULT NULL::uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_tenant uuid;
  v_source text;
  v_row public.media_transcripts%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'not_authenticated' USING ERRCODE = '28000';
  END IF;
  IF p_sermon_id IS NULL AND p_live_stream_id IS NULL THEN
    RAISE EXCEPTION 'target_required';
  END IF;

  IF p_sermon_id IS NOT NULL THEN
    SELECT COALESCE(s.tenant_id, c.tenant_id),
           COALESCE(
             NULLIF(btrim(s.audio_url), ''),
             NULLIF(btrim(s.archive_url), ''),
             NULLIF(btrim(s.video_url), '')
           )
      INTO v_tenant, v_source
      FROM public.sermons s
      LEFT JOIN public.churches c ON c.id = s.church_id
     WHERE s.id = p_sermon_id;
  ELSE
    -- live_streams.church_id IS the tenancy id (20261270), so no churches join
    -- is needed or correct here.
    SELECT l.church_id,
           COALESCE(
             NULLIF(btrim(l.archive_url), ''),
             NULLIF(btrim(l.hls_url), ''),
             NULLIF(btrim(l.stream_url), '')
           )
      INTO v_tenant, v_source
      FROM public.live_streams l
     WHERE l.id = p_live_stream_id;
  END IF;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'target_not_found';
  END IF;
  IF v_source IS NULL OR btrim(v_source) = '' THEN
    RAISE EXCEPTION 'no_media_source';
  END IF;
  IF NOT public.is_transcript_leader(v_tenant) THEN
    RAISE EXCEPTION 'leadership_required' USING ERRCODE = '42501';
  END IF;

  SELECT * INTO v_row
    FROM public.media_transcripts
   WHERE (p_sermon_id IS NOT NULL AND sermon_id = p_sermon_id)
      OR (p_live_stream_id IS NOT NULL AND live_stream_id = p_live_stream_id)
   LIMIT 1;

  IF FOUND THEN
    IF v_row.status IN ('ready', 'processing', 'pending') THEN
      RETURN jsonb_build_object(
        'queued', false, 'status', v_row.status, 'transcript', to_jsonb(v_row));
    END IF;
    -- failed -> retry
    UPDATE public.media_transcripts
       SET status = 'pending', error = NULL, source_url = v_source,
           chunk_index = 0, chunk_total = 1, updated_at = now()
     WHERE id = v_row.id
     RETURNING * INTO v_row;
    RETURN jsonb_build_object(
      'queued', true, 'status', v_row.status, 'transcript', to_jsonb(v_row));
  END IF;

  INSERT INTO public.media_transcripts (
    tenant_id, sermon_id, live_stream_id, source_url, status
  ) VALUES (v_tenant, p_sermon_id, p_live_stream_id, v_source, 'pending')
  RETURNING * INTO v_row;

  RETURN jsonb_build_object(
    'queued', true, 'status', v_row.status, 'transcript', to_jsonb(v_row));
END;
$function$;

CREATE OR REPLACE FUNCTION public.sync_recorded_service(p_stream_id uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $function$
DECLARE
  v_ls        public.live_streams%ROWTYPE;
  v_url       text;
  v_church    text;
  v_tenant    uuid;
  v_existing  uuid;
  v_sermon_id uuid;
  posters     text[] := ARRAY[
    'https://images.unsplash.com/photo-1438232992991-995b7058bbb3?w=1200&q=80&auto=format&fit=crop',
    'https://images.unsplash.com/photo-1510133755869-79a639739569?w=1200&q=80&auto=format&fit=crop',
    'https://images.unsplash.com/photo-1507699622108-4be3abd695ad?w=1200&q=80&auto=format&fit=crop',
    'https://images.unsplash.com/photo-1516280440614-37939bbacd81?w=1200&q=80&auto=format&fit=crop',
    'https://images.unsplash.com/photo-1544427928-c49cdfebf4ad?w=1200&q=80&auto=format&fit=crop',
    'https://images.unsplash.com/photo-1504052434569-70ad5836ab65?w=1200&q=80&auto=format&fit=crop',
    'https://images.unsplash.com/photo-1544427920-c49ccfb85579?w=1200&q=80&auto=format&fit=crop'
  ];
  n integer := 7;
BEGIN
  SELECT * INTO v_ls FROM public.live_streams WHERE id = p_stream_id;
  IF NOT FOUND THEN RETURN NULL; END IF;
  IF COALESCE(v_ls.status, '') NOT IN ('ended', 'archived') THEN RETURN NULL; END IF;

  -- Only a URL that actually plays.
  v_url := public.playable_recording_url(v_ls);

  -- No playable recording => no dead play button.
  IF v_url IS NULL THEN
    DELETE FROM public.sermons WHERE source_stream_id = p_stream_id;
    RETURN NULL;
  END IF;

  SELECT id INTO v_existing
    FROM public.sermons
   WHERE source_stream_id IS DISTINCT FROM p_stream_id
     AND (video_url = v_url OR archive_url = v_url)
   LIMIT 1;
  IF v_existing IS NOT NULL THEN
    RETURN v_existing;
  END IF;

  -- live_streams.church_id is a tenancy id: match the church by its own id OR
  -- by the tenancy it belongs to (the two differ for some seeded churches).
  SELECT name INTO v_church
    FROM public.churches
   WHERE id = v_ls.church_id OR tenant_id = v_ls.church_id
   LIMIT 1;

  v_tenant := v_ls.church_id;

  INSERT INTO public.sermons (
    title, preacher, speaker, description, thumbnail_url, video_url,
    category, is_live, church_id, tenant_id, viewer_count, duration_minutes,
    created_at, archive_url, cloudflare_video_id, source_stream_id
  ) VALUES (
    COALESCE(NULLIF(btrim(v_ls.title), ''), 'Recorded Service'),
    COALESCE(NULLIF(btrim(v_church), ''), 'Church Service'),
    COALESCE(NULLIF(btrim(v_church), ''), 'Church Service'),
    COALESCE(v_ls.description, 'Recorded live service.'),
    COALESCE(
      NULLIF(btrim(v_ls.thumbnail_url), ''),
      posters[(((hashtext(p_stream_id::text)::bigint % n) + n) % n)::int + 1]
    ),
    v_url,
    'Recorded Service', false, v_ls.church_id, v_tenant,
    COALESCE(v_ls.viewer_count, 0),
    CASE
      WHEN v_ls.started_at IS NOT NULL AND v_ls.ended_at IS NOT NULL
        THEN GREATEST(0, (EXTRACT(EPOCH FROM (v_ls.ended_at - v_ls.started_at)) / 60)::int)
      ELSE NULL
    END,
    COALESCE(v_ls.ended_at, v_ls.archived_at, v_ls.started_at, v_ls.created_at, now()),
    v_url,
    v_ls.cloudflare_video_id,
    p_stream_id
  )
  ON CONFLICT (source_stream_id) DO UPDATE SET
    title = EXCLUDED.title,
    preacher = EXCLUDED.preacher,
    speaker = EXCLUDED.speaker,
    description = EXCLUDED.description,
    thumbnail_url = COALESCE(NULLIF(btrim(sermons.thumbnail_url), ''), EXCLUDED.thumbnail_url),
    video_url = EXCLUDED.video_url,
    archive_url = EXCLUDED.archive_url,
    tenant_id = COALESCE(EXCLUDED.tenant_id, sermons.tenant_id),
    cloudflare_video_id = COALESCE(EXCLUDED.cloudflare_video_id, sermons.cloudflare_video_id),
    duration_minutes = COALESCE(EXCLUDED.duration_minutes, sermons.duration_minutes),
    viewer_count = GREATEST(COALESCE(sermons.viewer_count, 0), COALESCE(EXCLUDED.viewer_count, 0))
  RETURNING id INTO v_sermon_id;

  RETURN v_sermon_id;
END;
$function$;
