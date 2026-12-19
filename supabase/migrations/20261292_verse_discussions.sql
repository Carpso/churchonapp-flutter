-- 20261292_verse_discussions.sql
--
-- Community study: the reader had no way to discuss a verse with the church.
-- This adds a tenant-scoped discussion per verse.
--
-- Visibility: members of the same church (tenancy) read and write their own
-- church's discussion; platform staff can read everything. Nothing is public,
-- and the client can never post as someone else (auth.uid() = user_id).

CREATE TABLE IF NOT EXISTS public.verse_discussions (
  id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id  uuid NOT NULL REFERENCES public.tenants(id) ON DELETE CASCADE,
  user_id    uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  book_name  text NOT NULL,
  chapter    integer NOT NULL,
  verse      integer NOT NULL,
  message    text NOT NULL CHECK (length(btrim(message)) > 0),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_verse_discussions_thread
  ON public.verse_discussions (tenant_id, book_name, chapter, verse, created_at);

ALTER TABLE public.verse_discussions ENABLE ROW LEVEL SECURITY;

DO $$ BEGIN
  DROP POLICY IF EXISTS verse_discussions_read ON public.verse_discussions;
  DROP POLICY IF EXISTS verse_discussions_insert ON public.verse_discussions;
  DROP POLICY IF EXISTS verse_discussions_delete_own ON public.verse_discussions;
END $$;

-- Same church (or platform staff) can read.
CREATE POLICY verse_discussions_read ON public.verse_discussions
  FOR SELECT TO authenticated
  USING (
    tenant_id = public.get_my_tenant_id()::uuid
    OR public.is_platform_staff()
  );

-- You may only post as yourself, into your own church.
CREATE POLICY verse_discussions_insert ON public.verse_discussions
  FOR INSERT TO authenticated
  WITH CHECK (
    auth.uid() = user_id
    AND tenant_id = public.get_my_tenant_id()::uuid
  );

-- Authors (and staff) may remove their own message.
CREATE POLICY verse_discussions_delete_own ON public.verse_discussions
  FOR DELETE TO authenticated
  USING (auth.uid() = user_id OR public.is_platform_staff());

GRANT SELECT, INSERT, DELETE ON public.verse_discussions TO authenticated;
REVOKE ALL ON public.verse_discussions FROM anon;
