-- ============================================================================
-- 20261328_coa_moderation_and_recorded_sermons.sql
--
-- Two owner requests:
--
-- 1. THE COA TEAM MUST BE ABLE TO DELETE bad content from every list (prayer
--    wall, jobs, marketplace, social posts, sermons, events, news, klips,
--    testimonies, communities/groups). Most of those only had an
--    owner-scoped DELETE policy, and the few "moderation" policies that
--    existed still named the RETIRED `employee` role (renamed to
--    `coa_employee` in 20260848) - so a real COA employee could not moderate
--    anything. One explicit policy per table, gated on is_platform_staff().
--
-- 2. RECORDED SERVICES WITH NO PLAYABLE URL MUST STILL BE LISTED.
--    `sync_recorded_service` (20261220) DELETED the sermon row whenever no
--    playable source existed, so a streamed service whose recording was never
--    resolved simply vanished from the Sermons tab. The owner wants it listed;
--    the player already shows an honest "Recording Not Ready" state instead of
--    a dead play button.
-- ============================================================================

-- ── 1. Platform-staff moderation (delete) on every content list ────────────
DO $$
DECLARE
  t text;
  tables text[] := ARRAY[
    'prayers', 'jobs', 'marketplace_items', 'social_posts', 'sermons',
    'events', 'kingdom_news', 'klips', 'testimonies',
    'community_communities', 'community_groups'
  ];
BEGIN
  FOREACH t IN ARRAY tables LOOP
    CONTINUE WHEN to_regclass('public.' || t) IS NULL;
    EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I',
                   t || '_platform_staff_delete', t);
    EXECUTE format(
      'CREATE POLICY %I ON public.%I FOR DELETE TO authenticated USING (public.is_platform_staff())',
      t || '_platform_staff_delete', t);
  END LOOP;
END $$;

-- ── 2. Recorded services are always materialised ───────────────────────────
CREATE OR REPLACE FUNCTION public.sync_recorded_service(p_stream_id uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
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

  -- A URL that actually plays (R2 master or the recording's own manifest), or
  -- NULL - which is no longer a reason to hide the service.
  v_url := public.playable_recording_url(v_ls);

  IF v_url IS NOT NULL THEN
    -- Never duplicate a genuine (uploaded) sermon for the same media.
    SELECT id INTO v_existing
      FROM public.sermons
     WHERE source_stream_id IS DISTINCT FROM p_stream_id
       AND (video_url = v_url OR archive_url = v_url)
     LIMIT 1;
    IF v_existing IS NOT NULL THEN
      RETURN v_existing;
    END IF;
  END IF;

  SELECT name INTO v_church FROM public.churches WHERE id = v_ls.church_id;
  -- `live_streams.church_id` holds the tenant/church id; scope the sermon to it
  -- so tenant-filtered lists (Sermons tab) still surface the recording.
  SELECT id INTO v_tenant FROM public.tenants WHERE id = v_ls.church_id;

  INSERT INTO public.sermons (
    title, preacher, speaker, description, thumbnail_url, video_url,
    category, is_live, church_id, tenant_id, viewer_count, duration_minutes,
    created_at, archive_url, cloudflare_video_id, source_stream_id
  ) VALUES (
    COALESCE(NULLIF(btrim(v_ls.title), ''), 'Recorded Service'),
    COALESCE(NULLIF(btrim(v_church), ''), 'Church Service'),
    COALESCE(NULLIF(btrim(v_church), ''), 'Church Service'),
    COALESCE(v_ls.description,
             CASE WHEN v_url IS NULL
                  THEN 'Recorded live service. The recording is still being processed.'
                  ELSE 'Recorded live service.' END),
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
    -- A resolved URL may fill a placeholder, but never wipe a good one.
    video_url = COALESCE(EXCLUDED.video_url, sermons.video_url),
    archive_url = COALESCE(EXCLUDED.archive_url, sermons.archive_url),
    tenant_id = COALESCE(EXCLUDED.tenant_id, sermons.tenant_id),
    cloudflare_video_id = COALESCE(EXCLUDED.cloudflare_video_id, sermons.cloudflare_video_id),
    duration_minutes = COALESCE(EXCLUDED.duration_minutes, sermons.duration_minutes),
    viewer_count = GREATEST(COALESCE(sermons.viewer_count, 0), COALESCE(EXCLUDED.viewer_count, 0))
  RETURNING id INTO v_sermon_id;

  RETURN v_sermon_id;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.sync_recorded_service(uuid) FROM anon, public;

-- ── 3. BACKFILL: every ended/archived stream gets its sermon row ───────────
DO $$
DECLARE
  r record;
BEGIN
  FOR r IN
    SELECT id FROM public.live_streams
     WHERE COALESCE(status, '') IN ('ended', 'archived')
  LOOP
    BEGIN
      PERFORM public.sync_recorded_service(r.id);
    EXCEPTION WHEN OTHERS THEN
      NULL;
    END;
  END LOOP;
END $$;
