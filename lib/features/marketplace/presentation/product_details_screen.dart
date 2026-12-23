import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:church_on_app/core/widgets/app_image.dart';
import 'package:church_on_app/core/widgets/app_feedback.dart';
import 'package:church_on_app/core/providers/auth_provider.dart';
import '../data/marketplace_service.dart';
import 'post_product_screen.dart';
import 'vendor_dashboard_screen.dart' show vendorProductsProvider;
import 'package:church_on_app/features/admin/data/writer_approval_service.dart';

/// Latest reviews for a listing. A provider (not an inline FutureBuilder) so
/// the section can be refreshed right after a review is submitted, and so it
/// has a real error branch.
final productReviewsProvider =
    FutureProvider.family<List<Map<String, dynamic>>, String>((ref, productId) async {
  final data = await Supabase.instance.client
      .from('marketplace_reviews')
      .select()
      .eq('product_id', productId)
      .order('created_at', ascending: false)
      .limit(5);
  return List<Map<String, dynamic>>.from(data as List);
});

class ProductDetailsScreen extends ConsumerWidget {
  final MarketProduct product;
  const ProductDetailsScreen({super.key, required this.product});

  /// The seller edits/deletes their own listing without needing a vendor role
  /// or the seller dashboard (any member may list an item).
  Future<void> _editListing(BuildContext context, WidgetRef ref) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => PostProductScreen(
          product: {
            'id': product.id,
            'name': product.name,
            'price': product.price,
            'description': product.description,
            'image': product.image,
            'category': product.category,
            'market_type': product.marketType,
            'stock': product.stock,
            'download_url': product.downloadUrl,
            'isbn': product.isbn,
            'author': product.author,
            'pages': product.pages,
          },
        ),
      ),
    );
    ref.invalidate(productsProvider);
    ref.invalidate(vendorProductsProvider);
  }

  Future<void> _deleteListing(BuildContext context, WidgetRef ref) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Delete listing?'),
        content: Text('Delete "${product.name}"? This cannot be undone.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('CANCEL')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('DELETE'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    try {
      final done =
          await ref.read(marketplaceServiceProvider).deleteProduct(product.id);
      ref.invalidate(productsProvider);
      ref.invalidate(vendorProductsProvider);
      if (!context.mounted) return;
      showAppSnackBar(
        context,
        done
            ? 'Listing deleted'
            : 'Could not delete this listing (not found or not yours).',
        status: done ? AppStatus.success : AppStatus.warning,
      );
      if (done) Navigator.of(context).pop();
    } catch (e) {
      debugPrint('[ProductDetails] delete failed: $e');
      if (!context.mounted) return;
      showAppSnackBar(context, 'Could not delete this listing. Please try again.',
          status: AppStatus.error);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final currentUserId = ref.watch(authProvider).user?.id;
    final isOwner =
        currentUserId != null && product.vendorId == currentUserId;
    final verifiedWriterIds =
        ref.watch(verifiedWriterIdsProvider).value ?? const <String>{};
    final verifiedSellerIds =
        ref.watch(verifiedSellerIdsProvider).value ?? const <String>{};
    // Same rule as the marketplace card: a WRITER badge only on a book the
    // writer wrote; anything else is badged by seller verification.
    final isBookListing =
        product.category == 'book' || product.category == 'bookshop';
    final isVerifiedWriter = isBookListing &&
        product.vendorId != null &&
        verifiedWriterIds.contains(product.vendorId);
    final isVerifiedSeller =
        product.vendorId != null && verifiedSellerIds.contains(product.vendorId);
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: CustomScrollView(
        slivers: [
          SliverAppBar(
            expandedHeight: 350,
            pinned: true,
            actions: isOwner
                ? [
                    PopupMenuButton<String>(
                      icon: const Icon(Icons.more_vert),
                      onSelected: (v) {
                        if (v == 'edit') _editListing(context, ref);
                        if (v == 'delete') _deleteListing(context, ref);
                      },
                      itemBuilder: (_) => const [
                        PopupMenuItem(
                            value: 'edit', child: Text('Edit listing')),
                        PopupMenuItem(
                            value: 'delete', child: Text('Delete listing')),
                      ],
                    ),
                  ]
                : null,
            flexibleSpace: FlexibleSpaceBar(
              background: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    AppImage(
                      product.image ?? '',
                      fit: BoxFit.cover,
                    ),
                    Container(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [Colors.black.withValues(alpha: 0.4), Colors.transparent, Colors.black.withValues(alpha: 0.6)],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(25),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          product.name,
                          style: const TextStyle(fontSize: 28, fontWeight: FontWeight.bold),
                        ),
                      ),
                      Text(
                        "K ${product.price.toInt()}",
                        style: TextStyle(
                          fontSize: 24,
                          fontWeight: FontWeight.w900,
                          color: Theme.of(context).primaryColor,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Icon(LucideIcons.store, size: 16, color: Colors.grey.shade600),
                      const SizedBox(width: 8),
                      Text(
                        product.vendorName ?? "Verified Vendor",
                        style: TextStyle(color: Colors.grey.shade600, fontWeight: FontWeight.bold),
                      ),
                      if (isVerifiedWriter) ...[
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: const Color(0xFF7C3AED),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Row(
                            children: [
                              Icon(LucideIcons.badgeCheck, color: Colors.white, size: 11),
                              SizedBox(width: 4),
                              Text("VERIFIED WRITER",
                                  style: TextStyle(color: Colors.white, fontSize: 9, fontWeight: FontWeight.bold)),
                            ],
                          ),
                        ),
                      ] else if (isVerifiedSeller) ...[
                        const SizedBox(width: 8),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: const Color(0xFF4F46E5),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Row(
                            children: [
                              Icon(LucideIcons.store, color: Colors.white, size: 11),
                              SizedBox(width: 4),
                              Text("VERIFIED SELLER",
                                  style: TextStyle(color: Colors.white, fontSize: 9, fontWeight: FontWeight.bold)),
                            ],
                          ),
                        ),
                      ],
                    ],
                  ),
                  if (product.category == 'book' &&
                      (product.author != null ||
                          product.isbn != null ||
                          product.pages != null)) ...[
                    const SizedBox(height: 15),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(15),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(15),
                        border: Border.all(color: Colors.grey.withValues(alpha: 0.15)),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Icon(LucideIcons.bookOpen, size: 16, color: Theme.of(context).primaryColor),
                              const SizedBox(width: 8),
                              Text(
                                product.isDigitalBook ? "EBOOK" : "PHYSICAL BOOK",
                                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                              ),
                            ],
                          ),
                          if (product.author != null && product.author!.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: Text("Author: ${product.author}",
                                  style: TextStyle(color: Colors.grey.shade700, fontSize: 13)),
                            ),
                          if (product.isbn != null && product.isbn!.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Text("ISBN: ${product.isbn}",
                                  style: TextStyle(color: Colors.grey.shade700, fontSize: 13)),
                            ),
                          if (product.pages != null)
                            Padding(
                              padding: const EdgeInsets.only(top: 4),
                              child: Text("Pages: ${product.pages}",
                                  style: TextStyle(color: Colors.grey.shade700, fontSize: 13)),
                            ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 25),
                  const Text("Description", style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 10),
                  Text(
                    product.description ?? "This is a beautiful verified product from the Marketplace. Built to uplift and edify the body of Christ.",
                    style: TextStyle(color: Colors.grey.shade600, height: 1.5),
                  ),
                  if (product.stock == 0) ...[
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(color: Colors.orange.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(14), border: Border.all(color: Colors.orange.withValues(alpha: 0.3))),
                      child: Row(children: [
                        const Icon(LucideIcons.alertTriangle, color: Colors.orange, size: 20),
                        const SizedBox(width: 10),
                        Expanded(child: Text("Out of stock — the vendor is restocking. You can still browse but checkout will be blocked.", style: TextStyle(color: Colors.orange.shade800, fontSize: 12, fontWeight: FontWeight.w600))),
                      ]),
                    ),
                    const SizedBox(height: 20),
                  ],
                  _buildReviewsSection(context, ref),
                  const SizedBox(height: 30),
                  const Text("Delivery Options", style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 10),
                  _buildDeliveryOption(context, LucideIcons.truck, "Standard Delivery", "2-3 business days"),
                  const SizedBox(height: 10),
                  _buildDeliveryOption(context, LucideIcons.mapPin, "Pick up at Church", "Available next Sunday"),
                  const SizedBox(height: 100), // Space for bottom bar
                ],
              ),
            ),
          ),
        ],
      ),
      bottomSheet: Container(
        padding: const EdgeInsets.fromLTRB(25, 20, 25, 30),
        decoration: BoxDecoration(
          color: Colors.white,
          boxShadow: [
            BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 20, offset: const Offset(0, -5))
          ],
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(15),
              decoration: BoxDecoration(
                color: Theme.of(context).primaryColor.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(15),
              ),
              child: Icon(LucideIcons.heart, color: Theme.of(context).primaryColor),
            ),
            const SizedBox(width: 20),
            Expanded(
              child: ElevatedButton(
                onPressed: product.stock == 0
                    ? null
                    : () {
                        ref.read(cartProvider.notifier).addToCart(product);
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text("Added to cart!"), duration: Duration(seconds: 1)),
                        );
                        Navigator.pop(context);
                      },
                style: ElevatedButton.styleFrom(
                  backgroundColor: product.stock == 0 ? Colors.grey : Theme.of(context).colorScheme.secondary,
                  minimumSize: const Size(double.infinity, 60),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
                ),
                child: Text(product.stock == 0 ? "OUT OF STOCK" : "ADD TO CART", style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 16)),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDeliveryOption(BuildContext context, IconData icon, String title, String subtitle) {
    return Container(
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: Colors.grey.withValues(alpha: 0.1)),
      ),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: Theme.of(context).primaryColor.withValues(alpha: 0.1),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, color: Theme.of(context).primaryColor, size: 20),
          ),
          const SizedBox(width: 15),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
              Text(subtitle, style: TextStyle(color: Colors.grey.shade500, fontSize: 12)),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildReviewsSection(BuildContext context, WidgetRef ref) {
    final reviewsAsync = ref.watch(productReviewsProvider(product.id));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text("Reviews & Ratings", style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            TextButton.icon(
              onPressed: () => _showReviewDialog(context, ref),
              icon: const Icon(LucideIcons.star, size: 16),
              label: const Text("Write Review"),
            ),
          ],
        ),
        const SizedBox(height: 10),
        reviewsAsync.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (e, _) => Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.grey.withValues(alpha: 0.05),
              borderRadius: BorderRadius.circular(15),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Could not load reviews.',
                    style: TextStyle(color: Colors.grey.shade600),
                  ),
                ),
                TextButton(
                  onPressed: () => ref.invalidate(productReviewsProvider(product.id)),
                  child: const Text('RETRY'),
                ),
              ],
            ),
          ),
          data: (reviews) {
            if (reviews.isEmpty) {
              return Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: Colors.grey.withValues(alpha: 0.05),
                  borderRadius: BorderRadius.circular(15),
                ),
                child: Center(
                  child: Text(
                    "No reviews yet. Be the first to review!",
                    style: TextStyle(color: Colors.grey.shade500),
                  ),
                ),
              );
            }
            return Column(
              children: reviews.map((review) => _buildReviewTile(context, review)).toList(),
            );
          },
        ),
      ],
    );
  }

  Widget _buildReviewTile(BuildContext context, Map<String, dynamic> review) {
    final rating = (review['rating'] as num?)?.toInt() ??
        int.tryParse(review['rating']?.toString() ?? '') ??
        0;
    final reviewText = review['review']?.toString() ?? '';
    final createdAt = review['created_at']?.toString() ?? '';
    final parsedDate = createdAt.isEmpty ? null : DateTime.tryParse(createdAt);
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(15),
        border: Border.all(color: Colors.grey.withValues(alpha: 0.1)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              ...List.generate(5, (i) => Icon(
                LucideIcons.star,
                size: 14,
                color: i < rating ? Colors.orange : Colors.grey.shade300,
              )),
              const SizedBox(width: 8),
              Text(
                parsedDate != null
                    ? parsedDate.toString().substring(0, 10)
                    : '',
                style: TextStyle(color: Colors.grey.shade400, fontSize: 11),
              ),
            ],
          ),
          if (reviewText.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(reviewText, style: TextStyle(color: Colors.grey.shade700, height: 1.4)),
          ],
        ],
      ),
    );
  }

  Future<void> _showReviewDialog(BuildContext context, WidgetRef ref) async {
    int rating = 5;
    final reviewCtrl = TextEditingController();
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) => Container(
          height: MediaQuery.of(context).size.height * 0.5,
          decoration: const BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.vertical(top: Radius.circular(25)),
          ),
          padding: EdgeInsets.fromLTRB(25, 20, 25, MediaQuery.of(ctx).viewInsets.bottom + 20),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Center(child: Container(width: 40, height: 5, decoration: BoxDecoration(color: Colors.grey.shade300, borderRadius: BorderRadius.circular(10)))),
                const SizedBox(height: 20),
                const Text("Rate This Product", style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
                const SizedBox(height: 5),
                Text("How was ${product.name}?", style: TextStyle(color: Colors.grey.shade600, fontSize: 13)),
                const SizedBox(height: 20),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: List.generate(5, (i) => IconButton(
                    icon: Icon(LucideIcons.star, size: 35, color: i < rating ? Colors.orange : Colors.grey.shade300),
                    onPressed: () => setSheetState(() => rating = i + 1),
                  )),
                ),
                const SizedBox(height: 15),
                TextField(
                  controller: reviewCtrl,
                  maxLines: 3,
                  decoration: InputDecoration(
                    hintText: "Tell others what you think...",
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(15)),
                  ),
                ),
                const SizedBox(height: 20),
                SizedBox(
                  width: double.infinity, height: 55,
                  child: ElevatedButton(
                    onPressed: () async {
                      final user = Supabase.instance.client.auth.currentUser;
                      if (user == null) {
                        showAppSnackBar(ctx, 'Please sign in to review this product.',
                            status: AppStatus.warning);
                        return;
                      }
                      try {
                        await Supabase.instance.client.from('marketplace_reviews').upsert({
                          'reviewer_id': user.id,
                          'product_id': product.id,
                          'rating': rating,
                          'review': reviewCtrl.text.trim().isNotEmpty ? reviewCtrl.text.trim() : null,
                        }, onConflict: 'reviewer_id,product_id');
                        ref.invalidate(productReviewsProvider(product.id));
                        if (ctx.mounted) {
                          showAppSnackBar(ctx, 'Review submitted!',
                              status: AppStatus.success);
                          Navigator.pop(ctx);
                        }
                      } catch (e) {
                        debugPrint('[ProductDetails] review submit failed: $e');
                        if (ctx.mounted) {
                          showAppSnackBar(ctx, 'Could not submit your review. Please try again.',
                              status: AppStatus.error);
                        }
                      }
                    },
                    style: ElevatedButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.secondary, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(15))),
                    child: const Text("SUBMIT REVIEW", style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    reviewCtrl.dispose();
  }
}

