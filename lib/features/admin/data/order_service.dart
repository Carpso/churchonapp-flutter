import 'package:church_on_app/core/services/supabase_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class OrderItem {
  final String id;
  final String orderId;
  final String? itemId;
  final String itemName;
  final int quantity;
  final double unitPrice;
  final double totalPrice;
  final String? vendorId;

  OrderItem({
    required this.id,
    required this.orderId,
    this.itemId,
    required this.itemName,
    required this.quantity,
    required this.unitPrice,
    required this.totalPrice,
    this.vendorId,
  });

  factory OrderItem.fromMap(Map<String, dynamic> map) {
    return OrderItem(
      id: map['id'] as String,
      orderId: map['order_id'] as String,
      itemId: map['item_id'] as String?,
      itemName: map['item_name'] as String,
      quantity: map['quantity'] as int? ?? 1,
      unitPrice: (map['unit_price'] as num).toDouble(),
      totalPrice: (map['total_price'] as num).toDouble(),
      vendorId: map['vendor_id'] as String?,
    );
  }
}

class Order {
  final String id;
  final String userId;
  final String? tenantId;
  final String status;
  final double totalAmount;
  final double deliveryFee;
  final double platformFee;
  final String? paymentReference;
  final String paymentStatus;
  final String? shippingAddress;
  final String? contactPhone;
  final String? notes;
  final DateTime createdAt;
  List<OrderItem>? items;

  Order({
    required this.id,
    required this.userId,
    this.tenantId,
    required this.status,
    required this.totalAmount,
    this.deliveryFee = 0,
    this.platformFee = 0,
    this.paymentReference,
    this.paymentStatus = 'pending',
    this.shippingAddress,
    this.contactPhone,
    this.notes,
    required this.createdAt,
    this.items,
  });

  factory Order.fromMap(Map<String, dynamic> map, {List<OrderItem>? items}) {
    return Order(
      id: map['id'] as String,
      userId: map['user_id'] as String,
      tenantId: map['tenant_id'] as String?,
      status: map['status'] as String? ?? 'pending',
      totalAmount: (map['total_amount'] as num?)?.toDouble() ?? 0,
      deliveryFee: (map['delivery_fee'] as num?)?.toDouble() ?? 0,
      platformFee: (map['platform_fee'] as num?)?.toDouble() ?? 0,
      paymentReference: map['payment_reference'] as String?,
      paymentStatus: map['payment_status'] as String? ?? 'pending',
      shippingAddress: map['shipping_address'] as String?,
      contactPhone: map['contact_phone'] as String?,
      notes: map['notes'] as String?,
      createdAt: DateTime.parse(map['created_at'] as String),
      items: items,
    );
  }
}

class Delivery {
  final String id;
  final String? orderId;
  final String? deliveryRequestId;
  final String? driverId;
  final String status;
  final String? pickupAddress;
  final String? deliveryAddress;
  final double? pickupLat;
  final double? pickupLng;
  final double? deliveryLat;
  final double? deliveryLng;
  final DateTime? estimatedDeliveryTime;
  final DateTime? actualDeliveryTime;
  final String? proofOfDeliveryUrl;
  final String? recipientName;
  final String? recipientPhone;
  final String? notes;
  final DateTime createdAt;

  Delivery({
    required this.id,
    this.orderId,
    this.deliveryRequestId,
    this.driverId,
    required this.status,
    this.pickupAddress,
    this.deliveryAddress,
    this.pickupLat,
    this.pickupLng,
    this.deliveryLat,
    this.deliveryLng,
    this.estimatedDeliveryTime,
    this.actualDeliveryTime,
    this.proofOfDeliveryUrl,
    this.recipientName,
    this.recipientPhone,
    this.notes,
    required this.createdAt,
  });

  factory Delivery.fromMap(Map<String, dynamic> map) {
    return Delivery(
      id: map['id'] as String,
      orderId: map['order_id'] as String?,
      deliveryRequestId: map['delivery_request_id'] as String?,
      driverId: map['driver_id'] as String?,
      status: map['status'] as String? ?? 'pending',
      pickupAddress: map['pickup_address'] as String?,
      deliveryAddress: map['delivery_address'] as String?,
      pickupLat: (map['pickup_lat'] as num?)?.toDouble(),
      pickupLng: (map['pickup_lng'] as num?)?.toDouble(),
      deliveryLat: (map['delivery_lat'] as num?)?.toDouble(),
      deliveryLng: (map['delivery_lng'] as num?)?.toDouble(),
      estimatedDeliveryTime: map['estimated_delivery_time'] != null ? DateTime.parse(map['estimated_delivery_time'] as String) : null,
      actualDeliveryTime: map['actual_delivery_time'] != null ? DateTime.parse(map['actual_delivery_time'] as String) : null,
      proofOfDeliveryUrl: map['proof_of_delivery_url'] as String?,
      recipientName: map['recipient_name'] as String?,
      recipientPhone: map['recipient_phone'] as String?,
      notes: map['notes'] as String?,
      createdAt: DateTime.parse(map['created_at'] as String),
    );
  }
}

class OrderService {
  final SupabaseService _supabase;

  OrderService(this._supabase);

  Future<List<Order>> getMyOrders() async {
    final user = _supabase.client.auth.currentUser;
    if (user == null) return [];
    final result = await _supabase.client
        .from('orders')
        .select('*, order_items(*)')
        .eq('user_id', user.id)
        .order('created_at', ascending: false);
    return (result as List).map((e) {
      final items = (e['order_items'] as List?)
          ?.map((i) => OrderItem.fromMap(i as Map<String, dynamic>))
          .toList();
      return Order.fromMap(e, items: items);
    }).toList();
  }

  Future<List<OrderItem>> _getOrderItems(String orderId) async {
    final result = await _supabase.client
        .from('order_items')
        .select('id, order_id, item_id, item_name, quantity, unit_price, total_price, vendor_id')
        .eq('order_id', orderId);
    return (result as List).map((e) => OrderItem.fromMap(e)).toList();
  }

  Future<Order?> getOrderById(String orderId) async {
    final result = await _supabase.client
        .from('orders')
        .select('id, user_id, tenant_id, status, total_amount, delivery_fee, platform_fee, payment_reference, payment_status, shipping_address, contact_phone, notes, created_at')
        .eq('id', orderId)
        .single();
    final items = await _getOrderItems(orderId);
    return Order.fromMap(result, items: items);
  }

  Future<String> createOrder({
    required List<Map<String, dynamic>> items,
    required double totalAmount,
    double deliveryFee = 0,
    double platformFee = 0,
    String? paymentReference,
    String? shippingAddress,
    String? contactPhone,
    String? notes,
    String? tenantId,
  }) async {
    final user = _supabase.client.auth.currentUser;
    if (user == null) throw Exception("Not authenticated");

    // Prefer the atomic server-side RPC (validates prices/stock, inserts
    // order+items+purchases, decrements stock in one transaction). Falls back to
    // legacy client-side inserts only if the RPC is unavailable.
    try {
      final result = await _supabase.client.rpc('create_marketplace_order', params: {
        'p_items': items,
        'p_delivery_fee': deliveryFee,
        'p_platform_fee': platformFee,
        'p_payment_reference': paymentReference,
        'p_shipping_address': shippingAddress,
        'p_contact_phone': contactPhone,
        'p_notes': notes,
        'p_tenant_id': tenantId,
      });
      final orderId = result?.toString();
      if (orderId == null || orderId.isEmpty) {
        throw Exception('Order creation returned no id');
      }

      for (final item in items) {
        final vendorId = item['vendor_id']?.toString();
        if (vendorId != null && vendorId.isNotEmpty) {
          _notifyOrderPlaced(vendorId, orderId, item['item_name']?.toString() ?? 'Item');
        }
      }
      return orderId;
    } catch (e) {
      // Fallback for environments where the RPC is not deployed yet.
      final msg = e.toString().toLowerCase();
      final missingRpc = msg.contains('create_marketplace_order') &&
          (msg.contains('function') || msg.contains('schema cache') || msg.contains('not found'));
      if (!missingRpc) rethrow;

      final userId = user.id;
      final orderResult = await _supabase.client.from('orders').insert({
        'user_id': userId,
        'tenant_id': tenantId,
        'total_amount': totalAmount,
        'delivery_fee': deliveryFee,
        'platform_fee': platformFee,
        'payment_reference': paymentReference,
        'payment_status': paymentReference != null ? 'paid' : 'pending',
        'shipping_address': shippingAddress,
        'contact_phone': contactPhone,
        'notes': notes,
      }).select('id').single();
      final orderId = orderResult['id'] as String;

      for (final item in items) {
        await _supabase.client.from('order_items').insert({
          'order_id': orderId,
          'item_id': item['item_id'],
          'item_name': item['item_name'],
          'quantity': item['quantity'],
          'unit_price': item['unit_price'],
          'total_price': item['total_price'],
          'vendor_id': item['vendor_id'],
          'tenant_id': tenantId,
          'church_id': tenantId,
        });
        if (item['vendor_id'] != null) {
          _notifyOrderPlaced(item['vendor_id'].toString(), orderId, item['item_name']?.toString() ?? 'Item');
        }
        try {
          await _supabase.client.from('user_purchases').insert({
            'user_id': userId,
            'item_id': item['item_id'],
            'order_id': orderId,
            'price': item['total_price'],
            'quantity': item['quantity'],
            'tenant_id': tenantId,
          });
        } catch (_) {
          await _supabase.client.from('user_purchases').insert({
            'user_id': userId,
            'item_id': item['item_id'],
            'order_id': orderId,
            'price': item['total_price'],
            'quantity': item['quantity'],
          });
        }
        try {
          final qty = (item['quantity'] as num?)?.toInt() ?? 1;
          if (qty > 0 && item['item_id'] != null) {
            await _supabase.client.rpc('decrement_marketplace_stock', params: {
              'p_item_id': item['item_id'],
              'p_qty': qty,
            });
          }
        } catch (_) {}
      }

      return orderId;
    }
  }

  Future<void> updateOrderStatus(String orderId, String status) async {
    await _supabase.client.from('orders').update({
      'status': status,
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    }).eq('id', orderId);

    // Notify buyer of status change (fire-and-forget)
    try {
      final order = await _supabase.client
          .from('orders')
          .select('user_id')
          .eq('id', orderId)
          .maybeSingle();
      final buyerId = order?['user_id']?.toString();
      if (buyerId != null) {
        _notifyOrderStatusChanged(buyerId, orderId, status);
      }
    } catch (_) {}
  }

  /// Notify vendor of a new order (fire-and-forget).
  Future<void> _notifyOrderPlaced(String vendorId, String orderId, String itemName) async {
    try {
      final buyer = _supabase.client.auth.currentUser;
      final buyerName = buyer?.userMetadata?['full_name'] ?? 'A customer';
      await _supabase.client.functions.invoke('push-notifications', body: {
        'userId': vendorId,
        'title': 'New Order',
        'body': '$buyerName ordered $itemName',
        'type': 'order',
        'referenceId': orderId,
      });
    } catch (_) {}
  }

  /// Notify buyer when order status changes (fire-and-forget).
  Future<void> _notifyOrderStatusChanged(String buyerId, String orderId, String status) async {
    try {
      final label = status[0].toUpperCase() + status.substring(1).replaceAll('_', ' ');
      await _supabase.client.functions.invoke('push-notifications', body: {
        'userId': buyerId,
        'title': 'Order $label',
        'body': 'Your order #$orderId has been updated to $label.',
        'type': 'order',
        'referenceId': orderId,
      });
    } catch (_) {}
  }

  Future<List<Delivery>> getDeliveriesForOrder(String orderId) async {
    final result = await _supabase.client
        .from('deliveries')
        .select('id, order_id, delivery_request_id, driver_id, status, pickup_address, delivery_address, pickup_lat, pickup_lng, delivery_lat, delivery_lng, estimated_delivery_time, actual_delivery_time, proof_of_delivery_url, recipient_name, recipient_phone, notes, created_at')
        .eq('order_id', orderId)
        .order('created_at', ascending: false);
    return (result as List).map((e) => Delivery.fromMap(e)).toList();
  }

  Future<Delivery?> getMyActiveDelivery() async {
    final user = _supabase.client.auth.currentUser;
    if (user == null) throw Exception("Not authenticated");
    final userId = user.id;
    final result = await _supabase.client
        .from('deliveries')
        .select('*, orders!inner(user_id)')
        .eq('orders.user_id', userId)
        .or('status.eq.pending,status.eq.assigned,status.eq.picked_up,status.eq.in_transit')
        .limit(1)
        .maybeSingle();
    if (result == null) return null;
    return Delivery.fromMap(result);
  }
}

final orderServiceProvider = Provider<OrderService>((ref) {
  final supabase = ref.read(supabaseServiceProvider);
  return OrderService(supabase);
});

final myOrdersProvider = FutureProvider<List<Order>>((ref) async {
  return ref.read(orderServiceProvider).getMyOrders();
});
