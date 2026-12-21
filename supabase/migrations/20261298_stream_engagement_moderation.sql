-- 20261298_stream_engagement_moderation.sql
--
-- Reactions + chat moderation for live services.
--
-- * Reactions are the cheapest "watch together" signal: one tiny row per tap,
--   aggregated client-side over realtime. Members only (same rule as viewing).
-- * Moderation is a launch blocker for any public stream: delete, pin, mute,
--   ban, slow mode and a blocked-word list, with per-plan tool levels from
--   `private.stream_capabilities()`.
--
-- All writes go through SECURITY DEFINER RPCs so the membership/role check and
-- the rate limit live in one place; clients only ever read.

-- ---------------------------------------------------------------------------
-- 1. Reactions
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.stream_reactions (
  id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  stream_id  uuid NOT NULL REFERENCES public.live_streams(id) ON DELETE CASCADE,
  tenant_id  uuid,
  user_id    uuid NOT NULL,
  emoji      text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_stream_reactions_stream
  ON public.stream_reactions(stream_id, created_at DESC);

ALTER TABLE public.stream_reactions ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS stream_reactions_select ON public.stream_reactions;
CREATE POLICY stream_reactions_select ON public.stream_reactions
  FOR SELECT TO authenticated
  USING (
    user_id = auth.uid()
    OR private.is_stream_member(tenant_id, auth.uid())
    OR public.is_platform_staff()
  );

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime')
     AND NOT EXISTS (SELECT 1 FROM pg_publication_tables
                      WHERE pubname='supabase_realtime' AND schemaname='public' AND tablename='stream_reactions') THEN
    ALTER PUBLICATION supabase_realtime ADD TABLE public.stream_reactions;
  END IF;
END $$;

CREATE OR REPLACE FUNCTION public.send_stream_reaction(p_stream_id uuid, p_emoji text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_church  uuid;
  v_tenancy uuid;
  v_recent  integer;
  v_counts  jsonb;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  IF p_emoji NOT IN ('amen', 'love', 'fire', 'clap', 'wow', 'pray') THEN
    RAISE EXCEPTION 'invalid_reaction';
  END IF;

  SELECT church_id INTO v_church FROM public.live_streams WHERE id = p_stream_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'stream_not_found'; END IF;
  v_tenancy := private.resolve_stream_tenancy_id(v_church);

  IF NOT (private.is_stream_member(v_tenancy, auth.uid())
          OR public.is_platform_staff()) THEN
    RAISE EXCEPTION 'not_a_member';
  END IF;

  -- Flood guard: 10 taps / 10 s per member per stream.
  SELECT count(*) INTO v_recent
    FROM public.stream_reactions
   WHERE stream_id = p_stream_id
     AND user_id = auth.uid()
     AND created_at > now() - interval '10 seconds';
  IF v_recent >= 10 THEN RAISE EXCEPTION 'reaction_rate_limited'; END IF;

  INSERT INTO public.stream_reactions (stream_id, tenant_id, user_id, emoji)
  VALUES (p_stream_id, v_tenancy, auth.uid(), p_emoji);

  SELECT COALESCE(jsonb_object_agg(emoji, n), '{}'::jsonb) INTO v_counts
    FROM (SELECT emoji, count(*) AS n
            FROM public.stream_reactions
           WHERE stream_id = p_stream_id
           GROUP BY emoji) s;
  RETURN v_counts;
END;
$$;

REVOKE ALL ON FUNCTION public.send_stream_reaction(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.send_stream_reaction(uuid, text) TO authenticated, service_role;

CREATE OR REPLACE FUNCTION public.get_stream_reaction_counts(p_stream_id uuid)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT COALESCE(jsonb_object_agg(emoji, n), '{}'::jsonb)
    FROM (SELECT emoji, count(*) AS n
            FROM public.stream_reactions
           WHERE stream_id = p_stream_id
           GROUP BY emoji) s;
$$;

REVOKE ALL ON FUNCTION public.get_stream_reaction_counts(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_stream_reaction_counts(uuid) TO authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 2. Chat moderation state
-- ---------------------------------------------------------------------------
ALTER TABLE public.live_chat_messages ADD COLUMN IF NOT EXISTS deleted_at timestamptz;
ALTER TABLE public.live_chat_messages ADD COLUMN IF NOT EXISTS deleted_by uuid;
ALTER TABLE public.live_chat_messages ADD COLUMN IF NOT EXISTS is_pinned boolean NOT NULL DEFAULT false;
ALTER TABLE public.live_chat_messages ADD COLUMN IF NOT EXISTS pinned_at timestamptz;
ALTER TABLE public.live_chat_messages ADD COLUMN IF NOT EXISTS pinned_by uuid;

CREATE TABLE IF NOT EXISTS public.stream_chat_moderation (
  id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  stream_id   uuid NOT NULL REFERENCES public.live_streams(id) ON DELETE CASCADE,
  user_id     uuid NOT NULL,
  banned      boolean NOT NULL DEFAULT false,
  muted_until timestamptz,
  reason      text,
  action_by   uuid,
  created_at  timestamptz NOT NULL DEFAULT now(),
  updated_at  timestamptz NOT NULL DEFAULT now(),
  UNIQUE (stream_id, user_id)
);

ALTER TABLE public.stream_chat_moderation ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS stream_chat_moderation_select ON public.stream_chat_moderation;
CREATE POLICY stream_chat_moderation_select ON public.stream_chat_moderation
  FOR SELECT TO authenticated
  USING (
    user_id = auth.uid()
    OR EXISTS (
      SELECT 1 FROM public.live_streams ls
       WHERE ls.id = stream_id
         AND private.can_broadcast_stream(
               private.resolve_stream_tenancy_id(ls.church_id), auth.uid())
    )
    OR public.is_platform_staff()
  );

CREATE TABLE IF NOT EXISTS public.stream_chat_blocklist (
  id        uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id uuid NOT NULL,
  word      text NOT NULL,
  added_by  uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (tenant_id, word)
);

ALTER TABLE public.stream_chat_blocklist ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS stream_chat_blocklist_select ON public.stream_chat_blocklist;
CREATE POLICY stream_chat_blocklist_select ON public.stream_chat_blocklist
  FOR SELECT TO authenticated
  USING (private.can_broadcast_stream(tenant_id, auth.uid()) OR public.is_platform_staff());

DROP POLICY IF EXISTS stream_chat_blocklist_manage ON public.stream_chat_blocklist;
CREATE POLICY stream_chat_blocklist_manage ON public.stream_chat_blocklist
  FOR ALL TO authenticated
  USING (private.can_broadcast_stream(tenant_id, auth.uid()) OR public.is_platform_staff())
  WITH CHECK (private.can_broadcast_stream(tenant_id, auth.uid()) OR public.is_platform_staff());

-- Enforces mute / ban / slow mode / blocked words on every chat insert.
-- Runs as the definer because the sender cannot read the moderation table.
CREATE OR REPLACE FUNCTION private.enforce_chat_moderation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_mod     public.stream_chat_moderation%ROWTYPE;
  v_has_mod boolean := false;
  v_slow    integer;
  v_last    timestamptz;
  v_word    text;
  v_tenancy uuid;
BEGIN
  IF NEW.stream_id IS NULL THEN RETURN NEW; END IF;

  SELECT * INTO v_mod FROM public.stream_chat_moderation
   WHERE stream_id = NEW.stream_id AND user_id = NEW.user_id;
  v_has_mod := FOUND;

  IF v_has_mod AND v_mod.banned THEN
    RAISE EXCEPTION 'chat_banned';
  END IF;
  IF v_has_mod AND v_mod.muted_until IS NOT NULL AND v_mod.muted_until > now() THEN
    RAISE EXCEPTION 'chat_muted';
  END IF;

  SELECT chat_slow_seconds INTO v_slow FROM public.live_streams WHERE id = NEW.stream_id;
  IF COALESCE(v_slow, 0) > 0 THEN
    SELECT max(created_at) INTO v_last
      FROM public.live_chat_messages
     WHERE stream_id = NEW.stream_id AND user_id = NEW.user_id;
    IF v_last IS NOT NULL AND v_last > now() - make_interval(secs => v_slow) THEN
      RAISE EXCEPTION 'chat_slow_mode';
    END IF;
  END IF;

  -- Blocked words are masked, not rejected: the sender sees their own words
  -- starred out instead of a cryptic failure.
  SELECT ls.church_id INTO v_tenancy FROM public.live_streams ls WHERE ls.id = NEW.stream_id;
  FOR v_word IN
    SELECT word FROM public.stream_chat_blocklist
     WHERE tenant_id = private.resolve_stream_tenancy_id(v_tenancy)
  LOOP
    IF v_word <> '' AND position(lower(v_word) in lower(NEW.content)) > 0 THEN
      NEW.content := regexp_replace(NEW.content, '(?i)' || regexp_escape(v_word),
                                    repeat('*', length(v_word)), 'g');
    END IF;
  END LOOP;

  RETURN NEW;
END;
$$;

-- Small escaping helper for the blocklist regex.
CREATE OR REPLACE FUNCTION private.regexp_escape(p text)
RETURNS text
LANGUAGE sql
IMMUTABLE
AS $$
  SELECT regexp_replace(p, '([\\^$.|?*+()\[\]{}])', '\\\1', 'g');
$$;

DROP TRIGGER IF EXISTS trg_live_chat_moderation ON public.live_chat_messages;
CREATE TRIGGER trg_live_chat_moderation
  BEFORE INSERT ON public.live_chat_messages
  FOR EACH ROW EXECUTE FUNCTION private.enforce_chat_moderation();

-- ---------------------------------------------------------------------------
-- 3. Moderate (role + plan tool level checked server-side)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.moderate_stream_chat(
  p_stream_id uuid,
  p_action text,
  p_user_id uuid DEFAULT NULL,
  p_message_id uuid DEFAULT NULL,
  p_minutes integer DEFAULT NULL,
  p_reason text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_church  uuid;
  v_tenancy uuid;
  v_level   text;
  v_row     public.stream_chat_moderation%ROWTYPE;
  v_state   jsonb;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;

  SELECT church_id INTO v_church FROM public.live_streams WHERE id = p_stream_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'stream_not_found'; END IF;
  v_tenancy := private.resolve_stream_tenancy_id(v_church);

  IF NOT (private.can_broadcast_stream(v_tenancy, auth.uid())
          OR public.is_platform_staff()) THEN
    RAISE EXCEPTION 'not_authorized';
  END IF;

  v_level := COALESCE(private.stream_capabilities(v_tenancy) ->> 'moderation_level', 'basic');

  IF p_action = 'delete' THEN
    IF p_message_id IS NULL THEN RAISE EXCEPTION 'message_required'; END IF;
    UPDATE public.live_chat_messages
       SET deleted_at = now(), deleted_by = auth.uid()
     WHERE id = p_message_id AND stream_id = p_stream_id;
  ELSIF p_action = 'pin' THEN
    IF v_level = 'basic' THEN RAISE EXCEPTION 'moderation_requires_plan'; END IF;
    IF p_message_id IS NULL THEN RAISE EXCEPTION 'message_required'; END IF;
    UPDATE public.live_chat_messages
       SET is_pinned = NOT COALESCE(is_pinned, false),
           pinned_at = CASE WHEN COALESCE(is_pinned, false) THEN NULL ELSE now() END,
           pinned_by = CASE WHEN COALESCE(is_pinned, false) THEN NULL ELSE auth.uid() END
     WHERE id = p_message_id AND stream_id = p_stream_id;
  ELSIF p_action = 'slow' THEN
    IF v_level = 'basic' THEN RAISE EXCEPTION 'moderation_requires_plan'; END IF;
    UPDATE public.live_streams
       SET chat_slow_seconds = GREATEST(0, LEAST(3600, COALESCE(p_minutes, 0)))
     WHERE id = p_stream_id;
  ELSIF p_action IN ('mute', 'ban', 'unmute', 'unban') THEN
    IF p_user_id IS NULL THEN RAISE EXCEPTION 'user_required'; END IF;
    IF p_action = 'mute' AND v_level = 'basic' THEN RAISE EXCEPTION 'moderation_requires_plan'; END IF;
    IF p_action = 'ban' AND v_level <> 'full' THEN RAISE EXCEPTION 'moderation_requires_plan'; END IF;

    INSERT INTO public.stream_chat_moderation (stream_id, user_id, action_by, reason)
    VALUES (p_stream_id, p_user_id, auth.uid(), p_reason)
    ON CONFLICT (stream_id, user_id) DO NOTHING;

    IF p_action = 'mute' THEN
      UPDATE public.stream_chat_moderation
         SET muted_until = now() + make_interval(mins => GREATEST(1, LEAST(10080, COALESCE(p_minutes, 10)))),
             action_by = auth.uid(), reason = p_reason, updated_at = now()
       WHERE stream_id = p_stream_id AND user_id = p_user_id;
    ELSIF p_action = 'ban' THEN
      UPDATE public.stream_chat_moderation
         SET banned = true, muted_until = NULL, action_by = auth.uid(),
             reason = p_reason, updated_at = now()
       WHERE stream_id = p_stream_id AND user_id = p_user_id;
    ELSIF p_action = 'unmute' THEN
      UPDATE public.stream_chat_moderation
         SET muted_until = NULL, action_by = auth.uid(), updated_at = now()
       WHERE stream_id = p_stream_id AND user_id = p_user_id;
    ELSE
      UPDATE public.stream_chat_moderation
         SET banned = false, action_by = auth.uid(), updated_at = now()
       WHERE stream_id = p_stream_id AND user_id = p_user_id;
    END IF;
  ELSE
    RAISE EXCEPTION 'unknown_action';
  END IF;

  SELECT * INTO v_row FROM public.stream_chat_moderation
   WHERE stream_id = p_stream_id AND user_id = COALESCE(p_user_id, auth.uid());

  v_state := jsonb_build_object(
    'action', p_action,
    'moderation_level', v_level,
    'banned', COALESCE(v_row.banned, false),
    'muted_until', v_row.muted_until);

  RETURN v_state;
END;
$$;

REVOKE ALL ON FUNCTION public.moderate_stream_chat(uuid, text, uuid, uuid, integer, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.moderate_stream_chat(uuid, text, uuid, uuid, integer, text) TO authenticated, service_role;
