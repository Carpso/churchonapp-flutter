-- owner can edit their own klip (caption/metadata), matching the existing delete policy
DROP POLICY IF EXISTS "Users can update own klips" ON public.klips;
CREATE POLICY "Users can update own klips"
  ON public.klips FOR UPDATE
  USING (auth.uid() = user_id)
  WITH CHECK (auth.uid() = user_id);
