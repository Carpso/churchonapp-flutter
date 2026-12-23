-- ============================================================================
-- event_ticketing_test.sql
-- Exercises the event ticketing v2 RPCs with REAL data against the linked DB
-- inside a transaction that ROLLBACKs.
--
--   supabase db query --linked --file supabase/tests/event_ticketing_test.sql
--
-- Covers: inventory, reserve (anchored on a confirmed coa_payments row),
-- oversell rejection, QR validation (used-once), transfer, refund, waitlist.
-- The final result set is the assertion table: every `ok` must be true.
-- ============================================================================
BEGIN;

CREATE TEMP TABLE _a (name text, expected text, actual text, ok boolean);

-- ── Fixtures ──────────────────────────────────────────────────────────────
INSERT INTO public.events (id, title, date, created_by, hosted_by, tenant_id)
VALUES ('eeeeeeee-0000-0000-0000-000000000001', 'Audit Ticketed Event',
        now() + interval '7 days',
        '6fbd2f98-3520-480e-b35f-5e1ce39ed4b2',
        '6fbd2f98-3520-480e-b35f-5e1ce39ed4b2',
        'a7d7ef90-5555-4444-9999-d8c9735d4b53');

INSERT INTO public.event_ticket_tiers
  (id, event_id, tenant_id, name, price_kwacha, quantity_total, max_per_order, is_active)
VALUES
  ('dddddddd-0000-0000-0000-000000000001', 'eeeeeeee-0000-0000-0000-000000000001',
   'a7d7ef90-5555-4444-9999-d8c9735d4b53', 'General', 10, 5, 4, true);

-- The payment anchor the reserve call must find (buyer + reference + amount).
INSERT INTO public.coa_payments
  (user_id, service_type, amount, payment_ref, status, category)
VALUES
  ('446bd7c1-70d9-4bac-bca6-77e582e86c9d', 'event_ticket', 30, 'audit-ticket-1',
   'confirmed', 'event_ticket');

-- ── 1. Reserve 2 tickets as the buyer ─────────────────────────────────────
SET LOCAL request.jwt.claims = '{"sub":"446bd7c1-70d9-4bac-bca6-77e582e86c9d","role":"authenticated"}';

WITH r AS (
  SELECT public.reserve_event_tickets(
           'eeeeeeee-0000-0000-0000-000000000001',
           'dddddddd-0000-0000-0000-000000000001', 2, 'audit-ticket-1') AS res
)
INSERT INTO _a
SELECT 'reserve_order_paid', 'paid', res->>'status', (res->>'status') = 'paid' FROM r;

INSERT INTO _a
SELECT 'reserve_tickets_created', '2', count(*)::text, count(*) = 2
  FROM public.event_tickets
 WHERE event_id = 'eeeeeeee-0000-0000-0000-000000000001';

INSERT INTO _a
SELECT 'tier_quantity_sold', '2', quantity_sold::text, quantity_sold = 2
  FROM public.event_ticket_tiers
 WHERE id = 'dddddddd-0000-0000-0000-000000000001';

-- ── 2. Overselling is rejected ───────────────────────────────────────────
-- A NEW payment reference: reusing the first one is idempotent (it returns the
-- existing order) and would not exercise the capacity check.
INSERT INTO public.coa_payments
  (user_id, service_type, amount, payment_ref, status, category)
VALUES
  ('446bd7c1-70d9-4bac-bca6-77e582e86c9d', 'event_ticket', 100, 'audit-ticket-2',
   'confirmed', 'event_ticket');

DO $$
BEGIN
  -- 3 places left, 4 requested, within max_per_order -> must be sold_out.
  PERFORM public.reserve_event_tickets(
    'eeeeeeee-0000-0000-0000-000000000001',
    'dddddddd-0000-0000-0000-000000000001', 4, 'audit-ticket-2');
  INSERT INTO _a VALUES ('oversell_rejected', 'error', 'no error raised', false);
EXCEPTION WHEN others THEN
  INSERT INTO _a VALUES ('oversell_rejected', 'sold_out', SQLERRM,
                         SQLERRM ILIKE '%sold_out%');
END $$;

-- ── 3. Validate (host scans the QR) ───────────────────────────────────────
SET LOCAL request.jwt.claims = '{"sub":"6fbd2f98-3520-480e-b35f-5e1ce39ed4b2","role":"authenticated"}';

DO $$
DECLARE v_code text; v_checked timestamptz;
BEGIN
  SELECT ticket_code INTO v_code FROM public.event_tickets
   WHERE event_id = 'eeeeeeee-0000-0000-0000-000000000001' ORDER BY ticket_code LIMIT 1;

  PERFORM public.validate_event_ticket('eeeeeeee-0000-0000-0000-000000000001', v_code);
  SELECT checked_in_at INTO v_checked FROM public.event_tickets WHERE ticket_code = v_code;
  INSERT INTO _a VALUES ('validate_checks_in', 'checked in', COALESCE(v_checked::text, 'null'),
                         v_checked IS NOT NULL);

  -- Second scan must not change the check-in time (used-once, idempotent).
  PERFORM public.validate_event_ticket('eeeeeeee-0000-0000-0000-000000000001', v_code);
  INSERT INTO _a VALUES ('validate_is_idempotent', v_checked::text,
    (SELECT checked_in_at::text FROM public.event_tickets WHERE ticket_code = v_code),
    (SELECT checked_in_at FROM public.event_tickets WHERE ticket_code = v_code) = v_checked);
END $$;

-- ── 4. Transfer ──────────────────────────────────────────────────────────
SET LOCAL request.jwt.claims = '{"sub":"446bd7c1-70d9-4bac-bca6-77e582e86c9d","role":"authenticated"}';

DO $$
DECLARE v_ticket uuid;
BEGIN
  SELECT id INTO v_ticket FROM public.event_tickets
   WHERE event_id = 'eeeeeeee-0000-0000-0000-000000000001'
     AND owner_id = '446bd7c1-70d9-4bac-bca6-77e582e86c9d'
     AND checked_in_at IS NULL
   ORDER BY ticket_code LIMIT 1;
  PERFORM public.transfer_event_ticket(v_ticket, '68ae4f09-84e1-47dc-84c1-8f6eee58db99');
  -- Transfer RETIRES the original and issues a NEW valid ticket to the
  -- recipient (so the sender can never keep using the old code).
  INSERT INTO _a
  SELECT 'transfer_marks_original', 'transferred', status, status = 'transferred'
    FROM public.event_tickets WHERE id = v_ticket;
  INSERT INTO _a
  SELECT 'transfer_new_ticket', '1', count(*)::text, count(*) = 1
    FROM public.event_tickets
   WHERE event_id = 'eeeeeeee-0000-0000-0000-000000000001'
     AND owner_id = '68ae4f09-84e1-47dc-84c1-8f6eee58db99'
     AND status = 'valid';
END $$;

-- ── 5. Refund (host) ─────────────────────────────────────────────────────
SET LOCAL request.jwt.claims = '{"sub":"6fbd2f98-3520-480e-b35f-5e1ce39ed4b2","role":"authenticated"}';

DO $$
DECLARE v_ticket uuid; v_status text;
BEGIN
  SELECT id INTO v_ticket FROM public.event_tickets
   WHERE event_id = 'eeeeeeee-0000-0000-0000-000000000001'
     AND owner_id = '68ae4f09-84e1-47dc-84c1-8f6eee58db99'
   ORDER BY ticket_code LIMIT 1;
  PERFORM public.refund_event_ticket(v_ticket, 'audit');
  SELECT status INTO v_status FROM public.event_tickets WHERE id = v_ticket;
  INSERT INTO _a VALUES ('refund_marks_ticket', 'refunded', v_status,
                         v_status ILIKE '%refund%');
  INSERT INTO _a
  SELECT 'refund_row_logged', '1', count(*)::text, count(*) >= 1
    FROM public.event_ticket_refunds WHERE ticket_id = v_ticket;
END $$;

-- ── 6. Waitlist ─────────────────────────────────────────────────────────
SET LOCAL request.jwt.claims = '{"sub":"18dbaf98-ff37-4a0d-8fd4-bf3d592c40da","role":"authenticated"}';

SELECT public.join_event_waitlist('eeeeeeee-0000-0000-0000-000000000001',
                                  'dddddddd-0000-0000-0000-000000000001');

INSERT INTO _a
SELECT 'waitlist_row', '1', count(*)::text, count(*) = 1
  FROM public.event_ticket_waitlist
 WHERE event_id = 'eeeeeeee-0000-0000-0000-000000000001';

-- ── 7. Inventory read model ──────────────────────────────────────────────
INSERT INTO _a
SELECT 'inventory_reads', 'ok',
       left(public.get_event_ticket_inventory('eeeeeeee-0000-0000-0000-000000000001')::text, 60),
       public.get_event_ticket_inventory('eeeeeeee-0000-0000-0000-000000000001') IS NOT NULL;

SELECT name, ok, expected, actual FROM _a ORDER BY name;

ROLLBACK;
