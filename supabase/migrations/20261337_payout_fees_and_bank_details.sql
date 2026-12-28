-- COA fee ledger on payout_tasks (so the platform-fee sweep captures the COA
-- cut deducted on giving/event/order/ride disbursements, not only church
-- withdrawals) + tenant bank details for future bank disbursement rails
-- (gated by platform_settings.bank_disbursement_enabled, default false).
-- Idempotent: safe to re-run.

ALTER TABLE public.payout_tasks ADD COLUMN IF NOT EXISTS coa_fee NUMERIC;
ALTER TABLE public.payout_tasks ADD COLUMN IF NOT EXISTS lipila_fee NUMERIC;

ALTER TABLE public.churches ADD COLUMN IF NOT EXISTS bank_name TEXT;
ALTER TABLE public.churches ADD COLUMN IF NOT EXISTS bank_account_name TEXT;
ALTER TABLE public.churches ADD COLUMN IF NOT EXISTS bank_account_number TEXT;

ALTER TABLE public.bookshops ADD COLUMN IF NOT EXISTS bank_name TEXT;
ALTER TABLE public.bookshops ADD COLUMN IF NOT EXISTS bank_account_name TEXT;
ALTER TABLE public.bookshops ADD COLUMN IF NOT EXISTS bank_account_number TEXT;
