import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';
import 'package:go_router/go_router.dart';
import '../data/marketplace_service.dart';
import 'product_details_screen.dart';
import 'post_product_screen.dart';
import 'package:church_on_app/core/widgets/app_image.dart';
import 'package:church_on_app/core/widgets/app_error_view.dart';

import 'package:church_on_app/core/services/tenant_service.dart';
import 'package:church_on_app/core/providers/auth_provider.dart';
import 'package:church_on_app/core/widgets/shimmer_loader.dart';
import 'package:church_on_app/features/admin/data/writer_approval_service.dart';
import 'package:church_on_app/features/auth/presentation/select_church_screen.dart'
    show SelectTenantScreen;

class MarketplaceScreen extends ConsumerStatefulWidget {
  final String? initialCategory;
  const MarketplaceScreen({super.key, this.initialCategory});

  @override
  ConsumerState<MarketplaceScreen> createState() => _MarketplaceScreenState();
}

class _MarketplaceScreenState extends ConsumerState<MarketplaceScreen> {
  late String _selectedCategory;
  String _activeTab = "shop";
  List<MarketProduct> _products = [];
  bool _isLoading = false;
  bool _isLoadingMore = false;
  Object? _error;
  bool _hasMore = true;
  int _offset = 0;
  int _requestToken = 0;
  static const int _limit = 30;

  @override
  void initState() {
    super.initState();
    _selectedCategory = widget.initialCategory ?? "all";
    _loadProducts();
  }

  Future<void> _loadProducts() async {
    final token = ++_requestToken;
    setState(() {
      // Only shimmer on a COLD load. A refresh (returning from a product page,
      // switching tab) must keep the current grid on screen instead of
      // blanking it and looking like the products disappeared.
      if (_products.isEmpty) _isLoading = true;
      _error = null;
    });
    try {
      final service = ref.read(marketplaceServiceProvider);
      final tenant = ref.read(currentTenantProvider);
      // NEVER tenant-scope the church marketplace to the viewer's own church:
      // every seeded/active item belongs to Rock Of Ages, so any other
      // member saw an empty marketplace ("no marketplace products"). RLS
      // (`marketplace_items_select_visible`) already enforces visibility —
      // church items are visible to all, bookshop items only when the shop
      // opted into public listing — so a church/null tenant fetches globally.
      // Only a BOOKSHOP storefront stays scoped to its own catalogue.
      final scopedTenantId = marketplaceScopeTenantId(
        tenantId: tenant?.id,
        isBookshop: tenant?.isBookshop ?? false,
      );
      final batch = await service.fetchProducts(
        category: _selectedCategory,
        marketType: _tabs.firstWhere((t) => t['id'] == _activeTab)['marketType'] as String?,
        tenantId: scopedTenantId,
        includeCrossListedBookshops: false,
        offset: 0,
        limit: _limit,
      );
      if (!mounted || token != _requestToken) return;
      setState(() {
        _products = batch;
        _hasMore = batch.length >= _limit;
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted || token != _requestToken) return;
      setState(() {
        // Keep what is already on screen; the error view is only for a cold
        // load (otherwise the whole grid vanished on one failed refresh).
        _error = _products.isEmpty ? e : null;
        _isLoading = false;
      });
      if (_products.isNotEmpty) {
        showAppSnackBar(
          context,
          'Could not refresh the marketplace. Showing the last items.',
          status: AppStatus.warning,
        );
      }
    }
  }

  void _loadMore() async {
    if (_isLoadingMore || !_hasMore || _isLoading) return;
    final token = _requestToken;
    setState(() => _isLoadingMore = true);
    try {
      final service = ref.read(marketplaceServiceProvider);
      final tenant = ref.read(currentTenantProvider);
      // Same rule as _loadProducts: only bookshop storefronts are scoped.
      final scopedTenantId = marketplaceScopeTenantId(
        tenantId: tenant?.id,
        isBookshop: tenant?.isBookshop ?? false,
      );
      final more = await service.fetchProducts(
        category: _selectedCategory,
        marketType: _tabs.firstWhere((t) => t['id'] == _activeTab)['marketType'] as String?,
        tenantId: scopedTenantId,
        includeCrossListedBookshops: false,
        offset: _offset + _limit,
        limit: _limit,
      );
      // A newer request (category/tab change or refresh) superseded this one:
      // clear the spinner flag or the "Load More" footer stays stuck.
      if (!mounted || token != _requestToken) {
        if (mounted) setState(() => _isLoadingMore = false);
        return;
      }
      setState(() {
        _offset += _limit;
        _products = [..._products, ...more];
        _hasMore = more.length >= _limit;
        _isLoadingMore = false;
      });
    } catch (e) {
      debugPrint('[Marketplace] load more failed: $e');
      if (mounted && token == _requestToken) {
        setState(() => _isLoadingMore = false);
      }
    }
  }

  final List<Map<String, dynamic>> _tabs = [
    {'id': 'shop', 'label': 'Buy On App', 'marketType': 'general'},
    {'id': 'tuesday', 'label': 'Tue Market', 'marketType': 'tuesday'},
    {'id': 'saturday', 'label': 'Sat Market', 'marketType': 'saturday'},
    {'id': 'services', 'label': 'Services', 'marketType': null},
  ];

  @override
  Widget build(BuildContext context) {
    final cartItems = ref.watch(cartProvider);
    final verifiedWriterIds =
        ref.watch(verifiedWriterIdsProvider).value ?? const <String>{};
    final verifiedSellerIds =
        ref.watch(verifiedSellerIdsProvider).value ?? const <String>{};

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        title: Text(
          widget.initialCategory == 'bookshop' ? 'Bookshop Store' : 'Marketplace',
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
        actions: [
          if (ref.watch(authProvider).user != null)
            IconButton(
              icon: const Icon(LucideIcons.wallet),
              tooltip: 'My sales',
              onPressed: () => context.push('/vendor-dashboard'),
            ),
          if (widget.initialCategory == 'bookshop')
            IconButton(
              icon: const Icon(LucideIcons.arrowLeftRight),
              tooltip: 'Switch church / bookshop',
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) => const SelectTenantScreen(),
                ),
              ),
            ),
          Stack(
            alignment: Alignment.center,
            children: [
              IconButton(
                icon: const Icon(LucideIcons.shoppingBag),
                onPressed: () => context.push('/cart'),
              ),
              if (cartItems.isNotEmpty)
                Positioned(
                  right: 8,
                  top: 8,
                  child: Container(
                    padding: const EdgeInsets.all(4),
                    decoration: const BoxDecoration(color: Colors.red, shape: BoxShape.circle),
                    child: Text(
                      cartItems.length.toString(),
                      style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
      body: _isLoading 
        ? _buildShimmerGrid()
        : _error != null 
          ? AppErrorView(error: _error, onRetry: _loadProducts)
          : Column(
              children: [
                if (widget.initialCategory != 'bookshop') _buildTabRibbon(),
                _buildCategoryRibbon(),
                Expanded(
                  child: _products.isEmpty && !_isLoadingMore
                      ? _buildEmptyState()
                      : RefreshIndicator(
                        onRefresh: () async {
                          setState(() {
                            _products = [];
                            _offset = 0;
                            _hasMore = true;
                          });
                          await _loadProducts();
                        },
                        child: MasonryGridView.count(
                          padding: const EdgeInsets.all(20),
                          crossAxisCount: 2,
                          mainAxisSpacing: 15,
                          crossAxisSpacing: 15,
                          itemCount: _products.length + (_hasMore ? 1 : 0),
                          itemBuilder: (context, index) {
                            if (index == _products.length) {
                              return _isLoadingMore
                                  ? Padding(
                                      padding: const EdgeInsets.symmetric(vertical: 8),
                                      child: Row(
                                        children: [
                                          Expanded(child: _shimmerCard()),
                                          const SizedBox(width: 15),
                                          Expanded(child: _shimmerCard()),
                                        ],
                                      ),
                                    )
                                  : GestureDetector(
                                      onTap: _loadMore,
                                      behavior: HitTestBehavior.opaque,
                          child: Container(
                                        padding: const EdgeInsets.symmetric(vertical: 14),
                                        decoration: BoxDecoration(
                                          color: Theme.of(context).colorScheme.surface,
                                          borderRadius: BorderRadius.circular(12),
                                          border: Border.all(
                                            color: Theme.of(context).primaryColor.withValues(alpha: 0.3),
                                          ),
                                        ),
                                        child: Center(
                                          child: Text(
                                            "Load More",
                                            style: TextStyle(
                                              color: Theme.of(context).primaryColor,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                        ),
                                      ),
                                    );
                            }
                            return _buildMarketItem(
                              _products[index],
                              verifiedWriterIds,
                              verifiedSellerIds,
                            );
                          },
                        ),
                      ),
                ),
              ],
            ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () {
          // `marketplace_items` INSERT requires auth.uid() = vendor_id, so a
          // signed-out visitor would only reach a failing form.
          final user = ref.read(authProvider).user;
          if (user == null) {
            showAppSnackBar(context, 'Sign in to list an item.',
                status: AppStatus.warning);
            return;
          }
          // A book listing is a book because of its CATEGORY, never because the
          // seller happens to be a verified writer.
          final bookPreset = _selectedCategory == 'book' || _selectedCategory == 'bookshop';
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (context) => PostProductScreen(initialCategory: bookPreset ? 'book' : null),
            ),
          );
        },
         backgroundColor: Theme.of(context).primaryColor,
        icon: Icon(LucideIcons.plus, color: Theme.of(context).colorScheme.onPrimary),
        label: Text(
          _selectedCategory == 'bookshop' ? "Sell a Book" : "List Item",
          style: TextStyle(color: Theme.of(context).colorScheme.onPrimary, fontWeight: FontWeight.bold),
        ),
      ),
    );
  }

  Widget _buildTabRibbon() {
    return Container(
      height: 50,
      margin: const EdgeInsets.symmetric(vertical: 10),
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 15),
        itemCount: _tabs.length,
        itemBuilder: (context, index) {
          final isSelected = _activeTab == _tabs[index]['id'];
          return GestureDetector(
            onTap: () {
              setState(() => _activeTab = _tabs[index]['id']!);
              _offset = 0;
              _hasMore = true;
              _loadProducts();
            },
            child: Container(
              margin: const EdgeInsets.only(right: 10),
              padding: const EdgeInsets.symmetric(horizontal: 20),
              decoration: BoxDecoration(
                color: isSelected ? Theme.of(context).colorScheme.secondary : Theme.of(context).colorScheme.surface,
                borderRadius: BorderRadius.circular(15),
                border: Border.all(color: Theme.of(context).primaryColor.withValues(alpha: 0.2)),
              ),
              child: Center(
                child: Text(
                  _tabs[index]['label'] as String,
                  style: TextStyle(
                    color: isSelected ? Theme.of(context).colorScheme.onSecondary : Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.5),
                    fontWeight: FontWeight.bold,
                    fontSize: 12,
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildCategoryRibbon() {
    final categories = widget.initialCategory == 'bookshop'
        ? const ['bookshop']
        : const ['all', 'bookshop', 'book', 'apparel', 'worship', 'tickets', 'media'];
    return Container(
      height: 40,
      margin: const EdgeInsets.only(bottom: 10),
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 15),
        itemCount: categories.length,
        itemBuilder: (context, index) {
          final isSelected = _selectedCategory == categories[index];
          return GestureDetector(
            onTap: () {
              setState(() => _selectedCategory = categories[index]);
              _offset = 0;
              _hasMore = true;
              _loadProducts();
            },
            child: Container(
              margin: const EdgeInsets.only(right: 10),
              padding: const EdgeInsets.symmetric(horizontal: 15),
              decoration: BoxDecoration(
                color: isSelected ? Theme.of(context).primaryColor : Theme.of(context).colorScheme.surface.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Center(
                child: Text(
                  categories[index].toUpperCase(),
                  style: TextStyle(
                    color: isSelected ? Theme.of(context).colorScheme.secondary : Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.5),
                    fontWeight: FontWeight.w900,
                    fontSize: 11,
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _shimmerCard() {
    return Container(
      margin: const EdgeInsets.only(bottom: 15),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(25),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const ShimmerLoader.rectangular(height: 140),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ShimmerLoader.rectangular(width: 120, height: 14),
                const SizedBox(height: 8),
                ShimmerLoader.rectangular(width: 70, height: 12),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildShimmerGrid() {
    return MasonryGridView.count(
      padding: const EdgeInsets.all(20),
      crossAxisCount: 2,
      mainAxisSpacing: 15,
      crossAxisSpacing: 15,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: 8,
      itemBuilder: (context, index) => _shimmerCard(),
    );
  }

  Widget _buildMarketItem(
    MarketProduct product,
    Set<String> verifiedWriterIds,
    Set<String> verifiedSellerIds,
  ) {
    // A WRITER badge only makes sense on something the writer wrote (a book),
    // and only for a VERIFIED writer. Every other listing is badged by the
    // seller's own verification - showing a writer badge there was the
    // misplacement being fixed.
    final isBookListing =
        product.category == 'book' || product.category == 'bookshop';
    final isVerifiedWriter = isBookListing &&
        product.vendorId != null &&
        verifiedWriterIds.contains(product.vendorId);
    final isVerifiedSeller =
        product.vendorId != null && verifiedSellerIds.contains(product.vendorId);
    return GestureDetector(
      onTap: () {
        Navigator.push(context, MaterialPageRoute(builder: (context) => ProductDetailsScreen(product: product)));
      },
      child: Container(
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface,
          borderRadius: BorderRadius.circular(25),
          boxShadow: [
            BoxShadow(
              color: Theme.of(context).colorScheme.shadow.withValues(alpha: 0.02),
              blurRadius: 10,
            ),
          ],
        ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Stack(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: AspectRatio(
                  aspectRatio: 1.0,
                  child: AppImage(
                    product.image ?? '',
                    fit: BoxFit.cover,
                  ),
                ),
              ),
              if (isVerifiedWriter)
                Positioned(
                  top: 10,
                  left: 10,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(color: const Color(0xFF7C3AED), borderRadius: BorderRadius.circular(8)),
                    child: const Row(
                      children: [
                        Icon(LucideIcons.badgeCheck, color: Colors.white, size: 12),
                        SizedBox(width: 4),
                        Text("VERIFIED WRITER", style: TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold)),
                      ],
                    ),
                  ),
                )
              else if (isVerifiedSeller)
                Positioned(
                  top: 10,
                  left: 10,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(color: const Color(0xFF4F46E5), borderRadius: BorderRadius.circular(8)),
                    child: const Row(
                      children: [
                        Icon(LucideIcons.store, color: Colors.white, size: 12),
                        SizedBox(width: 4),
                        Text("VERIFIED SELLER", style: TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold)),
                      ],
                    ),
                  ),
                ),
              if (product.isCurated)
                Positioned(
                  top: 10,
                  right: 10,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(color: Colors.amber, borderRadius: BorderRadius.circular(8)),
                    child: const Row(
                      children: [
                        Icon(LucideIcons.shieldCheck, color: Colors.black, size: 12),
                        SizedBox(width: 4),
                        Text("VERIFIED", style: TextStyle(color: Colors.black, fontSize: 11, fontWeight: FontWeight.bold)),
                      ],
                    ),
                  ),
                ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.all(15),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(product.name, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13), maxLines: 1, overflow: TextOverflow.ellipsis),
                const SizedBox(height: 5),
                Text(product.vendorName ?? "Vendor", style: const TextStyle(color: Colors.grey, fontSize: 11), maxLines: 1, overflow: TextOverflow.ellipsis),
                if (product.category == 'book') ...[
                  const SizedBox(height: 4),
                  Text(
                    product.isDigitalBook ? "EBOOK" : "PHYSICAL BOOK",
                    style: TextStyle(color: Theme.of(context).primaryColor, fontSize: 9, fontWeight: FontWeight.w900, letterSpacing: 0.5),
                  ),
                ],
                const SizedBox(height: 10),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text("K ${product.price.toStringAsFixed(2)}", style: TextStyle(color: Theme.of(context).primaryColor, fontWeight: FontWeight.w900, fontSize: 14)),
                    GestureDetector(
                      onTap: () {
                        ref.read(cartProvider.notifier).addToCart(product);
                        showAppSnackBar(
                          context,
                          "Added to cart!",
                          status: AppStatus.success,
                        );
                      },
                      child: Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(color: Theme.of(context).primaryColor, shape: BoxShape.circle),
                        child: Icon(LucideIcons.plus, size: 16, color: Theme.of(context).colorScheme.secondary),
                      ),
                    )
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

  Widget _buildEmptyState() {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(LucideIcons.shoppingBag, size: 64, color: Colors.grey),
          const SizedBox(height: 20),
          const Text("No items found", style: TextStyle(fontWeight: FontWeight.bold, color: Colors.grey, fontSize: 16)),
          const SizedBox(height: 8),
          Text("Try changing categories or tabs", style: TextStyle(color: Colors.grey.withValues(alpha: 0.6), fontSize: 12)),
          const SizedBox(height: 24),
          ElevatedButton(
            onPressed: () {
              setState(() { _selectedCategory = "all"; _activeTab = "shop"; });
              _offset = 0;
              _hasMore = true;
              _loadProducts();
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: Theme.of(context).primaryColor,
              foregroundColor: Theme.of(context).colorScheme.secondary,
              minimumSize: const Size(180, 48),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            ),
            child: const Text("Browse All Items", style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }
}

