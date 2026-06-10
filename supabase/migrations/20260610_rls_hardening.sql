-- ============================================================================
-- BOWLSTRACK RLS HARDENING
-- Applied: 2026-06-10
-- Project: ckgppsxswmpzrngzpacv (afon-analytics)
--
-- Closes three privilege-escalation paths left open by the original
-- multi-tenancy migration (20260318_multi_tenancy.sql):
--
--   1. A user could UPDATE their own users.org_id to any organisation UUID
--      and thereby join — and read/write — another club's data.
--   2. Any org member (not just owners) could UPDATE organisations, and
--      organisations.plan was unprotected, so a free user could self-upgrade
--      to 'elite' with a single UPDATE.
--   3. create_organisation_for_customer() is SECURITY DEFINER but executable
--      by PUBLIC, so any caller could mint themselves an elite org.
--
-- Tier/plan changes are driven exclusively by the Stripe webhook, which runs
-- with the service_role key. All guards below exempt service_role so billing
-- automation and the data loader continue to work.
-- ============================================================================

-- ── 1. Pin search_path on existing SECURITY DEFINER functions ───────────────
-- Prevents search_path-injection against definer-rights functions.
ALTER FUNCTION public.user_org_id() SET search_path = public;
ALTER FUNCTION public.set_org_id() SET search_path = public;
ALTER FUNCTION public.create_organisation_for_customer(TEXT, TEXT, TEXT, UUID, TEXT, TEXT, TEXT)
  SET search_path = public;

-- ── 2. Helper: is the current user an owner/admin of their org? ─────────────
CREATE OR REPLACE FUNCTION public.user_is_org_owner()
RETURNS BOOLEAN
LANGUAGE sql STABLE SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1 FROM public.users
    WHERE id = auth.uid() AND org_role IN ('owner', 'admin')
  )
$$;

-- ── 3. Lock down create_organisation_for_customer to service_role only ──────
REVOKE ALL ON FUNCTION public.create_organisation_for_customer(TEXT, TEXT, TEXT, UUID, TEXT, TEXT, TEXT) FROM PUBLIC;
REVOKE ALL ON FUNCTION public.create_organisation_for_customer(TEXT, TEXT, TEXT, UUID, TEXT, TEXT, TEXT) FROM anon;
REVOKE ALL ON FUNCTION public.create_organisation_for_customer(TEXT, TEXT, TEXT, UUID, TEXT, TEXT, TEXT) FROM authenticated;
GRANT EXECUTE ON FUNCTION public.create_organisation_for_customer(TEXT, TEXT, TEXT, UUID, TEXT, TEXT, TEXT) TO service_role;

-- ── 4. Prevent users from changing their own org_id / org_role ──────────────
-- RLS WITH CHECK cannot compare to the OLD row, so a trigger enforces this.
-- service_role (Stripe webhook, admin tooling) is exempt.
CREATE OR REPLACE FUNCTION public.prevent_user_privilege_escalation()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF auth.role() IS DISTINCT FROM 'service_role' THEN
    NEW.org_id   := OLD.org_id;
    NEW.org_role := OLD.org_role;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS prevent_user_escalation ON public.users;
CREATE TRIGGER prevent_user_escalation
  BEFORE UPDATE ON public.users
  FOR EACH ROW EXECUTE FUNCTION public.prevent_user_privilege_escalation();

-- Replace the over-broad "FOR ALL" self policy with read + update only.
-- (The public.users row is created server-side at signup, never by the client,
--  so clients need neither INSERT nor DELETE here.)
DROP POLICY IF EXISTS "users can manage own record" ON public.users;
CREATE POLICY "users can read own record" ON public.users
  FOR SELECT USING (id = auth.uid());
CREATE POLICY "users can update own profile" ON public.users
  FOR UPDATE USING (id = auth.uid()) WITH CHECK (id = auth.uid());

-- ── 5. Protect organisations.plan and restrict updates to owners ────────────
CREATE OR REPLACE FUNCTION public.prevent_org_plan_escalation()
RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF auth.role() IS DISTINCT FROM 'service_role' THEN
    -- plan and Stripe linkage are billing-controlled; never client-editable.
    NEW.plan               := OLD.plan;
    NEW.stripe_customer_id := OLD.stripe_customer_id;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS prevent_org_plan_escalation ON public.organisations;
CREATE TRIGGER prevent_org_plan_escalation
  BEFORE UPDATE ON public.organisations
  FOR EACH ROW EXECUTE FUNCTION public.prevent_org_plan_escalation();

-- Only owners/admins may update org settings (name, settings JSON, etc.).
DROP POLICY IF EXISTS "org owners can update own org" ON public.organisations;
CREATE POLICY "org owners can update own org" ON public.organisations
  FOR UPDATE
  USING (id = public.user_org_id() AND public.user_is_org_owner())
  WITH CHECK (id = public.user_org_id());
