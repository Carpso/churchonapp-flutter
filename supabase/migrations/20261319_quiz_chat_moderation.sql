-- ============================================================================
-- 20261319_quiz_chat_moderation.sql
-- Gives the COA team a moderation QUEUE for spectator chat reports.
--
-- Before this, a watcher could report a message but nothing ever surfaced the
-- report: the only way to act was to be inside that match's chat room at that
-- moment and hide the message by hand.
--
--   * reports gain a resolution (resolved_at / resolved_by / resolution),
--   * get_quiz_chat_reports() is the queue (one row per reported message with
--     its report count and reasons), staff only,
--   * resolve_quiz_chat_report(chat_id, hide) dismisses or hides + resolves in
--     one call (hiding still goes through the same is_hidden column).
-- ============================================================================

ALTER TABLE public.pvp_match_chat_reports
  ADD COLUMN IF NOT EXISTS resolved_at timestamptz,
  ADD COLUMN IF NOT EXISTS resolved_by uuid,
  ADD COLUMN IF NOT EXISTS resolution  text;

CREATE INDEX IF NOT EXISTS idx_pvp_chat_reports_open
  ON public.pvp_match_chat_reports (created_at DESC)
  WHERE resolved_at IS NULL;

-- ── Moderation queue ─────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.get_quiz_chat_reports(p_limit int DEFAULT 50)
RETURNS TABLE (
  chat_id          uuid,
  match_id         uuid,
  tournament_title text,
  author_id        uuid,
  author_name      text,
  body             text,
  is_hidden        boolean,
  created_at       timestamptz,
  report_count     int,
  reasons          text[],
  last_reported_at timestamptz
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT c.id,
         c.match_id,
         t.title,
         c.user_id,
         pr.full_name,
         c.body,
         c.is_hidden,
         c.created_at,
         count(r.reporter_id)::int,
         array_agg(DISTINCT r.reason) FILTER (WHERE r.reason IS NOT NULL),
         max(r.created_at)
    FROM public.pvp_match_chat_reports r
    JOIN public.pvp_match_chat c ON c.id = r.chat_id
    LEFT JOIN public.profiles pr ON pr.id = c.user_id
    LEFT JOIN public.quiz_tournament_matches bm
      ON bm.match_id = c.match_id
      OR EXISTS (SELECT 1 FROM public.quiz_tournament_match_legs l
                  WHERE l.match_id = bm.id AND l.pvp_match_id = c.match_id)
    LEFT JOIN public.quiz_tournaments t ON t.id = bm.tournament_id
   WHERE r.resolved_at IS NULL
     AND EXISTS (
       SELECT 1 FROM public.profiles p
       WHERE p.id = auth.uid()
         AND p.role IN ('superadmin', 'super_admin', 'coa_employee', 'employee'))
   GROUP BY c.id, t.title, pr.full_name
   ORDER BY max(r.created_at) DESC
   LIMIT GREATEST(LEAST(COALESCE(p_limit, 50), 200), 1);
$$;

REVOKE EXECUTE ON FUNCTION public.get_quiz_chat_reports(int) FROM anon;
REVOKE EXECUTE ON FUNCTION public.get_quiz_chat_reports(int) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_quiz_chat_reports(int) TO authenticated;

-- ── Resolve a report (dismiss, or hide the message too) ──────────────────
CREATE OR REPLACE FUNCTION public.resolve_quiz_chat_report(
  p_chat_id uuid,
  p_hide    boolean DEFAULT false,
  p_reason  text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_n   int;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'not authenticated'; END IF;
  IF NOT EXISTS (
    SELECT 1 FROM public.profiles p
    WHERE p.id = v_uid
      AND p.role IN ('superadmin', 'super_admin', 'coa_employee', 'employee')) THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_staff');
  END IF;

  UPDATE public.pvp_match_chat_reports
     SET resolved_at = now(),
         resolved_by = v_uid,
         resolution = CASE WHEN COALESCE(p_hide, false) THEN 'hidden' ELSE 'dismissed' END
   WHERE chat_id = p_chat_id AND resolved_at IS NULL;
  GET DIAGNOSTICS v_n = ROW_COUNT;

  IF COALESCE(p_hide, false) THEN
    UPDATE public.pvp_match_chat
       SET is_hidden = true,
           hidden_by = v_uid,
           hidden_reason = left(COALESCE(p_reason, 'reported'), 300)
     WHERE id = p_chat_id;
  END IF;

  RETURN jsonb_build_object('ok', true, 'resolved', v_n,
                            'hidden', COALESCE(p_hide, false));
END;
$$;

REVOKE EXECUTE ON FUNCTION public.resolve_quiz_chat_report(uuid, boolean, text) FROM anon;
REVOKE EXECUTE ON FUNCTION public.resolve_quiz_chat_report(uuid, boolean, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.resolve_quiz_chat_report(uuid, boolean, text) TO authenticated;
