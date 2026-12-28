-- Text post background presets for Church Social (Facebook-style).
-- Nullable: existing posts unaffected; client only sends when set.
ALTER TABLE public.social_posts
  ADD COLUMN IF NOT EXISTS background_style TEXT;
