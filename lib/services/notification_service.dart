import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../core/errors/app_logger.dart';
import '../utils/app_theme.dart';

/// Handles local phone notifications (Android & iOS via native MethodChannel)
/// as well as in-app foreground banners via [scaffoldMessengerKey].
class NotificationService {
  NotificationService._();
  static final NotificationService instance = NotificationService._();

  static const MethodChannel _channel = MethodChannel('com.sheinconnect.app/notifications');

  final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();
  final GlobalKey<ScaffoldMessengerState> scaffoldMessengerKey = GlobalKey<ScaffoldMessengerState>();

  int _nextNotificationId = 100;
  bool _permissionRequested = false;

  bool get _isMobilePlatform => !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  Future<void> initialize() async {
    if (!_isMobilePlatform || _permissionRequested) return;
    _permissionRequested = true;
    try {
      await _channel.invokeMethod('requestPermission');
    } catch (e) {
      AppLogger.warning('Notification permission request notice: $e', 'NotificationService');
    }
  }

  /// Displays a system notification on mobile devices and optionally an in-app banner.
  Future<void> showNotification({
    required String title,
    required String body,
    bool isSuccess = false,
    bool isError = false,
    bool showPhoneAlert = true,
    bool showInAppBanner = true,
  }) async {
    if (showPhoneAlert && _isMobilePlatform) {
      try {
        _nextNotificationId = (_nextNotificationId + 1) % 100000;
        await _channel.invokeMethod('showNotification', {
          'id': _nextNotificationId,
          'title': title,
          'body': body,
        });
      } catch (e) {
        AppLogger.warning('Native phone notification notice: $e', 'NotificationService');
      }
    }

    if (showInAppBanner) {
      showInAppSnackBar(
        title: title,
        body: body,
        isSuccess: isSuccess,
        isError: isError,
      );
    }
  }

  void showInAppSnackBar({
    required String title,
    required String body,
    bool isSuccess = false,
    bool isError = false,
  }) {
    final messenger = scaffoldMessengerKey.currentState;
    if (messenger == null) return;

    final Color bgColor = isError
        ? Colors.red.shade700
        : (isSuccess ? AppTheme.successGreen : AppTheme.primaryBlack);
    final IconData icon = isError
        ? Icons.error_outline
        : (isSuccess ? Icons.verified_outlined : Icons.notifications_active_outlined);

    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        backgroundColor: bgColor,
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 4),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        content: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: Colors.white, size: 22),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                      fontSize: 13,
                    ),
                  ),
                  if (body.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      body,
                      style: const TextStyle(color: Colors.white, fontSize: 12),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
