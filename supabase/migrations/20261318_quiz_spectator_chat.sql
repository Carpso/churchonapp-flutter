-- ============================================================================
-- 20261318_quiz_spectator_chat.sql
-- Spectator chat for a quiz match, with the safety rails a public room needs.
--
--   * Only people who can WATCH the match can read or post (private.can_watch_match).
--   * Writes go through one RPC: trimmed, 200-char cap, 3-second slow mode,
--     200-message cap per user per match.
--   * Blocked words are MASKED (not dropped), from `platform_settings.chat_blocked_words`,
--     reusing private.regexp_escape.
--   * Hidden messages disappear for everyone except staff (RLS + is_hidden).
--   * Any watcher can REPORT a message; COA staff can hide it.
--   * Reads go through get_quiz_match_chat so author names resolve without
--     depending on cross-tenant profile RLS.
-- ============================================================================

-- ── 1. Tables ─────────────────────────────────────────────────────────────
CREATE TABLE IF NOT EXISTS public.pvp_match_chat (
  id            uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  match_id      uuid NOT NULL,
  user_id       uuid NOT NULL,
  body          text NOT NULL,
  is_hidden     boolean NOT NULL DEFAULT false,
  hidden_by     uuid,
  hidden_reason text,
  created_at    timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_pvp_chat_match
  ON public.pvp_match_chat (match_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_pvp_chat_user
  ON public.pvp_match_chat (match_id, user_id, created_at DESC);

CREATE TABLE IF NOT EXISTS public.pvp_match_chat_reports (
  chat_id     uuid NOT NULL,
  reporter_id uuid NOT NULL,
  reason      text,
  created_at  timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (chat_id, reporter_id)
);

-- ── 2. RLS ────────────────────────────────────────────────────────────────
ALTER TABLE public.pvp_match_chat ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "pvp_chat_read" ON public.pvp_match_chat;
CREATE POLICY "pvp_chat_read"
  ON public.pvp_match_chat FOR SELECT TO authenticated
  USING (
    private.can_watch_match(match_id, auth.uid())
    AND (
      NOT is_hidden
      OR EXISTS (
        SELECT 1 FROM public.profiles p
        WHERE p.id = auth.uid()
          AND p.role IN ('superadmin', 'super_admin', 'coa_employee', 'employee'))
    )
  );

-- Staff moderation only; there is deliberately NO client INSERT policy.
DROP POLICY IF EXISTS "pvp_chat_staff_moderate" ON public.pvp_match_chat;
CREATE POLICY "pvp_chat_staff_moderate"
  ON public.pvp_match_chat FOR UPDATE TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.profiles p
      WHERE p.id = auth.uid()
        AND p.role IN ('superadmin', 'super_admin', 'coa_employee', 'employee'))
  )
  -- A moderator may only hide a message (and is recorded as the one who did).
  WITH CHECK (
    is_hidden
    AND hidden_by = auth.uid()
    AND EXISTS (
      SELECT 1 FROM public.profiles p
      WHERE p.id = auth.uid()
        AND p.role IN ('superadmin', 'super_admin', 'coa_employee', 'employee'))
  );

ALTER TABLE public.pvp_match_chat_reports ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "pvp_chat_reports_own" ON public.pvp_match_chat_reports;
CREATE POLICY "pvp_chat_reports_own"
  ON public.pvp_match_chat_reports FOR SELECT TO authenticated
  USING (reporter_id = auth.uid());

DROP POLICY IF EXISTS "pvp_chat_reports_staff" ON public.pvp_match_chat_reports;
CREATE POLICY "pvp_chat_reports_staff"
  ON public.pvp_match_chat_reports FOR SELECT TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.profiles p
      WHERE p.id = auth.uid()
        AND p.role IN ('superadmin', 'super_admin', 'coa_employee', 'employee'))
  );

-- ── 3. Masking ────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION private.quiz_chat_blocked_words()
RETURNS text[]
LANGUAGE sql
STABLE
SET search_path = public
AS $$
  SELECT string_to_array(
    lower(COALESCE(
      (SELECT value FROM public.platform_settings
        WHERE key = 'chat_blocked_words' LIMIT 1),
      'fuck,shit,bitch,asshole,bastard,idiot,stupid')),
    ',');
$$;

CREATE OR REPLACE FUNCTION private.mask_chat_body(p_body text)
RETURNS text
LANGUAGE plpgsql
STABLE
SET search_path = public
AS $$
DECLARE
  w text;
  v text := COALESCE(p_body, '');
BEGIN
  FOREACH w IN ARRAY private.quiz_chat_blocked_words() LOOP
    w := btrim(w);
    CONTINUE WHEN w = '';
    v := regexp_replace(v, '(?i)' || private.regexp_escape(w),
                       repeat('*', length(w)), 'g');
  END LOOP;
  RETURN v;
END;
$$;

-- ── 4. Post ──────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.send_quiz_match_chat(
  p_match_id uuid,
  p_body     text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid  uuid := auth.uid();
  v_body text := btrim(COALESCE(p_body, ''));
  v_id   uuid;
  v_sent int;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'not authenticated'; END IF;
  IF NOT private.can_watch_match(p_match_id, v_uid) THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_allowed');
  END IF;
  IF v_body = '' THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'empty');
  END IF;
  IF length(v_body) > 200 THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'too_long');
  END IF;

  -- Slow mode: one message every 3 seconds.
  IF EXISTS (SELECT 1 FROM public.pvp_match_chat
              WHERE match_id = p_match_id AND user_id = v_uid
                AND created_at > now() - interval '3 seconds') THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'slow_down');
  END IF;

  -- Per-match cap so one account cannot flood a room.
  SELECT count(*) INTO v_sent FROM public.pvp_match_chat
   WHERE match_id = p_match_id AND user_id = v_uid;
  IF v_sent >= 200 THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'message_limit');
  END IF;

  INSERT INTO public.pvp_match_chat (match_id, user_id, body)
  VALUES (p_match_id, v_uid, private.mask_chat_body(v_body))
  RETURNING id INTO v_id;

  RETURN jsonb_build_object('ok', true, 'id', v_id);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.send_quiz_match_chat(uuid, text) FROM anon;
REVOKE EXECUTE ON FUNCTION public.send_quiz_match_chat(uuid, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.send_quiz_match_chat(uuid, text) TO authenticated;

-- ── 5. Read ──────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.get_quiz_match_chat(
  p_match_id uuid,
  p_limit    int DEFAULT 100
)
RETURNS TABLE (
  id         uuid,
  user_id    uuid,
  full_name  text,
  body       text,
  is_hidden  boolean,
  created_at timestamptz
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT c.id, c.user_id, pr.full_name, c.body, c.is_hidden, c.created_at
    FROM public.pvp_match_chat c
    LEFT JOIN public.profiles pr ON pr.id = c.user_id
   WHERE c.match_id = p_match_id
     AND private.can_watch_match(p_match_id, auth.uid())
     AND (
       NOT c.is_hidden
       OR EXISTS (
         SELECT 1 FROM public.profiles p
         WHERE p.id = auth.uid()
           AND p.role IN ('superadmin', 'super_admin', 'coa_employee', 'employee'))
     )
   ORDER BY c.created_at DESC
   LIMIT GREATEST(LEAST(COALESCE(p_limit, 100), 200), 1);
$$;

REVOKE EXECUTE ON FUNCTION public.get_quiz_match_chat(uuid, int) FROM anon;
REVOKE EXECUTE ON FUNCTION public.get_quiz_match_chat(uuid, int) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_quiz_match_chat(uuid, int) TO authenticated;

-- ── 6. Report / moderate ─────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.report_quiz_match_chat(
  p_chat_id uuid,
  p_reason  text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_c   public.pvp_match_chat%ROWTYPE;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'not authenticated'; END IF;
  SELECT * INTO v_c FROM public.pvp_match_chat WHERE id = p_chat_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_found');
  END IF;
  IF NOT private.can_watch_match(v_c.match_id, v_uid) THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_allowed');
  END IF;
  IF v_c.user_id = v_uid THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'cannot_report_own');
  END IF;

  INSERT INTO public.pvp_match_chat_reports (chat_id, reporter_id, reason)
  VALUES (p_chat_id, v_uid, left(COALESCE(p_reason, ''), 300))
  ON CONFLICT (chat_id, reporter_id) DO NOTHING;

  RETURN jsonb_build_object('ok', true);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.report_quiz_match_chat(uuid, text) FROM anon;
REVOKE EXECUTE ON FUNCTION public.report_quiz_match_chat(uuid, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.report_quiz_match_chat(uuid, text) TO authenticated;

CREATE OR REPLACE FUNCTION public.hide_quiz_match_chat(
  p_chat_id uuid,
  p_reason  text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'not authenticated'; END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.id = v_uid
      AND p.role IN ('superadmin', 'super_admin', 'coa_employee', 'employee')) THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_staff');
  END IF;

  UPDATE public.pvp_match_chat
     SET is_hidden = true, hidden_by = v_uid,
         hidden_reason = left(COALESCE(p_reason, ''), 300)
   WHERE id = p_chat_id;

  RETURN jsonb_build_object('ok', FOUND);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.hide_quiz_match_chat(uuid, text) FROM anon;
REVOKE EXECUTE ON FUNCTION public.hide_quiz_match_chat(uuid, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.hide_quiz_match_chat(uuid, text) TO authenticated;

-- ── 7. Seed the editable blocklist ───────────────────────────────────────
INSERT INTO public.platform_settings (key, value)
VALUES ('chat_blocked_words',
        'fuck,shit,bitch,asshole,bastard,idiot,stupid')
ON CONFLICT (key) DO NOTHING;
