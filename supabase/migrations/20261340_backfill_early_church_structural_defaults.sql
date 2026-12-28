-- 1) Tenant-only church records (no churches row) -> create minimal church row.
INSERT INTO public.churches (
  id, tenant_id, name, slug, country, is_verified,
  subscription_status, plan, settings, service_times, social_links,
  is_active, bank_status, onboarding_fee_paid
)
SELECT
  t.id,
  t.id,
  t.name,
  left(regexp_replace(lower(trim(t.name)), '[^a-z0-9]+', '-', 'g'), 40)
    || '-' || substr(replace(t.id::text, '-', ''), 1, 6),
  coalesce(nullif(t.country, ''), 'Zambia'),
  false,
  'trial',
  'silver',
  '{}'::jsonb,
  '[]'::jsonb,
  '{}'::jsonb,
  true,
  'none',
  false
FROM public.tenants t
LEFT JOIN public.churches c ON c.tenant_id = t.id OR c.id = t.id
WHERE t.type = 'church'
  AND c.id IS NULL
ON CONFLICT (id) DO NOTHING;

-- 2) Missing stream config for any church tenant (keyed by tenant id).
INSERT INTO public.church_stream_config (church_id)
SELECT t.id
FROM public.tenants t
LEFT JOIN public.church_stream_config s ON s.church_id = t.id
WHERE t.type = 'church'
  AND s.church_id IS NULL
ON CONFLICT (church_id) DO NOTHING;

-- 3) Normalize missing structural defaults (no subscription/business state changes).
UPDATE public.churches
SET
  plan = COALESCE(nullif(plan, ''), 'silver'),
  subscription_status = COALESCE(nullif(subscription_status, ''), 'trial'),
  settings = COALESCE(settings, '{}'::jsonb),
  service_times = COALESCE(service_times, '[]'::jsonb),
  social_links = COALESCE(social_links, '{}'::jsonb),
  bank_status = COALESCE(nullif(bank_status, ''), 'none'),
  is_active = COALESCE(is_active, true),
  onboarding_fee_paid = COALESCE(onboarding_fee_paid, false),
  updated_at = now()
WHERE plan IS NULL OR plan = ''
   OR subscription_status IS NULL OR subscription_status = ''
   OR settings IS NULL
   OR service_times IS NULL
   OR social_links IS NULL
   OR bank_status IS NULL OR bank_status = ''
   OR is_active IS NULL
   OR onboarding_fee_paid IS NULL;
