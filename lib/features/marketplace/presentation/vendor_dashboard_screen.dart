import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:go_router/go_router.dart';
import 'package:church_on_app/features/marketplace/presentation/post_product_screen.dart';
import 'package:church_on_app/features/marketplace/data/marketplace_service.dart';
import 'package:church_on_app/core/widgets/app_image.dart';
import 'package:church_on_app/core/providers/auth_provider.dart';
import 'package:church_on_app/features/admin/data/writer_approval_service.dart';
import 'package:church_on_app/features/bookshop/data/payout_account_service.dart';

final vendorStatsProvider = FutureProvider<Map<String, dynamic>>((ref) async {
  final userId = ref.watch(authProvider).user?.id;
  if (userId == null) {
    return {'products': 0, 'active': 0, 'orders': 0, 'revenue': 0.0, 'paid': 0.0, 'commission': 0.0};
  }

  final client = Supabase.instance.client;
  final products = await client
      .from('marketplace_items')
      .select('id, status')
      .eq('vendor_id', userId);

  final productList = (products as List);
  final totalProducts = productList.length;
  final activeListings = productList.where((p) => p['status'] == 'active').length;

  // Money comes from the SERVER-SIDE ledger (`bookshop_sales`), never from the
  // gross `order_items.total_price`. Order items ignore the platform's sales
  // cut and the delivery fee, so the old figure was money the seller never
  // received.
  List<dynamic> sales = const [];
  try {
    sales = await client
        .from('bookshop_sales')
        .select('order_id, gross, commission, net, status')
        .eq('owner_id', userId) as List;
  } catch (e) {
    debugPrint('[VendorDashboard] sales ledger unavailable: $e');
  }

  double sum(Iterable<dynamic> rows, String key) => rows.fold<double>(
      0, (acc, r) => acc + (((r as Map)[key] as num?)?.toDouble() ?? 0));

  final orderIds = sales
      .map((s) => (s as Map)['order_id']?.toString())
      .whereType<String>()
      .toSet();
  final paidSales = sales.where((s) => (s as Map)['status'] == 'paid');

  return {
    'products': totalProducts,
    'active': activeListings,
    'orders': orderIds.length,
    'revenue': sum(sales, 'net'),
    'paid': sum(paidSales, 'net'),
    'commission': sum(sales, 'commission'),
  };
});

/// The seller's own settlement rows (the ledger the payout engine pays from).
final vendorSalesProvider = FutureProvider<List<Map<String, dynamic>>>((ref) async {
  final userId = ref.watch(authProvider).user?.id;
  if (userId == null) return [];
  try {
    final data = await Supabase.instance.client
        .from('bookshop_sales')
        .select('id, order_id, gross, commission, net, status, created_at')
        .eq('owner_id', userId)
        .order('created_at', ascending: false)
        .limit(20);
    return (data as List).cast<Map<String, dynamic>>();
  } catch (e) {
    debugPrint('[VendorDashboard] sales list failed: $e');
    return [];
  }
});

final vendorProductsProvider = FutureProvider<List<Map<String, dynamic>>>((ref) async {
  final userId = ref.watch(authProvider).user?.id;
  if (userId == null) return [];
  // Select the FULL row the edit form reads, otherwise editing resets
  // description/category/market_type/stock/download_url to defaults.
  final data = await Supabase.instance.client
      .from('marketplace_items')
      .select(
          'id, name, price, image, status, created_at, vendor_id, description, '
          'category, market_type, stock, download_url, condition, tenant_id')
      .eq('vendor_id', userId)
      .order('created_at', ascending: false);
  return (data as List).cast<Map<String, dynamic>>();
});

class VendorDashboardScreen extends ConsumerStatefulWidget {
  const VendorDashboardScreen({super.key});

  @override
  ConsumerState<VendorDashboardScreen> createState() => _VendorDashboardScreenState();
}

class _VendorDashboardScreenState extends ConsumerState<VendorDashboardScreen> {
  Future<void> _deleteProduct(String productId) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text("Delete Product"),
        content: const Text("Are you sure you want to delete this product?"),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text("CANCEL")),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            child: const Text("DELETE", style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      try {
        final ok = await ref
            .read(marketplaceServiceProvider)
            .deleteProduct(productId);
        ref.invalidate(vendorProductsProvider);
        ref.invalidate(vendorStatsProvider);
        ref.invalidate(productsProvider);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(ok
                  ? "Product deleted"
                  : "Could not delete this listing (not found or not yours)."),
              backgroundColor: ok ? Colors.green : Colors.redAccent,
            ),
          );
        }
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text("Delete failed: $e"), backgroundColor: Colors.redAccent),
          );
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final statsAsync = ref.watch(vendorStatsProvider);
    final productsAsync = ref.watch(vendorProductsProvider);
    final ordersAsync = ref.watch(vendorSalesProvider);
    final isVerifiedWriter = ref.watch(isVerifiedWriterProvider).value ?? false;
    final myId = ref.watch(authProvider).user?.id;
    final verifiedSellerIds =
        ref.watch(verifiedSellerIdsProvider).value ?? const <String>{};
    final isVerifiedSeller = myId != null && verifiedSellerIds.contains(myId);
    final payoutAsync = ref.watch(myPayoutAccountProvider);
    final theme = Theme.of(context);

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        title: const Text("Seller Dashboard", style: TextStyle(fontWeight: FontWeight.bold)),
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        elevation: 0,
        actions: [
          IconButton(
            icon: const Icon(LucideIcons.plus),
            onPressed: () {
              Navigator.push(context, MaterialPageRoute(builder: (_) => const PostProductScreen()));
            },
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(vendorStatsProvider);
          ref.invalidate(vendorProductsProvider);
          ref.invalidate(vendorSalesProvider);
          ref.invalidate(myPayoutAccountProvider);
          ref.invalidate(verifiedSellerIdsProvider);
        },
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildSellerIdentity(isVerifiedSeller, isVerifiedWriter, payoutAsync),
              const SizedBox(height: 20),
              statsAsync.when(
                data: (stats) => _buildStatsGrid(stats),
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (e, _) => _buildStatsGrid({'products': 0, 'active': 0, 'orders': 0, 'revenue': 0.0, 'commission': 0.0, 'paid': 0.0}),
              ),
              const SizedBox(height: 30),
              Text("Quick Actions", style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: theme.colorScheme.onSurface)),
              const SizedBox(height: 15),
              _buildQuickActions(),
              const SizedBox(height: 30),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text("My Products", style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: theme.colorScheme.onSurface)),
                  TextButton.icon(
                    onPressed: () {
                      Navigator.push(context, MaterialPageRoute(builder: (_) => const PostProductScreen()));
                    },
                    icon: const Icon(LucideIcons.plus, size: 16),
                    label: const Text("Add New"),
                  ),
                ],
              ),
              const SizedBox(height: 15),
              productsAsync.when(
                data: (products) => products.isEmpty
                    ? _buildEmptyProducts()
                    : Column(children: products.map((p) => _buildProductCard(p)).toList()),
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (e, _) => const Text("Error loading products"),
              ),
              const SizedBox(height: 30),
              Text("Recent Sales", style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: theme.colorScheme.onSurface)),
              const SizedBox(height: 15),
              ordersAsync.when(
                data: (sales) => sales.isEmpty
                    ? _buildEmptyOrders()
                    : Column(children: sales.take(8).map((s) => _buildSaleCard(s)).toList()),
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (e, _) => const Text("Error loading sales"),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildStatsGrid(Map<String, dynamic> stats) {
    return GridView.count(
      physics: const NeverScrollableScrollPhysics(),
      crossAxisCount: 2,
      mainAxisSpacing: 15,
      crossAxisSpacing: 15,
      childAspectRatio: 1.5,
      children: [
        _buildStatCard("Total Products", "${stats['products']}", LucideIcons.package, Theme.of(context).primaryColor),
        _buildStatCard("Active Listings", "${stats['active']}", LucideIcons.checkCircle, Colors.green),
        _buildStatCard("Sales", "${stats['orders']}", LucideIcons.shoppingCart, Colors.orange),
        _buildStatCard("Net Earned", "K ${((stats['revenue'] as num?) ?? 0).toStringAsFixed(0)}", LucideIcons.coins, Colors.amber),
      ],
    );
  }

  Widget _buildStatCard(String label, String value, IconData icon, Color color) {
    return Container(
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 10)],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(icon, color: color, size: 22),
          const SizedBox(height: 8),
          Text(value, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
          Text(label, style: TextStyle(color: Colors.grey, fontSize: 11)),
        ],
      ),
    );
  }

  /// Who the seller is and where their money goes. Verification is a server
  /// fact (`verified_seller_ids()` / approved writer application), never a role
  /// name, and the payout number is the seller's OWN.
  Widget _buildSellerIdentity(
    bool isVerifiedSeller,
    bool isVerifiedWriter,
    AsyncValue<PayoutAccount> payoutAsync,
  ) {
    final payout = payoutAsync.value;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 10)],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                isVerifiedSeller ? LucideIcons.badgeCheck : LucideIcons.store,
                size: 18,
                color: isVerifiedSeller ? Colors.indigo : Colors.grey,
              ),
              const SizedBox(width: 8),
              Text(
                isVerifiedSeller ? "VERIFIED SELLER" : "SELLER",
                style: TextStyle(
                  fontWeight: FontWeight.w900,
                  fontSize: 12,
                  letterSpacing: 0.6,
                  color: isVerifiedSeller ? Colors.indigo : Colors.grey.shade700,
                ),
              ),
              if (isVerifiedWriter) ...[
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                    color: const Color(0xFF7C3AED).withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Text("WRITER",
                      style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Color(0xFF7C3AED))),
                ),
              ],
            ],
          ),
          const SizedBox(height: 12),
          InkWell(
            onTap: () => context.push('/account-settings'),
            borderRadius: BorderRadius.circular(12),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              decoration: BoxDecoration(
                color: Colors.grey.shade100,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  const Icon(LucideIcons.smartphone, size: 16),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text("Payout Mobile Money",
                            style: TextStyle(fontSize: 11, color: Colors.grey, fontWeight: FontWeight.bold)),
                        Text(
                          payout?.isConfigured == true ? payout!.display : 'Not set - tap to add',
                          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                        ),
                      ],
                    ),
                  ),
                  const Icon(LucideIcons.chevronRight, size: 16),
                ],
              ),
            ),
          ),
          if (!isVerifiedSeller) ...[
            const SizedBox(height: 10),
            Text(
              "Seller verification comes from your verified identity (KYC) or a verified bookshop.",
              style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildQuickActions() {
    return Row(
      children: [
        Expanded(child: _buildActionButton(LucideIcons.bookOpen, "Sell a Book", () {
          Navigator.push(context, MaterialPageRoute(builder: (_) => const PostProductScreen(initialCategory: 'book')));
        })),
        const SizedBox(width: 10),
        Expanded(child: _buildActionButton(LucideIcons.plus, "Add Product", () {
          Navigator.push(context, MaterialPageRoute(builder: (_) => const PostProductScreen()));
        })),
        const SizedBox(width: 10),
        Expanded(child: _buildActionButton(LucideIcons.list, "View Orders", () {
          context.push('/orders');
        })),
        const SizedBox(width: 10),
        // Vendors have no separate shop record — their public shop identity is
        // their profile (name/avatar shown as vendor_name on their listings),
        // and Account Settings holds their payout number.
        Expanded(child: _buildActionButton(LucideIcons.store, "Shop Settings", () {
          context.push('/account-settings');
        })),
      ],
    );
  }

  Widget _buildActionButton(IconData icon, String label, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 10),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(15),
          boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 10)],
        ),
        child: Column(
          children: [
            Icon(icon, color: Theme.of(context).primaryColor, size: 24),
            const SizedBox(height: 8),
            Text(label, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold), textAlign: TextAlign.center),
          ],
        ),
      ),
    );
  }

  Widget _buildProductCard(Map<String, dynamic> product) {
    final status = product['status'] as String?;
    final statusColor = status == 'active' ? Colors.green : status == 'inactive' ? Colors.grey : Colors.orange;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(15),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 10)],
      ),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(10),
            child: AppImage(
              product['image']?.toString() ?? '',
              width: 60,
              height: 60,
              fit: BoxFit.cover,
              placeholder: Container(
                width: 60,
                height: 60,
                color: Colors.grey.shade200,
                child: const Icon(LucideIcons.image, color: Colors.grey),
              ),
              errorWidget: (_, __) => Container(
                width: 60,
                height: 60,
                color: Colors.grey.shade200,
                child: const Icon(LucideIcons.image, color: Colors.grey),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(product['name'] ?? '', style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14), maxLines: 1, overflow: TextOverflow.ellipsis),
                const SizedBox(height: 4),
                Text("K ${(product['price'] as num?)?.toStringAsFixed(0) ?? '0'}", style: TextStyle(color: Theme.of(context).primaryColor, fontWeight: FontWeight.bold, fontSize: 13)),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: statusColor.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              (status ?? 'unknown').toUpperCase(),
              style: TextStyle(color: statusColor, fontSize: 11, fontWeight: FontWeight.bold),
            ),
          ),
          const SizedBox(width: 8),
          IconButton(
            icon: const Icon(LucideIcons.pencil, size: 16),
            onPressed: () async {
              await Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => PostProductScreen(product: product),
                ),
              );
              ref.invalidate(vendorProductsProvider);
              ref.invalidate(vendorStatsProvider);
            },
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(),
          ),
          const SizedBox(width: 4),
          IconButton(
            icon: const Icon(LucideIcons.trash2, size: 16, color: Colors.red),
            onPressed: () => _deleteProduct(product['id'] as String),
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(),
          ),
        ],
      ),
    );
  }

  Widget _buildSaleCard(Map<String, dynamic> sale) {
    final status = (sale['status'] ?? 'pending').toString();
    final statusColor = status == 'paid'
        ? Colors.green
        : status == 'failed'
            ? Colors.red
            : status == 'no_recipient'
                ? Colors.orange
                : Colors.blueGrey;
    final net = (sale['net'] as num?)?.toDouble() ?? 0;
    final commission = (sale['commission'] as num?)?.toDouble() ?? 0;
    final orderId = (sale['order_id'] ?? '').toString();
    final shortId = orderId.length >= 8 ? orderId.substring(0, 8).toUpperCase() : orderId;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(15),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 10)],
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: statusColor.withValues(alpha: 0.1),
              shape: BoxShape.circle,
            ),
            child: Icon(LucideIcons.shoppingBag, color: statusColor, size: 20),
          ),
          const SizedBox(width: 15),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  "Order #$shortId",
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                ),
                const SizedBox(height: 4),
                Text(
                  "You earned K ${net.toStringAsFixed(2)}"
                  "${commission > 0 ? ' \u00b7 platform fee K ${commission.toStringAsFixed(2)}' : ''}",
                  style: TextStyle(color: Colors.grey, fontSize: 12),
                ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: statusColor.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              status.replaceAll('_', ' ').toUpperCase(),
              style: TextStyle(color: statusColor, fontSize: 11, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyProducts() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(30),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(
        children: [
          Icon(LucideIcons.package, size: 40, color: Colors.grey.shade300),
          const SizedBox(height: 15),
          const Text("No products yet", style: TextStyle(fontWeight: FontWeight.bold, color: Colors.grey)),
          const SizedBox(height: 5),
          const Text("Tap 'Add Product' to get started", style: TextStyle(color: Colors.grey, fontSize: 12)),
        ],
      ),
    );
  }

  Widget _buildEmptyOrders() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(30),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(
        children: [
          Icon(LucideIcons.shoppingBag, size: 40, color: Colors.grey.shade300),
          const SizedBox(height: 15),
          const Text("No orders yet", style: TextStyle(fontWeight: FontWeight.bold, color: Colors.grey)),
          const SizedBox(height: 5),
          const Text("Orders will appear here when customers buy", style: TextStyle(color: Colors.grey, fontSize: 12)),
        ],
      ),
    );
  }
}
