# SheIn Connect — End-User Workflow Discrepancies & Flaws

Audit of end-to-end workflows for **Normal Users**, **Administrators**, and **Supabase Backend / RLS**, with fixes applied in Dart (`lib/`) and Supabase migration [`supabase/migrations/20261213_workflow_security_and_sync_fixes.sql`](supabase/migrations/20261213_workflow_security_and_sync_fixes.sql).

> **Deployment Note:** Apply `supabase/migrations/20261213_workflow_security_and_sync_fixes.sql` to your Supabase project (via Supabase Dashboard SQL Editor or `supabase db push` with DB credentials) to enforce the backend RLS, trigger, and atomic RPC hardening. The Flutter client includes graceful fallbacks for pre-migration columns/RPCs where applicable.

---

## 1. Normal User Workflow Issues

### A. Onboarding, Authentication & Account Management
- [x] **NU-01 — Stale Offline Session Fallback Bypasses Deactivation & Breaks Role State** (`lib/services/auth_service.dart`)
  - Removed unvalidated `SharedPreferences` user restoration when no live Supabase session exists; stale cache is cleared on startup and `signedOut`.
- [x] **NU-02 — Registration Collects Gender Then Discards It** (`lib/screens/auth/register_screen.dart`, `lib/services/auth_service.dart`, `lib/models/profile_model.dart`)
  - Gender is now passed in `signUp` metadata, persisted in `profiles.gender`, and mapped onto `ProfileModel` / `UserModel`.
- [x] **NU-03 — Missing Self-Service "Forgot Password" Flow** (`lib/screens/auth/login_screen.dart`, `lib/services/auth_service.dart`)
  - Added `sendPasswordResetEmail()` (supporting email or Malawian phone lookup) and a `"Forgot Password?"` modal on `LoginScreen`.
- [x] **NU-04 — Email-Confirmation Registration Dead-End** (`lib/screens/auth/register_screen.dart`, `lib/screens/browser/product_capture_modal.dart`)
  - Added a clear `"Confirm Your Email"` guidance dialog when email confirmation is pending after registration.
- [x] **NU-05 — Broken Unauthenticated Phone-Login Fallback & Non-Unique Phone Lookup** (`lib/services/auth_service.dart`, `supabase/migrations/20260925_phone_auth_rpc.sql`)
  - Removed the dead unauthenticated `profiles` table query fallback in `AuthService.login` and surfaced a clear message to sign in with email if phone lookup returns no match.

### B. Browsing, Share Intent & Product Capture
- [x] **NU-06 — Shared Shein Links Hidden Behind Pushed Sub-Routes** (`lib/screens/main_navigation_screen.dart`)
  - `_checkPendingSharedLink()` now pops pushed sub-routes (`popUntil((r) => r.isFirst)`) before switching to the Shein Browser tab.
- [x] **NU-07 — Premature 4-Second Auto-Capture Timer** (`lib/screens/browser/browser_screen.dart`)
  - Extended fallback timer to 8s and guarded against capturing while still on `sharejump`/`onelink` redirect URLs.
- [x] **NU-08 — Fake Fallback Prices Shown as "Verified Shein Price (Read Only)"** (`lib/screens/browser/browser_screen.dart`, `lib/screens/browser/product_capture_modal.dart`, `lib/models/cart_item_model.dart`)
  - Added `CartItem.isPriceVerified`; failed extractions default to `$0.00` with `isPriceVerified: false` and unlock the USD price input in `ProductCaptureModal` with validation before adding to cart.

### C. Cart Sync & Exchange Rate Discrepancies
- [x] **NU-09 — Cart Leaks Across Accounts on Logout / User Switch** (`lib/services/cart_service.dart`)
  - Scoped local cart cache by `userId` (`shein_pro_cart_items_<userId>`), cleared legacy shared keys, cleared `_items` on `signedOut`, and treated empty remote `cart_items` as authoritative when online.
- [x] **NU-10 — Cart Quantity, Notes & Deletion Out of Sync With Supabase** (`lib/services/cart_service.dart`, `lib/models/cart_item_model.dart`, `supabase/migrations/20261213_workflow_security_and_sync_fixes.sql`)
  - Added `quantity` and `notes` columns to `public.cart_items`, updated `CartService.addItem()` to store returned DB UUIDs and update quantities in Supabase, wired `updateQuantity()` to Supabase, and guarded `removeItem()` against non-UUID IDs.
- [x] **NU-11 — Hardcoded `1750` Exchange Rate in Capture/Cart vs Live Rate at Checkout** (`lib/services/cart_service.dart`, `lib/screens/cart/cart_screen.dart`, `lib/screens/browser/product_capture_modal.dart`, `lib/screens/dashboard/dashboard_screen.dart`)
  - Capture modal, cart cards, cart summary, WhatsApp export (`SheIn Connect` rebrand), and dashboard cart card now use `activeSession?.exchangeRate` with `1750.0` only as fallback.
- [x] **NU-12 — Dashboard Session Selector Disconnected From Checkout & Broken Status Badge** (`lib/screens/dashboard/dashboard_screen.dart`, `lib/screens/cart/cart_screen.dart`)
  - Selecting an `OPEN` session on `DashboardScreen` syncs `SessionService.setActiveSession`, `CartScreen` offers an open-batch dropdown when multiple `OPEN` sessions exist, and the Dashboard hero status badge uses `status.displayName` with status-appropriate colors.

### D. Checkout, Order Cancellation & Proof of Payment
- [x] **NU-13 — Non-Atomic Order Submission & Null-Session Check Gap** (`lib/services/session_service.dart`, `lib/screens/cart/cart_screen.dart`, `supabase/migrations/20261213_workflow_security_and_sync_fixes.sql`)
  - Added atomic `submit_order` RPC, fixed null-session rejection + `order_items` rollback in fallback mode, and added `_isSubmittingOrder` double-tap protection in `CartScreen`.
- [x] **NU-14 — Customers Can Downgrade `PAID` Orders or Re-Submit Unchanged `REJECTED` Proof** (`lib/screens/orders/my_orders_screen.dart`, `lib/models/session_order_model.dart`, `lib/services/session_service.dart`)
  - Added `canModifyProof` guard hiding proof replacement on `PAID` or locked/closed orders (unless `REJECTED`), removed `"Keep Existing Receipt"` re-submission, required a new image/URL when rejected, and displayed `rejectionReason`.
- [x] **NU-15 — Customers Can Delete Already `PAID` or `VERIFYING` Orders** (`lib/models/session_order_model.dart`, `lib/services/session_service.dart`, `lib/screens/orders/my_orders_screen.dart`)
  - Restricted `canRemove` and `deleteUserOrder()` to `OPEN` sessions with `PENDING_PAYMENT` or `REJECTED` status.
- [x] **NU-16 — Nested `Scaffold` Without Back Button When Opening Shein From Orders** (`lib/screens/orders/my_orders_screen.dart`, `lib/screens/browser/browser_screen.dart`)
  - Pushed `BrowserScreen` directly and added a close/back button when `Navigator.canPop()` is true.
- [x] **NU-17 — Spurious Realtime Notifications on Order Updates** (`lib/services/session_service.dart`, `supabase/migrations/20261213_workflow_security_and_sync_fixes.sql`)
  - Enabled `REPLICA IDENTITY FULL` on `session_orders` and added client-side `_userOrders` status diffing fallback before emitting payment notifications.

---

## 2. Admin Workflow Issues

### A. Navigation, Auth & Session Leakage
- [x] **AD-01 — Duplicate Pushed `AdminDashboardScreen` & Broken Logout State** (`lib/screens/dashboard/dashboard_screen.dart`, `lib/screens/profile/profile_screen.dart`, `lib/screens/admin/admin_dashboard_screen.dart`)
  - Switched to Tab 0 via `onOpenAdminHub` when inside `MainNavigationScreen`, and popped pushed routes on admin logout.
- [x] **AD-02 — Admin Data Remains Cached in Memory After Logout** (`lib/services/session_service.dart`)
  - Cleared `_allOrders`, `_customers`, and `_userOrders` on `signedOut` or user change.
- [x] **AD-03 — Tab Index Shifts When Role Changes** (`lib/screens/main_navigation_screen.dart`)
  - Reset `_currentIndex = 0` when `isAdmin` role state changes.
- [x] **AD-04 — Windows Admin WebView Does Not Isolate Cookies** (`lib/screens/browser/browser_screen.dart`)
  - Added `clearCookies()` and `clearCache()` on Windows WebView2 when switching roles.

### B. Session Management & Overview KPIs
- [x] **AD-05 — Overview KPI `"Active Batch Sessions"` Shows Total Sessions** (`lib/screens/admin/admin_dashboard_screen.dart`, `lib/services/session_service.dart`)
  - Updated KPI to `"Open Batch Sessions"` showing `openSessionsCount / sessions.length`.
- [x] **AD-06 — Create Session Modal Silences Invalid Inputs, Lacks Loading State & Pops on Error** (`lib/screens/admin/admin_dashboard_screen.dart`)
  - Added strict validation, inline error display, loading spinner, and kept modal open on failure.
- [x] **AD-07 — Deleting a Session Silently Cascades & Destroys Paid Orders** (`lib/screens/admin/admin_dashboard_screen.dart`)
  - Added explicit cascade deletion warning with order count, paid count, and MWK total in `_confirmDeleteSession`.
- [x] **AD-08 — Unrestricted Session Status Transitions & Self-Notifications** (`lib/screens/admin/admin_dashboard_screen.dart`, `lib/services/session_service.dart`)
  - Added confirmation dialog when reopening or closing a session, and suppressed self-triggered realtime session banners during admin mutations.

### C. Order Verification & Consolidated Procurement
- [x] **AD-09 — Consolidated Batch List Includes Unverified (`VERIFYING`) Orders** (`lib/services/session_service.dart`, `lib/screens/admin/admin_dashboard_screen.dart`)
  - Restricted `getConsolidatedItemsForSession` strictly to `PaymentStatus.paid`.
- [x] **AD-10 — Consolidated Batch `"Procure on Shein"` Ignores Product URL** (`lib/screens/admin/admin_dashboard_screen.dart`)
  - Passed `initialUrl: item.productUrl` directly to `BrowserScreen`.
- [x] **AD-11 — `Pending Verifications` Count Inflated by Unpaid Orders** (`lib/services/session_service.dart`)
  - Updated `pendingApprovalsCount` to count only `PaymentStatus.verifying`.
- [x] **AD-12 — Orders Tab Lacks Search/Filters, Admin Delete Action, Inline Proof Actions & Flickers Full Screen** (`lib/screens/admin/admin_dashboard_screen.dart`, `lib/services/session_service.dart`)
  - Added search bar, batch session filter, status chips, admin Delete Order action, rejection reason prompt, inline Confirm Paid / Reject buttons in `_showProofPreviewDialog`, and silent background refreshes (`showLoading: false`).
- [x] **AD-13 — Moving Orders Between Sessions Breaks Local Currency Totals** (`lib/screens/admin/admin_dashboard_screen.dart`, `lib/services/session_service.dart`, `supabase/migrations/20261213_workflow_security_and_sync_fixes.sql`)
  - Added `admin_move_order_to_session` RPC (plus client fallback recalculating `order_items.price_local` and `total_cost_local`), and disabled moving orders into `CLOSED` batches.

### D. User Governance & Payment Accounts
- [x] **AD-14 — Modal Validation SnackBars Hidden Behind Bottom Sheets & Missing Saving State** (`lib/screens/admin/admin_dashboard_screen.dart`)
  - Replaced behind-modal SnackBars with inline error messages inside `_showResetUserModal`, `_showEditSessionModal`, and `_showAddEditPaymentDetailModal`, added `isSaving` spinner, and required bank name for Bank Transfer accounts.
- [x] **AD-15 — No Safeguard Against Deactivating/Resetting Other Admins or Last Admin** (`supabase/migrations/20261213_workflow_security_and_sync_fixes.sql`)
  - Hardened `admin_set_user_active` to reject deactivating the last remaining active administrator.
- [x] **AD-16 — Redundant / Mismatched FAB Across Admin Tabs** (`lib/screens/admin/admin_dashboard_screen.dart`)
  - Scoped `"New Session"` FAB to Overview/Sessions tabs and removed duplicate `"Add Account"` header button on Payment Accounts tab.

---

## 3. Backend / Supabase Security & Schema Flaws

- [x] **SEC-01 — Admin Role Escalation via Signup Metadata & Profile Self-Update** (`supabase/migrations/20261213_workflow_security_and_sync_fixes.sql`, `lib/services/auth_service.dart`)
  - `handle_new_user()` forces `role = 'customer'`; `prevent_profile_privilege_escalation` trigger + RLS block non-admin updates to `role`/`is_active`; client no longer grants admin from email substring or `userMetadata['role']`.
- [x] **SEC-02 — Customers Can Forge Order Status (`PAID`), Totals & Delete Locked/Paid Orders via RLS** (`supabase/migrations/20261213_workflow_security_and_sync_fixes.sql`)
  - Tightened `session_orders` and `order_items` RLS + added `guard_user_order_update` trigger and atomic `submit_order` RPC.
- [x] **SEC-03 — Storage `"Payment proofs admin all"` Grants Full Access to All Authenticated Users** (`supabase/migrations/20261213_workflow_security_and_sync_fixes.sql`)
  - Replaced with owner-or-admin UPDATE/DELETE storage policies checking `owner = (select auth.uid()) OR public.is_admin()`.
- [x] **SEC-04 — Deactivated Users Still Pass RLS Until JWT Expires** (`supabase/migrations/20261213_workflow_security_and_sync_fixes.sql`)
  - Added `public.is_active_user()` check across `is_admin()`, `cart_items`, `session_orders`, `order_items`, and storage upload policies.
- [x] **ARCH-01 — Unused Disconnected Riverpod Providers & Outdated Widget Test** (`lib/core/providers/app_providers.dart`, `test/widget_test.dart`, `test/workflow_fixes_test.dart`)
  - Removed disconnected Riverpod service factories in `app_providers.dart`, updated `test/widget_test.dart` for `CONNECT`, and added `test/workflow_fixes_test.dart`.
