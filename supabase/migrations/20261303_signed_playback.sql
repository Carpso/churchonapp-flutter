-- 20261303_signed_playback.sql
--
-- ONE access rule for playback, usable from the app AND from the Edge function.
--
-- `stream_watch_access(stream_id)` reads `auth.uid()`, which is NULL inside the
-- `cloudflare-stream` Edge function (it authenticates as service role), so the
-- rule lives in `stream_watch_access_as(stream_id, user_id)` and the app-facing
-- function is a one-line delegate. The Edge `sign_playback` action calls the
-- `_as` form before it signs anything.
--
-- The signed token itself (RS256 JWT) is produced in the Edge function with
-- CLOUDFLARE_STREAM_SIGNING_JWK; enabling enforcement is an owner action:
--   1. create a key in the Cloudflare dashboard (Stream -> Signed URLs)
--   2. supabase secrets set CLOUDFLARE_STREAM_SIGNING_KEY_ID=... CLOUDFLARE_STREAM_SIGNING_JWK='...'
--   3. requireSignedURLs on the assets
--   4. UPDATE platform_settings SET value='true' WHERE key='stream_require_signed_playback';

CREATE OR REPLACE FUNCTION public.stream_watch_access_as(
  p_stream_id uuid,
  p_user_id uuid
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_stream  public.live_streams%ROWTYPE;
  v_tenancy uuid;
  v_ticket  boolean := false;
  v_member  boolean := false;
  v_staff   boolean := false;
BEGIN
  SELECT * INTO v_stream FROM public.live_streams WHERE id = p_stream_id;
  IF NOT FOUND THEN
    RETURN jsonb_build_object('allowed', false, 'reason', 'stream_not_found');
  END IF;
  IF p_user_id IS NULL THEN
    RETURN jsonb_build_object('allowed', false, 'reason', 'not_authenticated');
  END IF;

  v_tenancy := private.resolve_stream_tenancy_id(v_stream.church_id);

  SELECT EXISTS (
    SELECT 1 FROM public.profiles pr
     WHERE pr.id = p_user_id AND lower(pr.role) IN ('superadmin', 'coa_employee')
  ) INTO v_staff;

  IF v_staff OR private.can_broadcast_stream(v_tenancy, p_user_id) THEN
    RETURN jsonb_build_object('allowed', true, 'reason', 'leader');
  END IF;

  v_member := private.is_stream_member(v_tenancy, p_user_id);

  IF v_stream.is_ticketed AND v_stream.event_id IS NOT NULL THEN
    SELECT EXISTS (
      SELECT 1 FROM public.event_tickets t
       WHERE t.event_id = v_stream.event_id
         AND t.owner_id = p_user_id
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

REVOKE ALL ON FUNCTION public.stream_watch_access_as(uuid, uuid) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.stream_watch_access_as(uuid, uuid) TO service_role;

CREATE OR REPLACE FUNCTION public.stream_watch_access(p_stream_id uuid)
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT public.stream_watch_access_as(p_stream_id, auth.uid());
$$;

REVOKE ALL ON FUNCTION public.stream_watch_access(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.stream_watch_access(uuid) TO authenticated, service_role;

INSERT INTO platform_settings (key, value)
VALUES ('stream_require_signed_playback', 'false')
ON CONFLICT (key) DO NOTHING;
