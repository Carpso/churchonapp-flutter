-- Bank account approval workflow for disbursements.
-- Tenants (church leadership / bookshop owners) record bank details in
-- Payment Accounts; the record lands as bank_status='pending'. COA staff
-- approve or reject from the Bank Review admin screen (or set a bank account
-- directly for an entity). Every submit/edit/approve/reject is written to
-- audit_logs by the client (action bank_account_*).
-- Idempotent: safe to re-run.

ALTER TABLE public.churches ADD COLUMN IF NOT EXISTS bank_status TEXT NOT NULL DEFAULT 'none';
ALTER TABLE public.churches ADD COLUMN IF NOT EXISTS bank_reviewed_by UUID;
ALTER TABLE public.churches ADD COLUMN IF NOT EXISTS bank_reviewed_at TIMESTAMPTZ;
ALTER TABLE public.churches ADD COLUMN IF NOT EXISTS bank_rejection_reason TEXT;

ALTER TABLE public.bookshops ADD COLUMN IF NOT EXISTS bank_status TEXT NOT NULL DEFAULT 'none';
ALTER TABLE public.bookshops ADD COLUMN IF NOT EXISTS bank_reviewed_by UUID;
ALTER TABLE public.bookshops ADD COLUMN IF NOT EXISTS bank_reviewed_at TIMESTAMPTZ;
ALTER TABLE public.bookshops ADD COLUMN IF NOT EXISTS bank_rejection_reason TEXT;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'churches_bank_status_check'
  ) THEN
    ALTER TABLE public.churches ADD CONSTRAINT churches_bank_status_check
      CHECK (bank_status IN ('none','pending','approved','rejected'));
  END IF;
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'bookshops_bank_status_check'
  ) THEN
    ALTER TABLE public.bookshops ADD CONSTRAINT bookshops_bank_status_check
      CHECK (bank_status IN ('none','pending','approved','rejected'));
  END IF;
END $$;
