-- ============================================================================
-- 20261270_streaming_tenant_audit.sql
--
-- Audit of the streaming path for EVERY tenant (old and new) and its members.
-- Six real defects are fixed here. Each one is described with the symptom it
-- caused, because several of them were silent.
--
--  1. STREAMING TABLES WERE KEYED TO A DIFFERENT ID THAN THE APP USES.
--     `profiles.tenant_id` (the value the studio, the RLS policies and every
--     query pass around) is a TENANTS id. But `live_streams.church_id`,
--     `church_stream_config.church_id` and `streaming_usage.church_id` had FKs
--     to `churches(id)`. For the 27 churches where tenants.id = churches.id
--     that only works by coincidence; 5 churches have distinct ids, so their
--     leaders' stream inserts would fail with a foreign-key violation (23503)
--     and their config row was invisible to getStreamingConfig().
--     Fix: key those tables to `tenants(id)` (move the 5 orphaned config rows
--     first) so the stored id always matches what the client and RLS use.
--
--  2. NEW CHURCHES GOT NO STREAM CONFIG.
--     Nothing created a `church_stream_config` row when a church registered,
--     and `gate_stream_creation` raises 'streaming_not_configured' when the row
--     is missing. So every church registered after the last backfill could
--     never go live. Fix: an AFTER INSERT trigger provisions it (with the
--     trial grant applied by the existing BEFORE INSERT trigger).
--
--  3. `church_live_status` STUCK AT is_live = TRUE.
--     The deployed version of private.sync_church_live_status() was the old
--     20261241 body that only ever sets TRUE; the end-of-stream fix in
--     20261258 was not what the database actually had. Members therefore saw
--     a church "LIVE" indefinitely after a service ended.
--
--  4. THE SERVER-SIDE BROADCAST DETECTION CRON SENT AN EMPTY SECRET.
--     `stream-broadcast-detect` used current_setting('app.cron_secret'), which
--     is never configured, so `cloudflare-stream` answered 403 every minute and
--     `broadcast_started_at` was never stamped when OBS broadcast with the app
--     backgrounded (no live pill, no "service is live" push). Fix: use the
--     vault-backed private.get_cron_secret(), exactly like weather-alert-sweep.
--
--  5. A CONFIRMED BROADCAST COULD BE EXPIRED AFTER 4 MINUTES.
--     expire_stale_live_streams(p_church_id) ended ANY live row whose
--     heartbeat was older than 4 minutes - including a row Cloudflare had
--     confirmed as broadcasting. With OBS and the app closed there is no
--     heartbeat, so the service was killed by the next gate check. It now only
--     applies the heartbeat rule before the broadcast is confirmed, and uses
--     the same 6-hour ceiling as the global variant afterwards.
--
--  6. THE PLATFORM CONFIG GUARD BLOCKED AUTO-PROVISIONING.
--     The provisioning insert runs as the registering user, so the guard would
--     have forced is_paid=true (free unlimited streaming). A transaction-local
--     flag lets only the provisioning path through.
-- ============================================================================

-- ---------------------------------------------------------------------------
-- 1. Move streaming rows onto the tenancy id, then repoint the FKs.
--    (Verified before writing: 5 config rows move, 0 conflicts, and every
--    live_streams / streaming_usage row already resolves to a tenants row.)
-- ---------------------------------------------------------------------------
-- Drop the old churches(id) FKs FIRST: moving a row onto its tenancy id would
-- otherwise violate the constraint mid-statement.
ALTER TABLE public.church_stream_config
  DROP CONSTRAINT IF EXISTS church_stream_config_church_id_fkey;
ALTER TABLE public.live_streams
  DROP CONSTRAINT IF EXISTS live_streams_church_id_fkey;
ALTER TABLE public.streaming_usage
  DROP CONSTRAINT IF EXISTS streaming_usage_church_id_fkey;

UPDATE public.church_stream_config s
   SET church_id = c.tenant_id
  FROM public.churches c
 WHERE s.church_id = c.id
   AND c.tenant_id <> c.id
   AND NOT EXISTS (
     SELECT 1 FROM public.church_stream_config x WHERE x.church_id = c.tenant_id
   );

ALTER TABLE public.church_stream_config
  ADD CONSTRAINT church_stream_config_church_id_fkey
  FOREIGN KEY (church_id) REFERENCES public.tenants(id) ON DELETE CASCADE;
ALTER TABLE public.live_streams
  ADD CONSTRAINT live_streams_church_id_fkey
  FOREIGN KEY (church_id) REFERENCES public.tenants(id) ON DELETE CASCADE;
ALTER TABLE public.streaming_usage
  ADD CONSTRAINT streaming_usage_church_id_fkey
  FOREIGN KEY (church_id) REFERENCES public.tenants(id) ON DELETE CASCADE;

-- ---------------------------------------------------------------------------
-- 2. Provisioning: a new church gets a stream config keyed by its tenancy id.
--    is_paid stays FALSE (the trial grant governs); the functional limits are
--    the paid baseline so the trial is bounded by minutes, not by a 10-minute
--    weekly cap.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.provision_church_stream_config()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  -- Lets the platform-column guard know this is a system provisioning write,
  -- not a leader trying to self-grant capacity. Transaction-local only.
  PERFORM set_config('coa.stream_provisioning', 'on', true);

  INSERT INTO public.church_stream_config (
    church_id, is_paid, max_minutes_per_week, max_viewers,
    retention_days, max_storage_gb, max_stream_duration_sec, max_quality
  ) VALUES (
    NEW.tenant_id, false, 480, 1000, 90, 10.0, 14400, 1080
  )
  ON CONFLICT (church_id) DO NOTHING;

  PERFORM set_config('coa.stream_provisioning', 'off', true);
  RETURN NEW;
EXCEPTION WHEN OTHERS THEN
  PERFORM set_config('coa.stream_provisioning', 'off', true);
  RAISE WARNING 'stream config provisioning failed for church %: %', NEW.id, SQLERRM;
  RETURN NEW; -- never block church registration
END;
$$;

REVOKE ALL ON FUNCTION private.provision_church_stream_config() FROM PUBLIC;

DROP TRIGGER IF EXISTS trg_provision_church_stream_config ON public.churches;
CREATE TRIGGER trg_provision_church_stream_config
  AFTER INSERT ON public.churches
  FOR EACH ROW EXECUTE FUNCTION private.provision_church_stream_config();

-- Backfill any church that still has no config under its tenancy id.
INSERT INTO public.church_stream_config (
  church_id, is_paid, max_minutes_per_week, max_viewers,
  retention_days, max_storage_gb, max_stream_duration_sec, max_quality
)
SELECT c.tenant_id, false, 480, 1000, 90, 10.0, 14400, 1080
  FROM public.churches c
 WHERE NOT EXISTS (
   SELECT 1 FROM public.church_stream_config s WHERE s.church_id = c.tenant_id
 )
ON CONFLICT (church_id) DO NOTHING;

-- ---------------------------------------------------------------------------
-- 3. Guard: allow the provisioning write (flag) but keep blocking leaders.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.guard_church_stream_config_platform_cols()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_role text;
BEGIN
  -- Service role / migrations / cron: no auth context -> allow.
  IF auth.uid() IS NULL THEN
    RETURN NEW;
  END IF;

  -- System provisioning (see private.provision_church_stream_config).
  IF current_setting('coa.stream_provisioning', true) = 'on' THEN
    RETURN NEW;
  END IF;

  SELECT role INTO v_role FROM public.profiles WHERE id = auth.uid();
  IF v_role IN ('superadmin', 'super_admin', 'coa_employee', 'employee') THEN
    RETURN NEW;
  END IF;

  IF TG_OP = 'INSERT' THEN
    NEW.is_paid                  := true;
    NEW.max_minutes_per_week     := 480;
    NEW.max_viewers              := 1000;
    NEW.retention_days           := 90;
    NEW.max_storage_gb           := 10.0;
    NEW.max_stream_duration_sec  := 14400;
    NEW.max_quality              := 1080;
    NEW.cloudflare_account_id    := NULL;
    NEW.cloudflare_api_token     := NULL;
  ELSE
    NEW.is_paid                  := OLD.is_paid;
    NEW.max_minutes_per_week     := OLD.max_minutes_per_week;
    NEW.max_viewers              := OLD.max_viewers;
    NEW.retention_days           := OLD.retention_days;
    NEW.max_storage_gb           := OLD.max_storage_gb;
    NEW.max_stream_duration_sec  := OLD.max_stream_duration_sec;
    NEW.max_quality              := OLD.max_quality;
    NEW.cloudflare_account_id    := OLD.cloudflare_account_id;
    NEW.cloudflare_api_token     := OLD.cloudflare_api_token;
  END IF;

  RETURN NEW;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.guard_church_stream_config_platform_cols() FROM anon;
REVOKE EXECUTE ON FUNCTION public.guard_church_stream_config_platform_cols() FROM authenticated;

-- ---------------------------------------------------------------------------
-- 4. church_live_status: set TRUE while broadcasting, FALSE when the last
--    live stream for that tenancy ends. Keyed by the tenancy id the client
--    reads it with (table has no FK constraint, only a unique index).
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION private.sync_church_live_status()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF NEW.church_id IS NULL THEN
    RETURN NEW;
  END IF;

  IF NEW.status IN ('ended', 'archived') THEN
    IF NOT EXISTS (
      SELECT 1 FROM public.live_streams ls
       WHERE ls.church_id = NEW.church_id
         AND ls.status = 'live'
         AND ls.id <> NEW.id
    ) THEN
      UPDATE public.church_live_status
         SET is_live = FALSE,
             updated_at = now()
       WHERE church_id = NEW.church_id;
    END IF;
    RETURN NEW;
  END IF;

  IF NEW.status = 'live' AND NEW.broadcast_started_at IS NOT NULL THEN
    INSERT INTO public.church_live_status AS c
      (church_id, is_live, title, stream_url, updated_at)
    VALUES (
      NEW.church_id,
      TRUE,
      COALESCE(NEW.title, 'Live Service'),
      COALESCE(
        CASE WHEN NEW.ingest_mode = 'whip' THEN NULLIF(NEW.preview_url, '') ELSE NULL END,
        NULLIF(NEW.hls_url, ''),
        NULLIF(NEW.preview_url, '')
      ),
      now()
    )
    ON CONFLICT (church_id) DO UPDATE
      SET is_live    = TRUE,
          title      = COALESCE(EXCLUDED.title, c.title),
          stream_url = COALESCE(EXCLUDED.stream_url, c.stream_url),
          updated_at = now();
  END IF;

  RETURN NEW;
EXCEPTION WHEN undefined_table OR unique_violation OR not_null_violation THEN
  RETURN NEW; -- schema drift must never break a broadcast write
END;
$$;

REVOKE ALL ON FUNCTION private.sync_church_live_status() FROM PUBLIC;

DROP TRIGGER IF EXISTS trg_live_streams_sync_live_status ON public.live_streams;
CREATE TRIGGER trg_live_streams_sync_live_status
  AFTER UPDATE OF broadcast_started_at, status ON public.live_streams
  FOR EACH ROW EXECUTE FUNCTION private.sync_church_live_status();

-- Heal stale LIVE indicators: a church marked live with no live stream.
UPDATE public.church_live_status cls
   SET is_live = FALSE,
       updated_at = now()
 WHERE cls.is_live = TRUE
   AND NOT EXISTS (
     SELECT 1 FROM public.live_streams ls
      WHERE ls.church_id = cls.church_id
        AND ls.status = 'live'
   );

-- ---------------------------------------------------------------------------
-- 5. Expiry: never end a CONFIRMED broadcast because the app (and therefore
--    the heartbeat) is closed while OBS keeps publishing.
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.expire_stale_live_streams(p_church_id uuid)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_own_tenant TEXT;
  v_staff BOOLEAN;
  v_expired INTEGER;
BEGIN
  SELECT tenant_id::text INTO v_own_tenant
    FROM public.profiles WHERE id = auth.uid();
  SELECT EXISTS (
    SELECT 1 FROM public.profiles
     WHERE id = auth.uid() AND role IN ('superadmin', 'coa_employee')
  ) INTO v_staff;

  IF NOT (v_staff OR v_own_tenant = p_church_id::text) THEN
    RETURN 0;
  END IF;

  UPDATE public.live_streams
     SET status = 'ended',
         ended_at = COALESCE(ended_at, now())
   WHERE church_id = p_church_id
     AND status = 'live'
     AND (
       -- Armed but never confirmed: the heartbeat proves the app is there.
       (
         broadcast_started_at IS NULL
         AND (
           (last_heartbeat IS NOT NULL AND last_heartbeat < now() - interval '4 minutes')
           OR (last_heartbeat IS NULL AND created_at < now() - interval '4 minutes')
         )
       )
       -- Confirmed on air: only the hard duration ceiling applies, exactly
       -- like the global variant. A closed app must not end a real broadcast.
       OR (
         broadcast_started_at IS NOT NULL
         AND broadcast_started_at < now() - interval '6 hours'
       )
     );

  GET DIAGNOSTICS v_expired = ROW_COUNT;
  RETURN v_expired;
END;
$$;

-- ---------------------------------------------------------------------------
-- 6. Server-side broadcast detection cron must actually authenticate.
-- ---------------------------------------------------------------------------
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'stream-broadcast-detect') THEN
    PERFORM cron.unschedule('stream-broadcast-detect');
  END IF;
END;
$$;

SELECT cron.schedule(
  'stream-broadcast-detect',
  '* * * * *',
  $cron$
  SELECT net.http_post(
    url     := 'https://daboihiudmglwhdfvsku.supabase.co/functions/v1/cloudflare-stream',
    headers := jsonb_build_object(
                 'Content-Type', 'application/json',
                 'x-cron-secret', private.get_cron_secret()
               ),
    body    := jsonb_build_object('action', 'detect_broadcast')
  );
  $cron$
);
