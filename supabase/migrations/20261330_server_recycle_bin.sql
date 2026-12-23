-- ============================================================================
-- 20261330_server_recycle_bin.sql
--
-- The COA team can now delete content, but a DELETE is forever - one wrong
-- tap on a sermon (or a prayer, a job, a listing…) destroyed it. The owner
-- asked for a SERVER-SIDE RECYCLE BIN that only the COA team can see.
--
-- Design
--   * `content_recycle_bin` stores the COMPLETE row as jsonb, so a restore is
--     a real re-insert (not a partial reconstruction).
--   * No client INSERT/UPDATE/DELETE policies: the bin is written and emptied
--     only through SECURITY DEFINER RPCs that check `is_platform_staff()`.
--     The COA team can READ it (SELECT policy) - nobody else can.
--   * `coa_bin_row()` is the ONE delete path: it removes the row and records
--     it in the same transaction, so nothing can be deleted without landing
--     in the bin.
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.content_recycle_bin (
  id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  source_table text NOT NULL,
  source_id    uuid NOT NULL,
  payload      jsonb NOT NULL,
  label        text,
  deleted_by   uuid,
  deleted_at   timestamptz NOT NULL DEFAULT now(),
  reason       text,
  restored_at  timestamptz,
  restored_by  uuid,
  purged_at    timestamptz
);

CREATE INDEX IF NOT EXISTS idx_content_recycle_bin_deleted_at
  ON public.content_recycle_bin (deleted_at DESC);

ALTER TABLE public.content_recycle_bin ENABLE ROW LEVEL SECURITY;

-- COA team reads the bin. No write policies: writes go through the RPCs.
DROP POLICY IF EXISTS "Recycle bin is COA-only" ON public.content_recycle_bin;
CREATE POLICY "Recycle bin is COA-only"
  ON public.content_recycle_bin FOR SELECT TO authenticated
  USING (public.is_platform_staff());

-- ── Move one row into the bin (the only delete path) ───────────────────────
CREATE OR REPLACE FUNCTION public.coa_bin_row(
  p_table text,
  p_id uuid,
  p_reason text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_allowed text[] := ARRAY[
    'sermons', 'prayers', 'jobs', 'marketplace_items', 'social_posts',
    'events', 'kingdom_news', 'klips', 'testimonies',
    'community_communities', 'community_groups', 'business_meetings'
  ];
  v_payload jsonb;
  v_label   text;
  v_bin_id  uuid;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'not authenticated'; END IF;
  IF NOT public.is_platform_staff() THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_allowed');
  END IF;
  IF NOT (p_table = ANY (v_allowed)) OR to_regclass('public.' || p_table) IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'table_not_allowed');
  END IF;

  EXECUTE format('DELETE FROM public.%I x WHERE x.id = $1 RETURNING to_jsonb(x)', p_table)
     INTO v_payload USING p_id;

  IF v_payload IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'row_not_found');
  END IF;

  v_label := COALESCE(
    NULLIF(v_payload ->> 'title', ''),
    NULLIF(v_payload ->> 'name', ''),
    NULLIF(v_payload ->> 'full_name', ''),
    NULLIF(left(COALESCE(v_payload ->> 'content', ''), 60), ''),
    p_table || ' row'
  );

  INSERT INTO public.content_recycle_bin
    (source_table, source_id, payload, label, deleted_by, reason)
  VALUES
    (p_table, p_id, v_payload, v_label, auth.uid(), p_reason)
  RETURNING id INTO v_bin_id;

  RETURN jsonb_build_object('ok', true, 'bin_id', v_bin_id, 'label', v_label);
EXCEPTION
  WHEN foreign_key_violation THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'in_use_by_other_records');
  WHEN OTHERS THEN
    RETURN jsonb_build_object('ok', false, 'reason', SQLERRM);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.coa_bin_row(text, uuid, text) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION public.coa_bin_row(text, uuid, text) FROM anon;
GRANT EXECUTE ON FUNCTION public.coa_bin_row(text, uuid, text) TO authenticated;

-- ── Restore ────────────────────────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.restore_from_bin(p_bin_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_row public.content_recycle_bin%ROWTYPE;
BEGIN
  IF NOT public.is_platform_staff() THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_allowed');
  END IF;
  SELECT * INTO v_row FROM public.content_recycle_bin WHERE id = p_bin_id FOR UPDATE;
  IF NOT FOUND THEN RETURN jsonb_build_object('ok', false, 'reason', 'not_found'); END IF;
  IF v_row.restored_at IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'already_restored');
  END IF;
  IF v_row.purged_at IS NOT NULL THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'already_purged');
  END IF;
  IF to_regclass('public.' || v_row.source_table) IS NULL THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'table_missing');
  END IF;

  EXECUTE format(
    'INSERT INTO public.%I SELECT * FROM jsonb_populate_record(NULL::public.%I, $1) ON CONFLICT (id) DO NOTHING',
    v_row.source_table, v_row.source_table
  ) USING v_row.payload;

  UPDATE public.content_recycle_bin
     SET restored_at = now(), restored_by = auth.uid()
   WHERE id = p_bin_id;

  RETURN jsonb_build_object('ok', true, 'table', v_row.source_table, 'label', v_row.label);
EXCEPTION WHEN OTHERS THEN
  RETURN jsonb_build_object('ok', false, 'reason', SQLERRM);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.restore_from_bin(uuid) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION public.restore_from_bin(uuid) FROM anon;
GRANT EXECUTE ON FUNCTION public.restore_from_bin(uuid) TO authenticated;

-- ── Permanent delete / empty ───────────────────────────────────────────────
CREATE OR REPLACE FUNCTION public.purge_from_bin(p_bin_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_n int;
BEGIN
  IF NOT public.is_platform_staff() THEN
    RETURN jsonb_build_object('ok', false, 'reason', 'not_allowed');
  END IF;
  UPDATE public.content_recycle_bin
     SET purged_at = now(), payload = '{}'::jsonb
   WHERE id = p_bin_id AND purged_at IS NULL;
  GET DIAGNOSTICS v_n = ROW_COUNT;
  RETURN jsonb_build_object('ok', v_n > 0);
END;
$$;

CREATE OR REPLACE FUNCTION public.empty_recycle_bin()
RETURNS int
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_n int;
BEGIN
  IF NOT public.is_platform_staff() THEN
    RAISE EXCEPTION 'not_allowed';
  END IF;
  UPDATE public.content_recycle_bin
     SET purged_at = now(), payload = '{}'::jsonb
   WHERE purged_at IS NULL;
  GET DIAGNOSTICS v_n = ROW_COUNT;
  RETURN v_n;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.purge_from_bin(uuid) FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION public.purge_from_bin(uuid) FROM anon;
GRANT EXECUTE ON FUNCTION public.purge_from_bin(uuid) TO authenticated;
REVOKE EXECUTE ON FUNCTION public.empty_recycle_bin() FROM PUBLIC;
REVOKE EXECUTE ON FUNCTION public.empty_recycle_bin() FROM anon;
GRANT EXECUTE ON FUNCTION public.empty_recycle_bin() TO authenticated;
