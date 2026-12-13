import 'dart:async';
import 'dart:io' show Platform;
import 'package:app_links/app_links.dart';
import 'package:flutter/foundation.dart' show ChangeNotifier, kIsWeb;
import 'package:flutter/services.dart';
import '../core/errors/app_logger.dart';

/// Receives links shared from external apps (such as the official Shein app)
/// and forwards them to the in-app Shein Browser for instant capture.
class ShareIntentService extends ChangeNotifier {
  static const MethodChannel _shareChannel = MethodChannel('com.sheinconnect.app/share');

  String? _pendingSharedUrl;
  bool _pendingAutoCapture = false;
  bool _initialized = false;
  StreamSubscription<Uri>? _appLinksSub;

  String? get pendingSharedUrl => _pendingSharedUrl;
  bool get hasPendingSharedUrl => _pendingSharedUrl != null && _pendingSharedUrl!.isNotEmpty;

  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;

    if (!kIsWeb && Platform.isAndroid) {
      _shareChannel.setMethodCallHandler((call) async {
        if (call.method == 'onSharedText') {
          final raw = call.arguments?.toString();
          if (raw != null && raw.trim().isNotEmpty) {
            _handleIncomingSharedText(raw);
          }
        }
      });

      try {
        final initialText = await _shareChannel.invokeMethod<String>('getInitialSharedText');
        if (initialText != null && initialText.trim().isNotEmpty) {
          _handleIncomingSharedText(initialText);
        }
      } catch (e) {
        AppLogger.warning('Initial share check notice: $e', 'ShareIntentService');
      }
    }

    // Also listen for universal/web links shared directly via AppLinks (ignoring Supabase auth callbacks)
    try {
      final appLinks = AppLinks();
      _appLinksSub = appLinks.uriLinkStream.listen((uri) {
        final str = uri.toString();
        if (uri.scheme == 'sheinproc') return;
        if (str.startsWith('http://') || str.startsWith('https://')) {
          _handleIncomingSharedText(str);
        }
      }, onError: (e) {
        AppLogger.warning('AppLinks share stream error: $e', 'ShareIntentService');
      });
    } catch (e) {
      AppLogger.warning('AppLinks init notice: $e', 'ShareIntentService');
    }
  }

  /// Extracts a clean URL from a Shein share message or raw link.
  static String? extractUrl(String rawText) {
    final trimmed = rawText.trim();
    if (trimmed.isEmpty) return null;

    final match = RegExp(r'https?://[^\s\r\n<>"]+', caseSensitive: false).firstMatch(trimmed);
    if (match != null) {
      var url = match.group(0)!;
      // Trim trailing punctuation often added by messaging/share text
      url = url.replaceAll(RegExp(r'[.,;!?\)\]]+$'), '');
      return url;
    }

    // Support URLs without scheme if they reference shein
    if (trimmed.contains('shein.')) {
      return 'https://$trimmed';
    }
    return null;
  }

  void _handleIncomingSharedText(String rawText) {
    final extracted = extractUrl(rawText);
    if (extracted == null || extracted.isEmpty) return;

    AppLogger.info('Received shared link: $extracted', 'ShareIntentService');
    _pendingSharedUrl = extracted;
    _pendingAutoCapture = true;
    notifyListeners();
  }

  /// Manually queue a shared/pasted URL (useful for testing or in-app flows).
  void queueSharedUrl(String url, {bool autoCapture = true}) {
    final extracted = extractUrl(url) ?? url.trim();
    if (extracted.isEmpty) return;
    _pendingSharedUrl = extracted;
    _pendingAutoCapture = autoCapture;
    notifyListeners();
  }

  /// Returns and clears the currently queued shared URL.
  ({String url, bool autoCapture})? consumePendingSharedUrl() {
    if (_pendingSharedUrl == null || _pendingSharedUrl!.isEmpty) return null;
    final payload = (url: _pendingSharedUrl!, autoCapture: _pendingAutoCapture);
    _pendingSharedUrl = null;
    _pendingAutoCapture = false;
    return payload;
  }

  @override
  void dispose() {
    _appLinksSub?.cancel();
    super.dispose();
  }
}
