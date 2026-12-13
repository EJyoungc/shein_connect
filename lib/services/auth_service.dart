import 'dart:async';
import 'dart:convert';
import 'package:app_links/app_links.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../core/constants/app_config.dart';
import '../core/errors/app_logger.dart';
import '../core/services/supabase_service.dart';
import '../models/profile_model.dart';
import '../models/user_model.dart';
import '../screens/main_navigation_screen.dart';
import '../utils/validators.dart';
import 'notification_service.dart';

/// Authentication service operating directly against Supabase Auth and public.profiles.
/// Strictly uses live Supabase backend with no local mock scopes or hardcoded credentials.
class AuthService extends ChangeNotifier {
  static const String _currentUserKey = 'shein_pro_current_user';

  UserModel? _currentUser;
  ProfileModel? _currentProfile;
  bool _isLoading = true;
  bool _isManualLoginInProgress = false;
  bool _pendingVerificationCallback = false;
  StreamSubscription<Uri>? _authDeepLinkSub;

  UserModel? get currentUser => _currentUser;
  ProfileModel? get currentProfile => _currentProfile;
  bool get isGuest => _currentUser?.id.startsWith('guest_') ?? false;
  bool get isAuthenticated => _currentUser != null && !isGuest;
  bool get isLoggedIn => isAuthenticated;
  bool get isLoading => _isLoading;
  bool get isAdmin => _currentProfile?.isAdmin ?? false;

  AuthService() {
    _init();
  }

  Future<void> _init() async {
    final prefs = await SharedPreferences.getInstance();

    // Listen to deep-link auth verification callbacks (sheinproc://login-callback)
    _listenForAuthDeepLinks();

    // 1. Check if Supabase session is active
    if (AppConfig.isSupabaseConfigured) {
      final supaClient = SupabaseService.clientOrNull;
      final session = supaClient?.auth.currentSession;
      if (session != null && supaClient?.auth.currentUser != null) {
        final allowed = await _fetchAndSyncSupabaseProfile(supaClient!.auth.currentUser!);
        if (!allowed) {
          await logout();
        }
      }

      // Listen for incoming auth state changes (e.g. from deep link verification or email change)
      supaClient?.auth.onAuthStateChange.listen((data) async {
        final AuthChangeEvent event = data.event;
        final Session? newSession = data.session;

        if ((event == AuthChangeEvent.signedIn ||
                event == AuthChangeEvent.userUpdated ||
                event == AuthChangeEvent.tokenRefreshed) &&
            newSession?.user != null) {
          final wasLoggedIn = _currentUser != null && !isGuest;
          final allowed = await _fetchAndSyncSupabaseProfile(newSession!.user);

          if (!allowed) {
            await logout();
            await NotificationService.instance.showNotification(
              title: 'Account Deactivated',
              body: 'Your account has been deactivated by an administrator.',
              isError: true,
              showPhoneAlert: false,
            );
            return;
          }

          if (event == AuthChangeEvent.userUpdated) {
            await NotificationService.instance.showNotification(
              title: 'Verification Successful!',
              body: 'Your email verification and account update succeeded.',
              isSuccess: true,
            );
          } else if (event == AuthChangeEvent.signedIn &&
              (_pendingVerificationCallback || (!wasLoggedIn && !_isManualLoginInProgress))) {
            _pendingVerificationCallback = false;
            _navigateToHomeAfterVerification();
            await NotificationService.instance.showNotification(
              title: 'Verification Successful!',
              body: 'Your email has been verified. Welcome to SheIn Connect!',
              isSuccess: true,
            );
          }
        } else if (event == AuthChangeEvent.signedOut) {
          await prefs.remove(_currentUserKey);
          _currentUser = null;
          _currentProfile = null;
          notifyListeners();
        }
      });
    }

    // 2. Clean up any stale cached user if no live Supabase session exists
    if (_currentUser == null) {
      await prefs.remove(_currentUserKey);
    }

    _isLoading = false;
    notifyListeners();
  }

  void _listenForAuthDeepLinks() {
    try {
      final appLinks = AppLinks();
      appLinks.getInitialLink().then((uri) {
        if (uri != null) _inspectAuthCallbackUri(uri);
      }).catchError((_) {});

      _authDeepLinkSub = appLinks.uriLinkStream.listen((uri) {
        _inspectAuthCallbackUri(uri);
      }, onError: (e) {
        AppLogger.warning('Auth deep link stream error: $e', 'AuthService');
      });
    } catch (e) {
      AppLogger.warning('Auth deep link setup notice: $e', 'AuthService');
    }
  }

  void _inspectAuthCallbackUri(Uri uri) {
    if (uri.scheme != 'sheinproc') return;

    final errorDesc = uri.queryParameters['error_description'] ?? uri.queryParameters['error'];
    if (errorDesc != null && errorDesc.isNotEmpty) {
      NotificationService.instance.showNotification(
        title: 'Verification Failed',
        body: errorDesc.replaceAll('+', ' '),
        isError: true,
      );
      return;
    }

    _pendingVerificationCallback = true;
    // If Supabase already created a session by the time the link opened, emit success immediately
    final supa = SupabaseService.clientOrNull;
    if (supa?.auth.currentSession != null && supa?.auth.currentUser != null) {
      _pendingVerificationCallback = false;
      _fetchAndSyncSupabaseProfile(supa!.auth.currentUser!).then((allowed) {
        if (allowed) {
          NotificationService.instance.showNotification(
            title: 'Verification Successful!',
            body: 'Your email has been verified. Welcome to SheIn Connect!',
            isSuccess: true,
          );
          _navigateToHomeAfterVerification();
        }
      });
    }
  }

  void _navigateToHomeAfterVerification() {
    final nav = NotificationService.instance.navigatorKey.currentState;
    if (nav == null) return;
    nav.pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const MainNavigationScreen()),
      (route) => false,
    );
  }

  /// Register user directly with Supabase Auth + public.profiles
  Future<({bool success, String message})> register(UserModel newUser) async {
    if (!AppConfig.isSupabaseConfigured) {
      return (success: false, message: 'Supabase authentication service is not configured.');
    }

    final cleanMobile = Validators.cleanMalawianNumber(newUser.mobile);
    final cleanEmail = newUser.email.trim().toLowerCase();

    try {
      final supaClient = SupabaseService.client;
      final response = await supaClient.auth.signUp(
        email: cleanEmail,
        password: newUser.password ?? '',
        emailRedirectTo: 'sheinproc://login-callback',
        data: {
          'full_name': newUser.fullName.trim(),
          'phone_number': cleanMobile,
          'gender': newUser.gender.trim(),
        },
      );

      final user = response.user;
      if (user != null) {
        // Upsert public.profiles directly only when an authenticated session is active
        if (response.session != null) {
          try {
            await supaClient.from('profiles').upsert({
              'id': user.id,
              'full_name': newUser.fullName.trim(),
              'phone_number': cleanMobile,
              'gender': newUser.gender.trim(),
              'role': 'customer',
              'email': cleanEmail,
              'is_active': true,
            });
          } catch (e) {
            try {
              await supaClient.from('profiles').upsert({
                'id': user.id,
                'full_name': newUser.fullName.trim(),
                'phone_number': cleanMobile,
                'role': 'customer',
                'email': cleanEmail,
                'is_active': true,
              });
            } catch (err) {
              AppLogger.warning('Direct profiles insert notice: $err', 'AuthService');
            }
          }
        }

        if (response.session != null) {
          await _fetchAndSyncSupabaseProfile(user);
          return (success: true, message: 'Registration successful! Welcome to SheIn Connect.');
        } else {
          return (success: true, message: 'Registration successful! Please check your email to confirm your account.');
        }
      }

      return (success: false, message: 'Registration failed. No user was returned by Supabase.');
    } on AuthException catch (e) {
      AppLogger.warning('Supabase sign-up error: ${e.message}', 'AuthService');
      return (success: false, message: e.message);
    } catch (e) {
      AppLogger.error('Supabase sign-up exception', e, null, 'AuthService');
      return (success: false, message: 'Registration failed: ${e.toString()}');
    }
  }

  /// Login directly with Supabase via either Email OR Malawian Mobile + Password
  Future<({bool success, String message, bool isEmailNotConfirmed, String? unconfirmedEmail})> login(
    String identifier,
    String password,
  ) async {
    if (!AppConfig.isSupabaseConfigured) {
      return (
        success: false,
        message: 'Supabase authentication service is not configured.',
        isEmailNotConfirmed: false,
        unconfirmedEmail: null,
      );
    }

    final trimmedId = identifier.trim();
    if (trimmedId.isEmpty) {
      return (
        success: false,
        message: 'Please enter your email or mobile number.',
        isEmailNotConfirmed: false,
        unconfirmedEmail: null,
      );
    }
    if (password.isEmpty) {
      return (
        success: false,
        message: 'Please enter your password.',
        isEmailNotConfirmed: false,
        unconfirmedEmail: null,
      );
    }

    final isPhone = RegExp(r'^[+0-9]').hasMatch(trimmedId) && !trimmedId.contains('@');
    final normalizedId = isPhone ? Validators.cleanMalawianNumber(trimmedId) : trimmedId.toLowerCase();

    String? targetEmail;
    _isManualLoginInProgress = true;
    try {
      final supaClient = SupabaseService.client;

      if (!isPhone) {
        targetEmail = normalizedId;
      } else {
        // Look up email associated with phone using the secure Supabase RPC function
        try {
          final rpcEmail = await supaClient.rpc<String?>(
            'get_email_by_phone',
            params: {'phone_input': trimmedId},
          );
          if (rpcEmail != null && rpcEmail.isNotEmpty) {
            targetEmail = rpcEmail;
          }
        } catch (e) {
          AppLogger.warning('Supabase get_email_by_phone RPC notice: $e', 'AuthService');
        }

        if (targetEmail == null || targetEmail.isEmpty) {
          return (
            success: false,
            message: 'No account found with mobile number "$trimmedId". Please check your number or sign in with your email.',
            isEmailNotConfirmed: false,
            unconfirmedEmail: null,
          );
        }
      }

      // Perform live Supabase sign-in
      final response = await supaClient.auth.signInWithPassword(
        email: targetEmail,
        password: password,
      );

      if (response.user != null) {
        final allowed = await _fetchAndSyncSupabaseProfile(response.user!);
        if (!allowed) {
          await logout();
          return (
            success: false,
            message: 'Your account has been deactivated by an administrator. Please contact support.',
            isEmailNotConfirmed: false,
            unconfirmedEmail: null,
          );
        }

        final name = _currentProfile?.fullName ?? _currentUser?.fullName ?? 'Customer';
        return (
          success: true,
          message: 'Welcome back, $name!',
          isEmailNotConfirmed: false,
          unconfirmedEmail: null,
        );
      }

      return (
        success: false,
        message: 'Login failed. Please verify your credentials.',
        isEmailNotConfirmed: false,
        unconfirmedEmail: null,
      );
    } on AuthException catch (e) {
      AppLogger.warning('Supabase login error: ${e.message}', 'AuthService');
      final isEmailNotConfirmed = e.message.toLowerCase().contains('email not confirmed') ||
          (e.code?.toLowerCase().contains('email_not_confirmed') ?? false);
      if (isEmailNotConfirmed) {
        return (
          success: false,
          message: 'Your email has not been confirmed yet. Please check your inbox for the confirmation link.',
          isEmailNotConfirmed: true,
          unconfirmedEmail: targetEmail,
        );
      }
      if (e.message.toLowerCase().contains('invalid login credentials')) {
        return (
          success: false,
          message: 'Incorrect ${isPhone ? "mobile number" : "email"} or password. Please try again.',
          isEmailNotConfirmed: false,
          unconfirmedEmail: null,
        );
      }
      if (e.message.toLowerCase().contains('banned')) {
        return (
          success: false,
          message: 'Your account has been deactivated by an administrator.',
          isEmailNotConfirmed: false,
          unconfirmedEmail: null,
        );
      }
      return (
        success: false,
        message: e.message,
        isEmailNotConfirmed: false,
        unconfirmedEmail: null,
      );
    } catch (e) {
      AppLogger.error('Supabase login exception', e, null, 'AuthService');
      return (
        success: false,
        message: 'Login failed: ${e.toString()}',
        isEmailNotConfirmed: false,
        unconfirmedEmail: null,
      );
    } finally {
      _isManualLoginInProgress = false;
    }
  }

  /// Update the authenticated user's password in Supabase Auth.
  Future<({bool success, String message})> changePassword({
    required String newPassword,
  }) async {
    if (!AppConfig.isSupabaseConfigured) {
      return (success: false, message: 'Supabase authentication service is not configured.');
    }

    final supaClient = SupabaseService.clientOrNull;
    if (supaClient == null || supaClient.auth.currentUser == null || isGuest) {
      return (success: false, message: 'Please sign in with a registered account to change your password.');
    }

    final validationError = Validators.validatePassword(newPassword);
    if (validationError != null) {
      return (success: false, message: validationError);
    }

    try {
      await supaClient.auth.updateUser(UserAttributes(password: newPassword.trim()));
      return (success: true, message: 'Password updated successfully.');
    } on AuthException catch (e) {
      return (success: false, message: e.message);
    } catch (e) {
      AppLogger.error('Change password error', e, null, 'AuthService');
      return (success: false, message: 'Failed to update password: $e');
    }
  }

  /// Update the authenticated user's email address in Supabase Auth.
  Future<({bool success, String message})> changeEmail({
    required String newEmail,
  }) async {
    if (!AppConfig.isSupabaseConfigured) {
      return (success: false, message: 'Supabase authentication service is not configured.');
    }

    final supaClient = SupabaseService.clientOrNull;
    if (supaClient == null || supaClient.auth.currentUser == null || isGuest) {
      return (success: false, message: 'Please sign in with a registered account to change your email.');
    }

    final cleanEmail = newEmail.trim().toLowerCase();
    final emailErr = Validators.validateEmail(cleanEmail);
    if (emailErr != null) {
      return (success: false, message: emailErr);
    }

    if (cleanEmail == (_currentUser?.email.toLowerCase() ?? '')) {
      return (success: false, message: 'Please enter a different email address.');
    }

    try {
      await supaClient.auth.updateUser(
        UserAttributes(email: cleanEmail),
        emailRedirectTo: 'sheinproc://login-callback',
      );
      return (
        success: true,
        message: 'Verification email sent to $cleanEmail. Tap the confirmation link in your inbox to finish changing your email.',
      );
    } on AuthException catch (e) {
      return (success: false, message: e.message);
    } catch (e) {
      AppLogger.error('Change email error', e, null, 'AuthService');
      return (success: false, message: 'Failed to request email change: $e');
    }
  }

  /// Send a password reset email via Supabase Auth (supports email or Malawian mobile).
  Future<({bool success, String message})> sendPasswordResetEmail(String identifier) async {
    if (!AppConfig.isSupabaseConfigured) {
      return (success: false, message: 'Supabase authentication service is not configured.');
    }

    final trimmed = identifier.trim();
    if (trimmed.isEmpty) {
      return (success: false, message: 'Please enter your email address or mobile number.');
    }

    try {
      final supaClient = SupabaseService.client;
      final isPhone = RegExp(r'^[+0-9]').hasMatch(trimmed) && !trimmed.contains('@');
      String? targetEmail = isPhone ? null : trimmed.toLowerCase();

      if (isPhone) {
        if (!Validators.isValidMalawianMobile(trimmed)) {
          return (success: false, message: 'Please enter a valid 10-digit Malawian mobile number or email.');
        }
        targetEmail = await supaClient.rpc<String?>(
          'get_email_by_phone',
          params: {'phone_input': trimmed},
        );
        if (targetEmail == null || targetEmail.isEmpty) {
          return (success: false, message: 'No account found with mobile number "$trimmed".');
        }
      } else if (!Validators.isValidEmail(targetEmail!)) {
        return (success: false, message: 'Please enter a valid email address.');
      }

      await supaClient.auth.resetPasswordForEmail(
        targetEmail,
        redirectTo: 'sheinproc://login-callback',
      );
      return (
        success: true,
        message: 'Password reset instructions sent to $targetEmail. Please check your inbox.',
      );
    } on AuthException catch (e) {
      return (success: false, message: e.message);
    } catch (e) {
      AppLogger.error('Password reset error', e, null, 'AuthService');
      return (success: false, message: 'Failed to send password reset email: $e');
    }
  }

  /// Resends the signup confirmation email to the specified email address.
  Future<({bool success, String message})> resendConfirmationEmail(String email) async {
    if (!AppConfig.isSupabaseConfigured) {
      return (success: false, message: 'Supabase authentication service is not configured.');
    }

    final cleanEmail = email.trim().toLowerCase();
    if (cleanEmail.isEmpty || !cleanEmail.contains('@')) {
      return (success: false, message: 'Please provide a valid email address to resend confirmation.');
    }

    try {
      final supaClient = SupabaseService.client;
      await supaClient.auth.resend(
        type: OtpType.signup,
        email: cleanEmail,
        emailRedirectTo: 'sheinproc://login-callback',
      );
      return (
        success: true,
        message: 'Confirmation email sent to $cleanEmail. Please check your inbox and spam folder.',
      );
    } on AuthException catch (e) {
      AppLogger.warning('Resend confirmation error: ${e.message}', 'AuthService');
      return (success: false, message: e.message);
    } catch (e) {
      AppLogger.error('Resend confirmation exception', e, null, 'AuthService');
      return (success: false, message: 'Failed to resend confirmation email: ${e.toString()}');
    }
  }

  Future<bool> _fetchAndSyncSupabaseProfile(User user) async {
    final supaClient = SupabaseService.clientOrNull;
    ProfileModel? profile;

    if (supaClient != null) {
      try {
        final data = await supaClient.from('profiles').select().eq('id', user.id).maybeSingle();
        if (data != null) {
          profile = ProfileModel.fromJson(data);
          // Sync email back to public.profiles if it changed in auth.users
          if (user.email != null && user.email!.isNotEmpty && data['email'] != user.email) {
            try {
              await supaClient.from('profiles').update({'email': user.email}).eq('id', user.id);
            } catch (_) {}
          }
        }
      } catch (e) {
        AppLogger.warning('Could not fetch remote profile: $e', 'AuthService');
      }
    }

    profile ??= ProfileModel(
      id: user.id,
      fullName: user.userMetadata?['full_name'] as String? ?? user.email?.split('@').first ?? 'Customer',
      phoneNumber: user.userMetadata?['phone_number'] as String? ?? '',
      email: user.email,
      gender: user.userMetadata?['gender'] as String?,
      role: UserRole.customer,
      isActive: true,
    );

    if (!profile.isActive) {
      return false;
    }

    _currentProfile = profile;
    _currentUser = UserModel(
      id: user.id,
      fullName: profile.fullName,
      email: user.email ?? '',
      mobile: profile.phoneNumber,
      gender: profile.gender ?? (user.userMetadata?['gender'] as String?) ?? 'Other',
    );

    final prefs = await SharedPreferences.getInstance();
    await _saveLocalSession(_currentUser!, prefs, profile.role);
    return true;
  }

  Future<void> _saveLocalSession(UserModel user, SharedPreferences prefs, [UserRole? role]) async {
    _currentUser = user;
    final userRole = role ?? UserRole.customer;
    _currentProfile = ProfileModel(
      id: user.id,
      fullName: user.fullName,
      phoneNumber: user.mobile,
      email: user.email,
      gender: user.gender,
      role: userRole,
      isActive: _currentProfile?.isActive ?? true,
    );
    await prefs.setString(_currentUserKey, jsonEncode(user.toJson()));
    notifyListeners();
  }

  /// Continue as guest
  void continueAsGuest() {
    _currentUser = UserModel(
      id: 'guest_${DateTime.now().millisecondsSinceEpoch}',
      fullName: 'Guest Shopper',
      email: 'guest@sheinconnect.mw',
      mobile: '0880000000',
      gender: 'Other',
    );
    _currentProfile = ProfileModel(
      id: _currentUser!.id,
      fullName: 'Guest Shopper',
      phoneNumber: '0880000000',
      email: _currentUser!.email,
      role: UserRole.customer,
      isActive: true,
    );
    notifyListeners();
  }

  /// Logout directly from Supabase session
  Future<void> logout() async {
    if (AppConfig.isSupabaseConfigured) {
      try {
        await SupabaseService.clientOrNull?.auth.signOut();
      } catch (e) {
        AppLogger.warning('Supabase sign-out notice: $e', 'AuthService');
      }
    }

    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_currentUserKey);
    _currentUser = null;
    _currentProfile = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _authDeepLinkSub?.cancel();
    super.dispose();
  }
}
