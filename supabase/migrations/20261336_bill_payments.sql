-- Bill payments (ZESCO, water, airtime, TV) paid through the existing Lenco
-- collection gateway (category 'bill_payment', platform income in settlement).
-- Gated client-side by platform_settings.bill_payment_enabled (default false,
-- COA-controlled). This table is the member-facing payment history.
-- Idempotent: safe to re-run.

CREATE TABLE IF NOT EXISTS public.bill_payments (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  tenant_id TEXT,
  biller TEXT NOT NULL,
  account_number TEXT NOT NULL,
  amount NUMERIC NOT NULL CHECK (amount > 0),
  phone TEXT,
  payment_ref TEXT,
  status TEXT NOT NULL DEFAULT 'completed',
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

ALTER TABLE public.bill_payments ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS bill_payments_select_own ON public.bill_payments;
CREATE POLICY bill_payments_select_own ON public.bill_payments
  FOR SELECT TO authenticated
  USING (auth.uid() = user_id OR public.is_admin_or_employee());

DROP POLICY IF EXISTS bill_payments_insert_own ON public.bill_payments;
CREATE POLICY bill_payments_insert_own ON public.bill_payments
  FOR INSERT TO authenticated
  WITH CHECK (auth.uid() = user_id);

CREATE INDEX IF NOT EXISTS idx_bill_payments_user_created
  ON public.bill_payments (user_id, created_at DESC);
