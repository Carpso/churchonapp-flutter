import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:go_router/go_router.dart';

import '../../events/presentation/events_screen.dart';
import '../../jobs/presentation/jobs_portal_screen.dart';
import '../../logistics/presentation/map_screen.dart';
import '../../kids/presentation/kids_zone_screen.dart';
import '../../media/presentation/radio_screen.dart';
import 'package:church_on_app/features/transport/presentation/rider_onboarding_screen.dart';
import '../../bible_quiz/presentation/bible_quiz_hub_screen.dart';
import 'package:church_on_app/features/logistics/presentation/church_commute_screen.dart';
import 'package:church_on_app/core/services/tenant_service.dart';
import 'package:church_on_app/core/providers/profile_provider.dart';
import 'package:church_on_app/features/home/presentation/discover_screen.dart';
import 'package:church_on_app/features/disciple/presentation/discipleship_screen.dart';
import 'package:church_on_app/features/modules/media/presentation/worship_lyrics_screen.dart';
import 'package:church_on_app/features/admin/presentation/year_planner_screen.dart';
import 'package:church_on_app/features/connect/presentation/interchurch_network_screen.dart';
import 'package:church_on_app/features/connect/presentation/network_activity_screen.dart';
import 'package:church_on_app/features/finance/presentation/tithe_card_screen.dart';
import 'package:church_on_app/features/connect/presentation/pastors_corner_screen.dart';
import 'package:church_on_app/features/modules/jobs/presentation/my_jobs_screen.dart';
import 'package:church_on_app/features/modules/jobs/presentation/my_applications_screen.dart';
import 'package:church_on_app/features/connect/presentation/poll_creator_screen.dart';
import 'package:church_on_app/features/connect/presentation/create_klip_screen.dart';
import 'package:church_on_app/features/transport/presentation/ride_history_screen.dart';
import 'package:church_on_app/features/home/presentation/news_list_screen.dart';
import 'package:church_on_app/features/home/presentation/branch_locator_screen.dart';
import 'package:church_on_app/features/transport/presentation/sos_trigger_screen.dart';

class MoreHubScreen extends ConsumerWidget {
  const MoreHubScreen({super.key});

  bool _isFeatureEnabled(Tenant? tenant, String key) {
    if (tenant == null) return true;
    return tenant.settings?[key] ?? true;
  }

  void _handleNavigation(BuildContext context, Tenant? tenant, String label,
      String key, Widget destination) {
    if (!_isFeatureEnabled(tenant, key)) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(
            "'$label' has been disabled for this church by the Superadmin."),
        backgroundColor: Colors.amber,
      ));
      return;
    }
    Navigator.push(
        context, MaterialPageRoute(builder: (context) => destination));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tenant = ref.watch(currentTenantProvider);
    final profile = ref.watch(profileProvider).value;
    final isAdmin = profile?.isLeadershipTeam ?? false;
    final theme = Theme.of(context);

    return Scaffold(
      backgroundColor: theme.scaffoldBackgroundColor,
      appBar: AppBar(
        title: const Text("Life & Modules",
            style: TextStyle(fontWeight: FontWeight.bold)),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(25),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _sectionTitle("Worship & Media"),
            _moduleGrid([
              _ModuleItem("Radio", LucideIcons.radio, Colors.red,
                  () => _handleNavigation(context, tenant, "Radio", "kingdom_radio", const RadioScreen())),
              _ModuleItem("Bible Quizzing", LucideIcons.brainCircuit, theme.primaryColor.withValues(alpha: 0.8),
                  () => _handleNavigation(context, tenant, "Bible Quizzing", "game_arena", const BibleQuizHubScreen())),
              _ModuleItem("Song Lyrics", LucideIcons.music, Colors.pink,
                  () => _handleNavigation(context, tenant, "Song Lyrics", "worship_lyrics", const WorshipLyricsScreen())),
              _ModuleItem("Kids Zone", LucideIcons.gamepad2, Colors.deepPurple,
                  () => _handleNavigation(context, tenant, "Kids Zone", "kids_zone", const KidsZoneScreen())),
              _ModuleItem("Kael AI", LucideIcons.sparkles, Colors.amber.shade700,
                  () => context.push('/kael-chat')),
            ]),
            _sectionTitle("Community"),
            _moduleGrid([
              _ModuleItem("Communities", LucideIcons.users, theme.primaryColor,
                  () => context.push('/communities')),
              _ModuleItem("Testimonies", LucideIcons.flame, Colors.orange,
                  () => context.push('/testimonies')),
              _ModuleItem("Prayer Wall", LucideIcons.heartHandshake, Colors.teal,
                  () => context.push('/prayer-wall')),
              _ModuleItem("Klips", LucideIcons.video, Colors.redAccent,
                  () => context.push('/kingdom-klips')),
              _ModuleItem("Create Klip", LucideIcons.clapperboard, Colors.deepOrange,
                  () => _handleNavigation(context, tenant, "Create Klip", "klips", const CreateKlipScreen())),
              _ModuleItem("Discover", LucideIcons.compass, Colors.indigo,
                  () => _handleNavigation(context, tenant, "Discover", "discover", const DiscoverScreen())),
              _ModuleItem("News", LucideIcons.newspaper, Colors.blueGrey,
                  () => _handleNavigation(context, tenant, "News", "news", const NewsListScreen())),
            ]),
            _sectionTitle("Ministry & Network"),
            _moduleGrid([
              _ModuleItem("Pastors Corner", LucideIcons.mic2, Colors.deepOrange,
                  () => _handleNavigation(context, tenant, "Pastors Corner", "pastors_corner", const PastorsCornerScreen())),
              _ModuleItem("Interchurch Network", LucideIcons.network, Colors.indigo,
                  () => _handleNavigation(context, tenant, "Interchurch Network", "interchurch_network", const InterchurchNetworkScreen())),
              _ModuleItem("Network Activity", LucideIcons.activity, Colors.cyan,
                  () => _handleNavigation(context, tenant, "Network Activity", "network_activity", const NetworkActivityScreen())),
              _ModuleItem("Poll Creator", LucideIcons.vote, Colors.deepPurple,
                  () => _handleNavigation(context, tenant, "Poll Creator", "polls", const PollCreatorScreen())),
              _ModuleItem("Discipleship", LucideIcons.graduationCap, Colors.teal,
                  () => _handleNavigation(context, tenant, "Discipleship", "discipleship", const DiscipleshipScreen())),
              _ModuleItem("Year Planner", LucideIcons.calendarDays, Colors.blue,
                  () => _handleNavigation(context, tenant, "Year Planner", "year_planner", const YearPlannerScreen())),
            ]),
            _sectionTitle("Events, Serve & Giving"),
            _moduleGrid([
              _ModuleItem("Events & Calendar", LucideIcons.calendar, theme.primaryColor,
                  () => _handleNavigation(context, tenant, "Events", "events_management", const EventsScreen())),
              _ModuleItem("Jobs & Serve", LucideIcons.briefcase, Colors.green,
                  () => _handleNavigation(context, tenant, "Jobs & Serve", "jobs_portal", const JobsPortalScreen())),
              _ModuleItem("My Jobs", LucideIcons.briefcase, Colors.green.shade700,
                  () => _handleNavigation(context, tenant, "My Jobs", "my_jobs", const MyJobsScreen())),
              _ModuleItem("My Applications", LucideIcons.fileText, Colors.lightBlue,
                  () => _handleNavigation(context, tenant, "My Applications", "my_applications", const MyApplicationsScreen())),
              _ModuleItem("Tithe Card", LucideIcons.creditCard, Colors.amber.shade800,
                  () => _handleNavigation(context, tenant, "Tithe Card", "tithe_card", const TitheCardScreen())),
            ]),
            _sectionTitle("Transport & Safety"),
            _moduleGrid([
              _ModuleItem("Church Commute", LucideIcons.bus, Colors.blue,
                  () => _handleNavigation(context, tenant, "Church Commute", "logistics_&_tracking", const ChurchCommuteScreen())),
              _ModuleItem("Maps", LucideIcons.map, Colors.orange,
                  () => _handleNavigation(context, tenant, "Maps", "logistics_&_tracking", const MapScreen())),
              _ModuleItem("Branch Locator", LucideIcons.mapPin, Colors.teal,
                  () => _handleNavigation(context, tenant, "Branch Locator", "branch_locator", const BranchLocatorScreen())),
              _ModuleItem("Drive & Earn", LucideIcons.car, Colors.green,
                  () => _handleNavigation(context, tenant, "Drive & Earn", "logistics_&_tracking", const RiderOnboardingScreen())),
              _ModuleItem("Ride History", LucideIcons.history, Colors.blueGrey,
                  () => _handleNavigation(context, tenant, "Ride History", "ride_history", const RideHistoryScreen())),
              _ModuleItem("SOS Emergency", LucideIcons.siren, Colors.redAccent,
                  () => _handleNavigation(context, tenant, "SOS Emergency", "sos", const SosTriggerScreen())),
            ]),
            if (isAdmin) ...[
              const SizedBox(height: 10),
              _sectionTitle("Administration"),
              _buildAdminBanner(context),
            ],
            const SizedBox(height: 30),
          ],
        ),
      ),
    );
  }

  Widget _sectionTitle(String title) {
    return Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 14),
      child: Text(title,
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
    );
  }

  Widget _moduleGrid(List<_ModuleItem> items) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: GridView.count(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        crossAxisCount: 2,
        mainAxisSpacing: 15,
        crossAxisSpacing: 15,
        childAspectRatio: 1.1,
        children: items
            .map((item) => _buildModuleCard(
                  context: null,
                  title: item.title,
                  icon: item.icon,
                  color: item.color,
                  onTap: item.onTap,
                ))
            .toList(),
      ),
    );
  }

  Widget _buildModuleCard({
    BuildContext? context,
    required String title,
    required IconData icon,
    required Color color,
    required VoidCallback onTap,
  }) {
    return Builder(builder: (context) {
      final theme = Theme.of(context);
      final isDark = theme.brightness == Brightness.dark;
      return GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(15),
          decoration: BoxDecoration(
            color: isDark ? theme.colorScheme.surface : Colors.white,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: theme.dividerColor.withValues(alpha: 0.12)),
            boxShadow: [
              BoxShadow(
                  color: color.withValues(alpha: 0.06),
                  blurRadius: 10,
                  offset: const Offset(0, 5))
            ],
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.1), shape: BoxShape.circle),
                child: Icon(icon, color: color, size: 28),
              ),
              const SizedBox(height: 15),
              Text(title,
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis),
            ],
          ),
        ),
      );
    });
  }

  Widget _buildAdminBanner(BuildContext context) {
    return GestureDetector(
      onTap: () => context.push('/admin-hub'),
      child: Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: Colors.black,
          borderRadius: BorderRadius.circular(20),
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(15)),
              child: const Icon(LucideIcons.shieldCheck,
                  color: Colors.white, size: 24),
            ),
            const SizedBox(width: 20),
            const Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text("Admin Hub",
                      style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          fontSize: 15)),
                  Text("Manage members, finance & streams",
                      style: TextStyle(color: Colors.white70, fontSize: 12)),
                ],
              ),
            ),
            const Icon(LucideIcons.chevronRight, color: Colors.white54),
          ],
        ),
      ),
    );
  }
}

class _ModuleItem {
  final String title;
  final IconData icon;
  final Color color;
  final VoidCallback onTap;
  const _ModuleItem(this.title, this.icon, this.color, this.onTap);
}
