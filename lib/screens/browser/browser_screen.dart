import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:http/http.dart' as http;
import 'package:url_launcher/url_launcher.dart';
import 'package:webview_flutter/webview_flutter.dart' as wf;
import 'package:webview_windows/webview_windows.dart' as ww;

import '../../models/cart_item_model.dart';
import '../../services/auth_service.dart';
import '../../services/share_intent_service.dart';
import '../../utils/app_theme.dart';
import 'product_capture_modal.dart';

class BrowserScreen extends StatefulWidget {
  final String? initialUrl;

  const BrowserScreen({super.key, this.initialUrl});

  @override
  State<BrowserScreen> createState() => _BrowserScreenState();
}

class _BrowserScreenState extends State<BrowserScreen> {
  static const String _customerSheinUrl = 'https://m.shein.com';
  static const String _adminSheinUrl = 'https://www.shein.com';
  static const String _adminSheinLoginUrl = 'https://www.shein.com/user/auth/login';

  // Separate browser user-agents for Customers (mobile DOM capture) vs Administrators (desktop Shein login & procurement)
  static const String _customerMobileUserAgent =
      'Mozilla/5.0 (iPhone; CPU iPhone OS 17_4 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.4 Mobile/15E148 Safari/604.1';
  static const String _adminDesktopUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36 SheInConnectAdmin/1.0';

  final TextEditingController _urlController = TextEditingController();

  // Mobile WebViewController (used on Android & iOS)
  wf.WebViewController? _mobileController;

  // Windows in-app WebViewController (used on Windows Desktop)
  ww.WebviewController? _windowsController;
  bool _isWindowsInitialized = false;
  bool _canGoBack = false;
  bool _canGoForward = false;

  bool _isLoading = true;
  double _progress = 0.0;
  String _currentUrl = _customerSheinUrl;
  String _pageTitle = 'SHEIN Official Online Store';

  // Role & User-Agent separation tracking
  bool _isAdminMode = false;
  bool _roleInitialized = false;

  // Shared link auto-capture tracking
  ShareIntentService? _shareService;
  bool _autoCapturePending = false;
  Timer? _autoCaptureFallbackTimer;

  // Docked FAB positions so user can move it if an element sits underneath
  int _fabPositionIndex = 0; // 0 = endFloat (bottom-right), 1 = startFloat (bottom-left), 2 = endTop (top-right)

  bool get _isMobile => !kIsWeb && (Platform.isAndroid || Platform.isIOS);
  bool get _isWindows => !kIsWeb && Platform.isWindows;
  String get _defaultHomeUrl => _isAdminMode ? _adminSheinUrl : _customerSheinUrl;
  String get _activeUserAgent => _isAdminMode ? _adminDesktopUserAgent : _customerMobileUserAgent;

  FloatingActionButtonLocation get _fabLocation {
    switch (_fabPositionIndex % 3) {
      case 1:
        return FloatingActionButtonLocation.startFloat;
      case 2:
        return FloatingActionButtonLocation.endTop;
      case 0:
      default:
        return FloatingActionButtonLocation.endFloat;
    }
  }

  @override
  void initState() {
    super.initState();
    final auth = Provider.of<AuthService>(context, listen: false);
    _isAdminMode = auth.isAdmin;
    _roleInitialized = true;
    _currentUrl = widget.initialUrl ?? _defaultHomeUrl;
    _urlController.text = _currentUrl;

    if (_isMobile) {
      _initMobileWebview();
    } else if (_isWindows) {
      _initWindowsWebview();
    } else {
      _isLoading = false;
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      _consumeAnySharedLink();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();

    // Listen for shared links coming from the original Shein app
    final shareSrv = Provider.of<ShareIntentService>(context, listen: false);
    if (_shareService != shareSrv) {
      _shareService?.removeListener(_onSharedLinkArrived);
      _shareService = shareSrv;
      _shareService?.addListener(_onSharedLinkArrived);
    }

    // Reconfigure browser user-agent & clear isolated session cookies if Admin/User role switched
    final isAdminNow = Provider.of<AuthService>(context).isAdmin;
    if (_roleInitialized && _isAdminMode != isAdminNow) {
      _isAdminMode = isAdminNow;
      _applyRoleBrowserAgentAndIsolateCookies();
    }
  }

  Future<void> _applyRoleBrowserAgentAndIsolateCookies() async {
    if (_isMobile) {
      try {
        await wf.WebViewCookieManager().clearCookies();
      } catch (_) {}
      await _mobileController?.setUserAgent(_activeUserAgent);
      _loadUrl(_defaultHomeUrl);
    } else if (_isWindows && _isWindowsInitialized && _windowsController != null) {
      try {
        await _windowsController?.clearCookies();
        await _windowsController?.clearCache();
      } catch (_) {}
      await _windowsController?.setUserAgent(_activeUserAgent);
      _loadUrl(_defaultHomeUrl);
    }
  }

  void _onSharedLinkArrived() {
    _consumeAnySharedLink();
  }

  void _consumeAnySharedLink() {
    if (!mounted) return;
    final shareSrv = _shareService ?? Provider.of<ShareIntentService>(context, listen: false);
    final payload = shareSrv.consumePendingSharedUrl();
    if (payload == null) return;

    _autoCapturePending = payload.autoCapture;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Shared Shein link received! Opening & preparing capture...'),
        backgroundColor: AppTheme.primaryBlack,
        behavior: SnackBarBehavior.floating,
        duration: Duration(seconds: 2),
      ),
    );

    _loadUrl(payload.url);

    // Fallback safety timer in case redirects or desktop fallback don't trigger onPageFinished
    _autoCaptureFallbackTimer?.cancel();
    _autoCaptureFallbackTimer = Timer(const Duration(seconds: 8), () {
      if (mounted && _autoCapturePending) {
        _autoCapturePending = false;
        if (!_currentUrl.contains('sharejump') && !_currentUrl.contains('onelink')) {
          _captureProductDetails();
        } else {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Page is still redirecting. Tap "Capture" once the product page finishes loading.'),
              behavior: SnackBarBehavior.floating,
            ),
          );
        }
      }
    });
  }

  void _initMobileWebview() {
    _mobileController = wf.WebViewController()
      ..setJavaScriptMode(wf.JavaScriptMode.unrestricted)
      ..setUserAgent(_activeUserAgent)
      ..setNavigationDelegate(
        wf.NavigationDelegate(
          onProgress: (int progress) {
            if (mounted) {
              setState(() {
                _progress = progress / 100.0;
              });
            }
          },
          onPageStarted: (String url) {
            if (mounted) {
              setState(() {
                _isLoading = true;
                _currentUrl = url;
                _urlController.text = url;
              });
            }
          },
          onPageFinished: (String url) async {
            if (!mounted) return;
            final title = await _mobileController?.getTitle();
            if (!mounted) return;
            setState(() {
              _isLoading = false;
              _currentUrl = url;
              _urlController.text = url;
              if (title != null && title.isNotEmpty) {
                _pageTitle = title;
              }
            });

            // Auto-capture once shared redirect settles on the product page
            if (_autoCapturePending && !url.contains('sharejump') && !url.contains('onelink')) {
              _autoCapturePending = false;
              _autoCaptureFallbackTimer?.cancel();
              Future.delayed(const Duration(milliseconds: 700), () {
                if (mounted) _captureProductDetails();
              });
            }
          },
        ),
      )
      ..loadRequest(Uri.parse(_currentUrl));
  }

  Future<void> _initWindowsWebview() async {
    try {
      final controller = ww.WebviewController();
      _windowsController = controller;

      await controller.initialize();
      await controller.setUserAgent(_activeUserAgent);

      controller.url.listen((url) {
        if (mounted) {
          setState(() {
            _currentUrl = url;
            _urlController.text = url;
          });
        }
      });

      controller.loadingState.listen((state) {
        if (mounted) {
          final loading = (state == ww.LoadingState.loading);
          setState(() {
            _isLoading = loading;
          });
          if (!loading && _autoCapturePending && !_currentUrl.contains('sharejump')) {
            _autoCapturePending = false;
            _autoCaptureFallbackTimer?.cancel();
            Future.delayed(const Duration(milliseconds: 700), () {
              if (mounted) _captureProductDetails();
            });
          }
        }
      });

      controller.title.listen((title) {
        if (mounted && title.isNotEmpty) {
          setState(() {
            _pageTitle = title;
          });
        }
      });

      controller.historyChanged.listen((history) {
        if (mounted) {
          setState(() {
            _canGoBack = history.canGoBack;
            _canGoForward = history.canGoForward;
          });
        }
      });

      await controller.loadUrl(_currentUrl);

      if (mounted) {
        setState(() {
          _isWindowsInitialized = true;
          _isLoading = false;
        });
      }
    } catch (e) {
      debugPrint('Error initializing Windows in-app WebView: $e');
      if (mounted) {
        setState(() {
          _isWindowsInitialized = false;
          _isLoading = false;
        });
      }
    }
  }

  @override
  void dispose() {
    _autoCaptureFallbackTimer?.cancel();
    _shareService?.removeListener(_onSharedLinkArrived);
    _urlController.dispose();
    if (_isWindows) {
      _windowsController?.dispose();
    }
    super.dispose();
  }

  void _loadUrl(String inputUrl) {
    var url = inputUrl.trim();
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      if (url.contains('.') && !url.contains(' ')) {
        url = 'https://$url';
      } else {
        // Search on Shein
        url = '${_isAdminMode ? _adminSheinUrl : _customerSheinUrl}/pdsearch/${Uri.encodeComponent(url)}';
      }
    }

    setState(() {
      _currentUrl = url;
      _urlController.text = url;
      _isLoading = true;
    });

    if (_isMobile && _mobileController != null) {
      _mobileController!.loadRequest(Uri.parse(url));
    } else if (_isWindows && _isWindowsInitialized && _windowsController != null) {
      _windowsController!.loadUrl(url);
    } else {
      setState(() => _isLoading = false);
      if (_autoCapturePending) {
        _autoCapturePending = false;
        _autoCaptureFallbackTimer?.cancel();
        _captureProductDetails();
      }
    }
  }

  /// Core JavaScript extractor to capture product data from the live Shein page (supports mobile & desktop DOM)
  Future<void> _captureProductDetails() async {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Capturing product details from Shein...'),
        duration: Duration(seconds: 1),
        behavior: SnackBarBehavior.floating,
      ),
    );

    // JavaScript to extract product attributes from Shein (mobile & desktop compatible)
    const jsExtractor = '''
      (function() {
        try {
          var title = "";
          var metaTitle = document.querySelector('meta[property="og:title"]');
          if (metaTitle && metaTitle.content) {
            title = metaTitle.content;
          } else {
            var h1 = document.querySelector('h1.product-intro__head-name, .goods-title, h1');
            if (h1) title = h1.innerText.trim();
            else title = document.title;
          }

          var price = "";
          var priceExtracted = false;
          var metaPrice = document.querySelector('meta[property="product:price:amount"], meta[property="og:price:amount"]');
          if (metaPrice && metaPrice.content) {
            price = "\$" + metaPrice.content;
            priceExtracted = true;
          } else {
            var priceElem = document.querySelector('.goods-price, .product-intro__head-price, .discount, .original-price, .from, [class*="price"]');
            if (priceElem && priceElem.innerText.trim()) {
              price = priceElem.innerText.trim();
              priceExtracted = true;
            }
          }

          var image = "";
          var metaImg = document.querySelector('meta[property="og:image"]');
          if (metaImg && metaImg.content) {
            image = metaImg.content;
          } else {
            var imgElem = document.querySelector('.goods-img, .product-intro__main-image img, img[src*="shein"], img[src*="ltwebstatic"], .swiper-slide-active img');
            if (imgElem) image = imgElem.src;
          }

          var color = "";
          var colorElem = document.querySelector('.goods-color__name, .product-intro__color-title .val, .color-select .active, [class*="color"] .active');
          if (colorElem) color = colorElem.innerText.trim();

          var size = "";
          var sizeElem = document.querySelector('.product-intro__size-radio_active, .goods-size__item--active, [class*="size"] .active');
          if (sizeElem) size = sizeElem.innerText.trim();

          var variationText = "Standard";
          if (color && size) variationText = "Color: " + color + " / Size: " + size;
          else if (color) variationText = "Color: " + color;
          else if (size) variationText = "Size: " + size;

          var desc = "";
          var metaDesc = document.querySelector('meta[name="description"], meta[property="og:description"]');
          if (metaDesc && metaDesc.content) desc = metaDesc.content;

          return JSON.stringify({
            url: window.location.href,
            name: title || "Shein Fashion Item",
            price: price || "\$19.99",
            priceExtracted: priceExtracted,
            imageUrl: image || "",
            variation: variationText,
            description: desc || ""
          });
        } catch(e) {
          return JSON.stringify({
            url: window.location.href,
            name: document.title,
            price: "\$19.99",
            priceExtracted: false,
            imageUrl: "",
            variation: "Standard",
            description: ""
          });
        }
      })();
    ''';

    CartItem? capturedItem;

    if (_isMobile && _mobileController != null) {
      try {
        final result = await _mobileController!.runJavaScriptReturningResult(jsExtractor);
        final rawString = result.toString();
        String jsonClean = rawString;
        if (jsonClean.startsWith('"') && jsonClean.endsWith('"')) {
          jsonClean = jsonDecode(jsonClean);
        }
        final Map<String, dynamic> data = jsonDecode(jsonClean);
        capturedItem = _buildCartItemFromMap(data);
      } catch (e) {
        debugPrint('Mobile JS extraction error: $e');
      }
    } else if (_isWindows && _isWindowsInitialized && _windowsController != null) {
      try {
        final result = await _windowsController!.executeScript(jsExtractor);
        Map<String, dynamic>? data;
        if (result is Map) {
          data = Map<String, dynamic>.from(result);
        } else if (result is String) {
          String jsonClean = result;
          if (jsonClean.startsWith('"') && jsonClean.endsWith('"')) {
            jsonClean = jsonDecode(jsonClean);
          }
          data = jsonDecode(jsonClean);
        }
        if (data != null) {
          capturedItem = _buildCartItemFromMap(data);
        }
      } catch (e) {
        debugPrint('Windows in-app JS extraction error: $e');
      }
    } else {
      try {
        capturedItem = await _scrapeProductHttp(_currentUrl);
      } catch (e) {
        debugPrint('Desktop scrape error: $e');
      }
    }

    // Fallback if scraping didn't produce data
    capturedItem ??= _buildFallbackItem(_currentUrl);
    if (!mounted) return;

    // Show capture modal
    final added = await showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => ProductCaptureModal(initialData: capturedItem!),
    );

    if (added == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const Row(
            children: [
              Icon(Icons.check_circle, color: Colors.white),
              SizedBox(width: 8),
              Text('Product successfully added to SheIn Connect Cart!'),
            ],
          ),
          backgroundColor: AppTheme.successGreen,
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  CartItem _buildCartItemFromMap(Map<String, dynamic> data) {
    final priceStr = data['price']?.toString() ?? '\$19.99';
    final rawPrice = CartItem.parsePriceToNumber(priceStr);
    final extracted = (data['priceExtracted'] == true) && rawPrice > 0;
    return CartItem(
      id: 'item_${DateTime.now().millisecondsSinceEpoch}',
      url: data['url']?.toString() ?? _currentUrl,
      name: data['name']?.toString() ?? 'Shein Product',
      price: extracted ? priceStr : '\$0.00',
      numericPrice: extracted ? rawPrice : 0.0,
      imageUrl: (data['imageUrl']?.toString().isNotEmpty ?? false) ? data['imageUrl'] : null,
      variation: data['variation']?.toString() ?? 'Color: Multi / Standard',
      description: data['description']?.toString() ?? 'Shein procurement item.',
      isPriceVerified: extracted,
    );
  }

  CartItem _buildFallbackItem(String url) {
    final uri = Uri.tryParse(url);
    String detectedName = _pageTitle;
    if (detectedName.contains('SHEIN') && detectedName.length > 10) {
      detectedName = detectedName.split('|').first.split('-').first.trim();
    }
    if (detectedName.isEmpty || detectedName == 'SHEIN Official Online Store') {
      final segments = uri?.pathSegments.where((s) => s.isNotEmpty).toList() ?? [];
      if (segments.isNotEmpty) {
        detectedName = segments.last.replaceAll(RegExp(r'[-_]'), ' ').replaceAll('.html', '');
      } else {
        detectedName = 'Shein Trending Product';
      }
    }

    return CartItem(
      id: 'item_${DateTime.now().millisecondsSinceEpoch}',
      url: url,
      name: detectedName,
      price: '\$0.00',
      numericPrice: 0.0,
      variation: 'Color: Default / Size: M',
      description: 'Imported from Shein Online Store',
      isPriceVerified: false,
    );
  }

  /// Attempts to fetch product title, price, and image via HTTP when on Desktop / shared link fallback
  Future<CartItem?> _scrapeProductHttp(String url) async {
    try {
      final uri = Uri.tryParse(url);
      if (uri == null || (!url.startsWith('http://') && !url.startsWith('https://'))) {
        return null;
      }
      final response = await http.get(
        uri,
        headers: {
          'User-Agent': _activeUserAgent,
          'Accept': 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
        },
      ).timeout(const Duration(seconds: 5));

      if (response.statusCode == 200) {
        final html = response.body;
        final resolvedUrl = response.request?.url.toString() ?? url;

        String? title;
        final titleMatch = RegExp(
          r'<meta\s+property=["\x27]og:title["\x27]\s+content=["\x27](.*?)["\x27]',
          caseSensitive: false,
        ).firstMatch(html);
        if (titleMatch != null) {
          title = titleMatch.group(1);
        } else {
          final tMatch = RegExp(r'<title>(.*?)</title>', caseSensitive: false).firstMatch(html);
          title = tMatch?.group(1);
        }

        String? imageUrl;
        final imgMatch = RegExp(
          r'<meta\s+property=["\x27]og:image["\x27]\s+content=["\x27](.*?)["\x27]',
          caseSensitive: false,
        ).firstMatch(html);
        if (imgMatch != null) {
          imageUrl = imgMatch.group(1);
        }

        String price = '\$0.00';
        bool hasExtractedPrice = false;
        final priceMatch = RegExp(
          r'<meta\s+property=["\x27]product:price:amount["\x27]\s+content=["\x27](.*?)["\x27]',
          caseSensitive: false,
        ).firstMatch(html);
        if (priceMatch != null && (priceMatch.group(1)?.trim().isNotEmpty ?? false)) {
          price = '\$${priceMatch.group(1)}';
          hasExtractedPrice = true;
        }

        if (title != null && title.trim().isNotEmpty) {
          var cleanTitle = title.trim();
          if (cleanTitle.contains('|')) cleanTitle = cleanTitle.split('|').first.trim();
          if (cleanTitle.contains('- SHEIN')) cleanTitle = cleanTitle.replaceAll('- SHEIN', '').trim();
          final rawPrice = CartItem.parsePriceToNumber(price);
          return CartItem(
            id: 'item_${DateTime.now().millisecondsSinceEpoch}',
            url: resolvedUrl,
            name: cleanTitle.isNotEmpty ? cleanTitle : 'Shein Fashion Item',
            price: (hasExtractedPrice && rawPrice > 0) ? price : '\$0.00',
            numericPrice: (hasExtractedPrice && rawPrice > 0) ? rawPrice : 0.0,
            imageUrl: (imageUrl != null && imageUrl.isNotEmpty) ? imageUrl : null,
            variation: 'Color: Default / Size: Standard',
            description: 'Captured Shein product from link.',
            isPriceVerified: hasExtractedPrice && rawPrice > 0,
          );
        }
      }
    } catch (_) {}
    return null;
  }

  /// Launch external browser (Chrome / Edge / Safari)
  Future<void> _openCurrentUrlInExternalBrowser([String? targetUrl]) async {
    final url = targetUrl ?? _currentUrl;
    final uri = Uri.tryParse(url);
    if (uri != null) {
      if (await canLaunchUrl(uri)) {
        await launchUrl(uri, mode: LaunchMode.externalApplication);
      }
    }
  }

  /// Dialog to manually paste any Shein link
  void _showPasteLinkDialog() {
    final pasteController = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Row(
            children: [
              Icon(Icons.link, color: AppTheme.sheinCoral),
              SizedBox(width: 8),
              Text('Paste Shein Link', style: TextStyle(fontSize: 16)),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text(
                'Paste any Shein product link to open it or capture directly into your cart.',
                style: TextStyle(fontSize: 13, color: Colors.grey),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: pasteController,
                decoration: const InputDecoration(
                  hintText: 'https://shein.com/product-link...',
                  contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 12),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Cancel'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.primaryBlack,
                minimumSize: const Size(90, 40),
              ),
              onPressed: () {
                final extracted = ShareIntentService.extractUrl(pasteController.text) ??
                    pasteController.text.trim();
                Navigator.of(ctx).pop();
                if (extracted.isNotEmpty) {
                  _loadUrl(extracted);
                }
              },
              child: const Text('Open & Browse'),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final canPopRoute = Navigator.of(context).canPop();
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: PreferredSize(
        preferredSize: Size.fromHeight(_isAdminMode ? 94 : 60),
        child: AppBar(
          automaticallyImplyLeading: false,
          elevation: 1,
          titleSpacing: 8,
          title: Row(
            children: [
              if (canPopRoute)
                IconButton(
                  icon: const Icon(Icons.close, size: 22),
                  tooltip: 'Close Browser',
                  onPressed: () => Navigator.of(context).pop(),
                ),
              // Home button
              IconButton(
                icon: const Icon(Icons.home_outlined, size: 22),
                tooltip: 'Shein Home',
                onPressed: () => _loadUrl(_defaultHomeUrl),
              ),
              // Back Button
              IconButton(
                icon: const Icon(Icons.arrow_back_ios_new, size: 18),
                tooltip: 'Back',
                onPressed: () async {
                  if (_isMobile && (await _mobileController?.canGoBack() ?? false)) {
                    _mobileController?.goBack();
                  } else if (_isWindows && _isWindowsInitialized && _canGoBack) {
                    _windowsController?.goBack();
                  }
                },
              ),
              // Forward Button
              IconButton(
                icon: const Icon(Icons.arrow_forward_ios, size: 18),
                tooltip: 'Forward',
                onPressed: () async {
                  if (_isMobile && (await _mobileController?.canGoForward() ?? false)) {
                    _mobileController?.goForward();
                  } else if (_isWindows && _isWindowsInitialized && _canGoForward) {
                    _windowsController?.goForward();
                  }
                },
              ),
              // URL input field
              Expanded(
                child: Container(
                  height: 38,
                  decoration: BoxDecoration(
                    color: AppTheme.lightGray,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    children: [
                      const Icon(Icons.lock, size: 14, color: AppTheme.successGreen),
                      const SizedBox(width: 6),
                      Expanded(
                        child: TextField(
                          controller: _urlController,
                          style: const TextStyle(fontSize: 12),
                          decoration: const InputDecoration(
                            border: InputBorder.none,
                            enabledBorder: InputBorder.none,
                            focusedBorder: InputBorder.none,
                            isDense: true,
                            contentPadding: EdgeInsets.zero,
                            hintText: 'Search or paste Shein URL',
                          ),
                          onSubmitted: _loadUrl,
                        ),
                      ),
                      if (_isLoading)
                        const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      else
                        InkWell(
                          onTap: () {
                            if (_isMobile && _mobileController != null) {
                              _mobileController?.reload();
                            } else if (_isWindows && _isWindowsInitialized && _windowsController != null) {
                              _windowsController?.reload();
                            }
                          },
                          child: const Icon(Icons.refresh, size: 18),
                        ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 4),
              // Paste link quick tool
              IconButton(
                icon: const Icon(Icons.paste_rounded, size: 20, color: AppTheme.sheinCoral),
                tooltip: 'Paste Shein Link',
                onPressed: _showPasteLinkDialog,
              ),
              // Move FAB position quick button so user can tuck it away from any web element
              IconButton(
                icon: const Icon(Icons.open_with, size: 18, color: Colors.black54),
                tooltip: 'Move Capture Button Corner',
                onPressed: () {
                  setState(() {
                    _fabPositionIndex = (_fabPositionIndex + 1) % 3;
                  });
                },
              ),
              if (!_isMobile)
                IconButton(
                  icon: const Icon(Icons.open_in_new, size: 20, color: AppTheme.sheinCoral),
                  tooltip: 'Open in Browser',
                  onPressed: () => _openCurrentUrlInExternalBrowser(),
                ),
            ],
          ),
          bottom: PreferredSize(
            preferredSize: Size.fromHeight((_isAdminMode ? 34 : 0) + (_isLoading ? 3 : 0)),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (_isAdminMode)
                  Container(
                    height: 34,
                    width: double.infinity,
                    color: AppTheme.primaryBlack,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Row(
                      children: [
                        const Icon(Icons.admin_panel_settings, color: AppTheme.sheinCoral, size: 15),
                        const SizedBox(width: 6),
                        const Expanded(
                          child: Text(
                            'Admin Browser Agent (Desktop Session)',
                            style: TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.w600),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        TextButton.icon(
                          style: TextButton.styleFrom(
                            foregroundColor: Colors.white,
                            backgroundColor: AppTheme.sheinCoral,
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
                            minimumSize: Size.zero,
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          icon: const Icon(Icons.login, size: 13),
                          label: const Text('Shein Login', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                          onPressed: () => _loadUrl(_adminSheinLoginUrl),
                        ),
                      ],
                    ),
                  ),
                if (_isLoading)
                  LinearProgressIndicator(
                    value: _progress > 0 ? _progress : null,
                    color: AppTheme.sheinCoral,
                    backgroundColor: Colors.transparent,
                    minHeight: 3,
                  ),
              ],
            ),
          ),
        ),
      ),
      body: _isMobile && _mobileController != null
          ? wf.WebViewWidget(controller: _mobileController!)
          : (_isWindows
              ? (_isWindowsInitialized && _windowsController != null
                  ? ww.Webview(_windowsController!)
                  : const Center(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          CircularProgressIndicator(color: AppTheme.sheinCoral),
                          SizedBox(height: 16),
                          Text(
                            'Loading Shein in-app browser...',
                            style: TextStyle(color: Colors.grey, fontSize: 13),
                          ),
                        ],
                      ),
                    ))
              : _buildDesktopOrFallbackBrowser()),
      floatingActionButtonLocation: _fabLocation,
      floatingActionButton: Tooltip(
        message: 'Tap to capture product • Tap move icon in toolbar to relocate',
        child: FloatingActionButton.extended(
          heroTag: 'browser_capture_fab',
          backgroundColor: AppTheme.sheinCoral,
          foregroundColor: Colors.white,
          elevation: 4,
          onPressed: _captureProductDetails,
          icon: const Icon(Icons.add_shopping_cart, size: 18),
          label: const Text(
            'Capture',
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
          ),
        ),
      ),
    );
  }

  /// Fallback / Desktop Browser interface when native webview runtime initializes
  Widget _buildDesktopOrFallbackBrowser() {
    return Container(
      color: const Color(0xFFF7F7F8),
      padding: const EdgeInsets.all(20),
      child: Center(
        child: SingleChildScrollView(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                width: 76,
                height: 76,
                decoration: BoxDecoration(
                  color: Colors.white,
                  shape: BoxShape.circle,
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withValues(alpha: 0.08),
                      blurRadius: 15,
                    ),
                  ],
                ),
                child: const Icon(
                  Icons.travel_explore,
                  size: 40,
                  color: AppTheme.sheinCoral,
                ),
              ),
              const SizedBox(height: 18),
              const Text(
                'Shein In-App Shopping Browser',
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                  color: AppTheme.primaryBlack,
                ),
              ),
              const SizedBox(height: 8),
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 32),
                child: Text(
                  'Browse and capture Shein products with automatic name, link, price, and variation extraction into your local cart.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13, color: Colors.grey),
                ),
              ),
              const SizedBox(height: 24),

              // Quick Category Shortcuts
              Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  _buildQuickPill('👗 Women Fashion', 'https://m.shein.com/women-fashion-c-1727.html'),
                  _buildQuickPill('👔 Men Collection', 'https://m.shein.com/men-c-1970.html'),
                  _buildQuickPill('👠 Shoes & Bags', 'https://m.shein.com/shoes-c-1748.html'),
                  _buildQuickPill('✨ Curve & Plus', 'https://m.shein.com/curve-c-1937.html'),
                  _buildQuickPill('🔥 Flash Sale', 'https://m.shein.com/flashsale.html'),
                ],
              ),
              const SizedBox(height: 24),

              // Active Target URL & External Browser Action Card
              Container(
                constraints: const BoxConstraints(maxWidth: 480),
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Colors.grey.shade200),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.language, color: AppTheme.sheinCoral, size: 20),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _currentUrl,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              side: const BorderSide(color: AppTheme.sheinCoral),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                            ),
                            icon: const Icon(Icons.open_in_browser, size: 16, color: AppTheme.sheinCoral),
                            label: const Text('Open in Browser', style: TextStyle(color: AppTheme.sheinCoral, fontSize: 12)),
                            onPressed: () => _openCurrentUrlInExternalBrowser(),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: ElevatedButton.icon(
                            style: ElevatedButton.styleFrom(
                              backgroundColor: AppTheme.primaryBlack,
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                            ),
                            icon: const Icon(Icons.add_shopping_cart, size: 16),
                            label: const Text('Capture Page', style: TextStyle(fontSize: 12)),
                            onPressed: _captureProductDetails,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 20),

              // Test Capture Card for instant preview
              Container(
                constraints: const BoxConstraints(maxWidth: 480),
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: Colors.grey.shade200),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Row(
                      children: [
                        Icon(Icons.bolt, color: AppTheme.sheinCoral, size: 20),
                        SizedBox(width: 6),
                        Text(
                          'Instant Shein Product Test & Capture',
                          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    const Text(
                      'Try capturing sample Shein items directly to verify local cart capture:',
                      style: TextStyle(fontSize: 12, color: Colors.grey),
                    ),
                    const SizedBox(height: 12),
                    _buildSampleProductTile(
                      name: 'Letter Graphic Drop Shoulder Thermal Sweatshirt',
                      price: '\$14.49',
                      numeric: 14.49,
                      url: 'https://m.shein.com/Letter-Graphic-Drop-Shoulder-Thermal-Sweatshirt-p-1294821.html',
                      variation: 'Color: Heather Gray / Size: M',
                      imageUrl: 'https://img.ltwebstatic.com/images3_pi/2022/10/24/1666579622d057da00f73f6087d853ba36efee4ee5_thumbnail_750x999.webp',
                    ),
                    const SizedBox(height: 10),
                    _buildSampleProductTile(
                      name: 'Solid Pocket Patched Drop Shoulder Corduroy Shirt',
                      price: '\$19.99',
                      numeric: 19.99,
                      url: 'https://m.shein.com/Solid-Pocket-Patched-Corduroy-Shirt-p-1849201.html',
                      variation: 'Color: Navy Blue / Size: L',
                      imageUrl: 'https://img.ltwebstatic.com/images3_pi/2023/09/14/06/16946765798939c3cb941e739228d49a7c36a3f3b4_thumbnail_750x999.webp',
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 80),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildQuickPill(String label, String targetUrl) {
    return ActionChip(
      label: Text(label, style: const TextStyle(fontSize: 12)),
      backgroundColor: Colors.white,
      side: BorderSide(color: Colors.grey.shade300),
      onPressed: () => _loadUrl(targetUrl),
    );
  }

  Widget _buildSampleProductTile({
    required String name,
    required String price,
    required double numeric,
    required String url,
    required String variation,
    required String imageUrl,
  }) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppTheme.lightGray,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: Container(
              width: 44,
              height: 44,
              color: Colors.grey.shade300,
              child: Image.network(
                imageUrl,
                fit: BoxFit.cover,
                errorBuilder: (context, error, stackTrace) => const Icon(Icons.image, size: 20),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
                ),
                Text(
                  '$price  •  $variation',
                  style: const TextStyle(fontSize: 11, color: AppTheme.sheinCoral),
                ),
              ],
            ),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.primaryBlack,
              minimumSize: const Size(64, 32),
              padding: const EdgeInsets.symmetric(horizontal: 8),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
            ),
            onPressed: () async {
              final item = CartItem(
                id: 'sample_${DateTime.now().millisecondsSinceEpoch}',
                url: url,
                name: name,
                price: price,
                numericPrice: numeric,
                imageUrl: imageUrl,
                variation: variation,
                description: 'Imported high demand fashion item from Shein.',
              );
              final added = await showModalBottomSheet<bool>(
                context: context,
                isScrollControlled: true,
                backgroundColor: Colors.transparent,
                builder: (_) => ProductCaptureModal(initialData: item),
              );
              if (added == true && mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('Item added to local cart!'),
                    backgroundColor: AppTheme.successGreen,
                  ),
                );
              }
            },
            child: const Text('Capture', style: TextStyle(fontSize: 11)),
          ),
        ],
      ),
    );
  }
}
