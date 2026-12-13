import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../core/constants/app_config.dart';
import '../core/errors/app_logger.dart';
import '../core/services/supabase_service.dart';
import '../models/cart_item_model.dart';

class CartService extends ChangeNotifier {
  static const String _cartKey = 'shein_pro_cart_items';
  // Fallback conversion estimate for MWK when no active procurement session is loaded
  static const double usdToMwkRate = 1750.0;
  static final RegExp _uuidRegex = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );

  List<CartItem> _items = [];
  bool _isLoading = true;
  String? _loadedUserId;
  StreamSubscription<AuthState>? _authSub;

  List<CartItem> get items => List.unmodifiable(_items);
  bool get isLoading => _isLoading;
  int get itemCount => _items.fold(0, (sum, item) => sum + item.quantity);
  int get uniqueItemCount => _items.length;

  double get subtotalUsd => _items.fold(0.0, (sum, item) => sum + item.totalPrice);
  double get subtotalMwk => subtotalUsd * usdToMwkRate;
  double getSubtotalMwk(double exchangeRate) => subtotalUsd * exchangeRate;
  double get totalPriceLocal => subtotalMwk;

  String? get _activeUserId => SupabaseService.clientOrNull?.auth.currentUser?.id;

  String _storageKeyForUser(String userId) => '${_cartKey}_$userId';

  bool _isUuid(String id) => _uuidRegex.hasMatch(id);

  CartService() {
    _loadCart();
    if (AppConfig.isSupabaseConfigured) {
      _authSub = SupabaseService.clientOrNull?.auth.onAuthStateChange.listen((data) {
        if (data.event == AuthChangeEvent.signedIn || data.event == AuthChangeEvent.signedOut) {
          _loadCart();
        }
      });
    }
  }

  @override
  void dispose() {
    _authSub?.cancel();
    super.dispose();
  }

  Future<void> _loadCart() async {
    final supaClient = SupabaseService.clientOrNull;
    final userId = supaClient?.auth.currentUser?.id;
    final prefs = await SharedPreferences.getInstance();

    // Clear legacy unscoped cart key so items never leak across accounts
    if (prefs.containsKey(_cartKey)) {
      await prefs.remove(_cartKey);
    }

    if (userId == null) {
      _loadedUserId = null;
      _items = [];
      _isLoading = false;
      notifyListeners();
      return;
    }

    if (_loadedUserId != userId) {
      _items = [];
      _loadedUserId = userId;
    }

    // 1. If user is logged into Supabase, sync from public.cart_items (authoritative even when empty)
    if (AppConfig.isSupabaseConfigured && supaClient != null) {
      try {
        final rows = await supaClient.from('cart_items').select().eq('user_id', userId);
        _items = (rows as List).map((e) => CartItem.fromDb(Map<String, dynamic>.from(e as Map))).toList();
        await _persistLocal(userId);
        _isLoading = false;
        notifyListeners();
        return;
      } catch (e) {
        AppLogger.warning('Notice fetching remote cart: $e', 'CartService');
      }
    }

    // 2. Offline fallback scoped strictly to the current user
    final raw = prefs.getString(_storageKeyForUser(userId));
    if (raw != null && raw.isNotEmpty) {
      try {
        final List<dynamic> decoded = jsonDecode(raw);
        _items = decoded.map((e) => CartItem.fromJson(e as Map<String, dynamic>)).toList();
      } catch (e) {
        AppLogger.error('Error loading local cart items', e, null, 'CartService');
        _items = [];
      }
    } else {
      _items = [];
    }
    _isLoading = false;
    notifyListeners();
  }

  Future<void> _persistLocal([String? explicitUserId]) async {
    final userId = explicitUserId ?? _activeUserId;
    if (userId == null) return;
    final prefs = await SharedPreferences.getInstance();
    final jsonStr = jsonEncode(_items.map((i) => i.toJson()).toList());
    await prefs.setString(_storageKeyForUser(userId), jsonStr);
  }

  /// Add item to cart or increment quantity if matching link and variation exists
  Future<void> addItem(CartItem newItem) async {
    final existingIndex = _items.indexWhere(
      (item) => item.url == newItem.url && item.variation == newItem.variation,
    );

    final supaClient = SupabaseService.clientOrNull;
    final userId = supaClient?.auth.currentUser?.id;

    if (existingIndex != -1) {
      final existing = _items[existingIndex];
      final updatedQty = existing.quantity + newItem.quantity;
      _items[existingIndex] = existing.copyWith(
        quantity: updatedQty,
        notes: newItem.notes ?? existing.notes,
      );
      await _persistLocal(userId);

      if (AppConfig.isSupabaseConfigured && supaClient != null && userId != null && _isUuid(existing.id)) {
        try {
          await supaClient.from('cart_items').update({
            'quantity': updatedQty,
            if ((newItem.notes ?? existing.notes) != null) 'notes': newItem.notes ?? existing.notes,
          }).eq('id', existing.id);
        } catch (e) {
          AppLogger.warning('Notice updating cart item quantity in Supabase: $e', 'CartService');
        }
      }
    } else {
      var itemToStore = newItem;
      if (AppConfig.isSupabaseConfigured && supaClient != null && userId != null) {
        try {
          final inserted = await supaClient
              .from('cart_items')
              .insert(newItem.toDbInsert(userId, includeExtendedFields: true))
              .select('id')
              .single();
          itemToStore = newItem.copyWith(id: inserted['id'] as String);
        } catch (e) {
          try {
            final inserted = await supaClient
                .from('cart_items')
                .insert(newItem.toDbInsert(userId, includeExtendedFields: false))
                .select('id')
                .single();
            itemToStore = newItem.copyWith(id: inserted['id'] as String);
          } catch (err) {
            AppLogger.warning('Notice syncing added cart item to Supabase: $err', 'CartService');
          }
        }
      }
      _items.insert(0, itemToStore);
      await _persistLocal(userId);
    }

    notifyListeners();
  }

  /// Update item quantity
  Future<void> updateQuantity(String id, int quantity) async {
    if (quantity <= 0) {
      await removeItem(id);
      return;
    }

    final index = _items.indexWhere((item) => item.id == id);
    if (index != -1) {
      _items[index] = _items[index].copyWith(quantity: quantity);
      await _persistLocal();

      final supaClient = SupabaseService.clientOrNull;
      if (AppConfig.isSupabaseConfigured &&
          supaClient != null &&
          supaClient.auth.currentUser != null &&
          _isUuid(id)) {
        try {
          await supaClient.from('cart_items').update({'quantity': quantity}).eq('id', id);
        } catch (e) {
          AppLogger.warning('Notice syncing cart quantity to Supabase: $e', 'CartService');
        }
      }

      notifyListeners();
    }
  }

  /// Remove item by id
  Future<void> removeItem(String id) async {
    _items.removeWhere((item) => item.id == id);
    await _persistLocal();

    final supaClient = SupabaseService.clientOrNull;
    if (AppConfig.isSupabaseConfigured &&
        supaClient != null &&
        supaClient.auth.currentUser != null &&
        _isUuid(id)) {
      try {
        await supaClient.from('cart_items').delete().eq('id', id);
      } catch (e) {
        AppLogger.warning('Notice removing cart item from Supabase: $e', 'CartService');
      }
    }

    notifyListeners();
  }

  /// Clear entire cart
  Future<void> clearCart() async {
    _items.clear();
    final userId = _activeUserId;
    if (userId != null) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_storageKeyForUser(userId));
    }

    final supaClient = SupabaseService.clientOrNull;
    if (AppConfig.isSupabaseConfigured && supaClient != null && userId != null) {
      try {
        await supaClient.from('cart_items').delete().eq('user_id', userId);
      } catch (e) {
        AppLogger.warning('Notice clearing cart in Supabase: $e', 'CartService');
      }
    }

    notifyListeners();
  }
}
