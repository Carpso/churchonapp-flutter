import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:church_on_app/core/config/app_constants.dart';
import 'package:church_on_app/core/services/tenant_service.dart';
import 'package:church_on_app/core/i18n/l10n.dart';
import 'package:go_router/go_router.dart';
import 'home_section_title.dart';

class HomeQuickActions extends StatelessWidget {
  const HomeQuickActions({super.key});

  @override
  Widget build(BuildContext context) {
    final actions = <Map<String, Object>>[
      {"icon": LucideIcons.bookOpen, "label": "Sermons"},
      {"icon": LucideIcons.calendar, "label": "Events"},
      {"icon": LucideIcons.book, "label": "Bible"},
      {"icon": LucideIcons.helpCircle, "label": "Bible Quiz"},
      {"icon": LucideIcons.penTool, "label": "Notebook"},
      {"icon": LucideIcons.shoppingBag, "label": "Marketplace"},
      {"icon": LucideIcons.car, "label": "Carpso Ride"},
      {"icon": LucideIcons.qrCode, "label": "Check-in"},
      {"icon": LucideIcons.flame, "label": "Fasting"},
      {"icon": LucideIcons.layoutGrid, "label": "Life"},
      {"icon": LucideIcons.heartPulse, "label": "Prayer Requests"},
      {"icon": LucideIcons.heartHandshake, "label": "Testimonies"},
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        HomeSectionTitle(title: context.tr('Quick Actions')),
        LayoutBuilder(
          builder: (context, constraints) {
            final width = constraints.maxWidth;
            if (width < 600) {
              return SizedBox(
                height: 96,
                child: ListView.builder(
                  scrollDirection: Axis.horizontal,
                  itemCount: actions.length,
                  itemBuilder: (context, index) {
                    return Padding(
                      padding: const EdgeInsets.only(right: 10),
                      child: Semantics(
                        label: "${actions[index]['label']} quick action",
                        button: true,
                        child: GestureDetector(
                          onTap: () => _handleTap(
                            context,
                            actions[index]['label'] as String,
                          ),
                          child: _buildTile(context, actions[index], 84),
                        ),
                      ),
                    );
                  },
                ),
              );
            }
            // Wide screens: wrap into a grid so all actions are visible.
            final perRow = (width / 100).floor().clamp(4, 10);
            final tileWidth = (width - 15 * (perRow - 1)) / perRow;
            return Wrap(
              spacing: 15,
              runSpacing: 15,
              children: [
                for (final action in actions)
                  GestureDetector(
                    onTap: () => _handleTap(context, action['label'] as String),
                    child: _buildTile(context, action, tileWidth),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }

  /// Quiet surface tile: brand-tinted icon chip over a hairline card. Replaces
  /// the old solid amber gradients, which clashed with tenant theming and had
  /// poor label contrast in dark mode.
  Widget _buildTile(
    BuildContext context,
    Map<String, Object> action,
    double width,
  ) {
    final theme = Theme.of(context);
    return Container(
      width: width,
      height: 96,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 10),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: theme.colorScheme.outlineVariant.withValues(alpha: 0.55),
        ),
        boxShadow: [
          BoxShadow(
            color: theme.shadowColor.withValues(alpha: 0.04),
            blurRadius: 12,
            offset: const Offset(0, 5),
          ),
        ],
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 40,
            height: 40,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AppConstants.sunflowerYellow.withValues(alpha: 0.18),
              borderRadius: BorderRadius.circular(13),
            ),
            child: Icon(
              action['icon'] as IconData,
              color: theme.colorScheme.primary,
              size: 20,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            context.tr(action['label'] as String),
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurface,
              fontSize: 10.5,
              fontWeight: FontWeight.w700,
              height: 1.2,
            ),
          ),
        ],
      ),
    );
  }

  void _handleTap(BuildContext context, String label) {
    final tenant = ProviderScope.containerOf(
      context,
    ).read(currentTenantProvider);
    if (label == "Fasting") {
      context.push('/fasting');
    } else if (label == "Life") {
      context.push('/more-hub');
    } else if (label == "Bible Quiz") {
      if (tenant?.settings?['game_arena'] == false) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              "'Bible Quiz' module has been disabled by the Superadmin. 🔒",
            ),
            backgroundColor: Colors.amber,
          ),
        );
        return;
      }
      // Route through go_router so the subscription-expiry redirect guard
      // in app_router.dart is enforced (Navigator.push bypassed it).
      context.push('/quiz');
    } else if (label == "Bible") {
      context.push('/bible');
    } else if (label == "Prayer Requests") {
      context.push('/prayer-wall');
    } else if (label == "Testimonies") {
      context.push('/testimonies');
    } else if (label == "Check-in") {
      context.push('/ride-scanner');
    } else if (label == "Sermons") {
      context.push('/sermons');
    } else if (label == "Events") {
      if (tenant?.settings?['events_management'] == false) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              "'Events' module has been disabled by the Superadmin. 🔒",
            ),
            backgroundColor: Colors.amber,
          ),
        );
        return;
      }
      context.push('/events');
    } else if (label == "Marketplace") {
      if (tenant?.settings?['marketplace'] == false) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              "'Marketplace' module has been disabled by the Superadmin. 🔒",
            ),
            backgroundColor: Colors.amber,
          ),
        );
        return;
      }
      context.push('/marketplace');
    } else if (label == "Notebook") {
      context.push('/notebook');
    } else if (label == "Carpso Ride") {
      context.push('/ride');
    } else if (label == "Radio") {
      if (tenant?.settings?['kingdom_radio'] == false) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              "'Radio' module has been disabled by the Superadmin. 🔒",
            ),
            backgroundColor: Colors.amber,
          ),
        );
        return;
      }
      context.push('/radio');
    }
  }
}
