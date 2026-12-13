-- SheIn Connect: Public Platform Stats RPC & Unauthenticated Session Read
-- Allows visitors (before login) to view live session counts, registered user counts,
-- and active procurement batch details to encourage registration.

-- 1. Allow unauthenticated (anon) visitors to view public procurement session metadata
DROP POLICY IF EXISTS "Sessions read authenticated" ON public.procurement_sessions;
DROP POLICY IF EXISTS "Sessions read public" ON public.procurement_sessions;
CREATE POLICY "Sessions read public" ON public.procurement_sessions
  FOR SELECT TO anon, authenticated USING (true);

-- 2. Privacy-safe aggregate platform stats RPC (no PII returned)
CREATE OR REPLACE FUNCTION public.get_public_platform_stats()
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_total_users INT := 0;
  v_total_sessions INT := 0;
  v_open_sessions INT := 0;
  v_total_orders INT := 0;
BEGIN
  SELECT COUNT(*) INTO v_total_users
  FROM public.profiles
  WHERE is_active = true;

  SELECT COUNT(*) INTO v_total_sessions
  FROM public.procurement_sessions;

  SELECT COUNT(*) INTO v_open_sessions
  FROM public.procurement_sessions
  WHERE status = 'OPEN';

  SELECT COUNT(*) INTO v_total_orders
  FROM public.session_orders;

  RETURN jsonb_build_object(
    'total_users', v_total_users,
    'total_sessions', v_total_sessions,
    'open_sessions', v_open_sessions,
    'total_orders', v_total_orders
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.get_public_platform_stats() TO anon, authenticated;
