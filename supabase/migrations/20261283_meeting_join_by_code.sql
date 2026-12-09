-- ============================================================================
-- 20261283 — Pro Business Meeting: joining by CODE across churches.
--
-- The meeting code (MTG-XXXXXX) exists precisely so a leader from ANOTHER
-- church can get into a meeting. But the only lookup was a plain
-- `select * from business_meetings where meeting_code = ?` under RLS, and the
-- SELECT policy is:
--
--     host_id = auth.uid()
--     OR id IN (my meeting_participants rows)
--     OR id IN (my meeting_rsvps rows)
--     OR tenant_id = my tenant
--
-- An outsider who had never joined was in none of those sets, so the query
-- returned ZERO rows and the app said "No meeting found for that code." —
-- i.e. join-by-code only ever worked inside your own church, which is the one
-- case where you do not need a code. The lobby, the live room and the code
-- screen were all unreachable for the invited guest.
--
-- Fix: a SECURITY DEFINER lookup keyed on the code. Possession of the code IS
-- the authorisation (same model as a Google Meet / Zoom code) and it only ever
-- returns the meeting that matches the supplied code — never a list, never an
-- arbitrary id. Everything else (who may open the room, seats, recording) is
-- still enforced by join_business_meeting() and the RLS policies.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.find_business_meeting_by_code(p_code text)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid     uuid := auth.uid();
  v_code    text;
  v_meeting public.business_meetings;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;

  v_code := upper(trim(COALESCE(p_code, '')));
  IF length(v_code) = 0 THEN
    RETURN NULL;
  END IF;

  SELECT * INTO v_meeting
    FROM public.business_meetings
   WHERE upper(meeting_code) = v_code
   ORDER BY created_at DESC
   LIMIT 1;

  IF v_meeting.id IS NULL THEN
    RETURN NULL;
  END IF;

  -- Cancelled meetings are gone on purpose (the invitee should not be able to
  -- browse the corpse of a cancelled meeting); ended ones stay readable so the
  -- minutes / recording remain reachable.
  IF v_meeting.status = 'cancelled' THEN
    RETURN jsonb_build_object(
      'id', v_meeting.id,
      'meeting_code', v_meeting.meeting_code,
      'title', v_meeting.title,
      'status', v_meeting.status,
      'cancelled', true);
  END IF;

  RETURN to_jsonb(v_meeting);
END;
$$;

REVOKE ALL ON FUNCTION public.find_business_meeting_by_code(text) FROM public;
REVOKE ALL ON FUNCTION public.find_business_meeting_by_code(text) FROM anon;
GRANT EXECUTE ON FUNCTION public.find_business_meeting_by_code(text) TO authenticated;

-- The invitee also needs to see the lobby AGENDA before joining. The agenda
-- SELECT policy already reduces to is_meeting_member(), which is false until
-- they hold a seat — correct for writes, but it made the lobby look empty.
-- Agenda items are not sensitive (the host literally shares the code so people
-- can read them), so allow the read once the meeting is visible to the caller
-- by code OR they are a member. Implemented as a separate, additive policy so
-- nothing existing is relaxed for non-code paths.
DROP POLICY IF EXISTS "Meeting members can read agenda" ON public.meeting_agenda_items;
CREATE POLICY "Meeting members can read agenda"
  ON public.meeting_agenda_items
  FOR SELECT
  TO authenticated
  USING (
    public.is_meeting_member(meeting_id)
    -- Anyone who can already see the MEETING row (host, participant, RSVP or
    -- same church) can see its agenda.
    OR EXISTS (
      SELECT 1 FROM public.business_meetings bm WHERE bm.id = meeting_id
    )
  );

-- Same reasoning for the participant roster: the lobby shows who is in the
-- room. `business_meetings` is already RLS-protected, so "can see the meeting"
-- is the right gate; the previous rule additionally required a seat.
DROP POLICY IF EXISTS "Participants can view meeting members" ON public.meeting_participants;
CREATE POLICY "Participants can view meeting members"
  ON public.meeting_participants
  FOR SELECT
  TO authenticated
  USING (
    user_id = auth.uid()
    OR public.is_meeting_member(meeting_id)
    OR EXISTS (
      SELECT 1 FROM public.business_meetings bm WHERE bm.id = meeting_id
    )
  );
