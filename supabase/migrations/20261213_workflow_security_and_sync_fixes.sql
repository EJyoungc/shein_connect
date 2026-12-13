-- SheIn Connect: Comprehensive Workflow, Security, RLS, and Sync Fixes
-- Migration: 20261213_workflow_security_and_sync_fixes.sql

-- =============================================================================
-- 1. PROFILES: Gender storage, trigger hardening, and privilege escalation protection
-- =============================================================================
ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS gender TEXT;

-- Helper: check active admin (verifies both role='admin' and is_active=true)
CREATE OR REPLACE FUNCTION public.is_admin()
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  RETURN COALESCE(
    (SELECT (role = 'admin' AND is_active = true) FROM public.profiles WHERE id = (select auth.uid())),
    false
  );
END;
$$;

-- Helper: check active authenticated user
CREATE OR REPLACE FUNCTION public.is_active_user()
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  RETURN COALESCE(
    (SELECT is_active FROM public.profiles WHERE id = (select auth.uid())),
    false
  );
END;
$$;

-- Harden handle_new_user(): never trust raw_user_meta_data->>'role'; always assign 'customer'
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth
AS $$
BEGIN
  INSERT INTO public.profiles (id, full_name, phone_number, gender, role, email, is_active, updated_at)
  VALUES (
    NEW.id,
    COALESCE(NULLIF(trim(NEW.raw_user_meta_data->>'full_name'), ''), 'Customer'),
    COALESCE(trim(NEW.raw_user_meta_data->>'phone_number'), ''),
    NULLIF(trim(NEW.raw_user_meta_data->>'gender'), ''),
    'customer',
    NEW.email,
    true,
    NOW()
  )
  ON CONFLICT (id) DO UPDATE
  SET full_name = COALESCE(NULLIF(EXCLUDED.full_name, ''), public.profiles.full_name),
      phone_number = COALESCE(NULLIF(EXCLUDED.phone_number, ''), public.profiles.phone_number),
      gender = COALESCE(EXCLUDED.gender, public.profiles.gender),
      email = COALESCE(EXCLUDED.email, public.profiles.email),
      updated_at = NOW();
  RETURN NEW;
END;
$$;

-- Trigger preventing non-admins from changing role or is_active on profiles
CREATE OR REPLACE FUNCTION public.prevent_profile_privilege_escalation()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF (select auth.uid()) IS NOT NULL AND NOT public.is_admin() THEN
    IF NEW.role IS DISTINCT FROM OLD.role THEN
      RAISE EXCEPTION 'Unauthorized: Only administrators can change user roles.';
    END IF;
    IF NEW.is_active IS DISTINCT FROM OLD.is_active THEN
      RAISE EXCEPTION 'Unauthorized: Only administrators can change account activation status.';
    END IF;
  END IF;
  NEW.updated_at := NOW();
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_prevent_profile_privilege_escalation ON public.profiles;
CREATE TRIGGER trg_prevent_profile_privilege_escalation
  BEFORE UPDATE ON public.profiles
  FOR EACH ROW EXECUTE FUNCTION public.prevent_profile_privilege_escalation();

-- Replace broad "Profile self or admin" policy with explicit per-operation policies
DROP POLICY IF EXISTS "Profile self or admin" ON public.profiles;
DROP POLICY IF EXISTS "Profile insert on signup" ON public.profiles;
DROP POLICY IF EXISTS "Profiles select self or admin" ON public.profiles;
DROP POLICY IF EXISTS "Profiles insert self customer" ON public.profiles;
DROP POLICY IF EXISTS "Profiles update self or admin" ON public.profiles;

CREATE POLICY "Profiles select self or admin" ON public.profiles
  FOR SELECT TO authenticated
  USING ((select auth.uid()) = id OR public.is_admin());

CREATE POLICY "Profiles insert self customer" ON public.profiles
  FOR INSERT TO authenticated
  WITH CHECK ((select auth.uid()) = id AND role = 'customer' AND is_active = true);

CREATE POLICY "Profiles update self or admin" ON public.profiles
  FOR UPDATE TO authenticated
  USING ((select auth.uid()) = id OR public.is_admin())
  WITH CHECK ((select auth.uid()) = id OR public.is_admin());

-- =============================================================================
-- 2. CART ITEMS: Add quantity & notes columns + enforce active user RLS
-- =============================================================================
ALTER TABLE public.cart_items
  ADD COLUMN IF NOT EXISTS quantity INT NOT NULL DEFAULT 1,
  ADD COLUMN IF NOT EXISTS notes TEXT;

DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'cart_items_quantity_positive'
  ) THEN
    ALTER TABLE public.cart_items
      ADD CONSTRAINT cart_items_quantity_positive CHECK (quantity > 0);
  END IF;
END $$;

DROP POLICY IF EXISTS "Cart self access" ON public.cart_items;
CREATE POLICY "Cart self access" ON public.cart_items
  FOR ALL TO authenticated
  USING ((select auth.uid()) = user_id AND public.is_active_user())
  WITH CHECK ((select auth.uid()) = user_id AND public.is_active_user());

-- =============================================================================
-- 3. SESSION ORDERS & ORDER ITEMS: Rejection reason, Realtime REPLICA IDENTITY FULL, RLS & triggers
-- =============================================================================
ALTER TABLE public.session_orders
  ADD COLUMN IF NOT EXISTS rejection_reason TEXT;

-- Ensure Realtime UPDATE payloads populate oldRecord.payment_status
ALTER TABLE public.session_orders REPLICA IDENTITY FULL;

-- Guard non-admin updates on session_orders so customers can only update proof_of_payment_url
-- (and transition status to VERIFYING when not already PAID)
CREATE OR REPLACE FUNCTION public.guard_user_order_update()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  IF (select auth.uid()) IS NOT NULL AND NOT public.is_admin() THEN
    IF OLD.payment_status = 'PAID' THEN
      RAISE EXCEPTION 'Confirmed paid orders cannot be modified by customers.';
    END IF;
    IF NEW.user_id IS DISTINCT FROM OLD.user_id
       OR NEW.session_id IS DISTINCT FROM OLD.session_id
       OR NEW.total_cost_local IS DISTINCT FROM OLD.total_cost_local
       OR NEW.rejection_reason IS DISTINCT FROM OLD.rejection_reason THEN
      RAISE EXCEPTION 'Unauthorized: Customers cannot alter order totals, ownership, or session.';
    END IF;
    IF NEW.payment_status NOT IN ('PENDING_PAYMENT', 'VERIFYING') THEN
      RAISE EXCEPTION 'Unauthorized: Customers cannot set payment status to %.', NEW.payment_status;
    END IF;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_guard_user_order_update ON public.session_orders;
CREATE TRIGGER trg_guard_user_order_update
  BEFORE UPDATE ON public.session_orders
  FOR EACH ROW EXECUTE FUNCTION public.guard_user_order_update();

-- Replace session_orders RLS policies
DROP POLICY IF EXISTS "Orders user read/admin all" ON public.session_orders;
DROP POLICY IF EXISTS "Orders user create" ON public.session_orders;
DROP POLICY IF EXISTS "Orders admin update" ON public.session_orders;
DROP POLICY IF EXISTS "Orders user update own proof" ON public.session_orders;
DROP POLICY IF EXISTS "Orders user or admin delete" ON public.session_orders;

CREATE POLICY "Orders user read/admin all" ON public.session_orders
  FOR SELECT TO authenticated
  USING (
    ((select auth.uid()) = user_id AND public.is_active_user())
    OR public.is_admin()
  );

CREATE POLICY "Orders user create" ON public.session_orders
  FOR INSERT TO authenticated
  WITH CHECK (
    (select auth.uid()) = user_id
    AND public.is_active_user()
    AND payment_status = 'PENDING_PAYMENT'
    AND EXISTS (
      SELECT 1 FROM public.procurement_sessions ps
      WHERE ps.id = session_id AND ps.status = 'OPEN'
    )
  );

CREATE POLICY "Orders user update own proof" ON public.session_orders
  FOR UPDATE TO authenticated
  USING (
    (select auth.uid()) = user_id
    AND public.is_active_user()
    AND payment_status IN ('PENDING_PAYMENT', 'VERIFYING', 'REJECTED')
  )
  WITH CHECK (
    (select auth.uid()) = user_id
    AND public.is_active_user()
    AND payment_status IN ('PENDING_PAYMENT', 'VERIFYING')
  );

CREATE POLICY "Orders admin update" ON public.session_orders
  FOR UPDATE TO authenticated
  USING (public.is_admin())
  WITH CHECK (public.is_admin());

CREATE POLICY "Orders user or admin delete" ON public.session_orders
  FOR DELETE TO authenticated
  USING (
    public.is_admin()
    OR (
      (select auth.uid()) = user_id
      AND public.is_active_user()
      AND payment_status IN ('PENDING_PAYMENT', 'REJECTED')
      AND EXISTS (
        SELECT 1 FROM public.procurement_sessions ps
        WHERE ps.id = session_id AND ps.status = 'OPEN'
      )
    )
  );

-- Replace order_items RLS policies
DROP POLICY IF EXISTS "Order items read own or admin" ON public.order_items;
DROP POLICY IF EXISTS "Order items insert own order" ON public.order_items;
DROP POLICY IF EXISTS "Order items user or admin delete" ON public.order_items;

CREATE POLICY "Order items read own or admin" ON public.order_items
  FOR SELECT TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.session_orders so
      WHERE so.id = order_items.order_id
        AND ((so.user_id = (select auth.uid()) AND public.is_active_user()) OR public.is_admin())
    )
  );

CREATE POLICY "Order items insert own order" ON public.order_items
  FOR INSERT TO authenticated
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM public.session_orders so
      WHERE so.id = order_items.order_id
        AND so.user_id = (select auth.uid())
        AND so.payment_status = 'PENDING_PAYMENT'
        AND public.is_active_user()
    )
  );

CREATE POLICY "Order items user or admin delete" ON public.order_items
  FOR DELETE TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.session_orders so
      WHERE so.id = order_items.order_id
        AND (
          public.is_admin()
          OR (
            so.user_id = (select auth.uid())
            AND public.is_active_user()
            AND so.payment_status IN ('PENDING_PAYMENT', 'REJECTED')
            AND EXISTS (
              SELECT 1 FROM public.procurement_sessions ps
              WHERE ps.id = so.session_id AND ps.status = 'OPEN'
            )
          )
        )
    )
  );

-- =============================================================================
-- 4. PROCUREMENT SESSIONS: Ensure admin modify policy uses WITH CHECK
-- =============================================================================
DROP POLICY IF EXISTS "Sessions admin modify" ON public.procurement_sessions;
CREATE POLICY "Sessions admin modify" ON public.procurement_sessions
  FOR ALL TO authenticated
  USING (public.is_admin())
  WITH CHECK (public.is_admin());

-- =============================================================================
-- 5. STORAGE RLS FIX FOR payment_proofs BUCKET
-- =============================================================================
DROP POLICY IF EXISTS "Payment proofs authenticated upload" ON storage.objects;
DROP POLICY IF EXISTS "Payment proofs public read" ON storage.objects;
DROP POLICY IF EXISTS "Payment proofs admin all" ON storage.objects;
DROP POLICY IF EXISTS "Payment proofs authenticated update" ON storage.objects;
DROP POLICY IF EXISTS "Payment proofs admin delete" ON storage.objects;

CREATE POLICY "Payment proofs authenticated upload" ON storage.objects
  FOR INSERT TO authenticated
  WITH CHECK (
    bucket_id = 'payment_proofs'
    AND public.is_active_user()
  );

CREATE POLICY "Payment proofs public read" ON storage.objects
  FOR SELECT
  USING (bucket_id = 'payment_proofs');

CREATE POLICY "Payment proofs owner or admin update" ON storage.objects
  FOR UPDATE TO authenticated
  USING (
    bucket_id = 'payment_proofs'
    AND (owner = (select auth.uid()) OR public.is_admin())
  )
  WITH CHECK (
    bucket_id = 'payment_proofs'
    AND (owner = (select auth.uid()) OR public.is_admin())
  );

CREATE POLICY "Payment proofs owner or admin delete" ON storage.objects
  FOR DELETE TO authenticated
  USING (
    bucket_id = 'payment_proofs'
    AND (owner = (select auth.uid()) OR public.is_admin())
  );

-- =============================================================================
-- 6. ATOMIC ORDER SUBMISSION & SESSION MOVE RPCs + ADMIN SAFEGUARDS
-- =============================================================================
CREATE OR REPLACE FUNCTION public.submit_order(
  p_session_id UUID,
  p_items JSONB
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_user_id UUID := (select auth.uid());
  v_session public.procurement_sessions%ROWTYPE;
  v_order_id UUID;
  v_total_local NUMERIC(12,2) := 0;
  v_item JSONB;
  v_price_usd NUMERIC(10,2);
  v_price_local NUMERIC(10,2);
  v_qty INT;
BEGIN
  IF v_user_id IS NULL THEN
    RAISE EXCEPTION 'Authentication required to submit an order.';
  END IF;

  IF NOT public.is_active_user() THEN
    RAISE EXCEPTION 'Your account is deactivated. Please contact support.';
  END IF;

  IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
    RAISE EXCEPTION 'Cart is empty. Add products before submitting.';
  END IF;

  SELECT * INTO v_session
  FROM public.procurement_sessions
  WHERE id = p_session_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Selected procurement session no longer exists.';
  END IF;

  IF v_session.status <> 'OPEN' THEN
    RAISE EXCEPTION 'Cannot place order: this procurement session is locked or closed.';
  END IF;

  -- Calculate authoritative server-side total using the session exchange rate
  FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
  LOOP
    v_price_usd := GREATEST(COALESCE((v_item->>'price_usd')::NUMERIC, 0), 0);
    v_qty := GREATEST(COALESCE((v_item->>'quantity')::INT, 1), 1);
    v_price_local := ROUND(v_price_usd * v_session.exchange_rate, 2);
    v_total_local := v_total_local + (v_price_local * v_qty);
  END LOOP;

  INSERT INTO public.session_orders (session_id, user_id, total_cost_local, payment_status)
  VALUES (p_session_id, v_user_id, v_total_local, 'PENDING_PAYMENT')
  RETURNING id INTO v_order_id;

  FOR v_item IN SELECT * FROM jsonb_array_elements(p_items)
  LOOP
    v_price_usd := GREATEST(COALESCE((v_item->>'price_usd')::NUMERIC, 0), 0);
    v_qty := GREATEST(COALESCE((v_item->>'quantity')::INT, 1), 1);
    v_price_local := ROUND(v_price_usd * v_session.exchange_rate, 2);

    INSERT INTO public.order_items (
      order_id,
      product_name,
      product_url,
      image_url,
      price_usd,
      price_local,
      quantity,
      selected_option
    ) VALUES (
      v_order_id,
      COALESCE(NULLIF(v_item->>'product_name', ''), 'Shein Item'),
      COALESCE(v_item->>'product_url', ''),
      COALESCE(v_item->>'image_url', ''),
      v_price_usd,
      v_price_local,
      v_qty,
      COALESCE(v_item->>'selected_option', '')
    );
  END LOOP;

  DELETE FROM public.cart_items WHERE user_id = v_user_id;

  RETURN jsonb_build_object(
    'order_id', v_order_id,
    'total_cost_local', v_total_local,
    'exchange_rate', v_session.exchange_rate
  );
END;
$$;

GRANT EXECUTE ON FUNCTION public.submit_order(UUID, JSONB) TO authenticated;

-- Atomic Admin RPC to move an order to another session and recalculate MWK totals
CREATE OR REPLACE FUNCTION public.admin_move_order_to_session(
  p_order_id UUID,
  p_target_session_id UUID
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_target_session public.procurement_sessions%ROWTYPE;
  v_new_total NUMERIC(12,2) := 0;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Unauthorized: Administrator privileges required.';
  END IF;

  SELECT * INTO v_target_session
  FROM public.procurement_sessions
  WHERE id = p_target_session_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Target procurement session not found.';
  END IF;

  UPDATE public.order_items
  SET price_local = ROUND(price_usd * v_target_session.exchange_rate, 2)
  WHERE order_id = p_order_id;

  SELECT COALESCE(SUM(price_local * quantity), 0)
  INTO v_new_total
  FROM public.order_items
  WHERE order_id = p_order_id;

  UPDATE public.session_orders
  SET session_id = p_target_session_id,
      total_cost_local = v_new_total
  WHERE id = p_order_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Order not found.';
  END IF;
END;
$$;

GRANT EXECUTE ON FUNCTION public.admin_move_order_to_session(UUID, UUID) TO authenticated;

-- Protect against deactivating the last active admin
CREATE OR REPLACE FUNCTION public.admin_set_user_active(
  target_user_id UUID,
  active_status BOOLEAN
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth
AS $$
DECLARE
  v_target_role TEXT;
  v_other_active_admins INT;
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Unauthorized: Administrator privileges required.';
  END IF;

  IF target_user_id = (select auth.uid()) THEN
    RAISE EXCEPTION 'Administrators cannot deactivate their own active account.';
  END IF;

  SELECT role INTO v_target_role
  FROM public.profiles
  WHERE id = target_user_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Target user profile not found.';
  END IF;

  IF NOT active_status AND v_target_role = 'admin' THEN
    SELECT COUNT(*) INTO v_other_active_admins
    FROM public.profiles
    WHERE role = 'admin' AND is_active = true AND id <> target_user_id;

    IF v_other_active_admins = 0 THEN
      RAISE EXCEPTION 'Cannot deactivate the last remaining active administrator.';
    END IF;
  END IF;

  UPDATE public.profiles
  SET is_active = active_status,
      updated_at = NOW()
  WHERE id = target_user_id;

  UPDATE auth.users
  SET banned_until = CASE
        WHEN active_status THEN NULL
        ELSE '2099-12-31 23:59:59+00'::timestamptz
      END,
      updated_at = NOW()
  WHERE id = target_user_id;

  IF NOT active_status THEN
    DELETE FROM auth.sessions WHERE user_id = target_user_id;
  END IF;
END;
$$;
