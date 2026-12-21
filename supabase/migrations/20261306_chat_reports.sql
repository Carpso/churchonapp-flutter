-- 20261306_chat_reports.sql
--
-- Member-facing reporting for live chat, with a leader triage queue.
-- Moderation without a way to flag a message is incomplete; nothing is
-- auto-deleted - a human decides.

CREATE TABLE IF NOT EXISTS public.stream_chat_reports (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  message_id uuid NOT NULL REFERENCES public.live_chat_messages(id) ON DELETE CASCADE,
  stream_id uuid REFERENCES public.live_streams(id) ON DELETE CASCADE,
  reporter_id uuid NOT NULL,
  reason text NOT NULL,
  details text,
  status text NOT NULL DEFAULT 'open',
  reviewed_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (message_id, reporter_id),
  CONSTRAINT stream_chat_reports_status_check
    CHECK (status IN ('open', 'actioned', 'dismissed'))
);

CREATE INDEX IF NOT EXISTS idx_stream_chat_reports_stream
  ON public.stream_chat_reports(stream_id, created_at DESC);

ALTER TABLE public.stream_chat_reports ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS stream_chat_reports_insert ON public.stream_chat_reports;
CREATE POLICY stream_chat_reports_insert ON public.stream_chat_reports
  FOR INSERT TO authenticated
  WITH CHECK (reporter_id = auth.uid());

DROP POLICY IF EXISTS stream_chat_reports_own_read ON public.stream_chat_reports;
CREATE POLICY stream_chat_reports_own_read ON public.stream_chat_reports
  FOR SELECT TO authenticated
  USING (reporter_id = auth.uid());

DROP POLICY IF EXISTS stream_chat_reports_leaders ON public.stream_chat_reports;
CREATE POLICY stream_chat_reports_leaders ON public.stream_chat_reports
  FOR SELECT TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.live_streams ls
       WHERE ls.id = stream_id
         AND private.can_broadcast_stream(
               private.resolve_stream_tenancy_id(ls.church_id), auth.uid()))
    OR public.is_platform_staff()
  );

DROP POLICY IF EXISTS stream_chat_reports_leaders_update ON public.stream_chat_reports;
CREATE POLICY stream_chat_reports_leaders_update ON public.stream_chat_reports
  FOR UPDATE TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.live_streams ls
       WHERE ls.id = stream_id
         AND private.can_broadcast_stream(
               private.resolve_stream_tenancy_id(ls.church_id), auth.uid()))
    OR public.is_platform_staff()
  )
  WITH CHECK (true);

CREATE OR REPLACE FUNCTION public.report_stream_chat_message(
  p_message_id uuid,
  p_reason text,
  p_details text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_msg      public.live_chat_messages%ROWTYPE;
  v_stream   uuid;
  v_church   uuid;
  v_tenancy  uuid;
  v_inserted boolean := false;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;
  IF COALESCE(btrim(p_reason), '') = '' THEN RAISE EXCEPTION 'reason_required'; END IF;

  SELECT * INTO v_msg FROM public.live_chat_messages WHERE id = p_message_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'message_not_found'; END IF;
  IF v_msg.user_id = auth.uid() THEN RAISE EXCEPTION 'cannot_report_own_message'; END IF;

  v_stream := v_msg.stream_id;
  SELECT church_id INTO v_church FROM public.live_streams WHERE id = v_stream;
  IF NOT FOUND THEN RAISE EXCEPTION 'stream_not_found'; END IF;
  v_tenancy := private.resolve_stream_tenancy_id(v_church);
  IF NOT (private.is_stream_member(v_tenancy, auth.uid()) OR public.is_platform_staff()) THEN
    RAISE EXCEPTION 'not_a_member';
  END IF;

  INSERT INTO public.stream_chat_reports (message_id, stream_id, reporter_id, reason, details)
  VALUES (p_message_id, v_stream, auth.uid(), left(p_reason, 60), left(p_details, 500))
  ON CONFLICT (message_id, reporter_id) DO NOTHING;
  v_inserted := FOUND;

  RETURN jsonb_build_object('reported', true, 'duplicate', NOT v_inserted);
END;
$$;

REVOKE ALL ON FUNCTION public.report_stream_chat_message(uuid, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.report_stream_chat_message(uuid, text, text) TO authenticated, service_role;
