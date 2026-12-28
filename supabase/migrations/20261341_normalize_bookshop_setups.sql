UPDATE public.bookshops
SET
  slug = COALESCE(NULLIF(slug, ''), left(regexp_replace(lower(trim(name)), '[^a-z0-9]+', '-', 'g'), 40) || '-' || substr(replace(id::text,'-',''),1,6)),
  status = CASE
    WHEN is_verified = true AND status = 'pending' THEN 'approved'
    ELSE COALESCE(NULLIF(status,''), 'pending')
  END,
  is_active = COALESCE(is_active, true),
  updated_at = now()
WHERE slug IS NULL OR slug = ''
   OR (is_verified = true AND status = 'pending')
   OR is_active IS NULL
   OR status IS NULL OR status = '';
