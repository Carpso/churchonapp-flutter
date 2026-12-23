-- ============================================================================
-- 20261333_kyc_status_request_guard.sql
--
-- 20261326 guarded the verification columns so a member cannot verify
-- themselves. It also froze `kyc_status` completely - but submitting KYC
-- documents legitimately sets `kyc_status = 'pending'` (KycService), so the
-- guard would have silently reverted every KYC submission and the review
-- queue would never see it.
--
-- A member may therefore only ASK for review ('pending'); the terminal states
-- ('verified' / 'rejected') stay staff-only, together with is_verified.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.guard_profile_verification()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF auth.uid() IS NOT NULL
     AND COALESCE(current_setting('role', true), '') <> 'service_role'
     AND NOT public.is_platform_staff()
  THEN
    -- The member may request a review, never conclude one.
    IF NEW.kyc_status IS DISTINCT FROM OLD.kyc_status
       AND NEW.kyc_status <> 'pending' THEN
      NEW.kyc_status := OLD.kyc_status;
    END IF;
    NEW.is_verified := OLD.is_verified;
    NEW.verified_at := OLD.verified_at;
    NEW.verified_by := OLD.verified_by;
    NEW.seller_verified := OLD.seller_verified;
    NEW.seller_verified_at := OLD.seller_verified_at;
    NEW.seller_verified_by := OLD.seller_verified_by;
  END IF;
  RETURN NEW;
END;
$$;
