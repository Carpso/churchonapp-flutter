import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:church_on_app/core/services/tenant_service.dart';
import 'package:church_on_app/core/services/recommendation_engine_service.dart';
import 'package:church_on_app/core/services/app_update_service.dart';
import 'package:church_on_app/core/services/birthday_service.dart';
import 'package:church_on_app/core/services/smart_prefetch_service.dart';
import 'package:church_on_app/core/services/offline_cache_service.dart';
import 'package:church_on_app/core/widgets/live_stream_indicator.dart';
import 'package:church_on_app/core/widgets/feature_lock.dart';
import 'package:church_on_app/core/widgets/onboarding_quick_start.dart';
import 'package:church_on_app/core/widgets/kael_explain_sheet.dart';
import 'package:church_on_app/features/connect/presentation/create_social_post_screen.dart';
import 'package:church_on_app/features/home/presentation/widgets/home_top_bar.dart';
import 'package:church_on_app/features/home/presentation/widgets/home_greeting_header.dart';

import 'package:church_on_app/features/home/presentation/widgets/home_quick_actions.dart';
import 'package:church_on_app/features/home/presentation/widgets/home_sparkle_grid.dart';
import 'package:church_on_app/features/home/presentation/widgets/home_latest_sermon.dart';
import 'package:church_on_app/features/home/presentation/widgets/home_event_timeline.dart';
import 'package:church_on_app/features/home/presentation/widgets/home_news.dart';
import 'package:church_on_app/features/home/presentation/widgets/home_daily_verse.dart';
import 'package:church_on_app/features/home/presentation/widgets/home_section_title.dart';
import 'package:church_on_app/features/home/presentation/widgets/home_streak_preview.dart';
import 'package:church_on_app/features/home/presentation/widgets/home_smart_reminder.dart';
import 'package:church_on_app/features/home/presentation/widgets/home_admin_dashboard.dart';
import 'package:church_on_app/features/home/presentation/widgets/home_hero_carousel.dart';
import 'package:church_on_app/features/home/presentation/widgets/home_promo_carousel.dart';
import 'package:church_on_app/features/home/presentation/widgets/home_subscription_paywall.dart';
import 'package:church_on_app/features/admin/presentation/special_offer_manager_screen.dart';
import 'package:church_on_app/features/admin/presentation/widgets/ad_banner_widget.dart';
import '../widgets/announcement_ticker.dart';

import 'package:church_on_app/core/providers/profile_provider.dart';
import 'package:church_on_app/core/providers/tenant_owner_provider.dart';
import 'package:church_on_app/features/home/data/sermon_service.dart';
import 'package:church_on_app/features/home/data/news_service.dart';
import 'package:church_on_app/features/marketplace/data/marketplace_service.dart';
import 'package:church_on_app/core/theme/app_theme.dart';
import 'package:church_on_app/core/utils/responsive.dart';

final unreadCountProvider = StreamProvider.autoDispose<int>((ref) {
  final supabase = Supabase.instance.client;
  final user = supabase.auth.currentUser ?? supabase.auth.currentSession?.user;
  if (user == null) return Stream.value(0);

  return supabase
      .from('notifications')
      .stream(primaryKey: ['id'])
      .eq('user_id', user.id)
      .map((rows) => rows.where((r) => r['is_read'] == false).length);
});

class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen>
    with AutomaticKeepAliveClientMixin {
  bool _showAdminPromo = false;

  final ScrollController _scrollCtrl = ScrollController();

  final Map<String, GlobalKey> _sectionKeys = {
    'actions': GlobalKey(),
    'sparkle': GlobalKey(),
    'sermons': GlobalKey(),
    'events': GlobalKey(),
    'recommended': GlobalKey(),
    'news': GlobalKey(),
  };

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _showWelcomeOverlay();
      _initPostAuthServices();
    });
  }

  Future<void> _initPostAuthServices() async {
    // Run critical data prefetch exactly once per app session; returning to
    // Home does not re-trigger a burst of 4 simultaneous network calls.
    if (_postAuthInitRunThisSession) return;
    _postAuthInitRunThisSession = true;

    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;
    if (!mounted) return;

    // Check for app updates. This now actually works (the previous
    // implementation silently no-op'd because `.maybeSingle()` on a 3-row table
    // always threw). `force: false` keeps the 6-hour throttle so returning to
    // Home repeatedly cannot spam the user with the dialog.
    unawaited(AppUpdateService.checkForUpdate(context));

    // Birthday celebration check
    unawaited(BirthdayService.checkAndShow(context, ref));

    // Prefetch data for offline resilience
    // Stagger background jobs so first frame isn't swamped by 4 simultaneous
    // network bursts — cache the important bits first, then harder work later.
    final tenant = ref.read(currentTenantProvider);
    final smartPrefetch = ref.read(smartPrefetchProvider);
    unawaited(smartPrefetch.prefetchAll(tenantId: tenant?.id));

    Future.delayed(const Duration(milliseconds: 600), () {
      if (!mounted) return;
      final cacheService = OfflineCacheService();
      final criticalCache = CriticalDataCache(
        cacheService,
        Supabase.instance.client,
      );
      unawaited(criticalCache.cacheAllCriticalData());
    });
  }

  /// At most one welcome overlay per app run, even if the persisted flag cannot
  /// be written (blocked storage / private mode). Without this, `initState` on
  /// every re-created Home showed the dialog again and again - the "blinks to
  /// the welcome page and back" loop.
  static bool _welcomeShownThisRun = false;

  /// Guards against re-fetching all critical data every time Home is recreated
  /// (it is AutomaticKeepAliveClientMixin, but tab switches still rebuild).
  static bool _postAuthInitRunThisSession = false;

  Future<void> _showWelcomeOverlay() async {
    if (_welcomeShownThisRun) return;
    final prefs = await SharedPreferences.getInstance();
    final hasSeen = prefs.getBool('coach_home_welcome') ?? false;
    if (hasSeen || !mounted) return;
    _welcomeShownThisRun = true;
    await prefs.setBool('coach_home_welcome', true);
    if (!mounted) return;
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        title: Row(
          children: [
            Icon(
              LucideIcons.sparkles,
              color: Theme.of(context).colorScheme.warning,
              size: 24,
            ),
            const SizedBox(width: 8),
            const Text(
              "Welcome!",
              style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _guideItem(
              LucideIcons.send,
              "Give",
              "Tap GIVE in your wallet to tithe or offer securely",
            ),
            _guideItem(
              LucideIcons.coins,
              "Church Coins",
              "Earn free coins daily or buy with Mobile Money",
            ),
            _guideItem(
              LucideIcons.badgePercent,
              "Redeem",
              "Spend coins at partner bookshops & coffee shops",
            ),
            _guideItem(
              LucideIcons.gamepad2,
              "Bible Quiz",
              "Test your knowledge and win coins",
            ),
            _guideItem(
              LucideIcons.users,
              "Connect",
              "Share testimonies and join prayer requests",
            ),
            const SizedBox(height: 12),
            Text(
              "Find help anytime from Profile > Support & Guides",
              style: TextStyle(
                color: Theme.of(
                  context,
                ).colorScheme.onSurface.withValues(alpha: 0.5),
                fontSize: 11,
              ),
            ),
          ],
        ),
        actions: [
          ElevatedButton(
            onPressed: () => Navigator.pop(context),
            style: ElevatedButton.styleFrom(
              backgroundColor: Theme.of(context).primaryColor,
              foregroundColor: Theme.of(context).colorScheme.onPrimary,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            child: const Text(
              "GET STARTED",
              style: TextStyle(fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
  }

  Widget _guideItem(IconData icon, String title, String desc) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            padding: const EdgeInsets.all(6),
            decoration: BoxDecoration(
              color: Theme.of(
                context,
              ).colorScheme.warning.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(
              icon,
              color: Theme.of(context).colorScheme.warning,
              size: 16,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 13,
                  ),
                ),
                Text(
                  desc,
                  style: TextStyle(
                    color: Theme.of(
                      context,
                    ).colorScheme.onSurface.withValues(alpha: 0.5),
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAdminPromoSection(Tenant? tenant) {
    final profile = ref.watch(profileProvider).value;
    final bool isAdmin = profile?.isAdminOrHigher ?? false;
    final bool isOwnerTeam = profile?.role == 'superadmin' ||
        profile?.role == 'coa_employee' ||
        profile?.role == 'employee';

    return Column(
      children: [
        // Special offers + ads are for EVERYONE — rendered whenever an active
        // offer exists. (Previously an ADMIN only saw them inside the COLLAPSED
        // "Admin & Promotions" section, so offers looked admin-hidden.)
        const HomePromoCarousel(),
        const SizedBox(height: 16),
        const AdBannerWidget(placement: 'home'),
        const SizedBox(height: 30),
        if (isAdmin) ...[
          GestureDetector(
            onTap: () => setState(() => _showAdminPromo = !_showAdminPromo),
            child: Container(
              margin: const EdgeInsets.only(bottom: 20),
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
              decoration: BoxDecoration(
                color: Theme.of(context).primaryColor.withValues(alpha: 0.1),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: Theme.of(context).primaryColor.withValues(alpha: 0.3),
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    LucideIcons.shieldCheck,
                    size: 18,
                    color: Theme.of(context).primaryColor,
                  ),
                  const SizedBox(width: 12),
                  const Expanded(
                    child: Text(
                      "ADMIN & PROMOTIONS",
                      style: TextStyle(
                        fontWeight: FontWeight.w900,
                        fontSize: 12,
                        letterSpacing: 1.2,
                      ),
                    ),
                  ),
                  Icon(
                    _showAdminPromo
                        ? LucideIcons.chevronUp
                        : LucideIcons.chevronDown,
                    size: 18,
                    color: Theme.of(context).colorScheme.onSurface.withValues(
                      alpha: 0.4,
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (_showAdminPromo) ...[
            const HomeAdminDashboard(),
            const SizedBox(height: 30),
            if (isOwnerTeam) ...[
              GestureDetector(
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (context) => const SpecialOfferManagerScreen(),
                  ),
                ),
                child: Container(
                  margin: const EdgeInsets.only(bottom: 16),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 14,
                  ),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: Theme.of(
                        context,
                      ).primaryColor.withValues(alpha: 0.3),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        LucideIcons.tag,
                        size: 18,
                        color: Theme.of(context).primaryColor,
                      ),
                      const SizedBox(width: 12),
                      const Expanded(
                        child: Text(
                          "MANAGE SPECIAL OFFERS",
                          style: TextStyle(
                            fontWeight: FontWeight.w900,
                            fontSize: 12,
                            letterSpacing: 1,
                          ),
                        ),
                      ),
                      Icon(
                        LucideIcons.chevronRight,
                        size: 18,
                        color: Theme.of(
                          context,
                        ).colorScheme.onSurface.withValues(alpha: 0.4),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ],
      ],
    );
  }


  @override
  Widget build(BuildContext context) {
    super.build(context);
    // Watch only identity-affecting tenant fields. Watching the whole Tenant
    // object rebuilt the entire home feed on every fresh instance (e.g.
    // pull-to-refresh reload()), causing the post-login flicker. The object
    // itself is read fresh at build time below.
    ref.watch(
      currentTenantProvider.select(
        (t) => (t?.id, t?.type, t?.subscriptionEndsAt?.toIso8601String()),
      ),
    );
    final tenant = ref.read(currentTenantProvider);
    final isExpired = tenant != null && tenant.isSubscriptionExpired;
    // Only the tenancy's OWNER TIER is ever asked to pay. Members and
    // non-owner leaders (assistant pastor/bishop, etc.) never see a paywall.
    final isOwner = ref.watch(isTenantOwnerProvider).value ?? false;
    // The onboarding fee prompt runs DURING the trial and after it: it is a
    // strong prompt, not a mandate (the church keeps working on Silver).
    // Bookshops pay no onboarding fee, so they are excluded.
    final needsOnboarding =
        tenant != null && tenant.isChurch && !tenant.onboardingFeePaid;
    final showUpgradeCard = isOwner && needsOnboarding;

    final bottomInset =
        MediaQuery.of(context).padding.bottom + kBottomNavigationBarHeight;
    final hPad = Responsive.hPadding(context);

    return Scaffold(
      body: SafeArea(
        top: true,
        bottom: false,
        child: RefreshIndicator(
          onRefresh: () async {
            // Capture the container BEFORE the await: `ref` is unsafe after
            // unmount (tab switch/tenant change mid-refresh crashed with
            // "Using ref when unmounted"). Container methods stay safe.
            final container = ProviderScope.containerOf(context, listen: false);
            // Refresh IN PLACE. Never invalidate the profile (or reset the
            // tenant) — that drops them to a loading state and flashes the
            // whole home header while the drag spinner is still showing.
            container.read(profileProvider.notifier).refresh();
            await container.read(currentTenantProvider.notifier).reload();
            // Re-fetch feed content. These are consumed with
            // `skipLoadingOnRefresh: true`, so their cards stay on screen
            // (no shimmer flash) until fresh data arrives.
            container.invalidate(latestSermonsProvider);
            container.invalidate(publicNewsProvider);
            container.invalidate(productsProvider);
          },
          child: CustomScrollView(
            controller: _scrollCtrl,
            slivers: [
              SliverToBoxAdapter(child: HomeTopBar(tenant: tenant)),
              SliverPadding(
                padding: EdgeInsets.symmetric(horizontal: hPad),
                sliver: isExpired && isOwner
                    // After the trial the onboarding fee is mandatory (it is
                    // what opens even the paid tier), so the page is the
                    // paywall. During the trial it is only a prompt below.
                    ? SliverToBoxAdapter(
                        child: HomeSubscriptionPaywall(tenant: tenant),
                      )
                    : SliverList(
                        delegate: SliverChildListDelegate([
                          // During the trial: a prompt, not a block.
                          if (showUpgradeCard) ...[
                            HomeSubscriptionPaywall(tenant: tenant),
                            const SizedBox(height: 4),
                          ],
                          const AnnouncementTicker(),
                          const SizedBox(height: 16),
                          FeatureLock(
                            featureKey: 'live_streaming',
                            showLockIcon: false,
                            child: const LiveStreamIndicator(),
                          ),
                          const SizedBox(height: 20),

                          // Personalised welcome first, then today's Word, then
                          // the church/streak cards, then the action grid.
                          // (The greeting used to sit BELOW the action grid,
                          // which made the top of Home feel anonymous.)
                          const HomeGreetingHeader(),
                          const SizedBox(height: 18),
                          const HomeDailyVerse(),
                          const SizedBox(height: 20),
                          const HomeHeroCarousel(),
                          const SizedBox(height: 20),
                          const HomeStreakPreview(),
                          const SizedBox(height: 20),
                          const OnboardingQuickStart(),
                          const SizedBox(height: 20),
                          if (tenant == null) const HomeSmartReminder(),
                          const SizedBox(height: 20),
                          Padding(
                            key: _sectionKeys['actions'],
                            padding: EdgeInsets.zero,
                            child: const HomeQuickActions(),
                          ),
                          const SizedBox(height: 30),

                          // Service priority per user feedback: latest sermon
                          // + events sit directly under quick actions.
                          Padding(
                            key: _sectionKeys['sermons'],
                            padding: EdgeInsets.zero,
                            child: const HomeLatestSermon(),
                          ),
                          const SizedBox(height: 30),
                          Padding(
                            key: _sectionKeys['events'],
                            padding: EdgeInsets.zero,
                            child: const HomeEventTimeline(),
                          ),
                          const SizedBox(height: 30),

                          // Collapsible Admin & Promo Section (Special Offer)
                          _buildAdminPromoSection(tenant),

                          Padding(
                            key: _sectionKeys['sparkle'],
                            padding: EdgeInsets.zero,
                            child: const HomeSectionTitle(
                              title: "Marketplace Picks",
                            ),
                          ),
                          const HomeSparkleGrid(),
                          const SizedBox(height: 30),
                          Padding(
                            key: _sectionKeys['recommended'],
                            padding: EdgeInsets.zero,
                            child: const RecommendationCarouselWidget(),
                          ),
                          const SizedBox(height: 30),
                          Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Padding(
                                key: _sectionKeys['news'],
                                padding: EdgeInsets.zero,
                                child: const HomeSectionTitle(title: "News"),
                              ),
                              Padding(
                                padding: const EdgeInsets.only(left: 10, bottom: 15),
                                child: Text(
                                  "Disclaimer: Church On App is not affiliated with any news providers. All content belongs to respective owners.",
                                  style: TextStyle(
                                    fontSize: 11,
                                    color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.4),
                                    fontStyle: FontStyle.italic,
                                  ),
                                ),
                              ),
                              const HomeNews(),
                            ],
                          ),
                          SizedBox(height: 120 + bottomInset),
                        ]),
                      ),
              ),
            ],
          ),
        ),
      ),
      floatingActionButton: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          // Home tab "Understand with Kael" — context-aware help for the app.
          FloatingActionButton.small(
            heroTag: 'homeKaelFab',
            tooltip: 'Understand with Kael',
            elevation: 2,
            backgroundColor: Theme.of(context).colorScheme.surface,
            foregroundColor: Colors.amber,
            onPressed: () => showKaelExplainSheet(
              context,
              action: 'exegesis',
              title: kKaelTabHelp[0]!.title,
              prompt: kKaelTabHelp[0]!.prompt,
            ),
            child: const Icon(LucideIcons.sparkles, size: 18),
          ),
          const SizedBox(height: 18),
          FloatingActionButton(
            heroTag: 'homeFab',
            tooltip: 'Create new post',
            onPressed: () => Navigator.push(
              context,
              MaterialPageRoute(
                builder: (context) => const CreateSocialPostScreen(),
              ),
            ),
            backgroundColor: Theme.of(context).primaryColor,
            child: Icon(
              LucideIcons.plus,
              color: Theme.of(context).colorScheme.onPrimary,
            ),
          ),
        ],
      ),
    );
  }
}
