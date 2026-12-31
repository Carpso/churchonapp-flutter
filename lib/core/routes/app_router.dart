import 'package:flutter/material.dart';
import 'package:church_on_app/features/church/presentation/church_officers_screen.dart';
import 'package:church_on_app/features/church/presentation/ordination_screen.dart';
import 'package:church_on_app/features/church/presentation/branch_licensing_screen.dart';
import 'package:church_on_app/features/finance/presentation/church_payment_accounts_screen.dart';
import 'package:church_on_app/features/modules/events/presentation/business_meetings_screen.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:church_on_app/features/navigation/presentation/main_navigation_shell.dart';
import 'package:church_on_app/features/auth/presentation/login_screen.dart';
import 'package:church_on_app/features/auth/presentation/signup_screen.dart';
import 'package:church_on_app/features/auth/presentation/onboarding_screen.dart';
import 'package:church_on_app/features/auth/presentation/select_church_screen.dart'
    show SelectTenantScreen;
import 'package:church_on_app/features/auth/presentation/landing_screen.dart';

import 'package:church_on_app/features/auth/presentation/splash_screen.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:church_on_app/features/home/presentation/home_screen.dart';
import 'package:church_on_app/features/home/presentation/sermon_library_screen.dart';
import 'package:church_on_app/features/home/presentation/post_sermon_screen.dart';
import 'package:church_on_app/features/home/presentation/sermon_by_id_screen.dart';
import 'package:church_on_app/features/transport/presentation/map_navigation_screen.dart';
import 'package:church_on_app/features/transport/presentation/ride_request_screen.dart';
import 'package:church_on_app/features/connect/presentation/connect_screen.dart';
import 'package:church_on_app/features/connect/presentation/church_social_profile_screen.dart';
import 'package:church_on_app/features/connect/presentation/followers_screen.dart';
import 'package:church_on_app/features/connect/presentation/saved_posts_screen.dart';
import 'package:church_on_app/features/finance/presentation/giving_screen.dart';
import 'package:church_on_app/features/finance/presentation/bill_payment_screen.dart';
import 'package:church_on_app/features/profile/presentation/profile_screen.dart';
import 'package:church_on_app/features/modules/jobs/presentation/jobs_portal_screen.dart';
import 'package:church_on_app/features/modules/jobs/presentation/job_details_screen.dart';
import 'package:church_on_app/features/modules/jobs/presentation/job_by_id_screen.dart';
import 'package:church_on_app/features/modules/jobs/presentation/manage_applications_screen.dart';
import 'package:church_on_app/features/modules/jobs/data/job_model.dart';
import 'package:church_on_app/features/connect/presentation/audio_call_screen.dart';
import 'package:church_on_app/features/connect/presentation/incoming_call_screen.dart';
import 'package:church_on_app/features/connect/presentation/prayer_wall_screen.dart';
import 'package:church_on_app/features/connect/data/call_service.dart';
import 'package:church_on_app/features/modules/events/presentation/event_details_screen.dart';
import 'package:church_on_app/features/modules/events/presentation/events_screen.dart';
import 'package:church_on_app/features/events/data/event_service.dart';
import 'package:church_on_app/features/finance/presentation/partner_redemption_screen.dart';
import 'package:church_on_app/features/admin/presentation/church_audit_screen.dart';
import 'package:church_on_app/features/admin/presentation/reporting_screen.dart';
import 'package:church_on_app/features/attendance/presentation/member_transfer_screen.dart';
import 'package:church_on_app/features/attendance/presentation/membership_classes_screen.dart';
import 'package:church_on_app/features/attendance/presentation/pastoral_care_screen.dart';
import 'package:church_on_app/features/admin/presentation/manage_partners_screen.dart';
import 'package:church_on_app/features/admin/presentation/church_directory_edit_screen.dart';
import '../providers/auth_provider.dart';
import '../providers/onboarding_provider.dart';
import '../services/tenant_service.dart';
import '../services/navigation_service.dart';
import 'package:church_on_app/features/connect/presentation/chat_messenger_screen.dart';
import 'package:church_on_app/features/bible/presentation/daily_devotions_screen.dart';
import 'package:church_on_app/features/finance/presentation/multi_currency_wallet_screen.dart';
import 'package:church_on_app/features/finance/presentation/receipt_screen.dart';
import 'package:church_on_app/features/finance/presentation/transaction_alerts_screen.dart';
import 'package:church_on_app/features/admin/presentation/church_invite_screen.dart';
import 'package:church_on_app/features/auth/presentation/join_church_screen.dart';
import 'package:church_on_app/features/connect/presentation/klip_detail_screen.dart';
import 'package:church_on_app/features/connect/presentation/post_detail_screen.dart';
import 'package:church_on_app/features/profile/presentation/privacy_policy_screen.dart';
import 'package:church_on_app/features/profile/presentation/terms_of_service_screen.dart';
import 'package:church_on_app/features/profile/presentation/about_screen.dart';
import 'package:church_on_app/features/support/presentation/support_hub_screen.dart';
import 'package:church_on_app/features/admin/presentation/expansion_leads_screen.dart';
import 'package:church_on_app/features/admin/presentation/member_management_screen.dart';
import 'package:church_on_app/features/modules/logistics/presentation/live_map_screen.dart';
import 'package:church_on_app/features/modules/logistics/presentation/fleet_management_screen.dart';
import 'package:church_on_app/features/admin/presentation/people_care_screen.dart';
import 'package:church_on_app/features/admin/presentation/households_screen.dart';
import 'package:church_on_app/features/admin/presentation/service_plans_screen.dart';
import 'package:church_on_app/features/admin/presentation/visitor_retention_screen.dart';
import 'package:church_on_app/features/admin/presentation/volunteer_rota_screen.dart';
import 'package:church_on_app/features/admin/presentation/people_search_screen.dart';
import 'package:church_on_app/features/admin/presentation/delegations_screen.dart';
import 'package:church_on_app/features/admin/presentation/event_scheduler_screen.dart';
import 'package:church_on_app/features/admin/presentation/carpso_driver_approval_screen.dart';
import 'package:church_on_app/features/admin/presentation/emergency_shutdown_screen.dart';
import 'package:church_on_app/features/admin/presentation/ad_management_screen.dart';
import 'package:church_on_app/features/admin/presentation/report_creator_screen.dart';
import 'package:church_on_app/features/admin/presentation/job_notifications_screen.dart';
import 'package:church_on_app/features/profile/presentation/role_onboarding_screen.dart';
import 'package:church_on_app/features/profile/presentation/security_screen.dart';
import 'package:church_on_app/features/profile/presentation/active_sessions_screen.dart';
import 'package:church_on_app/features/admin/presentation/role_approval_screen.dart';
import 'package:church_on_app/features/admin/presentation/custom_role_management_screen.dart';
import 'package:church_on_app/features/admin/presentation/writer_approval_screen.dart';
import 'package:church_on_app/features/admin/presentation/order_tracking_screen.dart';
import 'package:church_on_app/features/admin/presentation/pastor_dashboard_screen.dart';
import 'package:church_on_app/features/admin/presentation/apostle_dashboard_screen.dart';
import 'package:church_on_app/features/admin/presentation/coa_employee_dashboard.dart';
import 'package:church_on_app/features/admin/presentation/bookshop_dashboard_screen.dart';
import 'package:church_on_app/features/home/presentation/live_stream_screen.dart';
import 'package:church_on_app/features/admin/presentation/member_attendance_screen.dart';
import 'package:church_on_app/features/marketplace/presentation/bookshop_workspace_screen.dart';
import 'package:church_on_app/features/admin/presentation/year_planner_screen.dart';
import 'package:church_on_app/features/admin/presentation/pastor_bishop_report_screen.dart';
import 'package:church_on_app/features/admin/presentation/media_upload_screen.dart';
import 'package:church_on_app/features/admin/presentation/global_broadcast_screen.dart';
import 'package:church_on_app/features/admin/presentation/finance_dashboard_screen.dart';
import 'package:church_on_app/features/admin/presentation/prophetic_heatmap_screen.dart';
import 'package:church_on_app/features/admin/presentation/rider_dashboard_screen.dart';
import 'package:church_on_app/features/admin/presentation/writer_dashboard_screen.dart';
import 'package:church_on_app/features/admin/presentation/attendance_scanner_screen.dart';
import 'package:church_on_app/features/admin/presentation/admin_hub_screen.dart';
import 'package:church_on_app/features/modules/navigation/presentation/more_hub_screen.dart';
import 'package:church_on_app/features/home/presentation/fasting_tracker_screen.dart';
import 'package:church_on_app/features/modules/media/presentation/radio_screen.dart';
import 'package:church_on_app/features/modules/media/presentation/kael_chat_screen.dart';
import 'package:church_on_app/features/navigation/presentation/carpso_ride_scanner_screen.dart';
import 'package:church_on_app/features/profile/presentation/account_settings_screen.dart';
import 'package:church_on_app/features/profile/presentation/verification_request_screen.dart';
import 'package:church_on_app/features/profile/presentation/referral_system_screen.dart';
import 'package:church_on_app/features/finance/presentation/coa_missions_donate_screen.dart';
import 'package:church_on_app/features/profile/presentation/church_referral_screen.dart';
import 'package:church_on_app/features/profile/presentation/writer_application_screen.dart';
import 'package:church_on_app/features/marketplace/presentation/cart_screen.dart';
import 'package:church_on_app/features/marketplace/presentation/checkout_screen.dart';
import 'package:church_on_app/features/church/presentation/church_schedule_screen.dart';
import 'package:church_on_app/features/marketplace/presentation/marketplace_screen.dart';
import 'package:church_on_app/features/marketplace/presentation/vendor_dashboard_screen.dart';
import 'package:church_on_app/features/admin/presentation/ministry_management_screen.dart';
import 'package:church_on_app/features/admin/presentation/ministry_schedule_screen.dart';
import 'package:church_on_app/features/admin/presentation/news_management_screen.dart';
import 'package:church_on_app/features/profile/presentation/emergency_contacts_screen.dart';
import 'package:church_on_app/features/connect/presentation/poll_creator_screen.dart';
import 'package:church_on_app/features/marketplace/presentation/bookshop_onboarding_screen.dart';
import 'package:church_on_app/features/profile/presentation/camera_settings_screen.dart';
import 'package:church_on_app/features/connect/presentation/interchurch_network_screen.dart';
import 'package:church_on_app/features/connect/presentation/network_activity_screen.dart';
import 'package:church_on_app/features/connect/presentation/pastors_corner_screen.dart';
import 'package:church_on_app/features/home/presentation/discover_screen.dart';
import 'package:church_on_app/features/admin/presentation/system_docs_screen.dart';
import 'package:church_on_app/features/admin/presentation/database_setup_screen.dart';
import 'package:church_on_app/features/profile/presentation/feature_request_screen.dart';
import 'package:church_on_app/features/auth/presentation/forgot_password_screen.dart';
import 'package:church_on_app/features/auth/presentation/reset_password_screen.dart';
import 'package:church_on_app/features/auth/presentation/two_factor_setup_screen.dart';
import 'package:church_on_app/features/disciple/presentation/discipleship_screen.dart';
import 'package:church_on_app/features/notebook/presentation/notebook_screen.dart';
import 'package:church_on_app/features/transport/presentation/rider_onboarding_screen.dart';
import 'package:church_on_app/features/transport/presentation/driver_portal_screen.dart';
import 'package:church_on_app/features/logistics/presentation/church_commute_screen.dart';
import 'package:church_on_app/features/admin/presentation/financial_report_screen.dart';
// NOTE: go_live_screen.dart is deliberately NOT imported. It is a dead screen
// with zero call sites - the `/go-live` route redirects to `/live-studio`
// instead (see below). Importing it was the only `flutter analyze` warning in
// the project, and warnings are FATAL in the CI analyze gate, so a dead import
// alone was breaking the pipeline. The file itself is kept untouched per the
// do-not-delete rule.
import 'package:church_on_app/features/admin/presentation/member_directory_screen.dart';
import 'package:church_on_app/features/admin/presentation/platform_ad_screen.dart';
import 'package:church_on_app/features/admin/presentation/radio_station_management_screen.dart';
import 'package:church_on_app/features/admin/presentation/role_quick_actions.dart';
import 'package:church_on_app/features/admin/presentation/service_report_form_screen.dart';
import 'package:church_on_app/features/admin/presentation/sos_alerts_management_screen.dart';
import 'package:church_on_app/features/admin/presentation/streaming_config_screen.dart';
import 'package:church_on_app/features/modules/live_streaming/presentation/live_stream_studio_screen.dart';
import 'package:church_on_app/features/admin/presentation/turnover_tax_ledger_screen.dart';
import 'package:church_on_app/features/admin/presentation/volunteer_schedule_screen.dart';
import 'package:church_on_app/features/auth/presentation/two_factor_verify_screen.dart';
import 'package:church_on_app/features/bible/presentation/bible_books_audit_screen.dart';
import 'package:church_on_app/features/bible/presentation/bible_screen.dart';
import 'package:church_on_app/features/bible/presentation/parallel_bible_screen.dart';
import 'package:church_on_app/features/bible/presentation/verse_of_the_day_screen.dart';
import 'package:church_on_app/features/weather/presentation/weather_alert_settings_screen.dart';
import 'package:church_on_app/features/bible_study/presentation/bible_study_create_screen.dart';
import 'package:church_on_app/features/bible_study/presentation/bible_study_detail_screen.dart';
import 'package:church_on_app/features/bible_study/presentation/bible_study_list_screen.dart';
import 'package:church_on_app/features/bible/presentation/deep_study_suite_screen.dart';
import 'package:church_on_app/features/connect/presentation/create_klip_screen.dart';
import 'package:church_on_app/features/data_import/presentation/data_import_screen.dart';
import 'package:church_on_app/features/admin/presentation/feature_toggles_screen.dart';
import 'package:church_on_app/features/admin/presentation/platform_analytics_screen.dart';
import 'package:church_on_app/features/admin/presentation/webview_analytics_screen.dart';
import 'package:church_on_app/features/admin/presentation/bank_review_screen.dart';
import 'package:church_on_app/features/admin/presentation/bookshop_verification_screen.dart';
import 'package:church_on_app/features/admin/presentation/recycle_bin_screen.dart';
import 'package:church_on_app/features/admin/presentation/seller_approval_screen.dart';
import 'package:church_on_app/features/admin/presentation/application_terms_admin_screen.dart';
import 'package:church_on_app/features/marketplace/presentation/seller_application_screen.dart';
import 'package:church_on_app/features/admin/presentation/product_analytics_screen.dart';
import 'package:church_on_app/features/admin/presentation/ai_health_screen.dart';
import 'package:church_on_app/features/admin/presentation/tenant_owners_screen.dart';
import 'package:church_on_app/features/modules/kids/presentation/kids_zone_screen.dart';
import 'package:church_on_app/features/finance/presentation/giving_history_screen.dart';
import 'package:church_on_app/features/finance/presentation/offering_basket_manager_screen.dart';
import 'package:church_on_app/features/finance/presentation/offering_basket_summary_screen.dart';
import 'package:church_on_app/features/finance/presentation/my_pledges_screen.dart';
import 'package:church_on_app/features/finance/presentation/qr_payment_screen.dart';
import 'package:church_on_app/features/finance/presentation/pay_by_qr_screen.dart';
import 'package:church_on_app/features/finance/presentation/payment_complete_screen.dart';
import 'package:church_on_app/features/finance/presentation/tithe_card_screen.dart';
import 'package:church_on_app/features/fundraising/presentation/contribute_screen.dart';
import 'package:church_on_app/features/fundraising/presentation/create_fundraising_screen.dart';
import 'package:church_on_app/features/fundraising/presentation/create_group_contribution_screen.dart';
import 'package:church_on_app/features/fundraising/presentation/fundraising_detail_screen.dart';
import 'package:church_on_app/features/fundraising/presentation/fundraising_list_screen.dart';
import 'package:church_on_app/features/fundraising/presentation/group_contribution_detail_screen.dart';
import 'package:church_on_app/features/fundraising/presentation/group_contribution_list_screen.dart';
import 'package:church_on_app/features/home/presentation/branch_locator_screen.dart';
import 'package:church_on_app/features/home/presentation/news_list_screen.dart';
import 'package:church_on_app/features/home/presentation/news_detail_screen.dart';
import 'package:church_on_app/features/home/data/news_service.dart';
import 'package:church_on_app/features/home/presentation/song_lyrics_screen.dart';
import 'package:church_on_app/features/home/presentation/tech_fast_blocker.dart';
import 'package:church_on_app/features/modules/ai_sermon_notes/presentation/ai_sermon_notes_screen.dart';
import 'package:church_on_app/features/modules/bible_quiz/presentation/bible_quiz_arena_screen.dart';
import 'package:church_on_app/features/modules/bible_quiz/data/pvp_service.dart';
import 'package:church_on_app/features/modules/bible_quiz/presentation/bible_quiz_hub_screen.dart';
import 'package:church_on_app/features/admin/presentation/migration_import_screen.dart';
import 'package:church_on_app/features/admin/presentation/streaming_admin_screen.dart';
import 'package:church_on_app/features/modules/bible_quiz/presentation/quiz_hosting_screen.dart';
import 'package:church_on_app/features/modules/bible_quiz/presentation/quiz_set_questions_screen.dart';
import 'package:church_on_app/features/modules/bible_quiz/presentation/quiz_bracket_screen.dart';
import 'package:church_on_app/features/modules/bible_quiz/presentation/quiz_spectator_screen.dart';
import 'package:church_on_app/features/modules/bible_quiz/presentation/quiz_ops_monitor_screen.dart';
import 'package:church_on_app/features/modules/bible_quiz/presentation/church_competition_lobby_screen.dart';
import 'package:church_on_app/features/modules/bible_quiz/presentation/quiz_invite_handler_screen.dart';
import 'package:church_on_app/features/modules/church_website/presentation/church_website_builder_screen.dart';
import 'package:church_on_app/features/modules/church_website/presentation/public_church_website_screen.dart';
import 'package:church_on_app/features/modules/crm_donor_management/presentation/crm_donor_screen.dart';
import 'package:church_on_app/features/modules/events/presentation/event_ticket_scanner_screen.dart';
import 'package:church_on_app/features/modules/events/presentation/event_by_id_screens.dart';
import 'package:church_on_app/features/modules/events/presentation/ticket_detail_screen.dart';
import 'package:church_on_app/features/modules/jobs/presentation/my_applications_screen.dart';
import 'package:church_on_app/features/modules/jobs/presentation/my_jobs_screen.dart';
import 'package:church_on_app/features/modules/jobs/presentation/post_job_screen.dart';
import 'package:church_on_app/features/modules/live_streaming/presentation/live_streaming_screen.dart';
import 'package:church_on_app/features/modules/live_streaming/presentation/stream_analytics_screen.dart';
import 'package:church_on_app/features/modules/live_streaming/presentation/stream_clips_screen.dart';
import 'package:church_on_app/features/modules/live_streaming/presentation/stream_settings_screen.dart';
import 'package:church_on_app/features/modules/live_streaming/presentation/streaming_plan_screen.dart';
import 'package:church_on_app/features/admin/presentation/organization_branches_screen.dart';
import 'package:church_on_app/features/home/presentation/recommendations_screen.dart';
import 'package:church_on_app/features/modules/live_streaming/presentation/stream_admin_screen.dart';
import 'package:church_on_app/features/modules/media/presentation/flyer_studio_screen.dart';
import 'package:church_on_app/features/modules/media/presentation/worship_lyrics_screen.dart';
import 'package:church_on_app/features/modules/volunteer_scheduling/presentation/volunteer_scheduling_screen.dart';
import 'package:church_on_app/features/profile/presentation/certificates_screen.dart';
import 'package:church_on_app/features/profile/presentation/membership_card_screen.dart';
import 'package:church_on_app/features/profile/presentation/kyc_verification_screen.dart';
import 'package:church_on_app/features/profile/presentation/notification_preferences_screen.dart';
import 'package:church_on_app/features/profile/presentation/profile_deeplink_handler_screen.dart';
import 'package:church_on_app/features/profile/presentation/rewards_screen.dart';
import 'package:church_on_app/features/profile/presentation/subscription_screen.dart';
import 'package:church_on_app/features/transport/presentation/driver_earnings_screen.dart';
import 'package:church_on_app/features/transport/presentation/ride_history_screen.dart';
import 'package:church_on_app/features/transport/presentation/ride_track_screen.dart';
import 'package:church_on_app/features/transport/presentation/sos_trigger_screen.dart';
import 'package:church_on_app/features/admin/presentation/bishop_dashboard_screen.dart';
import 'package:church_on_app/features/admin/presentation/superadmin_hub_screen.dart';
import 'package:church_on_app/features/finance/presentation/buy_coins_screen.dart';
import 'package:church_on_app/features/finance/presentation/payout_request_screen.dart';
import 'package:church_on_app/features/auth/presentation/register_church_screen.dart';
import 'package:church_on_app/features/connect/presentation/communities_screen.dart';
import 'package:church_on_app/features/connect/presentation/kingdom_klips_screen.dart';
import 'package:church_on_app/features/connect/presentation/testimonies_screen.dart';
import 'package:church_on_app/features/marketplace/presentation/post_product_screen.dart';
import 'package:church_on_app/features/bible_study/data/bible_study_service.dart'
    show BibleStudy;
import 'package:church_on_app/core/providers/profile_provider.dart';
import 'package:church_on_app/core/services/analytics_service.dart';

class SplashCompletedNotifier extends Notifier<bool> {
  @override
  bool build() => false;
  void setCompleted(bool val) => state = val;
}

final splashCompletedProvider = NotifierProvider<SplashCompletedNotifier, bool>(
  SplashCompletedNotifier.new,
);
// The browser's first route must survive router recreation while Supabase
// restores the session. Without this, /login initially renders, then the next
// GoRouter instance starts at / and the user is dumped onto /landing.
String? _initialWebLocation;

String _initialRouteLocation() {
  if (!kIsWeb) return '/splash';
  return _initialWebLocation ??=
      WidgetsBinding.instance.platformDispatcher.defaultRouteName;
}

class _RouterRefresh extends ChangeNotifier {
  _RouterRefresh(Ref ref) {
    // Listen to SELECTED slices only. Listening to the whole auth/profile/
    // tenant providers re-ran the global redirect on every emission — every
    // profile refetch (coins/streak/avatar updates included) bounced the
    // router through its guards, which is the visible "flicker + dumped back
    // on Home" behaviour right after login (2026-12-09). The redirect only
    // reads: auth loading + user id, profile id/role/tenantId/loading,
    // tenant id/type — so notify exactly when those change.
    ref.listen(
      authProvider.select((a) => (a.isLoading, a.user?.id)),
      (_, __) => notifyListeners(),
    );
    ref.listen(
      profileProvider.select(
        (a) => (a.isLoading, a.value?.id, a.value?.role, a.value?.tenantId),
      ),
      (_, __) {
        // During an explicit tenant switch the profile is re-derived and its
        // role/tenantId change as a SIDE EFFECT of the switch. Notifying here
        // would re-run the global redirect (and rebuild the route) a second
        // time inside the same switch, which is what froze the tab. The
        // tenant-change refresh already re-evaluated the redirect.
        final fresh = ref.read(currentTenantProvider.notifier).isExplicitSwitchFresh;
        if (fresh) return;
        notifyListeners();
      },
    );
    ref.listen(
      currentTenantProvider.select((t) => (t?.id, t?.type)),
      (_, __) => notifyListeners(),
    );
    ref.listen(splashCompletedProvider, (_, __) => notifyListeners());
    ref.listen(onboardingProvider, (_, __) => notifyListeners());
    ref.listen(tenantInitializerProvider, (_, __) => notifyListeners());
    // Only the RESOLVED MFA value matters to the gate (null -> true/false).
    // Listening to the whole AsyncValue fired on every loading/refetch
    // emission and re-ran the global redirect mid-switch.
    ref.listen(
      mfaEnrolledProvider.select((a) => a.value),
      (_, __) => notifyListeners(),
    );
  }
}

final _routerRefreshProvider = Provider<_RouterRefresh>((ref) {
  final n = _RouterRefresh(ref);
  ref.onDispose(n.dispose);
  return n;
});

final routerProvider = Provider<GoRouter>((ref) {
  final refresh = ref.watch(_routerRefreshProvider);
  return GoRouter(
    refreshListenable: refresh,
    navigatorKey: NavigationService.navigatorKey,
    initialLocation: _initialRouteLocation(),
    // Product analytics: every route open/close is recorded by the app itself,
    // so "which features are actually used" needs no per-screen instrumentation.
    observers: [AnalyticsRouteObserver(ref.read(analyticsServiceProvider))],
    // OAuth callbacks land on URLs that don't match any route (e.g.
    // mobile deep links to /login-callback, or web hash fragments).
    // Without an errorBuilder GoRouter crashes; this catches those and
    // shows a brief loading screen while auth resolves and the redirect
    // fires to the correct destination.
    errorBuilder: (context, state) =>
        const Scaffold(body: Center(child: CircularProgressIndicator())),
    redirect: (context, state) {
      final authState = ref.read(authProvider);
      final onboardingAsync = ref.read(onboardingProvider);
      // NEVER guess while it is still loading. The old `value ?? true` guess
      // meant "assume they have seen onboarding" for a few milliseconds and
      // then flipped to the real answer - which redirects away from
      // /onboarding and straight back, i.e. the visible blink between Home and
      // the Welcome page. Staying put for the (millisecond) load is stable.
      if (onboardingAsync.isLoading) return null;
      final tenant = ref.read(currentTenantProvider);
      final tenantInit = ref.read(tenantInitializerProvider);
      // Public church websites — no splash, login or tenant required.
      // Shared links `churchonapp.carpsosolutions.store/church/<churchId>` and
      // `churchonapp.carpsosolutions.store/site/<tenantId>` render a published website for
      // anyone (the RLS policy exposes `is_published = true` rows to anon).
      final publicPath = state.uri.path;
      if (publicPath.startsWith('/church/') ||
          publicPath.startsWith('/site/') ||
          publicPath.startsWith('/c/')) {
        return null;
      }
      // Join-by-code links (`churchonapp.carpsosolutions.store/join?code=XXXX`) must open directly
      // — the screen itself offers Sign Up / Login when logged out, and the code
      // is carried through `?redirect=`.
      if (publicPath == '/join' ||
          publicPath.startsWith('/invite-church/') ||
          publicPath.startsWith('/invite/church/')) {
        return null;
      }

      // The marketing/auth pages are PUBLIC web pages, not app-onboarding
      // steps. Let a logged-out visitor open them directly (including while a
      // persisted session is still resolving). Otherwise /login was rewritten
      // to splash -> /landing, and /landing could bounce into church selection
      // with its location prompt instead of showing the website.
      const publicWebAuthPaths = <String>{
        '/',
        '/landing',
        '/login',
        '/signup',
        '/forgot-password',
        '/reset-password',
      };
      final isPublicWebAuthPath = kIsWeb && publicWebAuthPaths.contains(publicPath);
      if (isPublicWebAuthPath && (authState.isLoading || authState.user == null)) {
        // Avoid web redirect flicker and don't trap web users behind splash.
        return null;
      }

      final splashCompleted = ref.read(splashCompletedProvider);
      // (auth callback handled below after auth loading resolves)
      // Web should not be gated by the animated splash screen (it causes loops
      // when public auth pages are opened directly and leaves splashCompleted=false).
      // /auth/callback must also never be used as a splash redirect target.
      if (!kIsWeb && !splashCompleted && state.uri.path != '/splash') {
        final cur = state.uri.toString();
        if (cur != '/' && cur != '/splash' && cur != '/auth/callback') {
          return '/splash?redirect=${Uri.encodeComponent(cur)}';
        }
        return '/splash';
      }
      if (!kIsWeb && state.uri.path == '/splash' && !splashCompleted) {
        return null;
      }
      // On web, skip the splash gate entirely to prevent flicker/redirect loops.
      if (kIsWeb && !splashCompleted) {
        // Mark completion in-memory by allowing normal routing below.
      }

      // Wait for session recovery before deciding logged-out state.
      // On WEB do not bounce to /splash: it causes flicker and can get stuck
      // after Google OAuth callback / profile navigation. Keep the current route.
      if (authState.isLoading) {
        if (kIsWeb) return null;
        if (state.uri.path == '/auth/callback') return null;
        if (state.uri.path != '/splash') {
          final cur = state.uri.toString();
          if (cur != '/' && !cur.startsWith('/splash')) {
            return '/splash?redirect=${Uri.encodeComponent(cur)}';
          }
          return '/splash';
        }
        return null;
      }

      // On web, wait for the profile to load before redirecting to home so
      // the home screen doesn't flicker between loading and loaded states.
      if (kIsWeb && authState.user != null && state.uri.path == '/') {
        final profileAsync = ref.read(profileProvider);
        if (profileAsync.isLoading) {
          return null; // stay on current route until profile loads
        }
      }

      // OAuth callback route: resolve once auth loading is done.
      if (state.uri.path == '/auth/callback') {
        if (authState.user != null) {
          final redir = state.uri.queryParameters['redirect'];
          if (redir != null && redir.isNotEmpty) {
            final dec = Uri.decodeComponent(redir);
            if (dec.startsWith('/') && dec != '/auth/callback' && dec != '/splash') return dec;
          }
          return tenant != null ? (tenant.isBookshop ? '/bookshop' : '/') : '/select-church';
        }
        return kIsWeb ? '/landing' : '/login';
      }

      final seenOnboarding = onboardingAsync.value ?? true;
      if (!seenOnboarding && state.uri.path != '/onboarding') {
        return '/onboarding';
      }
      if (seenOnboarding &&
          (state.uri.path == '/onboarding' || state.uri.path == '/splash')) {
        final loggedIn = authState.user != null;
        if (!loggedIn) {
          final redir = state.uri.queryParameters['redirect'];
          if (redir != null && redir.isNotEmpty) {
            final dec = Uri.decodeComponent(redir);
            if (dec.startsWith('/')) {
              // A direct web visit to /login or /landing must survive splash.
              // Previously every logged-out web destination was rewritten to
              // /landing (even /login), and the tenant guard below then sent the
              // visitor to church selection instead of the requested page.
              final requestedPath = Uri.parse(dec).path;
              if (kIsWeb &&
                  (requestedPath == '/login' || requestedPath == '/landing')) {
                return dec;
              }
              return kIsWeb
                  ? '/landing?redirect=${Uri.encodeComponent(dec)}'
                  : '/login?redirect=${Uri.encodeComponent(dec)}';
            }
          }
          return kIsWeb ? '/landing' : '/login';
        }
        final redir = state.uri.queryParameters['redirect'];
        if (redir != null && redir.isNotEmpty) {
          final dec = Uri.decodeComponent(redir);
          if (dec.startsWith('/') && dec != '/splash' && dec != '/onboarding') {
            return dec;
          }
        }
        return tenant != null
            ? (tenant.isBookshop ? '/bookshop' : '/')
            : '/select-church';
      }

      // If tenant storage loading is not yet completed, wait
      if (tenantInit.isLoading) {
        return null;
      }

      // Signed-in but profile still loading: WAIT instead of guessing.
      // Guessing here is what flickered login → /select-church → church home
      // → /bookshop (and dumped deep links on Home): the tenant guards below
      // read `currentTenantProvider`, which can still hold the PREVIOUS
      // tenant (or null) until the profile fetch syncs `profiles.tenant_id`.
      // Staying put for the one profile round-trip removes the bounce on both
      // APK and web; the selected-profile notify re-runs redirect right after.
      if (authState.user != null && ref.read(profileProvider).isLoading) {
        return null;
      }

      final loggedIn = authState.user != null;
      final isLoggingIn = state.uri.path == '/login';
      final isSelectingChurch = state.uri.path == '/select-church';
      final isLanding = state.uri.path == '/landing';
      final isOAuthCallback = state.uri.path == '/auth/callback';
      final isSignUp = state.uri.path == '/signup';
      final isRegisteringChurch = state.uri.path == '/register-church';
      final isForgotPassword = state.uri.path == '/forgot-password';
      final isResetPassword = state.uri.path == '/reset-password';
      final isMfaSetup = state.uri.path == '/two-factor-setup';
      final isMfaVerify = state.uri.path == '/two-factor-verify';

      // Enforce MFA enrollment for all signed-in users (covers password + OAuth).
      //
      // ⚠ NEVER `ref.watch()` INSIDE THIS REDIRECT. `redirect` is a closure
      // owned by `routerProvider`, so a `watch` here registers the watched
      // provider as a dependency OF THE ROUTER: every emission rebuilds
      // `routerProvider`, which hands `MaterialApp.router` a BRAND-NEW
      // `GoRouter`. A new router restarts at `initialLocation`, so the
      // `StatefulShellRoute.indexedStack` is remounted on branch 0 — the
      // "tap a bottom-nav tab and the app flickers back to Home" bug
      // (reproduced 2026-12-11: one auth emission while sitting on /sermons
      // created router build #3 and rendered HOME again).
      //
      // `ref.read` keeps the router identity stable for the whole session.
      // The gate still re-evaluates when the resolved MFA value changes
      // because `_RouterRefresh` listens to `mfaEnrolledProvider.select(a =>
      // a.value)` and pings `GoRouter.refresh()` — which re-runs this
      // redirect WITHOUT recreating the router.
      if (loggedIn) {
        final mfaAsync = ref.read(mfaEnrolledProvider);
        // Only PROTECTED roles are forced to enroll: a member who signs in
        // with Google must never be trapped on /two-factor-setup. Same role
        // list as AuthNotifier.signIn (kMfaProtectedRoles).
        final role = ref.read(profileProvider).value?.role;
        if (roleNeedsMfaSetup(role) &&
            mfaAsync.hasValue &&
            mfaAsync.value == false &&
            !isMfaSetup &&
            !isMfaVerify &&
            !isResetPassword) {
          return '/two-factor-setup';
        }
      }

      // Only an AUTHENTICATED session needs a selected tenant. Applying this
      // guard to logged-out visitors made the public web landing page
      // unreachable: /landing bounced to /select-church?redirect=/landing and
      // displayed the location-consent dialog instead of the website.
      if (loggedIn &&
          tenant == null &&
          !isSelectingChurch &&
          !isRegisteringChurch &&
          state.uri.path != '/onboarding' &&
          !isLoggingIn &&
          !isSignUp &&
          !isForgotPassword &&
          !isResetPassword &&
          state.uri.path != '/join' &&
          state.uri.path != '/invite' &&
          state.uri.path != '/auth/callback') {
        // Preserve deep link so after tenant selection the user lands on the intended screen (not just /).
        final current = state.uri.toString();
        if (current != '/select-church' && current != '/') {
          return '/select-church?redirect=${Uri.encodeComponent(current)}';
        }
        return '/select-church';
      }
      if (!loggedIn) {
        if (isLoggingIn ||
            isSelectingChurch ||
            isSignUp ||
            isOAuthCallback ||
            state.uri.path == '/onboarding' ||
            isRegisteringChurch ||
            isForgotPassword ||
            isResetPassword ||
            isMfaVerify ||
            // The MFA setup screen must survive a transient auth blip: it was
            // missing here, so losing the session (or arriving a beat before it
            // was stored) bounced the user from /two-factor-setup back to the
            // marketing /landing page mid-enrollment.
            isMfaSetup) {
          return null;
        }
        final cur = state.uri.toString();
        if (cur != '/login' && cur != '/landing' && cur != '/') {
          final enc = Uri.encodeComponent(cur);
          // An APP route that lost its session belongs on the login screen
          // (with its destination preserved), not on the marketing page.
          return '/login?redirect=$enc';
        }
        if (kIsWeb && isLanding) return null;
        if (kIsWeb) return '/landing';
        return '/login';
      }

      if (loggedIn &&
          seenOnboarding &&
          (isLoggingIn ||
              isOAuthCallback ||
              isLanding ||
              state.uri.path == '/onboarding' ||
              isSelectingChurch)) {
        final redirect = state.uri.queryParameters['redirect'];
        // While an explicit tenant switch is in flight/fresh, the selection
        // screen owns where to land (it navigates itself once setTenant
        // completes). Honoring ?redirect= here re-routed away mid-switch.
        final explicitSwitchFresh =
            isSelectingChurch &&
            ref.read(currentTenantProvider.notifier).isExplicitSwitchFresh;
        if (redirect != null &&
            redirect.isNotEmpty &&
            !explicitSwitchFresh) {
          final decoded = Uri.decodeComponent(redirect);
          if (decoded.startsWith('/') && decoded != state.uri.path) {
            // After login/tenant selection, honor the original deep link.
            // If tenant still null and deep link needs tenant, let the
            // tenant-null guard above handle it on next cycle.
            if (decoded == '/select-church' ||
                decoded.startsWith('/select-church?')) {
              return null;
            }
            return decoded;
          }
        }
        // While the user is actively picking a church/bookshop, do NOT
        // auto-navigate away from /select-church. The selection screen drives
        // the landing itself (router.go/pop). Auto-redirecting here is what
        // unmounted the screen mid-switch and froze the app (2026-12-22).
        if (isSelectingChurch &&
            ref.read(currentTenantProvider.notifier).isExplicitSwitchFresh) {
          return null;
        }
        if (tenant != null) {
          return tenant.isBookshop ? '/bookshop' : '/';
        } else {
          return '/select-church';
        }
      }

      if (!ref.read(currentTenantProvider.notifier).isExplicitSwitchFresh) {
        if (tenant?.isChurch == true && state.uri.path.startsWith('/bookshop')) {
          return '/';
        }
        if (tenant?.isBookshop == true && state.uri.path == '/') {
          return '/bookshop';
        }
      }

      // Subscription check for quiz + kids-zone routes
      if (tenant != null && tenant.isSubscriptionExpired) {
        final gatedPaths = ['/quiz', '/quiz/', '/kids-zone'];
        if (gatedPaths.any(
          (p) => state.uri.path == p || state.uri.path.startsWith(p),
        )) {
          return '/';
        }
      }

      // Role-based route guards
      final path = state.uri.path;
      final profile = ref.read(profileProvider).value;
      if (profile == null &&
          ![
            '/login',
            '/signup',
            '/select-church',
            '/onboarding',
            '/splash',
            '/landing',
            '/register-church',
            '/forgot-password',
            '/join',
            '/invite',
          ].contains(path)) {
        return null; // Profile loading or not required
      }

      bool hasAccess(String route, UserProfile user) {
        // Platform level admin (SuperAdmin / COA Employee only)
        if (route.startsWith('/superadmin') ||
            route == '/coa-employee-dashboard' ||
            route == '/system-docs' ||
            route == '/database-setup' ||
            route == '/emergency-shutdown' ||
            route == '/ads' ||
            route == '/platform-ads' ||
            route == '/expansion-leads' ||
            route == '/shutdown' ||
            route == '/writer-approvals' ||
            route == '/carpso-approval' ||
            route == '/manage-partners' ||
            route == '/news-management' ||
            route == '/church-directory-edit' ||
            route == '/feature-toggles' ||
            route == '/platform-analytics' ||
            route == '/product-analytics' ||
            route == '/ai-health' ||
            route == '/admin/radio-mgmt' ||
            route == '/radio-stations' ||
            route == '/role-quick-actions') {
          return user.isEmployee;
        }

        // Executive level admin (Bishop / Apostle / SuperAdmin)
        if (route.startsWith('/bishop') || route.startsWith('/apostle')) {
          return user.isBishopOrHigher;
        }

        // Church level admin (Pastor / Admin / Leader)
        if (route.startsWith('/pastor-dashboard') ||
            route.startsWith('/service-report') ||
            route.startsWith('/streaming-config') ||
            route.startsWith('/crm-donors') ||
            route.startsWith('/stream-admin') ||
            route.startsWith('/volunteer-scheduling') ||
            route.startsWith('/role-approvals') ||
            route.startsWith('/custom-roles') ||
            route == '/media-upload' ||
            route == '/global-broadcast' ||
            route == '/finance-dashboard' ||
            route == '/pastor-report' ||
            route == '/prophetic-heatmap' ||
            route == '/admin-hub' ||
            route == '/ledger' ||
            route == '/financial-report' ||
            route == '/data-import' ||
            route == '/poll-creator' ||
            route == '/report-creator') {
          return user.isPastorOrHigher || user.role == 'general_treasurer';
        }

        // Live studio: pastors, bishops and assigned tenant leaders may stream
        if (route.startsWith('/live-studio') || route == '/admin/live-studio') {
          return user.isLeadershipTeam || user.role == 'general_treasurer';
        }

        // Admin hub registry tiles (member mgmt / event scheduler)
        if (route == '/admin/members' || route == '/admin/event-scheduler') {
          return user.isPastorOrHigher || user.isLeadershipTeam;
        }

        if (route == '/member-attendance') {
          return user.isPastorOrHigher || user.isLeadershipTeam;
        }

        // The activity log exposes who changed what, so it is leadership-only.
        // RLS enforces the same rule server-side; this just avoids showing a
        // member a screen they cannot read.
        if (route == '/church-audit') {
          return user.isPastorOrHigher || user.isLeadershipTeam;
        }

        // Payment accounts are SECURITY-SENSITIVE: these are the mobile money
        // numbers money is actually sent to. Leadership only, even though the
        // underlying table lets ordinary church members read the register.
        if (route == '/church-payment-accounts') {
          return user.isPastorOrHigher || user.isLeadershipTeam;
        }

        // Bank account review: COA team only (staff). Bank accounts are
        // financial data; the SQL enforces the same rule server-side.
        if (route == '/bank-review') {
          return user.isEmployee;
        }

        // The officer roll is readable by any church member (public office
        // roll), matching the SQL read policy, so no extra gate here.
        if (route == '/church-officers') {
          return true;
        }

        // Ordination is denominational authority: only a bishop / apostle /
        // prophet / conference officer may act. The SQL enforces this too, but
        // gating at the router avoids showing a member controls they cannot use.
        if (route == '/ordination') {
          return user.isPastorOrHigher ||
              user.isLeadershipTeam ||
              const [
                'bishop',
                'apostle',
                'prophet',
                'general_secretary',
                'general_treasurer',
                'treasurer',
              ].contains(user.role);
        }

        // Branch licensing is granted by the PARENT organisation, so a branch
        // pastor may apply but only an org officer may decide - the SQL
        // enforces the split, so both roles are allowed in here.
        if (route == '/branch-licensing') {
          return user.isPastorOrHigher || user.isLeadershipTeam;
        }

        // Business meetings: leaders create/host, members may join.
        if (route == '/business-meetings') {
          return true;
        }

        // Filing and reviewing returns is leadership work; members have no
        // part in it.
        if (route == '/reporting') {
          return user.isPastorOrHigher || user.isLeadershipTeam;
        }

        // Moving a member between churches changes who a member belongs
        // to, so it is leadership-only.
        if (route == '/member-transfers') {
          return user.isPastorOrHigher || user.isLeadershipTeam;
        }

        if (route == '/membership-classes') {
          return user.isPastorOrHigher || user.isLeadershipTeam;
        }

        // Narrower on purpose: mirrors the server's record_discipline guard,
        // which admits only pastoral leadership - not leader /
        // department_leader / treasurer.
        if (route == '/discipline-register') {
          return user.isPastorOrHigher ||
              user.role == 'admin' ||
              user.role == 'general_secretary';
        }

        // Pastoral care suite: attendance records are meaningless without
        // knowing who they belong to, so leadership gates it.
        if (route == '/people-care' ||
            route == '/households' ||
            route == '/service-plans' ||
            route == '/visitor-retention' ||
            route == '/volunteer-rota' ||
            route == '/people-search' ||
            route == '/church-fleet' ||
            route == '/delegations') {
          return user.isPastorOrHigher || user.isLeadershipTeam;
        }

        // Finance (Treasurer / Usher / Leadership)
        if (route == '/turnover-tax') {
          return user.isLedgerManager;
        }

        // Offering baskets (church leadership / treasurer manage + report)
        if (route == '/offering-baskets' ||
            route == '/offering-baskets-summary') {
          return user.isLeadershipTeam || user.isLedgerManager;
        }

        // Streaming allowances governance — COA team only (RPCs re-check).
        if (route == '/streaming-admin') {
          return user.isEmployee;
        }

        // Content migration (YouTube sermons / shop products) — leadership
        // or bookshop staff of the tenant being migrated.
        if (route == '/migration-import') {
          return user.isLeadershipTeam ||
              user.isBookshopStaff ||
              user.isEmployee;
        }

        // Quiz hosting console (church leadership)
        if (route == '/quiz-hosting' || route.startsWith('/quiz-hosting/')) {
          return user.isLeadershipTeam ||
              user.isLedgerManager ||
              user.isSuperadmin;
        }

        // Bible quiz operations console (COA team only; the RPC re-checks).
        if (route == '/quiz-monitor') {
          return user.isEmployee;
        }

        // Bookshop verification console (COA team only; the RPC re-checks).
        if (route == '/bookshop-verification') {
          return user.isEmployee;
        }

        // Recycle bin: COA-only (the table's SELECT policy is staff-only too).
        if (route == '/recycle-bin') {
          return user.isEmployee;
        }

        // Seller verification review + the editable application terms: COA only
        // (the RPCs re-check server-side).
        if (route == '/seller-approval' || route == '/application-terms') {
          return user.isEmployee;
        }

        // Posting a sermon (church leadership).
        if (route == '/post-sermon') {
          return user.isLeadershipTeam;
        }

        // Church staff scanning (Usher / Admin / Leader)
        if (route == '/attendance-scanner' ||
            route == '/ride-scanner' ||
            route.startsWith('/events/ticket-scanner')) {
          return user.isAdminOrHigher || user.role == 'usher';
        }

        // Event host ticketing console (tier management) — leadership only.
        // Buying (`/events/:id/tickets`) and viewing a ticket (`/ticket/:id`)
        // stay open to any signed-in member.
        if (route.startsWith('/events/') && route.endsWith('/manage-tickets')) {
          return user.isAdminOrHigher || user.isLeadershipTeam;
        }

        // Logistics (Driver / Rider / Employee)
        if (route.startsWith('/driver-portal') ||
            route == '/driver-earnings' ||
            route == '/ride-portal' ||
            route == '/rider-dashboard') {
          return user.canWork || user.isEmployee;
        }

        // Marketplace (Vendor / Merchant / Bookshop Staff / Employee)
        if (route == '/bookshop-dashboard') {
          return user.isBookshopStaff ||
              user.isEmployee ||
              user.role == 'vendor' ||
              user.role == 'merchant';
        }

        // Seller dashboard: ANY signed-in member may list an item (the
        // marketplace INSERT policy only requires auth.uid() = vendor_id), so
        // any member can have sales. The screen reads only their own rows.
        if (route == '/vendor-dashboard') return true;

        // Writer (author / manuscript studio). Writer status is a
        // VERIFICATION (an approved writer application), not a role, and the
        // dashboard only ever reads the signed-in user's own work.
        if (route == '/writer-dashboard') return true;

        // Onboarding routes were UNGUARDED (fell through to `true`) — any
        // authenticated user could open them. Drivers/riders and bookshop
        // owners only.
        if (route == '/rider-onboarding') {
          return user.role == 'driver' ||
              user.role == 'rider' ||
              user.role == 'member' ||
              user.isEmployee;
        }
        if (route == '/bookshop-onboarding') {
          // Self-service: ANY signed-in member may open a bookshop (the
          // profile offers "Set Up Bookshop" to everyone). The create-bookshop
          // function enforces the real rules: no COA staff owners, no second
          // shop for an existing bookshop owner.
          return true;
        }

        // Recommendations are personal, never privileged: every signed-in
        // member may open the full list behind the home carousel's Explore All.
        if (route == '/recommendations') return true;

        return true;
      }

      if (profile != null && !hasAccess(path, profile)) {
        debugPrint(
          'Security Guard: Access denied for $path to role ${profile.role}',
        );
        return '/';
      }

      return null;
    },
    routes: [
      GoRoute(
        path: '/splash',
        builder: (context, state) => const SplashScreen(),
      ),
      GoRoute(
        path: '/onboarding',
        builder: (context, state) => const OnboardingScreen(),
      ),
      GoRoute(
        path: '/select-church',
        builder: (context, state) => const SelectTenantScreen(),
      ),
      GoRoute(
        path: '/signup',
        builder: (context, state) => const SignupScreen(),
      ),
      GoRoute(
        path: '/register-church',
        builder: (context, state) {
          final extra = state.extra as Map<String, dynamic>?;
          return RegisterChurchScreen(
            initialName: extra?['name']?.toString(),
            initialAddress: extra?['address']?.toString(),
            initialLat: (extra?['lat'] as num?)?.toDouble(),
            initialLng: (extra?['lng'] as num?)?.toDouble(),
          );
        },
      ),

      GoRoute(
        path: '/landing',
        builder: (context, state) => const LandingScreen(),
      ),
      GoRoute(path: '/login', builder: (context, state) => const LoginScreen()),
      GoRoute(
        path: '/auth/callback',
        builder: (context, state) => const Scaffold(
          backgroundColor: Color(0xFFFFDA03),
          body: Center(
            child: CircularProgressIndicator(color: Colors.black87),
          ),
        ),
      ),
      GoRoute(
        path: '/forgot-password',
        builder: (context, state) => const ForgotPasswordScreen(),
      ),
      GoRoute(
        path: '/reset-password',
        builder: (context, state) => const ResetPasswordScreen(),
      ),
      GoRoute(
        path: '/join',
        builder: (context, state) {
          final churchId = state.uri.queryParameters['church'];
          final churchSlug = state.uri.queryParameters['slug'];
          final inviteCode = state.uri.queryParameters['code'];
          final referralCode = state.uri.queryParameters['ref'];
          return JoinChurchScreen(
            churchId: churchId,
            churchSlug: churchSlug,
            inviteCode: inviteCode,
            referralCode: referralCode,
          );
        },
      ),
      GoRoute(
        path: '/invite',
        builder: (context, state) {
          return const ChurchInviteScreen();
        },
      ),
      GoRoute(
        path: '/invite-church/:code',
        builder: (context, state) {
          final code = state.pathParameters['code']!;
          return JoinChurchScreen(inviteCode: code);
        },
      ),
      GoRoute(
        path: '/invite/church/:code',
        redirect: (context, state) {
          final code = state.pathParameters['code']!;
          return '/invite-church/$code';
        },
      ),
      GoRoute(
        path: '/privacy',
        builder: (context, state) => const PrivacyPolicyScreen(),
      ),
      GoRoute(
        path: '/terms',
        builder: (context, state) => const TermsOfServiceScreen(),
      ),
      GoRoute(path: '/about', builder: (context, state) => const AboutScreen()),
      GoRoute(
        path: '/support',
        builder: (context, state) => const SupportHubScreen(),
      ),
      GoRoute(
        path: '/security',
        builder: (context, state) => const SecurityScreen(),
      ),
      GoRoute(
        path: '/active-sessions',
        builder: (context, state) => const ActiveSessionsScreen(),
      ),
      GoRoute(
        path: '/shutdown',
        builder: (context, state) => const EmergencyShutdownScreen(),
      ),
      GoRoute(
        path: '/ads',
        builder: (context, state) => const AdManagementScreen(),
      ),
      GoRoute(
        path: '/job-notifications',
        builder: (context, state) => const JobNotificationsScreen(),
      ),
      GoRoute(
        path: '/report-creator',
        builder: (context, state) => const ReportCreatorScreen(),
      ),
      GoRoute(
        path: '/onboarding/:role',
        builder: (context, state) {
          final role = state.pathParameters['role']!;
          return RoleOnboardingScreen(role: role);
        },
      ),
      GoRoute(
        path: '/role-approvals',
        builder: (context, state) => const RoleApprovalScreen(),
      ),
      GoRoute(
        path: '/custom-roles',
        builder: (context, state) => const CustomRoleManagementScreen(),
      ),
      GoRoute(
        path: '/writer-approvals',
        builder: (context, state) => const WriterApprovalScreen(),
      ),
      GoRoute(
        path: '/apply-writer',
        builder: (context, state) => const WriterApplicationScreen(),
      ),
      GoRoute(
        path: '/pastor-dashboard',
        builder: (context, state) => const PastorDashboardScreen(),
      ),
      GoRoute(
        path: '/orders',
        builder: (context, state) => const OrderTrackingScreen(),
      ),
      GoRoute(
        path: '/checkout',
        builder: (context, state) => const CheckoutScreen(),
      ),
      GoRoute(
        path: '/refer-church',
        builder: (context, state) => const ChurchReferralScreen(),
      ),
      GoRoute(
        path: '/apostle-dashboard',
        builder: (context, state) => const ApostleDashboardScreen(),
      ),
      GoRoute(
        path: '/coa-employee-dashboard',
        builder: (context, state) => const CoaEmployeeDashboard(),
      ),
      GoRoute(
        path: '/data-import',
        builder: (context, state) => const DataImportScreen(),
      ),
      GoRoute(
        path: '/feature-toggles',
        builder: (context, state) => const FeatureTogglesScreen(),
      ),
      GoRoute(
        path: '/platform-analytics',
        builder: (context, state) => const PlatformAnalyticsScreen(),
      ),
      GoRoute(
        path: '/kids-zone',
        builder: (context, state) => const KidsZoneScreen(),
      ),
      GoRoute(path: '/cart', builder: (context, state) => const CartScreen()),
      GoRoute(
        path: '/vendor-dashboard',
        builder: (context, state) => const VendorDashboardScreen(),
      ),
      GoRoute(
        path: '/bookshop-dashboard',
        builder: (context, state) => const BookshopDashboardScreen(),
      ),
      GoRoute(
        path: '/member-attendance',
        builder: (context, state) => const MemberAttendanceScreen(),
      ),
      GoRoute(
        path: '/reporting',
        builder: (context, state) => ReportingScreen(
          tenantId: state.uri.queryParameters['tenant'] ?? '',
          organizationId: state.uri.queryParameters['org'],
        ),
      ),
      GoRoute(
        path: '/church-audit',
        builder: (context, state) => const ChurchAuditScreen(),
      ),
      GoRoute(
        path: '/membership-classes',
        builder: (context, state) => MembershipClassesScreen(
          tenantId: state.uri.queryParameters['tenant'] ?? '',
        ),
      ),
      GoRoute(
        path: '/discipline-register',
        builder: (context, state) => PastoralCareScreen(
          tenantId: state.uri.queryParameters['tenant'] ?? '',
        ),
      ),
      GoRoute(
        path: '/member-transfers',
        builder: (context, state) {
          final tenantId = state.uri.queryParameters['tenant'] ?? '';
          final name = state.uri.queryParameters['name'] ?? 'This church';
          return MemberTransferScreen(tenantId: tenantId, churchName: name);
        },
      ),
      // ------------------------------------------------------------------
      // Church governance registers (20261253) + payment accounts (20261251)
      // ------------------------------------------------------------------
      GoRoute(
        path: '/church-payment-accounts',
        builder: (context, state) => ChurchPaymentAccountsScreen(
          churchId: state.uri.queryParameters['church'],
        ),
      ),
      GoRoute(
        path: '/bank-review',
        builder: (context, state) => const BankReviewScreen(),
      ),
      GoRoute(
        path: '/church-officers',
        builder: (context, state) => ChurchOfficersScreen(
          churchId: state.uri.queryParameters['church'] ?? '',
        ),
      ),
      GoRoute(
        path: '/ordination',
        builder: (context, state) => OrdinationScreen(
          churchId: state.uri.queryParameters['church'] ?? '',
        ),
      ),
      GoRoute(
        path: '/branch-licensing',
        builder: (context, state) => BranchLicensingScreen(
          churchId: state.uri.queryParameters['church'] ?? '',
        ),
      ),
      GoRoute(
        path: '/business-meetings',
        builder: (context, state) => BusinessMeetingsScreen(
          meetingId: state.uri.queryParameters['id'],
          meetingCode: state.uri.queryParameters['code'],
        ),
      ),
      GoRoute(
        path: '/bookshop',
        builder: (context, state) => const BookshopWorkspaceScreen(),
      ),
      GoRoute(
        path: '/live-map',
        builder: (context, state) => const LiveMapScreen(),
      ),
      GoRoute(
        path: '/church-fleet',
        builder: (context, state) {
          final tenantId = state.extra is String
              ? state.extra as String
              : ref.read(currentTenantProvider)?.id ?? '';
          return FleetManagementScreen(tenantId: tenantId);
        },
      ),
      GoRoute(
        path: '/media-upload',
        builder: (context, state) => const MediaUploadScreen(),
      ),
      // ── Pastoral care / ChMS suite ──────────────────────────────────────
      // Every screen below is tenant-scoped: the tenant comes from the
      // caller's `extra` when supplied, otherwise from the current selection.
      GoRoute(
        path: '/people-care',
        builder: (context, state) {
          final tenantId = state.extra is String
              ? state.extra as String
              : ref.read(currentTenantProvider)?.id ?? '';
          return PeopleCareScreen(tenantId: tenantId);
        },
      ),
      GoRoute(
        path: '/households',
        builder: (context, state) {
          final tenantId = state.extra is String
              ? state.extra as String
              : ref.read(currentTenantProvider)?.id ?? '';
          return HouseholdsScreen(tenantId: tenantId);
        },
      ),
      GoRoute(
        path: '/service-plans',
        builder: (context, state) {
          final tenantId = state.extra is String
              ? state.extra as String
              : ref.read(currentTenantProvider)?.id ?? '';
          return ServicePlansScreen(tenantId: tenantId);
        },
      ),
      GoRoute(
        path: '/visitor-retention',
        builder: (context, state) {
          final tenantId = state.extra is String
              ? state.extra as String
              : ref.read(currentTenantProvider)?.id ?? '';
          return VisitorRetentionScreen(tenantId: tenantId);
        },
      ),
      GoRoute(
        path: '/volunteer-rota',
        builder: (context, state) {
          final tenantId = state.extra is String
              ? state.extra as String
              : ref.read(currentTenantProvider)?.id ?? '';
          return VolunteerRotaScreen(tenantId: tenantId);
        },
      ),
      GoRoute(
        path: '/people-search',
        builder: (context, state) {
          final tenantId = state.extra is String
              ? state.extra as String
              : ref.read(currentTenantProvider)?.id ?? '';
          return PeopleSearchScreen(tenantId: tenantId);
        },
      ),
      GoRoute(
        path: '/delegations',
        builder: (context, state) {
          final tenantId = state.extra is String
              ? state.extra as String
              : ref.read(currentTenantProvider)?.id ?? '';
          return DelegationsScreen(tenantId: tenantId);
        },
      ),
      GoRoute(
        path: '/global-broadcast',
        builder: (context, state) => const GlobalBroadcastScreen(),
      ),
      GoRoute(
        path: '/finance-dashboard',
        builder: (context, state) => const FinanceDashboardScreen(),
      ),
      GoRoute(
        path: '/pastor-report',
        builder: (context, state) => const PastorBishopReportScreen(),
      ),
      GoRoute(
        path: '/prophetic-heatmap',
        builder: (context, state) => const PropheticHeatmapScreen(),
      ),
      GoRoute(
        path: '/rider-dashboard',
        builder: (context, state) => const RiderDashboardScreen(),
      ),
      GoRoute(
        path: '/writer-dashboard',
        builder: (context, state) => const WriterDashboardScreen(),
      ),
      GoRoute(
        path: '/ministry-management',
        builder: (context, state) => const MinistryManagementScreen(),
      ),
      GoRoute(
        path: '/ministry-schedule',
        builder: (context, state) => const MinistryScheduleScreen(),
      ),
      GoRoute(
        path: '/news-management',
        builder: (context, state) => const NewsManagementScreen(),
      ),
      GoRoute(
        path: '/system-docs',
        builder: (context, state) => const SystemDocsScreen(),
      ),
      GoRoute(
        path: '/database-setup',
        builder: (context, state) => const DatabaseSetupScreen(),
      ),
      GoRoute(
        path: '/feature-request',
        builder: (context, state) => const FeatureRequestScreen(),
      ),
      GoRoute(
        path: '/interchurch-network',
        builder: (context, state) => const InterchurchNetworkScreen(),
      ),
      GoRoute(
        path: '/network-activity',
        builder: (context, state) => const NetworkActivityScreen(),
      ),
      GoRoute(
        path: '/pastors-corner',
        builder: (context, state) => const PastorsCornerScreen(),
      ),
      GoRoute(
        path: '/discover',
        builder: (context, state) => const DiscoverScreen(),
      ),
      GoRoute(
        path: '/daily-devotions',
        builder: (context, state) => const DailyDevotionsScreen(),
      ),
      GoRoute(
        path: '/klips/:id',
        builder: (context, state) {
          final klipId = state.pathParameters['id']!;
          return KlipDetailScreen(klipId: klipId);
        },
      ),
      GoRoute(
        path: '/posts/:id',
        builder: (context, state) {
          final postId = state.pathParameters['id']!;
          return PostDetailScreen(postId: postId);
        },
      ),
      GoRoute(
        path: '/saved',
        builder: (context, state) => const SavedPostsScreen(),
      ),
      GoRoute(
        path: '/events',
        builder: (context, state) => const EventsScreen(),
      ),
      GoRoute(
        path: '/event/:id',
        redirect: (context, state) {
          final id = state.pathParameters['id']!;
          final qs = state.uri.queryParameters;
          final qString = qs.isNotEmpty ? '?${state.uri.query}' : '';
          return '/events/$id$qString';
        },
      ),
      GoRoute(
        path: '/events/:id',
        builder: (context, state) {
          final eventId = state.pathParameters['id']!;
          final extraMap = state.extra as Map<String, dynamic>?;
          if (extraMap != null) {
            return EventDetailsScreen(event: extraMap);
          }
          return FutureBuilder<Map<String, dynamic>?>(
            future: ref.read(eventServiceProvider).getEventById(eventId),
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const Scaffold(
                  body: Center(
                    child: CircularProgressIndicator(color: Colors.amber),
                  ),
                );
              }
              if (!snapshot.hasData || snapshot.data == null) {
                return const Scaffold(
                  body: Center(child: Text("Event not found")),
                );
              }
              return EventDetailsScreen(event: snapshot.data!);
            },
          );
        },
      ),
      GoRoute(
        path: '/jobs',
        builder: (context, state) => const JobsPortalScreen(),
        routes: [
          GoRoute(
            path: 'details',
            builder: (context, state) {
              final job = state.extra as Job;
              return JobDetailsScreen(job: job);
            },
          ),
          GoRoute(
            path: 'manage',
            builder: (context, state) {
              final job = state.extra as Job;
              return ManageApplicationsScreen(job: job);
            },
          ),
          GoRoute(
            path: 'post',
            builder: (context, state) => const PostJobScreen(),
          ),
          // Deep link: https://churchonapp.carpsosolutions.store/jobs/<id>
          // (literal routes above take precedence). Lets a job shared on
          // WhatsApp/push open the right job inside the app.
          GoRoute(
            path: ':id',
            builder: (context, state) {
              final id = state.pathParameters['id']!;
              return JobByIdScreen(jobId: id);
            },
          ),
        ],
      ),
      GoRoute(
        path: '/chat/:id',
        builder: (context, state) {
          final messageId = state.pathParameters['id']!;
          return ChatMessengerScreen(
            userName: 'Chat',
            userAvatar: '',
            receiverId: messageId,
          );
        },
      ),
      GoRoute(
        path: '/wallet',
        builder: (context, state) => const MultiCurrencyWalletScreen(),
      ),
      GoRoute(
        path: '/receipt/:reference',
        builder: (context, state) {
          final reference = state.pathParameters['reference']!;
          return ReceiptScreen(reference: reference);
        },
      ),
      GoRoute(
        path: '/alerts',
        builder: (context, state) => const TransactionAlertsScreen(),
      ),
      GoRoute(
        path: '/notifications/:type/:id',
        redirect: (context, state) {
          final type = state.pathParameters['type']!;
          final id = state.pathParameters['id']!;
          switch (type) {
            case 'chat':
              return '/chat/$id';
            case 'post':
              return '/connect';
            case 'payment':
              return '/wallet';
            case 'announcement':
              return '/';
            default:
              return '/';
          }
        },
      ),
      GoRoute(
        path: '/call',
        builder: (context, state) {
          // Deep links / push taps land here with no `extra` — a hard cast
          // crashed ('Null' is not a subtype of 'CallSession').
          final call = state.extra as CallSession?;
          if (call == null) {
            return const Scaffold(
              body: Center(child: Text('No active call')),
            );
          }
          if (call.status == CallStatus.dialing) {
            return IncomingCallScreen(callSession: call);
          }
          return AudioCallScreen(
            userName: "Incoming Spiritual Call",
            userAvatar: "",
            callSession: call,
          );
        },
      ),
      GoRoute(
        path: '/emergency-contacts',
        builder: (context, state) => const EmergencyContactsScreen(),
      ),
      GoRoute(
        path: '/poll-creator',
        builder: (context, state) => const PollCreatorScreen(),
      ),
      GoRoute(
        path: '/bookshop-onboarding',
        builder: (context, state) => const BookshopOnboardingScreen(),
      ),
      GoRoute(
        path: '/camera-settings',
        builder: (context, state) => const CameraSettingsScreen(),
      ),
      GoRoute(
        path: '/two-factor-setup',
        builder: (context, state) => const TwoFactorSetupScreen(),
      ),
      GoRoute(
        path: '/discipleship',
        builder: (context, state) => const DiscipleshipScreen(),
      ),
      GoRoute(
        path: '/notebook',
        builder: (context, state) => const NotebookScreen(),
      ),
      GoRoute(
        path: '/rider-onboarding',
        builder: (context, state) => const RiderOnboardingScreen(),
      ),
      GoRoute(
        path: '/driver-portal',
        builder: (context, state) => const DriverPortalScreen(),
      ),
      GoRoute(
        path: '/church-commute',
        builder: (context, state) => const ChurchCommuteScreen(),
      ),
      GoRoute(
        path: '/marketplace',
        builder: (context, state) => const MarketplaceScreen(),
      ),
      GoRoute(
        path: '/prayer-wall',
        builder: (context, state) => const PrayerWallScreen(),
      ),
      GoRoute(
        path: '/partner-redemption',
        builder: (context, state) => const PartnerRedemptionScreen(),
      ),
      GoRoute(
        path: '/manage-partners',
        builder: (context, state) => const ManagePartnersScreen(),
      ),
      GoRoute(
        path: '/church-directory-edit',
        builder: (context, state) => const ChurchDirectoryEditScreen(),
      ),
      // === ORPHAN SCREENS ===
      GoRoute(
        path: '/financial-report',
        builder: (context, state) => const FinancialReportScreen(),
      ),
      GoRoute(path: '/go-live', redirect: (context, state) => '/live-studio'),
      GoRoute(
        path: '/member-directory',
        builder: (context, state) => const MemberDirectoryScreen(),
      ),
      GoRoute(
        path: '/platform-ads',
        builder: (context, state) => const PlatformAdScreen(),
      ),
      GoRoute(
        path: '/radio-stations',
        builder: (context, state) => const RadioStationManagementScreen(),
      ),
      GoRoute(
        path: '/admin/radio-mgmt',
        builder: (context, state) => const RadioStationManagementScreen(),
      ),
      GoRoute(
        path: '/role-quick-actions',
        builder: (context, state) {
          final profile = state.extra as UserProfile;
          return RoleQuickActions(profile: profile);
        },
      ),
      GoRoute(
        path: '/expansion-leads',
        builder: (context, state) => const ExpansionLeadsScreen(),
      ),
      GoRoute(
        path: '/carpso-approval',
        builder: (context, state) => const CarpsoDriverApprovalScreen(),
      ),
      GoRoute(
        path: '/service-report',
        builder: (context, state) => const ServiceReportFormScreen(),
      ),
      GoRoute(
        path: '/sos-alerts',
        builder: (context, state) => const SosAlertsManagementScreen(),
      ),
      GoRoute(
        path: '/year-planner',
        builder: (context, state) => const YearPlannerScreen(),
      ),
      GoRoute(
        path: '/pastor-bishop-report',
        builder: (context, state) => const PastorBishopReportScreen(),
      ),
      GoRoute(
        path: '/attendance-scanner',
        builder: (context, state) => const AttendanceScannerScreen(),
      ),
      GoRoute(
        path: '/admin-hub',
        builder: (context, state) => const AdminHubScreen(),
      ),
      GoRoute(
        path: '/church-schedule',
        builder: (context, state) => const ChurchScheduleScreen(),
      ),
      GoRoute(
        path: '/ledger',
        redirect: (context, state) => '/finance-dashboard',
      ),
      GoRoute(
        path: '/streaming-config/:tenantId',
        builder: (context, state) {
          final tenantId = state.pathParameters['tenantId']!;
          return StreamingConfigScreen(tenantId: tenantId);
        },
      ),
      GoRoute(
        path: '/turnover-tax',
        builder: (context, state) => const TurnoverTaxLedgerScreen(),
      ),
      GoRoute(
        path: '/volunteer-schedule',
        builder: (context, state) => const VolunteerScheduleScreen(),
      ),
      GoRoute(
        path: '/two-factor-verify',
        builder: (context, state) => const TwoFactorVerifyScreen(),
      ),
      GoRoute(
        path: '/bible-books-audit',
        builder: (context, state) => const BibleBooksAuditScreen(),
      ),
      // === NEW ROUTES FOR ORPHANED SCREENS ===
      GoRoute(
        path: '/bishop-hub',
        builder: (context, state) => const BishopDashboardScreen(),
      ),
      GoRoute(
        path: '/bishop-dashboard',
        builder: (context, state) => const BishopDashboardScreen(),
      ),
      GoRoute(
        path: '/superadmin-hub',
        builder: (context, state) => const SuperadminHubScreen(),
      ),
      GoRoute(
        path: '/buy-coins',
        builder: (context, state) => const BuyCoinsScreen(),
      ),
      GoRoute(
        path: '/bills',
        builder: (context, state) => const BillPaymentScreen(),
      ),
      GoRoute(
        path: '/payout-request',
        builder: (context, state) => const PayoutRequestScreen(),
      ),
      // QR / card payment landing pages — member level.
      // /pay is reached from scanned QR deep links
      // (churchonapp://pay?ref=... and https://churchonapp.carpsosolutions.store/pay?ref=...).
      // /payment-complete is the card checkout backUrl target — it MUST exist
      // on the web SPA or returning card payers land on the not-found page.
      GoRoute(
        path: '/pay',
        builder: (context, state) {
          final qp = state.uri.queryParameters;
          return PayByQrScreen(
            reference: qp['ref'],
            amount: qp['amount'],
            recipient: qp['recipient'],
            description: qp['description'],
          );
        },
      ),
      GoRoute(
        path: '/payment-complete',
        builder: (context, state) =>
            PaymentCompleteScreen(reference: state.uri.queryParameters['ref']),
      ),
      GoRoute(
        path: '/communities',
        builder: (context, state) => const CommunitiesScreen(),
      ),
      GoRoute(
        path: '/kingdom-klips',
        builder: (context, state) => const KingdomKlipsScreen(),
      ),
      GoRoute(
        path: '/testimonies',
        builder: (context, state) => const TestimoniesScreen(),
      ),
      GoRoute(
        path: '/post-product',
        builder: (context, state) {
          final category = state.uri.queryParameters['category'];
          return PostProductScreen(initialCategory: category);
        },
      ),
      GoRoute(path: '/bible', builder: (context, state) => const BibleScreen()),
      GoRoute(
        path: '/bible/:book/:chapter/:verse',
        builder: (context, state) {
          final book = state.pathParameters['book']!;
          final chapter =
              int.tryParse(state.pathParameters['chapter'] ?? '1') ?? 1;
          final verse = int.tryParse(state.pathParameters['verse'] ?? '1') ?? 1;
          return BibleScreen(
            initialBook: book,
            initialChapter: chapter,
            initialVerse: verse,
          );
        },
      ),
      GoRoute(
        path: '/bible/:book/:chapter',
        builder: (context, state) {
          final book = state.pathParameters['book']!;
          final chapter =
              int.tryParse(state.pathParameters['chapter'] ?? '1') ?? 1;
          return BibleScreen(initialBook: book, initialChapter: chapter);
        },
      ),
      GoRoute(
        path: '/bible/:book/:chapter/parallel',
        builder: (context, state) {
          final book = state.pathParameters['book']!;
          final chapter =
              int.tryParse(state.pathParameters['chapter'] ?? '1') ?? 1;
          return ParallelBibleScreen(book: book, chapter: chapter);
        },
      ),
      GoRoute(
        path: '/deep-study-suite',
        builder: (context, state) => const DeepStudySuiteScreen(),
      ),
      GoRoute(
        path: '/bible-study',
        builder: (context, state) => const BibleStudyListScreen(),
        routes: [
          GoRoute(
            path: 'create',
            builder: (context, state) {
              final study = state.extra as BibleStudy?;
              return BibleStudyCreateScreen(study: study);
            },
          ),
          GoRoute(
            path: ':studyId',
            builder: (context, state) {
              final studyId = state.pathParameters['studyId']!;
              return BibleStudyDetailScreen(studyId: studyId);
            },
            routes: [
              GoRoute(
                path: 'edit',
                builder: (context, state) {
                  final extraStudy = state.extra as BibleStudy?;
                  return BibleStudyCreateScreen(study: extraStudy);
                },
              ),
            ],
          ),
        ],
      ),
      GoRoute(
        path: '/create-klip',
        builder: (context, state) => const CreateKlipScreen(),
      ),
      GoRoute(
        path: '/giving-history',
        builder: (context, state) => const GivingHistoryScreen(),
      ),
      GoRoute(
        path: '/offering-baskets',
        builder: (context, state) => const OfferingBasketManagerScreen(),
      ),
      GoRoute(
        path: '/offering-baskets-summary',
        builder: (context, state) => const OfferingBasketSummaryScreen(),
      ),
      GoRoute(
        path: '/quiz-hosting',
        builder: (context, state) => const QuizHostingScreen(),
      ),
      GoRoute(
        path: '/quiz-monitor',
        builder: (context, state) => const QuizOpsMonitorScreen(),
      ),
      GoRoute(
        path: '/post-sermon',
        builder: (context, state) => const PostSermonScreen(),
      ),
      // Watch a match live as text (no video, no streaming bill). The RPC
      // decides who may watch, so the route itself stays member-level.
      GoRoute(
        path: '/quiz/spectate/:matchId',
        builder: (context, state) =>
            QuizSpectatorScreen(matchId: state.pathParameters['matchId']!),
      ),
      GoRoute(
        path: '/migration-import',
        builder: (context, state) => const MigrationImportScreen(),
      ),
      GoRoute(
        path: '/streaming-admin',
        builder: (context, state) => const StreamingAdminScreen(),
      ),
      GoRoute(
        path: '/quiz-hosting/questions/:setId',
        builder: (context, state) {
          final setId = state.pathParameters['setId']!;
          return QuizSetQuestionsScreen(
            setId: setId,
            title: state.extra is String ? state.extra as String : null,
          );
        },
      ),
      // Public tournament bracket. A church sharing its fixtures to another
      // church's members must not require them to be logged in as a host, so
      // this is the member-level entry point (the /quiz-hosting/... route above
      // stays leadership-gated). `extra` is absent on a shared link, which is
      // exactly why this separate path is needed.
      GoRoute(
        path: '/quiz/tournament/:tournamentId',
        builder: (context, state) {
          final tournamentId = state.pathParameters['tournamentId']!;
          final extra = state.extra;
          final map = extra is Map ? extra : const <String, dynamic>{};
          return QuizBracketScreen(
            tournamentId: tournamentId,
            title:
                map['title']?.toString() ??
                state.uri.queryParameters['title'] ??
                'Tournament',
            isHost: false,
          );
        },
      ),
      GoRoute(
        path: '/quiz-hosting/bracket/:tournamentId',
        builder: (context, state) {
          final tournamentId = state.pathParameters['tournamentId']!;
          final extra = state.extra;
          final map = extra is Map ? extra : const <String, dynamic>{};
          return QuizBracketScreen(
            tournamentId: tournamentId,
            title: map['title']?.toString() ?? 'Tournament',
            isHost: map['isHost'] == true,
          );
        },
      ),
      GoRoute(
        path: '/my-pledges',
        builder: (context, state) => const MyPledgesScreen(),
      ),
      GoRoute(
        path: '/qr-payment',
        builder: (context, state) {
          final extra = state.extra as Map<String, dynamic>;
          return QrPaymentScreen(
            amount: (extra['amount'] as num).toDouble(),
            description: extra['description'] as String,
            recipient: extra['recipient'] as String,
          );
        },
      ),
      GoRoute(
        path: '/tithe-card',
        builder: (context, state) => const TitheCardScreen(),
      ),
      GoRoute(
        path: '/finance-wallet',
        builder: (context, state) => const MultiCurrencyWalletScreen(),
      ),
      GoRoute(
        path: '/fundraising',
        builder: (context, state) => const FundraisingListScreen(),
        routes: [
          GoRoute(
            path: 'create',
            builder: (context, state) => const CreateFundraisingScreen(),
          ),
          GoRoute(
            path: ':ventureId',
            builder: (context, state) {
              final ventureId = state.pathParameters['ventureId']!;
              return FundraisingDetailScreen(ventureId: ventureId);
            },
          ),
          GoRoute(
            path: 'contribute/:ventureId',
            builder: (context, state) {
              final ventureId = state.pathParameters['ventureId']!;
              return ContributeScreen(ventureId: ventureId);
            },
          ),
          GoRoute(
            path: 'groups',
            builder: (context, state) => const GroupContributionListScreen(),
            routes: [
              GoRoute(
                path: 'create',
                builder: (context, state) {
                  final tenantId = state.extra is String
                      ? state.extra as String
                      : ref.read(currentTenantProvider)?.id ?? '';
                  return CreateGroupContributionScreen(tenantId: tenantId);
                },
              ),
              GoRoute(
                path: ':groupId',
                builder: (context, state) {
                  final groupId = state.pathParameters['groupId']!;
                  return GroupContributionDetailScreen(groupId: groupId);
                },
              ),
            ],
          ),
        ],
      ),
      GoRoute(
        path: '/branch-locator',
        builder: (context, state) => const BranchLocatorScreen(),
      ),
      GoRoute(
        path: '/news',
        builder: (context, state) => const NewsListScreen(),
        routes: [
          GoRoute(
            path: ':id',
            builder: (context, state) {
              final article = state.extra as NewsArticle?;
              return NewsDetailScreen(
                article:
                    article ??
                    NewsArticle(
                      id: state.pathParameters['id'] ?? '',
                      title: 'Article',
                      source: '',
                      description: '',
                      image: '',
                      pubDate: '',
                      link: '',
                      isLocal: true,
                    ),
              );
            },
          ),
        ],
      ),
      GoRoute(
        path: '/song-lyrics',
        builder: (context, state) => const SongLyricsScreen(),
      ),
      GoRoute(
        path: '/tech-fast-blocker',
        builder: (context, state) {
          final extra = state.extra as Map<String, dynamic>;
          return TechFastBlocker(
            categories: List<String>.from(extra['categories'] as List),
            child: extra['child'] as Widget,
          );
        },
      ),
      GoRoute(
        path: '/sermon/:sermonId',
        builder: (context, state) {
          final sermonId = state.pathParameters['sermonId']!;
          return SermonByIdScreen(sermonId: sermonId);
        },
      ),
      GoRoute(
        path: '/ai-sermon-notes/:sermonId',
        builder: (context, state) {
          final sermonId = state.pathParameters['sermonId']!;
          final extra = state.extra as Map<String, dynamic>?;
          return AISermonNotesScreen(
            sermonId: sermonId,
            sermonTitle: extra?['title'] as String? ?? 'Sermon Notes',
            sermonContent: extra?['content'] as String?,
          );
        },
      ),
      GoRoute(
        path: '/quiz',
        builder: (context, state) => const BibleQuizHubScreen(),
        routes: [
          GoRoute(
            path: 'lobby',
            builder: (context, state) {
              final extra = state.extra as Map<String, dynamic>?;
              return ChurchCompetitionLobbyScreen(
                competitionId: extra?['competitionId'] as String?,
                initialPin: extra?['pin'] as String?,
              );
            },
          ),
          GoRoute(
            path: 'arena',
            builder: (context, state) {
              final extra = state.extra as Map<String, dynamic>? ?? const {};
              final mode = extra['mode'] as String? ?? 'Solo';
              final matchData = extra['pvpMatch'];
              int qCount = (extra['questionCount'] as int?) ?? 10;
              int tpq = (extra['timePerQuestionSec'] as int?) ?? 15;
              PvPMatch? pvpMatch;
              if (matchData is PvPMatch) {
                pvpMatch = matchData;
                qCount = pvpMatch.questionCount;
                tpq = pvpMatch.timePerQuestion;
              } else if (matchData is Map<String, dynamic>) {
                pvpMatch = PvPMatch.fromMap(matchData);
                qCount = (matchData['questionCount'] as int?) ?? qCount;
                tpq = (matchData['timePerQuestion'] as int?) ?? tpq;
              }
              final wagerName = extra['wagerTier'] as String?;
              final wagerTier = WagerTier.values.firstWhere(
                (w) => w.name == wagerName,
                orElse: () => WagerTier.free,
              );
              final styleName = extra['style'] as String?;
              final style = QuizStyle.values.firstWhere(
                (s) => s.name == styleName,
                orElse: () => QuizStyle.classic,
              );
              return BibleQuizArenaScreen(
                mode: mode,
                questionCount: qCount,
                timePerQuestionSec: tpq,
                initialPvPMatch: pvpMatch,
                eventId: extra['eventId'] as String?,
                categoryFilter: extra['categoryFilter'] as String?,
                difficultyFilter: extra['difficultyFilter'] as String?,
                wagerTier: wagerTier,
                style: style,
              );
            },
          ),
          GoRoute(
            path: 'invite/:matchId',
            builder: (context, state) {
              final matchId = state.pathParameters['matchId']!;
              return QuizInviteHandlerScreen(matchId: matchId);
            },
          ),
        ],
      ),
      GoRoute(
        path: '/church-website/:tenantId',
        builder: (context, state) {
          final tenantId = state.pathParameters['tenantId']!;
          return ChurchWebsiteBuilderScreen(tenantId: tenantId);
        },
      ),
      GoRoute(
        path: '/church/:churchId',
        builder: (context, state) {
          final churchId = state.pathParameters['churchId']!;
          return PublicChurchWebsiteScreen(churchId: churchId);
        },
      ),

      // ── Deep links (see lib/core/services/deep_links.dart) ──────────────
      // A church's own live service. Resolves that church's current broadcast
      // server-side, so a shared link is stable and always points at THIS
      // tenant's stream rather than a generic list page.
      GoRoute(
        path: '/church/:churchId/live',
        builder: (context, state) {
          final churchId = state.pathParameters['churchId']!;
          return LiveStreamingScreen(initialChurchId: churchId);
        },
      ),

      // The Verse of the Day for a specific date, so a shared card still shows
      // the same verse the next day.
      GoRoute(
        path: '/bible/verse-of-the-day/:date',
        builder: (context, state) {
          final raw = state.pathParameters['date'] ?? '';
          return VerseOfTheDayScreen(dateIso: raw.isEmpty ? null : raw);
        },
      ),
      GoRoute(
        path: '/c/:slug',
        builder: (context, state) {
          final slug = state.pathParameters['slug']!;
          return PublicChurchWebsiteScreen(churchId: slug, slug: slug);
        },
      ),
      GoRoute(
        path: '/site/:tenantId',
        builder: (context, state) {
          final tenantId = state.pathParameters['tenantId']!;
          return PublicChurchWebsiteScreen(churchId: tenantId);
        },
      ),
      GoRoute(
        path: '/crm-donors/:tenantId',
        builder: (context, state) {
          final tenantId = state.pathParameters['tenantId']!;
          return CRMDonorScreen(tenantId: tenantId);
        },
      ),
      GoRoute(
        path: '/events/ticket-scanner/:eventId',
        builder: (context, state) {
          final eventId = state.pathParameters['eventId']!;
          final eventTitle = state.uri.queryParameters['title'] ?? 'Event';
          return EventTicketScannerScreen(
            eventId: eventId,
            eventTitle: eventTitle,
          );
        },
      ),
      GoRoute(
        path: '/ticket',
        builder: (context, state) {
          final event = state.extra as ChurchEvent;
          return TicketDetailScreen(event: event);
        },
      ),
      // Deep link used by the e-ticket QR (`…/ticket/<id>`). Resolves the
      // ticket by id — it must never need a `ChurchEvent` extra.
      GoRoute(
        path: '/ticket/:id',
        builder: (context, state) {
          final id = state.pathParameters['id']!;
          return TicketByIdScreen(ticketId: id);
        },
      ),
      // Buy screen reached by event id (share links / "My Tickets").
      GoRoute(
        path: '/events/:id/tickets',
        builder: (context, state) {
          final id = state.pathParameters['id']!;
          return BuyTicketByIdScreen(eventId: id);
        },
      ),
      // Host tier manager reached by event id.
      GoRoute(
        path: '/events/:id/manage-tickets',
        builder: (context, state) {
          final id = state.pathParameters['id']!;
          return ManageTicketsByIdScreen(eventId: id);
        },
      ),
      GoRoute(
        path: '/my-applications',
        builder: (context, state) => const MyApplicationsScreen(),
      ),
      GoRoute(
        path: '/my-jobs',
        builder: (context, state) => const MyJobsScreen(),
      ),
      GoRoute(path: '/live', redirect: (context, state) => '/live-streaming'),
      GoRoute(
        path: '/weather-alerts',
        builder: (context, state) => const WeatherAlertSettingsScreen(),
      ),
      GoRoute(
        path: '/live-streaming',
        builder: (context, state) {
          // A church's shareable link is `?tenant=<id>`; the screen then jumps
          // straight to that church's broadcast instead of showing the
          // platform-wide list.
          final tenant = state.uri.queryParameters['tenant'];
          return LiveStreamingScreen(initialChurchId: tenant);
        },
      ),
      GoRoute(
        path: '/streaming-plan',
        builder: (context, state) => const StreamingPlanScreen(),
      ),
      GoRoute(
        path: '/stream-analytics',
        builder: (context, state) => const StreamAnalyticsScreen(),
      ),
      GoRoute(
        path: '/stream-clips/:streamId',
        builder: (context, state) => StreamClipsScreen(
          streamId: state.pathParameters['streamId'] ?? '',
        ),
      ),
      GoRoute(
        path: '/stream-settings/:streamId',
        builder: (context, state) => StreamSettingsScreen(
          streamId: state.pathParameters['streamId'] ?? '',
        ),
      ),
      GoRoute(
        path: '/network-stream-analytics',
        builder: (context, state) =>
            const StreamAnalyticsScreen(platform: true),
      ),
      GoRoute(
        path: '/webview-analytics',
        builder: (context, state) => const WebviewAnalyticsScreen(),
      ),
      GoRoute(
        path: '/bookshop-verification',
        builder: (context, state) => const BookshopVerificationScreen(),
      ),
      GoRoute(
        path: '/recycle-bin',
        builder: (context, state) => const RecycleBinScreen(),
      ),
      GoRoute(
        path: '/seller-approval',
        builder: (context, state) => const SellerApprovalScreen(),
      ),
      GoRoute(
        path: '/application-terms',
        builder: (context, state) => const ApplicationTermsAdminScreen(),
      ),
      GoRoute(
        path: '/apply-seller',
        builder: (context, state) => const SellerApplicationScreen(),
      ),
      GoRoute(
        path: '/product-analytics',
        builder: (context, state) => const ProductAnalyticsScreen(),
      ),
      GoRoute(
        path: '/ai-health',
        builder: (context, state) => const AiHealthScreen(),
      ),
      GoRoute(
        path: '/church-owners',
        builder: (context, state) => const TenantOwnersScreen(),
      ),
      GoRoute(
        path: '/organization-branches',
        builder: (context, state) => const OrganizationBranchesScreen(),
      ),
      GoRoute(
        path: '/recommendations',
        builder: (context, state) => const RecommendationsScreen(),
      ),
      GoRoute(
        path: '/live-player',
        builder: (context, state) {
          final extra = state.extra as Map<String, dynamic>?;
          // Accept BOTH an in-app `extra` map and a shareable query string.
          // Previously only `extra` was read, so every shared/WA link
          // (`/live-player?id=<uuid>`) opened an empty viewer and errored —
          // which is exactly the link a stream notification and the studio QR
          // both hand out.
          final q = state.uri.queryParameters;
          String? pick(String key, String extraKey) {
            final v = q[key] ?? extra?[extraKey]?.toString();
            if (v == null) return null;
            final t = v.trim();
            return t.isEmpty ? null : t;
          }

          return LiveStreamScreen(
            streamUrl: q['url'] ?? extra?['streamUrl']?.toString() ?? '',
            title: q['title'] ?? extra?['title']?.toString() ?? 'Live Service',
            streamId: pick('id', 'streamId'),
            churchId: pick('church', 'churchId'),
            isAudioOnly: q['audio'] == '1' || extra?['isAudioOnly'] == true,
            thumbnailUrl: q['thumb'] ?? extra?['thumbnailUrl']?.toString(),
          );
        },
      ),
      GoRoute(
        path: '/stream-admin/:tenantId',
        builder: (context, state) {
          final tenantId = state.pathParameters['tenantId']!;
          return StreamAdminScreen(tenantId: tenantId);
        },
      ),
      GoRoute(
        path: '/live-studio',
        builder: (context, state) {
          final extra = state.extra as Map<String, dynamic>?;
          final tenantId = extra?['tenantId'] as String?;
          return LiveStreamStudioScreen(tenantId: tenantId);
        },
      ),
      GoRoute(
        path: '/admin/live-studio',
        builder: (context, state) {
          final extra = state.extra as Map<String, dynamic>?;
          final tenantId = extra?['tenantId'] as String?;
          return LiveStreamStudioScreen(tenantId: tenantId);
        },
      ),
      GoRoute(
        path: '/admin/members',
        builder: (context, state) => const MemberManagementScreen(),
      ),
      GoRoute(
        path: '/admin/event-scheduler',
        builder: (context, state) => const EventSchedulerScreen(),
      ),
      GoRoute(
        path: '/flyer-studio',
        builder: (context, state) => const FlyerStudioScreen(),
      ),
      GoRoute(
        path: '/kael-chat',
        builder: (context, state) => const KaelChatScreen(),
      ),
      GoRoute(
        path: '/worship-lyrics',
        builder: (context, state) => const WorshipLyricsScreen(),
      ),
      GoRoute(path: '/life-hub', redirect: (context, state) => '/more-hub'),
      GoRoute(
        path: '/more-hub',
        builder: (context, state) => const MoreHubScreen(),
      ),
      GoRoute(
        path: '/fasting',
        builder: (context, state) => const FastingTrackerScreen(),
      ),
      GoRoute(path: '/radio', builder: (context, state) => const RadioScreen()),
      GoRoute(
        path: '/ride-scanner',
        builder: (context, state) => const CarpsoRideScannerScreen(),
      ),
      // Standalone turn-by-turn navigation — opened from geo: /
      // google.navigation: intents (map-app chooser) and navigate deep links.
      GoRoute(
        path: '/navigate',
        builder: (context, state) {
          final qp = state.uri.queryParameters;
          final lat = double.tryParse(qp['lat'] ?? '');
          final lng = double.tryParse(qp['lng'] ?? '');
          if (lat == null || lng == null) {
            return const Scaffold(
              body: Center(child: Text('Missing destination coordinates')),
            );
          }
          return MapNavigationScreen(lat: lat, lng: lng, label: qp['label']);
        },
      ),
      GoRoute(
        path: '/account-settings',
        builder: (context, state) => const AccountSettingsScreen(),
      ),
      GoRoute(
        path: '/request-verification',
        builder: (context, state) => const VerificationRequestScreen(),
      ),
      GoRoute(
        path: '/referral-program',
        builder: (context, state) => const ReferralSystemScreen(),
      ),
      GoRoute(
        path: '/missions-donate',
        builder: (context, state) => const CoaMissionsDonateScreen(),
      ),
      GoRoute(
        path: '/volunteer-scheduling/:tenantId',
        builder: (context, state) {
          final tenantId = state.pathParameters['tenantId']!;
          return VolunteerSchedulingScreen(tenantId: tenantId);
        },
      ),
      GoRoute(
        path: '/certificates',
        builder: (context, state) => const CertificatesScreen(),
      ),
      GoRoute(
        path: '/membership-card',
        builder: (context, state) => const MembershipCardScreen(),
      ),
      GoRoute(
        path: '/kyc-verification',
        builder: (context, state) => const KycVerificationScreen(),
      ),
      GoRoute(
        path: '/notification-preferences',
        builder: (context, state) => const NotificationPreferencesScreen(),
      ),
      GoRoute(
        path: '/profile-by-id/:userId',
        builder: (context, state) {
          final userId = state.pathParameters['userId']!;
          return ProfileDeepLinkHandlerScreen(userId: userId);
        },
      ),
      GoRoute(
        path: '/followers/:userId',
        builder: (context, state) {
          final userId = state.pathParameters['userId']!;
          final tab = state.uri.queryParameters['tab'];
          return FollowersScreen(
            userId: userId,
            showFollowing: tab == 'following',
          );
        },
      ),
      GoRoute(
        path: '/church-social/:tenantId',
        builder: (context, state) {
          final tenantId = state.pathParameters['tenantId']!;
          return ChurchSocialProfileScreen(tenantId: tenantId);
        },
      ),
      GoRoute(
        path: '/rewards',
        builder: (context, state) => const RewardsScreen(),
      ),
      GoRoute(
        path: '/subscription',
        builder: (context, state) => const SubscriptionManagementScreen(),
      ),
      GoRoute(
        path: '/driver-earnings',
        builder: (context, state) => const DriverEarningsScreen(),
      ),
      GoRoute(
        path: '/ride-history',
        builder: (context, state) => const RideHistoryScreen(),
      ),
      GoRoute(
        path: '/track/:id',
        builder: (context, state) => RideTrackScreen(requestId: state.pathParameters['id'] ?? ''),
      ),
      GoRoute(
        path: '/sos-trigger',
        builder: (context, state) => const SosTriggerScreen(),
      ),
      GoRoute(
        path: '/ride',
        builder: (context, state) {
          final extra = state.extra;
          if (extra is Map && extra['mode'] is String) {
            return RideRequestScreen(mode: extra['mode'] as String);
          }
          return const RideRequestScreen();
        },
      ),
      StatefulShellRoute.indexedStack(
        builder: (context, state, navigationShell) {
          return MainNavigationShell(navigationShell: navigationShell);
        },
        branches: [
          StatefulShellBranch(
            routes: [
              GoRoute(path: '/', builder: (context, state) => HomeScreen()),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/sermons',
                builder: (context, state) => const SermonLibraryScreen(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/giving',
                builder: (context, state) => GivingScreen(
                  initialCategory: state.uri.queryParameters['category'],
                ),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/connect',
                builder: (context, state) => const ConnectScreen(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/profile',
                builder: (context, state) => const ProfileScreen(),
              ),
            ],
          ),
        ],
      ),
    ],
  );
});
