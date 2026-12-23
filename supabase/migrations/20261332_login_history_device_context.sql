-- ============================================================================
-- 20261332_login_history_device_context.sql
--
-- The login history list could only ever show an IP address - and it never
-- even had one, because nothing filled `login_history.ip_address` in.
--
-- The client cannot know its own public IP, but the API request carries the
-- headers that do (Cloudflare / proxy). A BEFORE INSERT trigger copies them
-- in, so every login row is attributed to the real address the request came
-- from, whoever wrote it (app, admin console, probe).
-- ============================================================================

CREATE OR REPLACE FUNCTION private.capture_login_context()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_headers jsonb := COALESCE(NULLIF(current_setting('request.headers', true), '')::jsonb, '{}'::jsonb);
  v_ip text;
  v_ua text;
BEGIN
  v_ip := split_part(
    COALESCE(
      v_headers ->> 'cf-connecting-ip',
      v_headers ->> 'x-real-ip',
      v_headers ->> 'x-forwarded-for',
      ''
    ), ',', 1);

  IF COALESCE(btrim(NEW.ip_address), '') = '' AND btrim(COALESCE(v_ip, '')) <> '' THEN
    NEW.ip_address := btrim(v_ip);
  END IF;

  v_ua := v_headers ->> 'user-agent';
  IF COALESCE(btrim(NEW.user_agent), '') = '' AND COALESCE(btrim(v_ua), '') <> '' THEN
    NEW.user_agent := btrim(v_ua);
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_capture_login_context ON public.login_history;
CREATE TRIGGER trg_capture_login_context
  BEFORE INSERT ON public.login_history
  FOR EACH ROW EXECUTE FUNCTION private.capture_login_context();
