-- COA-team toggles for optional Lenco channels (default OFF).
-- The COA team flips these from Subscription Pricing (admin UI); the app
-- reads them via RemoteConfig.getBool(key, false).
--   card_collection_enabled   - gates the Card option in the payment gateway
--                               (existing lipila-card-collect path)
--   bank_disbursement_enabled - reserved for bank-account disbursement rails
--                               (no bank payout code exists yet; settlement
--                               recipients are mobile-money numbers today)
--   bill_payment_enabled      - reserved for a future bill-payment feature
--                               (placement decided by product owner)
-- Idempotent: safe to re-run.

INSERT INTO public.platform_settings (key, value) VALUES
  ('card_collection_enabled', 'false'),
  ('bank_disbursement_enabled', 'false'),
  ('bill_payment_enabled', 'false')
ON CONFLICT (key) DO NOTHING;
