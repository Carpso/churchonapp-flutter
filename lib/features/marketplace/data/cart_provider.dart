import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'marketplace_service.dart';

class CartItem {
  final MarketProduct product;
  int quantity;

  CartItem({required this.product, this.quantity = 1});

  Map<String, dynamic> toMap() => {
        'product': product.toMap(),
        'quantity': quantity,
      };

  factory CartItem.fromMap(Map<String, dynamic> map) {
    final productMap = (map['product'] is Map)
        ? Map<String, dynamic>.from(map['product'] as Map)
        : <String, dynamic>{};
    return CartItem(
      product: MarketProduct.fromMap(productMap),
      quantity: (map['quantity'] as num?)?.toInt() ?? 1,
    );
  }
}

class CartNotifier extends Notifier<List<CartItem>> {
  static const _storageKey = 'marketplace_cart_v1';

  @override
  List<CartItem> build() {
    _restore();
    return [];
  }

  Future<void> _restore() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_storageKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is! List) return;
      final items = decoded
          .whereType<Map>()
          .map((m) => CartItem.fromMap(Map<String, dynamic>.from(m)))
          .where((i) => i.product.id.isNotEmpty && i.quantity > 0)
          .toList();
      if (items.isNotEmpty) state = items;
    } catch (e) {
      debugPrint('Cart restore failed: $e');
    }
  }

  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = jsonEncode(state.map((e) => e.toMap()).toList());
      await prefs.setString(_storageKey, raw);
    } catch (e) {
      debugPrint('Cart persist failed: $e');
    }
  }

  void addToCart(MarketProduct product) {
    final existingIndex = state.indexWhere((item) => item.product.id == product.id);
    if (existingIndex != -1) {
      state = [
        for (int i = 0; i < state.length; i++)
          if (i == existingIndex)
            CartItem(product: state[i].product, quantity: state[i].quantity + 1)
          else
            state[i],
      ];
    } else {
      state = [...state, CartItem(product: product)];
    }
    _persist();
  }

  void removeFromCart(String productId) {
    state = state.where((item) => item.product.id != productId).toList();
    _persist();
  }

  void updateQuantity(String productId, int quantity) {
    if (quantity <= 0) {
      removeFromCart(productId);
      return;
    }
    state = [
      for (final item in state)
        if (item.product.id == productId)
          CartItem(product: item.product, quantity: quantity)
        else
          item,
    ];
    _persist();
  }

  void clear() {
    state = [];
    _persist();
  }

  double get total => state.fold(0, (sum, item) => sum + (item.product.price * item.quantity));
}

final cartProvider = NotifierProvider<CartNotifier, List<CartItem>>(() => CartNotifier());
