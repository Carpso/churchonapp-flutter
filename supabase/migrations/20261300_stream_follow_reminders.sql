-- 20261300_stream_follow_reminders.sql
--
-- Following a church's stream and being reminded before a scheduled service.
--
-- The reminder is delivered through the SAME fan-out the started/ended events
-- use (`private.push_to_users` + a `notifications` row), but it is driven by its
-- own cron instead of the outbox: the outbox is unique per (stream, kind) and
-- has no title/body columns, so a third kind there would mean rewriting the
-- proven dispatcher. A reminder is also inherently per-user ("only people who
-- asked"), which the outbox's church-wide fan-out cannot express.

CREATE TABLE IF NOT EXISTS public.stream_follows (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  church_id uuid NOT NULL,
  user_id uuid NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (church_id, user_id)
);

CREATE TABLE IF NOT EXISTS public.stream_reminders (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  stream_id uuid NOT NULL REFERENCES public.live_streams(id) ON DELETE CASCADE,
  user_id uuid NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (stream_id, user_id)
);

-- Service-only marker: one reminder fan-out per stream.
CREATE TABLE IF NOT EXISTS public.stream_reminder_sent (
  stream_id uuid PRIMARY KEY REFERENCES public.live_streams(id) ON DELETE CASCADE,
  sent_at timestamptz NOT NULL DEFAULT now(),
  recipients integer NOT NULL DEFAULT 0
);

ALTER TABLE public.stream_follows ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.stream_reminders ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.stream_reminder_sent ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS stream_follows_own ON public.stream_follows;
CREATE POLICY stream_follows_own ON public.stream_follows
  FOR ALL TO authenticated
  USING (user_id = auth.uid())
  WITH CHECK (user_id = auth.uid());

DROP POLICY IF EXISTS stream_follows_leaders_read ON public.stream_follows;
CREATE POLICY stream_follows_leaders_read ON public.stream_follows
  FOR SELECT TO authenticated
  USING (private.can_broadcast_stream(church_id, auth.uid()) OR public.is_platform_staff());

DROP POLICY IF EXISTS stream_reminders_own ON public.stream_reminders;
CREATE POLICY stream_reminders_own ON public.stream_reminders
  FOR ALL TO authenticated
  USING (user_id = auth.uid())
  WITH CHECK (user_id = auth.uid());

DROP POLICY IF EXISTS stream_reminders_leaders_read ON public.stream_reminders;
CREATE POLICY stream_reminders_leaders_read ON public.stream_reminders
  FOR SELECT TO authenticated
  USING (EXISTS (
    SELECT 1 FROM public.live_streams ls
     WHERE ls.id = stream_id
       AND private.can_broadcast_stream(private.resolve_stream_tenancy_id(ls.church_id), auth.uid())
  ) OR public.is_platform_staff());

-- stream_reminder_sent: no client policy (deny-all); cron/service only.

-- ---------------------------------------------------------------------------
-- RPCs
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.toggle_stream_follow(p_church_id uuid)
RETURNS boolean
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_tenancy uuid;
  v_exists  boolean;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  v_tenancy := private.resolve_stream_tenancy_id(p_church_id);
  IF v_tenancy IS NULL THEN RAISE EXCEPTION 'unknown_church'; END IF;
  IF NOT private.is_stream_member(v_tenancy, auth.uid()) THEN
    RAISE EXCEPTION 'not_a_member';
  END IF;

  SELECT EXISTS (SELECT 1 FROM public.stream_follows
                  WHERE church_id = v_tenancy AND user_id = auth.uid()) INTO v_exists;
  IF v_exists THEN
    DELETE FROM public.stream_follows WHERE church_id = v_tenancy AND user_id = auth.uid();
    RETURN false;
  END IF;
  INSERT INTO public.stream_follows (church_id, user_id) VALUES (v_tenancy, auth.uid())
    ON CONFLICT DO NOTHING;
  RETURN true;
END;
$$;

REVOKE ALL ON FUNCTION public.toggle_stream_follow(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.toggle_stream_follow(uuid) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.set_stream_reminder(p_stream_id uuid, p_on boolean)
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
  IF NOT private.is_stream_member(v_tenancy, auth.uid()) THEN
    RAISE EXCEPTION 'not_a_member';
  END IF;

  IF p_on THEN
    INSERT INTO public.stream_reminders (stream_id, user_id)
    VALUES (p_stream_id, auth.uid()) ON CONFLICT DO NOTHING;
    RETURN true;
  END IF;
  DELETE FROM public.stream_reminders
   WHERE stream_id = p_stream_id AND user_id = auth.uid();
  RETURN false;
END;
$$;

REVOKE ALL ON FUNCTION public.set_stream_reminder(uuid, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_stream_reminder(uuid, boolean) TO authenticated, service_role;

-- ---------------------------------------------------------------------------
-- Reminder fan-out (cron)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.dispatch_stream_reminders(
  p_minutes integer DEFAULT 15,
  p_limit integer DEFAULT 20
)
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, private
AS $$
DECLARE
  v_ev         record;
  v_recipients uuid[];
  v_chunk      uuid[];
  v_i          integer;
  v_church     uuid;
  v_title      text;
  v_body       text;
  v_total      integer := 0;
BEGIN
  FOR v_ev IN
    SELECT s.id, s.church_id, s.title, s.scheduled_at
      FROM public.live_streams s
     WHERE s.status = 'scheduled'
       AND s.scheduled_at IS NOT NULL
       AND s.scheduled_at BETWEEN now() AND now() + make_interval(mins => GREATEST(1, LEAST(120, COALESCE(p_minutes, 15))))
       AND NOT EXISTS (SELECT 1 FROM public.stream_reminder_sent r WHERE r.stream_id = s.id)
     ORDER BY s.scheduled_at
     LIMIT GREATEST(1, LEAST(50, COALESCE(p_limit, 20)))
  LOOP
    SELECT COALESCE(array_agg(rem.user_id), ARRAY[]::uuid[])
      INTO v_recipients
      FROM public.stream_reminders rem
     WHERE rem.stream_id = v_ev.id;

    IF array_length(v_recipients, 1) IS NULL THEN
      -- Nobody asked: mark it so the same stream is not re-scanned every tick.
      INSERT INTO public.stream_reminder_sent (stream_id, recipients)
      VALUES (v_ev.id, 0) ON CONFLICT DO NOTHING;
      CONTINUE;
    END IF;

    SELECT c.id INTO v_church FROM public.churches c
     WHERE c.id = v_ev.church_id OR c.tenant_id = v_ev.church_id LIMIT 1;

    v_title := 'Service starts soon';
    v_body  := COALESCE(v_ev.title, 'Service') || ' starts at ' ||
               to_char(v_ev.scheduled_at AT TIME ZONE 'Africa/Lusaka', 'HH24:MI') ||
               '. Tap to get ready.';

    INSERT INTO public.notifications (user_id, title, body, type, reference_id, tenant_id)
    SELECT r, v_title, v_body, 'stream_scheduled_soon', v_ev.id::text, v_church
      FROM unnest(v_recipients) AS r
    ON CONFLICT DO NOTHING;

    v_i := 1;
    WHILE v_i <= array_length(v_recipients, 1) LOOP
      SELECT COALESCE(array_agg(x), ARRAY[]::uuid[]) INTO v_chunk
        FROM (SELECT unnest(v_recipients) AS x LIMIT 500 OFFSET (v_i - 1)) s;
      IF array_length(v_chunk, 1) IS NOT NULL THEN
        PERFORM private.push_to_users(
          v_chunk, v_title, v_body, 'stream_scheduled_soon', 'coa_live_stream', v_ev.id::text);
      END IF;
      v_i := v_i + 500;
    END LOOP;

    INSERT INTO public.stream_reminder_sent (stream_id, recipients)
    VALUES (v_ev.id, array_length(v_recipients, 1)) ON CONFLICT DO NOTHING;
    v_total := v_total + 1;
  END LOOP;

  RETURN v_total;
END;
$$;

REVOKE ALL ON FUNCTION public.dispatch_stream_reminders(integer, integer) FROM PUBLIC, anon, authenticated;

-- Scheduled in the project:
--   SELECT cron.schedule('stream-reminder-push', '*/5 * * * *',
--                        'SELECT public.dispatch_stream_reminders(15, 20);');
