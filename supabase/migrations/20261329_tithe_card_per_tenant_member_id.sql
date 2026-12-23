-- ============================================================================
-- 20261329_tithe_card_per_tenant_member_id.sql
--
-- `tithe_cards.member_id` was GLOBALLY unique (`tithe_cards_member_id_key`),
-- while a member code (COA-ZM-MEM-…) identifies a PERSON, and the table is
-- per (tenant_id, user_id). So once a member had a tithe card at their church,
-- any second card (another branch, or the bookshop workspace) failed with a
-- unique violation - which the app surfaced as the generic "Tithe Card Not
-- Ready" state.
--
-- The card number is only meaningful inside its church, so the uniqueness is
-- now per tenant.
-- ============================================================================

ALTER TABLE public.tithe_cards
  DROP CONSTRAINT IF EXISTS tithe_cards_member_id_key;

CREATE UNIQUE INDEX IF NOT EXISTS ux_tithe_cards_tenant_member
  ON public.tithe_cards (tenant_id, member_id);

COMMENT ON INDEX public.ux_tithe_cards_tenant_member IS
  'A member code is unique per church, not platform-wide (a person may hold a card at more than one tenant).';
