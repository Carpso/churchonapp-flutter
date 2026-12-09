-- 20261289_fix_stream_notification_trigger.sql
--
-- queue_stream_notification() was SECURITY INVOKER and authenticated has no
-- INSERT privilege on stream_notification_outbox, so stamping
-- broadcast_started_at (stream start) and ending a stream (status ->
-- ended/archived) both raised 42501 and FAILED the broadcast write itself —
-- streams stuck `live` until cron expiry (found by the 2026-12-09
-- three-tenant concurrent-stream E2E: create ✓, end ✗ 42501).
--
-- Fix the way consume_stream_minutes() already does it: SECURITY DEFINER +
-- SET search_path, and NEVER let notification bookkeeping break a broadcast
-- write (WHEN OTHERS -> swallow), per the function's own stated intent.

CREATE OR REPLACE FUNCTION private.queue_stream_notification()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public'
AS $$
DECLARE
  v_kind TEXT;
BEGIN
  IF NEW.broadcast_started_at IS NOT NULL
     AND OLD.broadcast_started_at IS NULL THEN
    v_kind := 'started';
  ELSIF NEW.status IN ('ended', 'archived')
        AND COALESCE(OLD.status, '') NOT IN ('ended', 'archived') THEN
    v_kind := 'ended';
  ELSE
    RETURN NEW;
  END IF;

  IF NEW.church_id IS NULL THEN
    RETURN NEW;
  END IF;

  BEGIN
    INSERT INTO public.stream_notification_outbox (stream_id, church_id, kind)
    VALUES (NEW.id, NEW.church_id, v_kind)
    ON CONFLICT (stream_id, kind) DO NOTHING;
  EXCEPTION WHEN OTHERS THEN
    -- Notification bookkeeping must never break the broadcast write.
    RETURN NEW;
  END;

  RETURN NEW;
END;
$$;
