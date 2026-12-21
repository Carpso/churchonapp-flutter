-- 20261302_ticketed_streams.sql
--
-- A stream can be sold through the EXISTING event ticketing engine
-- (`event_ticket_tiers` / `event_ticket_orders` / `event_tickets`, paid with the
-- platform payment gateway) instead of inventing a second checkout.
--
-- Access rule (owner decision: viewing is for members, or for members of a
-- multi-tenant event):
--   * platform staff and the broadcasting church's leaders -> always
--   * ticketed stream -> a valid ticket for the linked event, OR a member of
--     the broadcasting church
--   * non-ticketed -> members only, unless the plan allowed public/unlisted
--
-- HONEST LIMIT: this gates the viewer SESSION and the UI. The HLS manifest URL
-- itself still plays if copied out, until signed playback is enabled (Edge
-- `create_signed_url` exists; it needs CLOUDFLARE_STREAM_SIGNING_KEY and
-- `requireSignedURLs` on the input).

CREATE OR REPLACE FUNCTION public.stream_watch_access(p_stream_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_stream   public.live_streams%ROWTYPE;
  v_tenancy  uuid;
  v_uid      uuid := auth.uid();
  v_ticket   boolean := false;
  v_member   boolean := false;
BEGIN
  SELECT * INTO v_stream FROM public.live_streams WHERE id = p_stream_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('allowed', false, 'reason', 'stream_not_found');
  END IF;
  IF v_uid IS NULL THEN
    RETURN jsonb_build_object('allowed', false, 'reason', 'not_authenticated');
  END IF;

  v_tenancy := private.resolve_stream_tenancy_id(v_stream.church_id);

  IF public.is_platform_staff() OR private.can_broadcast_stream(v_tenancy, v_uid) THEN
    RETURN jsonb_build_object('allowed', true, 'reason', 'leader');
  END IF;

  v_member := private.is_stream_member(v_tenancy, v_uid);

  IF v_stream.is_ticketed AND v_stream.event_id IS NOT NULL THEN
    SELECT EXISTS (
      SELECT 1 FROM public.event_tickets t
       WHERE t.event_id = v_stream.event_id
         AND t.owner_id = v_uid
         AND t.status IN ('valid', 'used')
    ) INTO v_ticket;

    IF v_ticket OR v_member THEN
      RETURN jsonb_build_object(
        'allowed', true,
        'reason', CASE WHEN v_ticket THEN 'ticket' ELSE 'member' END,
        'event_id', v_stream.event_id,
        'has_ticket', v_ticket);
    END IF;
    RETURN jsonb_build_object(
      'allowed', false, 'reason', 'ticket_required',
      'event_id', v_stream.event_id, 'has_ticket', false);
  END IF;

  IF v_stream.visibility IN ('public', 'unlisted') THEN
    RETURN jsonb_build_object('allowed', true, 'reason', v_stream.visibility);
  END IF;
  IF v_member THEN
    RETURN jsonb_build_object('allowed', true, 'reason', 'member');
  END IF;
  RETURN jsonb_build_object('allowed', false, 'reason', 'members_only');
END;
$$;

REVOKE ALL ON FUNCTION public.stream_watch_access(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.stream_watch_access(uuid) TO authenticated, service_role;

-- The viewer session is the server-side gate (viewer counts, reminders and the
-- UI all key off it).
CREATE OR REPLACE FUNCTION public.stream_start_session(p_stream_id uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid     uuid := auth.uid();
  v_tenant  uuid;
  v_session uuid;
  v_access  jsonb;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;

  SELECT church_id INTO v_tenant FROM public.live_streams WHERE id = p_stream_id;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Stream not found';
  END IF;

  v_access := public.stream_watch_access(p_stream_id);
  IF NOT COALESCE((v_access ->> 'allowed')::boolean, false) THEN
    RAISE EXCEPTION 'watch_not_allowed:%', v_access ->> 'reason';
  END IF;

  INSERT INTO public.stream_view_sessions (stream_id, tenant_id, user_id, last_seen_at)
  VALUES (p_stream_id, v_tenant, v_uid, now())
  RETURNING id INTO v_session;

  PERFORM public.stream_refresh_viewer_count(p_stream_id);
  RETURN v_session;
END;
$$;

-- Link a stream to an event and decide whether it is sold as a ticket.
CREATE OR REPLACE FUNCTION public.set_stream_event(
  p_stream_id uuid,
  p_event_id uuid,
  p_ticketed boolean DEFAULT true
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_church   uuid;
  v_tenancy  uuid;
  v_event    public.events%ROWTYPE;
  v_caps     jsonb;
  v_row      public.live_streams%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'not_authenticated'; END IF;

  SELECT church_id INTO v_church FROM public.live_streams WHERE id = p_stream_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'stream_not_found'; END IF;
  v_tenancy := private.resolve_stream_tenancy_id(v_church);

  IF NOT (private.can_broadcast_stream(v_tenancy, auth.uid()) OR public.is_platform_staff()) THEN
    RAISE EXCEPTION 'not_authorized';
  END IF;

  IF p_event_id IS NOT NULL THEN
    SELECT * INTO v_event FROM public.events WHERE id = p_event_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'event_not_found'; END IF;
    IF v_event.tenant_id IS NOT NULL
       AND v_event.tenant_id::text NOT IN (v_tenancy::text, v_church::text) THEN
      RAISE EXCEPTION 'event_not_yours';
    END IF;
  END IF;

  IF COALESCE(p_ticketed, false) THEN
    v_caps := private.stream_capabilities(v_tenancy);
    IF NOT COALESCE((v_caps ->> 'can_ticketed')::boolean, false) THEN
      RAISE EXCEPTION 'ticketing_requires_plan';
    END IF;
    IF p_event_id IS NULL THEN RAISE EXCEPTION 'event_required'; END IF;
  END IF;

  UPDATE public.live_streams
     SET event_id = p_event_id,
         is_ticketed = COALESCE(p_ticketed, false)
   WHERE id = p_stream_id
   RETURNING * INTO v_row;

  RETURN jsonb_build_object(
    'stream_id', v_row.id, 'event_id', v_row.event_id, 'is_ticketed', v_row.is_ticketed);
END;
$$;

REVOKE ALL ON FUNCTION public.set_stream_event(uuid, uuid, boolean) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_stream_event(uuid, uuid, boolean) TO authenticated, service_role;
