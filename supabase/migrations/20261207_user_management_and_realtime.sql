-- SheIn Connect: User Account Management (Deactivate/Reset) & Realtime Notifications
-- Migration: 20261207_user_management_and_realtime.sql

-- 1. Add account activation and tracking fields to public.profiles
ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS is_active BOOLEAN NOT NULL DEFAULT true,
  ADD COLUMN IF NOT EXISTS updated_at TIMESTAMPTZ DEFAULT NOW();

CREATE INDEX IF NOT EXISTS idx_profiles_is_active ON public.profiles(is_active);

-- 2. Sync handle_new_user trigger so email/profile updates always keep updated_at fresh
CREATE OR REPLACE FUNCTION public.handle_new_user()
RETURNS TRIGGER AS $$
BEGIN
  INSERT INTO public.profiles (id, full_name, phone_number, role, email, is_active, updated_at)
  VALUES (
    NEW.id,
    COALESCE(NEW.raw_user_meta_data->>'full_name', 'Customer'),
    COALESCE(NEW.raw_user_meta_data->>'phone_number', ''),
    COALESCE(NEW.raw_user_meta_data->>'role', 'customer'),
    NEW.email,
    true,
    NOW()
  )
  ON CONFLICT (id) DO UPDATE
  SET full_name = EXCLUDED.full_name,
      phone_number = EXCLUDED.phone_number,
      email = COALESCE(EXCLUDED.email, public.profiles.email),
      updated_at = NOW();
  RETURN NEW;
END;
$$ LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, auth;

-- 3. Admin RPC: Deactivate or Reactivate a user account
CREATE OR REPLACE FUNCTION public.admin_set_user_active(
  target_user_id UUID,
  active_status BOOLEAN
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth
AS $$
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Unauthorized: Administrator privileges required.';
  END IF;

  IF target_user_id = auth.uid() THEN
    RAISE EXCEPTION 'Administrators cannot deactivate their own active account.';
  END IF;

  UPDATE public.profiles
  SET is_active = active_status,
      updated_at = NOW()
  WHERE id = target_user_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Target user profile not found.';
  END IF;

  -- Ban/unban at Supabase Auth level as well
  UPDATE auth.users
  SET banned_until = CASE
        WHEN active_status THEN NULL
        ELSE '2099-12-31 23:59:59+00'::timestamptz
      END,
      updated_at = NOW()
  WHERE id = target_user_id;

  -- Revoke active sessions immediately when deactivating
  IF NOT active_status THEN
    DELETE FROM auth.sessions WHERE user_id = target_user_id;
  END IF;
END;
$$;

GRANT EXECUTE ON FUNCTION public.admin_set_user_active(UUID, BOOLEAN) TO authenticated;

-- 4. Admin RPC: Reset user account (reactivate, confirm email, revoke stale sessions, optionally set new password)
CREATE OR REPLACE FUNCTION public.admin_reset_user(
  target_user_id UUID,
  new_password TEXT DEFAULT NULL
)
RETURNS VOID
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, extensions, auth
AS $$
BEGIN
  IF NOT public.is_admin() THEN
    RAISE EXCEPTION 'Unauthorized: Administrator privileges required.';
  END IF;

  UPDATE public.profiles
  SET is_active = true,
      updated_at = NOW()
  WHERE id = target_user_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Target user profile not found.';
  END IF;

  IF new_password IS NOT NULL AND length(trim(new_password)) >= 6 THEN
    UPDATE auth.users
    SET encrypted_password = extensions.crypt(trim(new_password), extensions.gen_salt('bf')),
        email_confirmed_at = COALESCE(email_confirmed_at, NOW()),
        banned_until = NULL,
        updated_at = NOW()
    WHERE id = target_user_id;
  ELSE
    UPDATE auth.users
    SET email_confirmed_at = COALESCE(email_confirmed_at, NOW()),
        banned_until = NULL,
        updated_at = NOW()
    WHERE id = target_user_id;
  END IF;

  -- Force fresh sign-in after reset
  DELETE FROM auth.sessions WHERE user_id = target_user_id;
END;
$$;

GRANT EXECUTE ON FUNCTION public.admin_reset_user(UUID, TEXT) TO authenticated;

-- 5. Enable Supabase Realtime on procurement_sessions and session_orders
DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_publication WHERE pubname = 'supabase_realtime') THEN
    IF NOT EXISTS (
      SELECT 1 FROM pg_publication_tables
      WHERE pubname = 'supabase_realtime'
        AND schemaname = 'public'
        AND tablename = 'procurement_sessions'
    ) THEN
      ALTER PUBLICATION supabase_realtime ADD TABLE public.procurement_sessions;
    END IF;

    IF NOT EXISTS (
      SELECT 1 FROM pg_publication_tables
      WHERE pubname = 'supabase_realtime'
        AND schemaname = 'public'
        AND tablename = 'session_orders'
    ) THEN
      ALTER PUBLICATION supabase_realtime ADD TABLE public.session_orders;
    END IF;
  END IF;
END $$;
