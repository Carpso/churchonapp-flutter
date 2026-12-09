-- ============================================================================
-- 20261282 — Pro Business Meeting: RLS recursion, entitlement bypass and
--             cross-meeting data leaks.
--
-- Found while auditing the feature end to end. Four real defects:
--
-- 1. INFINITE RECURSION (42P17). `meeting_participants`' SELECT policy queried
--    `meeting_participants` inside its own USING clause, and the policies on
--    `meeting_agenda_items`, `meeting_rsvps` and `meeting_signaling` also
--    sub-queried it — so Postgres re-applied the same policy and aborted with
--    "infinite recursion detected in policy for relation meeting_participants".
--    Every roster / agenda / RSVP / signalling read failed, i.e. the meeting
--    room could never show who was in the call. Replaced by one SECURITY
--    DEFINER helper (`is_meeting_member`) that bypasses RLS internally.
--
-- 2. FREE PRO SUBSCRIPTION. `meeting_subscriptions` granted INSERT + UPDATE to
--    any user for their own row, and `meeting_entitlement()` trusts
--    `is_active`/`end_date`. A single PostgREST insert
--    {is_active:true, end_date:'+100 years'} bought Pro (recording, recurring,
--    100 participants) for nothing. The live table even contained a row with
--    payment_ref '123456789'. Writes are now RPC-only.
--
-- 3. PAYMENT ANCHOR NOT CHECKED. `activate_meeting_subscription` matched any
--    confirmed `coa_payments` by reference alone — another user's payment, or a
--    K5 offering tagged 'meeting', unlocked a K1,500 yearly plan. It now
--    requires the caller's own meeting-category payment at (or above) the
--    server price, and is idempotent.
--
-- 4. CROSS-MEETING LEAKS. `meeting_votes` SELECT was `true`, INSERT had no
--    check (vote as somebody else, in anybody's meeting); `meeting_notes`
--    INSERT had no check and non-private notes were world-readable;
--    `meeting_signaling` INSERT had no check (inject SDP into any call).
-- ============================================================================

-- ── 1. Membership helper (the recursion fix) ────────────────────────────────
-- SECURITY DEFINER is what makes this safe: the function body runs as the
-- owner, so its own lookups do NOT re-enter the caller's RLS policies.
CREATE OR REPLACE FUNCTION public.is_meeting_member(p_meeting_id uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1
      FROM public.business_meetings bm
     WHERE bm.id = p_meeting_id
       AND (
         bm.host_id = auth.uid()
         -- Same-church business meetings are church-wide (the existing
         -- business_meetings SELECT policy already works this way). Compare as
         -- TEXT: profiles.tenant_id is text and may hold a seed slug such as
         -- 'zm_1', so casting it to uuid raises 22P02.
         OR bm.tenant_id::text = (
              SELECT p.tenant_id::text FROM public.profiles p WHERE p.id = auth.uid()
            )
       )
  )
  OR EXISTS (
    SELECT 1 FROM public.meeting_participants mp
     WHERE mp.meeting_id = p_meeting_id
       AND mp.user_id = auth.uid()
       AND mp.left_at IS NULL
  )
  OR EXISTS (
    SELECT 1 FROM public.meeting_rsvps r
     WHERE r.meeting_id = p_meeting_id
       AND r.user_id = auth.uid()
  );
$$;

REVOKE ALL ON FUNCTION public.is_meeting_member(uuid) FROM public;
REVOKE ALL ON FUNCTION public.is_meeting_member(uuid) FROM anon;
GRANT EXECUTE ON FUNCTION public.is_meeting_member(uuid) TO authenticated;

-- ── 2. business_meetings: keep the scope, drop the fragile uuid cast ────────
DROP POLICY IF EXISTS "Users can view meetings they host or participate in"
  ON public.business_meetings;
CREATE POLICY "Users can view meetings they host or participate in"
  ON public.business_meetings
  FOR SELECT
  TO authenticated
  USING (
    host_id = auth.uid()
    OR id IN (
      SELECT mp.meeting_id FROM public.meeting_participants mp
       WHERE mp.user_id = auth.uid()
    )
    OR id IN (
      SELECT r.meeting_id FROM public.meeting_rsvps r
       WHERE r.user_id = auth.uid()
    )
    OR tenant_id::text = (
      SELECT p.tenant_id::text FROM public.profiles p WHERE p.id = auth.uid()
    )
  );

-- ── 3. meeting_participants: roster visible to every member, no recursion ───
DROP POLICY IF EXISTS "Participants can view meeting members"
  ON public.meeting_participants;
CREATE POLICY "Participants can view meeting members"
  ON public.meeting_participants
  FOR SELECT
  TO authenticated
  USING (user_id = auth.uid() OR public.is_meeting_member(meeting_id));

DROP POLICY IF EXISTS "Users can update their own participation"
  ON public.meeting_participants;
CREATE POLICY "Users can update their own participation"
  ON public.meeting_participants
  FOR UPDATE
  TO authenticated
  USING (user_id = auth.uid())
  WITH CHECK (user_id = auth.uid());

-- ── 4. Related tables: same helper, real WITH CHECK clauses ─────────────────
DROP POLICY IF EXISTS "Meeting members can read agenda"
  ON public.meeting_agenda_items;
CREATE POLICY "Meeting members can read agenda"
  ON public.meeting_agenda_items
  FOR SELECT
  TO authenticated
  USING (public.is_meeting_member(meeting_id));

DROP POLICY IF EXISTS "Meeting members can read rsvps" ON public.meeting_rsvps;
CREATE POLICY "Meeting members can read rsvps"
  ON public.meeting_rsvps
  FOR SELECT
  TO authenticated
  USING (user_id = auth.uid() OR public.is_meeting_member(meeting_id));

DROP POLICY IF EXISTS "Participants can read signaling for their meetings"
  ON public.meeting_signaling;
CREATE POLICY "Participants can read signaling for their meetings"
  ON public.meeting_signaling
  FOR SELECT
  TO authenticated
  USING (public.is_meeting_member(meeting_id));

DROP POLICY IF EXISTS "Participants can send signaling"
  ON public.meeting_signaling;
CREATE POLICY "Participants can send signaling"
  ON public.meeting_signaling
  FOR INSERT
  TO authenticated
  WITH CHECK (
    sender_id = auth.uid()
    AND public.is_meeting_member(meeting_id)
  );

-- Notes: readable by meeting members, and a private note stays with its author.
DROP POLICY IF EXISTS "Users can view meeting notes" ON public.meeting_notes;
CREATE POLICY "Users can view meeting notes"
  ON public.meeting_notes
  FOR SELECT
  TO authenticated
  USING (
    public.is_meeting_member(meeting_id)
    AND (NOT is_private OR author_id = auth.uid())
  );

DROP POLICY IF EXISTS "Users can create notes" ON public.meeting_notes;
CREATE POLICY "Users can create notes"
  ON public.meeting_notes
  FOR INSERT
  TO authenticated
  WITH CHECK (
    author_id = auth.uid()
    AND public.is_meeting_member(meeting_id)
  );

-- Votes: only your own vote, only in a meeting you belong to.
DROP POLICY IF EXISTS "Anyone can view vote results" ON public.meeting_votes;
CREATE POLICY "Meeting members can view vote results"
  ON public.meeting_votes
  FOR SELECT
  TO authenticated
  USING (public.is_meeting_member(meeting_id));

DROP POLICY IF EXISTS "Users can vote once" ON public.meeting_votes;
CREATE POLICY "Users can vote once"
  ON public.meeting_votes
  FOR INSERT
  TO authenticated
  WITH CHECK (
    voter_id = auth.uid()
    AND public.is_meeting_member(meeting_id)
  );

DROP POLICY IF EXISTS "Users can change their own vote" ON public.meeting_votes;
CREATE POLICY "Users can change their own vote"
  ON public.meeting_votes
  FOR UPDATE
  TO authenticated
  USING (voter_id = auth.uid())
  WITH CHECK (voter_id = auth.uid());

-- ── 5. meeting_subscriptions is READ-ONLY for users ─────────────────────────
-- Entitlement rows are written ONLY by the SECURITY DEFINER RPCs below (and by
-- the Lenco payment confirmation path). A user must never be able to author
-- their own subscription.
DROP POLICY IF EXISTS "Users can create own subscriptions"
  ON public.meeting_subscriptions;
DROP POLICY IF EXISTS "Users can update own subscriptions"
  ON public.meeting_subscriptions;

-- ── 6. Entitlement must be anchored to a CONFIRMED payment ─────────────────
CREATE OR REPLACE FUNCTION public.meeting_entitlement(p_user_id uuid DEFAULT auth.uid())
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE
  s public.meeting_subscriptions;
  v_free jsonb := jsonb_build_object(
    'is_pro', false, 'pro', false, 'plan', null, 'expires_at', null,
    'status', 'none', 'max_participants', 5,
    'can_record', false, 'recording', false,
    'can_recur', false, 'recurring', false);
BEGIN
  IF p_user_id IS NULL THEN
    RETURN v_free;
  END IF;

  SELECT * INTO s
    FROM public.meeting_subscriptions
   WHERE user_id = p_user_id
   ORDER BY created_at DESC
   LIMIT 1;

  IF s.id IS NULL OR NOT COALESCE(s.is_active, false) THEN
    RETURN v_free;
  END IF;

  IF s.end_date IS NOT NULL AND s.end_date <= now() THEN
    RETURN v_free;
  END IF;

  -- Defence in depth: a subscription row is only real when the payment it was
  -- activated from is CONFIRMED, belongs to the same user, and is a meeting
  -- payment. This is what makes a hand-inserted row worthless.
  IF s.payment_ref IS NULL OR NOT EXISTS (
    SELECT 1
      FROM public.coa_payments cp
     WHERE cp.payment_ref = s.payment_ref
       AND cp.user_id = p_user_id
       AND cp.status IN ('approved', 'completed', 'confirmed', 'settled')
       AND (
         cp.service_type = 'meeting_subscription'
         OR cp.category = 'meeting'
       )
  ) THEN
    RETURN v_free;
  END IF;

  RETURN jsonb_build_object(
    'is_pro', true, 'pro', true,
    'plan', s.plan_type,
    'expires_at', s.end_date,
    'status', 'active',
    'max_participants', 100,
    'can_record', true, 'recording', true,
    'can_recur', true, 'recurring', true);
END $function$;

-- ── 7. Activation hardens: own payment, meeting category, real price ────────
CREATE OR REPLACE FUNCTION public.activate_meeting_subscription(p_payment_ref text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $function$
DECLARE
  v_amt      numeric;
  v_plan     text;
  v_pay      uuid;
  v_end      timestamptz;
  v_price    numeric;
  v_user     uuid := auth.uid();
  v_existing public.meeting_subscriptions;
BEGIN
  IF v_user IS NULL THEN
    RAISE EXCEPTION 'not_authenticated';
  END IF;
  IF p_payment_ref IS NULL OR length(trim(p_payment_ref)) = 0 THEN
    RAISE EXCEPTION 'missing_payment_ref';
  END IF;

  -- The caller's OWN confirmed MEETING payment. Previously any confirmed
  -- reference unlocked Pro, including another user's payment.
  SELECT cp.amount,
         COALESCE(cp.metadata->>'plan', 'monthly'),
         cp.id
    INTO v_amt, v_plan, v_pay
    FROM public.coa_payments cp
   WHERE cp.payment_ref = p_payment_ref
     AND cp.user_id = v_user
     AND cp.status IN ('approved', 'completed', 'confirmed', 'settled')
     AND (
       cp.service_type = 'meeting_subscription'
       OR cp.category = 'meeting'
     )
   LIMIT 1;

  IF v_amt IS NULL THEN
    RAISE EXCEPTION 'payment_not_confirmed';
  END IF;

  -- Idempotent: re-running for the same reference returns the live row instead
  -- of stacking duplicate subscriptions (and duplicate COA cut).
  SELECT * INTO v_existing
    FROM public.meeting_subscriptions
   WHERE payment_ref = p_payment_ref
     AND user_id = v_user
   ORDER BY created_at DESC
   LIMIT 1;
  IF v_existing.id IS NOT NULL THEN
    RETURN jsonb_build_object(
      'success', true,
      'is_pro', true,
      'plan', v_existing.plan_type,
      'expires_at', v_existing.end_date,
      'amount_kwacha', v_existing.amount_kwacha);
  END IF;

  -- Price floor re-derived SERVER-SIDE: a cheap payment tagged 'meeting' must
  -- not buy a yearly plan.
  SELECT COALESCE(
           (SELECT ps.value::numeric FROM public.platform_settings ps
             WHERE ps.key = CASE WHEN v_plan = 'yearly'
                                 THEN 'meeting_pro_yearly_kwacha'
                                 ELSE 'meeting_pro_monthly_kwacha' END),
           CASE WHEN v_plan = 'yearly' THEN 1500 ELSE 150 END)
    INTO v_price;

  IF v_amt < v_price THEN
    RAISE EXCEPTION 'amount_below_plan_price';
  END IF;

  v_end := now() + CASE WHEN v_plan = 'yearly'
                        THEN interval '365 days'
                        ELSE interval '30 days' END;

  UPDATE public.meeting_subscriptions
     SET is_active = false
   WHERE user_id = v_user
     AND is_active;

  INSERT INTO public.meeting_subscriptions (
    user_id, plan_type, start_date, end_date, is_active, payment_ref,
    amount_kwacha, coa_payment_id, coa_cut_kwacha
  ) VALUES (
    v_user, v_plan, now(), v_end, true, p_payment_ref,
    v_amt, v_pay,
    ROUND(v_amt * COALESCE(
      (SELECT ps.value::numeric FROM public.platform_settings ps
        WHERE ps.key = 'coa_meeting_cut_percent'), 0.30), 2)
  );

  RETURN jsonb_build_object(
    'success', true,
    'is_pro', true,
    'plan', v_plan,
    'expires_at', v_end,
    'amount_kwacha', v_amt);
END $function$;

-- ── 8. Tidy ups ────────────────────────────────────────────────────────────
-- Internal jsonb helper has no business being callable by anon.
REVOKE ALL ON FUNCTION public.meeting_entitlement_flag(jsonb, text) FROM public;
REVOKE ALL ON FUNCTION public.meeting_entitlement_flag(jsonb, text) FROM anon;

-- The live table carried one hand-made row (payment_ref '123456789') that never
-- had a payment behind it. It is already past its end_date, so this is just
-- hygiene and makes the audit trail honest.
UPDATE public.meeting_subscriptions s
   SET is_active = false
 WHERE s.is_active
   AND NOT EXISTS (
     SELECT 1 FROM public.coa_payments cp
      WHERE cp.payment_ref = s.payment_ref
        AND cp.user_id = s.user_id
        AND cp.status IN ('approved', 'completed', 'confirmed', 'settled')
   );
