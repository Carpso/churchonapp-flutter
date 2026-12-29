import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:church_on_app/core/i18n/l10n.dart';
import '../../connect/data/call_service.dart';

import '../../profile/data/notification_service.dart';
import '../../transport/data/location_tracker_service.dart';
import 'package:church_on_app/core/providers/tab_selection_provider.dart';
import 'package:church_on_app/core/providers/profile_provider.dart';

import 'package:church_on_app/core/providers/auth_provider.dart';
import 'package:church_on_app/features/admin/presentation/lockdown_overlay.dart';
import 'package:church_on_app/core/widgets/global_media_player.dart';
import 'package:church_on_app/core/widgets/notification_permission_dialog.dart';
import 'package:church_on_app/core/widgets/mini_player_bar.dart';
import 'package:church_on_app/core/services/session_guard_service.dart';
import 'package:church_on_app/core/services/offline_service.dart';
import 'package:church_on_app/core/services/coins_service.dart';
import 'package:church_on_app/core/config/remote_config.dart';
import 'package:church_on_app/features/connect/data/user_activity_service.dart';

import 'package:go_router/go_router.dart';
import 'package:church_on_app/core/utils/responsive.dart';

final navBarVisibleProvider = NotifierProvider<NavBarVisibleNotifier, bool>(
  NavBarVisibleNotifier.new,
);

class NavBarVisibleNotifier extends Notifier<bool> {
  @override
  bool build() => true;
  void show() => state = true;
  void hide() => state = false;
}

class MainNavigationShell extends ConsumerStatefulWidget {
  final StatefulNavigationShell navigationShell;

  const MainNavigationShell({super.key, required this.navigationShell});

  @override
  ConsumerState<MainNavigationShell> createState() =>
      _MainNavigationShellState();
}

class _MainNavigationShellState extends ConsumerState<MainNavigationShell>
    with WidgetsBindingObserver {
  DateTime? _lastBackPressTime;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      // Google Play "Prominent Disclosure and Consent": the in-app
      // "Stay Connected" disclosure must appear BEFORE the profile
      // NotificationService requests notification permissions.
      final notificationsAllowed =
          await ensureNotificationPermissionConsent(context);
      if (notificationsAllowed) {
        ref.read(profileNotificationServiceProvider).init();
      }
      // Activate session guard (remote-config inactivity lockout)
      final timeoutMinutes = widgetRemoteConfig(
        ref,
      ).getInt('session_inactivity_minutes', 30);
      ref
          .read(sessionGuardProvider)
          .startMonitoring(
            timeout: Duration(minutes: timeoutMinutes),
            onTimeout: _handleSessionTimeout,
          );
      // Activate offline write queue
      ref.read(offlineServiceProvider).startAutoSync();
      // Tiered app-open streak bonus (5/10/20/30 by day bucket, once per day)
      final coinsSvc = ref.read(coinsServiceProvider);
      final streakCount =
          ref.read(profileProvider).asData?.value?.streakCount ?? 0;
      coinsSvc
          .collectAppOpenStreakReward(streakCount)
          .then((earned) {
            if (earned > 0) {
              ref
                  .read(userActivityServiceProvider)
                  .logActivity(
                    type: ActivityType.coinCollected,
                    description: 'App-open streak reward',
                    coinsEarned: earned,
                  );
            }
          })
          .catchError((e) {
            final msg = e.toString();
            if (msg.contains('Not authenticated')) return;
            debugPrint('Streak reward auto-collect failed: $msg');
          });
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      ref.read(sessionGuardProvider).resumeMonitoring();
      ref.read(sessionGuardProvider).registerActivity();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.inactive) {
      // Never let the inactivity countdown fire while the app is in the
      // background — that was logging users out after a brief phone call.
      ref.read(sessionGuardProvider).pauseMonitoring();
    }
  }

  /// Real session timeout: signs the user out of Supabase, clears
  /// remember-me + tenant context, and redirects to the login screen
  /// (the router redirects automatically when authState.user becomes null).
  Future<void> _handleSessionTimeout() async {
    final client = Supabase.instance.client;
    if (client.auth.currentSession == null) {
      ref.read(sessionGuardProvider).unlock();
      return;
    }
    try {
      await ref.read(authProvider.notifier).signOut();
    } catch (e) {
      debugPrint('Session timeout sign-out failed: $e');
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Your session expired due to inactivity. Please sign in again.',
          ),
          backgroundColor: Colors.orange,
        ),
      );
    }
    ref.read(sessionGuardProvider).unlock();
  }

  void _onTap(int index) {
    ref.read(navBarVisibleProvider.notifier).show();
    // Kept-alive branches listen to this to refresh themselves when their tab
    // is opened again (e.g. Sermons after a recording was archived).
    ref.read(tabSelectionProvider.notifier).select(index);
    widget.navigationShell.goBranch(
      index,
      initialLocation: index == widget.navigationShell.currentIndex,
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AsyncValue<CallSession?>>(
      incomingCallStreamProvider,
      (previous, next) {
        if (next.hasValue && next.value != null) {
          final call = next.value!;
          context.push('/call', extra: call);
        }
      },
      // A realtime timeout on the calls channel must not become an uncaught
      // error — just log it and keep the app alive.
      onError: (error, stackTrace) =>
          debugPrint('incoming call listener error (non-fatal): $error'),
    );

    // Handle Location Tracking based on Work Mode OR driver on-duty
    ref.listen<AsyncValue<UserProfile?>>(profileProvider, (previous, next) {
      if (next.hasValue && next.value != null) {
        final isWorkOn =
            next.value!.isWorkMode || next.value!.driverStatus == 'online';
        if (isWorkOn) {
          ref.read(locationTrackerProvider).startTracking();
        } else {
          ref.read(locationTrackerProvider).stopTracking();
        }
      }
    });

    final isVisible = ref.watch(navBarVisibleProvider);
    final isWide = MediaQuery.sizeOf(context).width >= Responsive.medium;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) return;
        if (widget.navigationShell.currentIndex != 0) {
          _onTap(0);
          return;
        }
        final now = DateTime.now();
        if (_lastBackPressTime == null ||
            now.difference(_lastBackPressTime!) > const Duration(seconds: 2)) {
          _lastBackPressTime = now;
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text("Press back again to exit Church On App"),
              duration: Duration(seconds: 2),
              behavior: SnackBarBehavior.floating,
            ),
          );
        } else {
          SystemNavigator.pop();
        }
      },
      child: LockdownOverlay(
        child: Scaffold(
          body: NotificationListener<ScrollNotification>(
            onNotification: (notification) {
              if (!isWide &&
                  notification is ScrollUpdateNotification &&
                  notification.dragDetails != null) {
                final delta = notification.scrollDelta ?? 0;
                if (delta > 0) {
                  ref.read(navBarVisibleProvider.notifier).hide();
                } else if (delta < 0) {
                  ref.read(navBarVisibleProvider.notifier).show();
                }
              }
              return false;
            },
            child: Stack(
              children: [
                if (isWide)
                  _buildWideLayout(context)
                else
                  widget.navigationShell,
                ValueListenableBuilder<GlobalMediaState>(
                  valueListenable: globalMediaPlayerController.state,
                  builder: (context, mediaState, _) {
                    final bool hasMedia =
                        mediaState.isPlaying || mediaState.title.isNotEmpty;
                    return AnimatedPositioned(
                      duration: const Duration(milliseconds: 300),
                      curve: Curves.easeInOut,
                      left: isWide ? 80 : 0,
                      right: 0,
                      bottom: isVisible
                          ? 0
                          : -80, // Animate out with the nav bar
                      child: AnimatedOpacity(
                        duration: const Duration(milliseconds: 200),
                        opacity: hasMedia ? 1.0 : 0.0,
                        child: hasMedia
                            ? const GlobalMediaPlayer()
                            : const SizedBox.shrink(),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
          bottomNavigationBar: isWide
              ? null
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // "Now playing" strip for background audio (radio, audio
                    // sermons, kids stories) — hidden when nothing is loaded.
                    const MiniPlayerBar(),
                    AnimatedContainer(
                      duration: const Duration(milliseconds: 300),
                      curve: Curves.easeInOut,
                      height: isVisible
                          ? 80 + MediaQuery.of(context).padding.bottom
                          : 0,
                      decoration: const BoxDecoration(),
                      clipBehavior: Clip.hardEdge,
                      child: BottomAppBar(
                        padding: EdgeInsets.zero,
                        color: Theme.of(context).colorScheme.surface,
                        elevation: 8,
                        shadowColor: Theme.of(context).shadowColor,
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceAround,
                          children: [
                            _buildNavItem(
                              0,
                              LucideIcons.home,
                              context.tr('Home'),
                            ),
                            _buildNavItem(
                              1,
                              LucideIcons.video,
                              context.tr('Sermons'),
                            ),
                            _buildNavItem(
                              2,
                              LucideIcons.hand,
                              context.tr('Give'),
                            ),
                            _buildNavItem(
                              3,
                              LucideIcons.users,
                              context.tr('Connect'),
                            ),
                            _buildNavItem(
                              4,
                              LucideIcons.user,
                              context.tr('Profile'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }

  /// Desktop layout: a NavigationRail on the left + content capped to
  /// [Responsive.maxContentWidth] so wide screens don't stretch full-bleed.
  Widget _buildWideLayout(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final currentIndex = widget.navigationShell.currentIndex;
    final extended = MediaQuery.sizeOf(context).width >= 1280;

    return ColoredBox(
      color: scheme.surface,
      child: Row(
        children: [
          SafeArea(
            child: NavigationRail(
              extended: extended,
              minExtendedWidth: 200,
              backgroundColor: scheme.surfaceContainerLowest,
              selectedIndex: currentIndex,
              onDestinationSelected: _onTap,
              leading: Padding(
                padding: const EdgeInsets.only(top: 12, bottom: 8),
                child: Center(
                  child: Image.asset(
                    "assets/app_logo.png",
                    width: 36,
                    height: 36,
                    errorBuilder: (c, e, s) =>
                        const Icon(Icons.church, size: 32),
                  ),
                ),
              ),
              labelType: extended
                  ? NavigationRailLabelType.none
                  : NavigationRailLabelType.all,
              destinations: [
                _buildRailDestination(0, LucideIcons.home, context.tr('Home')),
                _buildRailDestination(
                  1,
                  LucideIcons.video,
                  context.tr('Sermons'),
                ),
                _buildRailDestination(2, LucideIcons.hand, context.tr('Give')),
                _buildRailDestination(
                  3,
                  LucideIcons.users,
                  context.tr('Connect'),
                ),
                _buildRailDestination(
                  4,
                  LucideIcons.user,
                  context.tr('Profile'),
                ),
              ],
            ),
          ),
          const VerticalDivider(width: 1, thickness: 1),
          Expanded(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  maxWidth: Responsive.maxContentWidth,
                ),
                child: widget.navigationShell,
              ),
            ),
          ),
        ],
      ),
    );
  }

  NavigationRailDestination _buildRailDestination(
    int index,
    IconData icon,
    String label,
  ) {
    final theme = Theme.of(context);
    return NavigationRailDestination(
      icon: Icon(icon, size: 22),
      selectedIcon: Icon(icon, size: 22, color: theme.primaryColor),
      label: Text(label),
    );
  }

  Widget _buildNavItem(int index, IconData icon, String label) {
    final bool isActive = widget.navigationShell.currentIndex == index;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Expanded(
      child: Semantics(
        label: "$label tab",
        button: true,
        selected: isActive,
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: () => _onTap(index),
            borderRadius: BorderRadius.circular(20),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                AnimatedContainer(
                  duration: const Duration(milliseconds: 200),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: isActive
                        ? theme.primaryColor.withValues(alpha: 0.15)
                        : Colors.transparent,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Icon(
                    icon,
                    color: isActive
                        ? theme.primaryColor
                        : scheme.onSurface.withValues(alpha: 0.4),
                    size: 22,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: isActive ? FontWeight.w900 : FontWeight.w500,
                    color: isActive
                        ? theme.primaryColor
                        : scheme.onSurface.withValues(alpha: 0.4),
                    letterSpacing: 0.2,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
