-- ============================================================================
-- 20261323_sermon_author_and_member_ids.sql
-- Two gaps from the platform audit:
--
-- 1. sermons had NO author column, yet SermonService.reactToSermon selects
--    `sermons.user_id` to notify the author of an insight - that select always
--    failed (42703) inside a catch, so the notification never fired. The column
--    is added and the posting flows now write it.
--
-- 2. profiles.membership_id is generated lazily (on profile load / tithe card),
--    so most existing members had none (3 of 18 at audit time) even though the
--    member card and tithe QR depend on it. This backfills every missing id with
--    the same COA-<ISO>-MEM-###### format, using each member's church country,
--    and pushes the id sequence past the highest number used so a future
--    generated code can never collide.
-- ============================================================================

-- ── 1. Sermon author ──────────────────────────────────────────────────────
ALTER TABLE public.sermons ADD COLUMN IF NOT EXISTS user_id uuid;
CREATE INDEX IF NOT EXISTS idx_sermons_user
  ON public.sermons (user_id)
  WHERE user_id IS NOT NULL;

-- ── 2. Membership ids for everyone ────────────────────────────────────────
WITH missing AS (
  SELECT p.id,
         row_number() OVER (ORDER BY p.created_at, p.id) AS rn,
         COALESCE(public.quiz_country_code(tn.country), 'ZM') AS iso
    FROM public.profiles p
    LEFT JOIN public.tenants tn ON tn.id::text = p.tenant_id
   WHERE p.membership_id IS NULL OR btrim(p.membership_id) = ''
), base AS (
  SELECT COALESCE(max((substring(membership_id FROM '([0-9]+)$'))::bigint), 0) AS mx
    FROM public.profiles
   WHERE membership_id ~ '[0-9]+$'
)
UPDATE public.profiles p
   SET membership_id =
         'COA-' || m.iso || '-MEM-' || lpad((b.mx + m.rn)::text, 6, '0')
  FROM missing m, base b
 WHERE p.id = m.id;

-- Keep the sequence ahead of every id in use (the app generates the next one).
UPDATE public.id_sequences s
   SET value = GREATEST(
     s.value,
     (SELECT COALESCE(max((substring(membership_id FROM '([0-9]+)$'))::bigint), 0)
        FROM public.profiles WHERE membership_id ~ '[0-9]+$'))
 WHERE s.name = 'membership_id';
