import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';

import 'package:flutter_staggered_grid_view/flutter_staggered_grid_view.dart';
import 'package:church_on_app/core/config/app_constants.dart';
import 'package:church_on_app/core/widgets/premium_ui.dart';
import 'package:church_on_app/features/marketplace/data/marketplace_service.dart';
import 'package:church_on_app/features/marketplace/presentation/product_details_screen.dart';
import 'package:church_on_app/core/widgets/app_image.dart';
import 'package:church_on_app/core/widgets/shimmer_loader.dart';
import 'package:go_router/go_router.dart';

class HomeSparkleGrid extends ConsumerWidget {
  const HomeSparkleGrid({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final productsAsync = ref.watch(
      productsProvider((category: 'all', marketType: null)),
    );

    return productsAsync.when(
      // A refresh (e.g. returning from a product page) must not blank the
      // section: keep showing the last products until the new ones arrive.
      skipLoadingOnRefresh: true,
      data: (products) {
        final displayProducts = products.take(4).toList();
        if (displayProducts.isEmpty) {
          return PremiumCard(
            padding: EdgeInsets.zero,
            child: PremiumEmpty(
              dense: true,
              icon: LucideIcons.shoppingBag,
              title: 'Nothing in the marketplace yet',
              subtitle: 'Products from your church and vendors appear here.',
              actionLabel: 'BROWSE MARKETPLACE',
              onAction: () => context.push('/marketplace'),
            ),
          );
        }
        return LayoutBuilder(
          builder: (context, constraints) {
            final cols = (constraints.maxWidth / 260).floor().clamp(2, 4);
            return MasonryGridView.count(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              crossAxisCount: cols,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              itemCount: displayProducts.length,
              itemBuilder: (context, index) {
                final prod = displayProducts[index];
                return Semantics(
                  button: true,
                  label:
                      'Marketplace: ${prod.name}. K${prod.price.toStringAsFixed(2)}',
                  child: _ProductTile(product: prod),
                );
              },
            );
          },
        );
      },
      loading: () => Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final cols = (constraints.maxWidth / 260).floor().clamp(2, 4);
            return MasonryGridView.count(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              crossAxisCount: cols,
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              itemCount: 4,
              itemBuilder: (context, index) => Container(
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surface,
                  borderRadius: BorderRadius.circular(18),
                  border: Border.all(
                    color: Theme.of(
                      context,
                    ).colorScheme.outlineVariant.withValues(alpha: 0.55),
                  ),
                ),
                child: Column(
                  children: [
                    const ShimmerLoader.rectangular(height: 120),
                    Padding(
                      padding: const EdgeInsets.all(12),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          ShimmerLoader.rectangular(width: 100, height: 13),
                          const SizedBox(height: 8),
                          ShimmerLoader.rectangular(width: 60, height: 11),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
      error: (e, s) => PremiumCard(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Row(
          children: [
            Icon(
              LucideIcons.wifiOff,
              size: 18,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Could not load marketplace picks',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
            TextButton(
              onPressed: () => ref.invalidate(
                productsProvider((category: 'all', marketType: null)),
              ),
              style: TextButton.styleFrom(
                foregroundColor: Theme.of(context).colorScheme.primary,
                minimumSize: const Size(0, 32),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                textStyle: const TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w800,
                ),
              ),
              child: const Text('RETRY'),
            ),
          ],
        ),
      ),
    );
  }
}

class _ProductTile extends StatelessWidget {
  const _ProductTile({required this.product});

  final MarketProduct product;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final hasImage = product.image != null && product.image!.isNotEmpty;
    return PremiumCard(
      padding: EdgeInsets.zero,
      radius: 18,
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => ProductDetailsScreen(product: product),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: const BorderRadius.vertical(top: Radius.circular(17)),
            child: SizedBox(
              height: 160,
              width: double.infinity,
              child: hasImage
                  ? AppImage(
                      product.image!,
                      width: double.infinity,
                      height: 160,
                      fit: BoxFit.cover,
                      placeholder: _placeholder(theme),
                      errorWidget: (c, u) => _placeholder(theme),
                    )
                  : _placeholder(theme),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(11, 10, 11, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  product.name,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    height: 1.25,
                    color: theme.colorScheme.onSurface,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  "K${product.price.toStringAsFixed(2)}",
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontSize: 13,
                    fontWeight: FontWeight.w900,
                    letterSpacing: -0.2,
                    color: theme.colorScheme.primary,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _placeholder(ThemeData theme) {
    return Container(
      color: AppConstants.sunflowerYellow.withValues(alpha: 0.14),
      alignment: Alignment.center,
      child: Icon(
        LucideIcons.shoppingBag,
        color: theme.colorScheme.primary,
        size: 30,
      ),
    );
  }
}
