import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:flutter_web_plugins/url_strategy.dart';
import 'core/utils/responsive.dart';
import 'core/theme/app_theme.dart';
import 'core/services/supabase_service.dart';
import 'core/services/analytics_service.dart';
import 'core/services/tenant_service.dart';
import 'core/services/notification_service.dart';
import 'core/services/fcm_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'core/i18n/app_languages.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart'
  if (dart.library.html) 'package:church_on_app/core/services/crashlytics_stub.dart';
import 'package:firebase_messaging/firebase_messaging.dart'
  if (dart.library.html) 'package:church_on_app/core/services/messaging_stub.dart';

import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'features/modules/logistics/presentation/providers/weather_provider.dart';
import 'package:flutter/foundation.dart';

import 'core/widgets/error_boundary.dart';
import 'core/widgets/notification_overlay.dart';
import 'core/widgets/notification_permission_dialog.dart';
import 'core/providers/global_state_provider.dart';
import 'core/providers/fcm_provider.dart';
import 'core/routes/app_router.dart';
import 'core/services/deep_links.dart';
import 'package:audio_service/audio_service.dart';
import 'core/services/audio_handler.dart';
import 'core/providers/audio_provider.dart' as ap;
import 'core/config/env.dart';
import 'core/config/app_constants.dart';
import 'package:app_links/app_links.dart';
import 'package:lucide_icons/lucide_icons.dart';

// Core service imports (for init calls and provider lifecycle)
import 'core/services/email_service.dart';
import 'core/services/error_reporter.dart';
import 'core/services/geocoding_service.dart';
import 'core/services/foreground_service_helper.dart';
import 'core/services/payout_service.dart';
import 'core/services/performance_service.dart';
import 'core/services/security_service.dart';
import 'core/services/service_rating_service.dart';
import 'core/services/session_guard_service.dart';
import 'core/services/smart_prefetch_service.dart';
import 'core/services/tutorial_service.dart';
import 'core/services/wake_service.dart';
import 'core/services/navigation_service.dart';
import 'core/services/screenshot_service.dart';
import 'core/widgets/screenshot_share_sheet.dart';

/// Expected, recoverable errors that must never be reported as FATAL
/// crashes (they dominated Crashlytics trending: AuthRetryable token-refresh
/// DNS failures while offline, map-tile "Cancelled" on camera moves, and
/// realtime websocket drops). They are recorded non-fatally for visibility.
bool _isBenignExpectedError(Object error) {
  final type = error.runtimeType.toString().toLowerCase();
  final msg = error.toString().toLowerCase();
  if (type.contains('authretryable')) return true;
  if (msg.trim() == 'cancelled') return true;
  if (type.contains('realtimesubscribeexception')) return true;
  if (type.contains('auth') &&
      (msg.contains('failed host lookup') ||
          msg.contains('socketexception') ||
          msg.contains('network'))) {
    return true;
  }
  return false;
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Clean web URLs (no `#`): makes shared links like
  // `churchonapp.carpsosolutions.store/join?code=XXXX`, `/sermon/<id>`, `/jobs/<id>` route
  // directly instead of relying on the hash/`app_links_web` sniffer.
  if (kIsWeb) {
    usePathUrlStrategy();
  }

  // ErrorWidget.builder replaces an ARBITRARY failing widget — very often a
  // small child inside a ListView/Sliver (e.g. one home-feed section). It must
  // return a SMALL, BOUNDED widget. Returning the full-screen
  // `CustomErrorBoundary` (a MaterialApp + Scaffold) laid a Scaffold out inside
  // a sliver child, which broke the whole viewport and painted a blank white
  // block under the first section that failed.
  ErrorWidget.builder = (FlutterErrorDetails details) {
    FirebaseCrashlytics.instance.recordFlutterError(details);
    return InlineErrorTile(details: details);
  };

  // Capture async errors outside the Flutter framework
  runZonedGuarded<Future<void>>(() async {
    debugPrint('Starting services initialization...');

    // 1. Environment MUST be loaded first. The web `.env` is a runtime asset
    // fetch, so retry a couple of times before giving up: Env falls back to
    // compile-time dart-defines if it never loads.
    for (var attempt = 1; attempt <= 3; attempt++) {
      try {
        await dotenv.load(fileName: '.env');
        debugPrint('Environment loaded (attempt $attempt).');
        break;
      } catch (e) {
        debugPrint('Error loading .env file (attempt $attempt): $e');
        if (attempt == 3) {
          debugPrint('Environment unavailable; using compile-time config.');
        } else {
          await Future.delayed(Duration(milliseconds: 400 * attempt));
        }
      }
    }

    // 2. Initialize Firebase
    try {
      await Firebase.initializeApp();
      debugPrint('Firebase initialized.');
      // Register FCM background handler immediately (must be done before runApp,
      // and independent of permission/dialog gates, so killed-app pushes wake).
      if (!kIsWeb) {
        try {
          FirebaseMessaging.onBackgroundMessage(firebaseMessagingBackgroundHandler);
          debugPrint('FCM background handler registered.');
        } catch (e) {
          debugPrint('FCM background handler registration failed: $e');
        }
      }
      FlutterError.onError = (FlutterErrorDetails details) {
        FlutterError.presentError(details);
        if (_isBenignExpectedError(details.exception)) {
          FirebaseCrashlytics.instance.recordError(
            details.exception,
            details.stack,
            fatal: false,
          );
        } else {
          FirebaseCrashlytics.instance.recordFlutterFatalError(details);
        }
        debugPrint('FlutterError: ${details.exception}');
      };
      PlatformDispatcher.instance.onError = (error, stack) {
        final msg = error.toString().toLowerCase();
        final staleAuthCallback = msg.contains('code verifier') &&
            (msg.contains('could not be found') || msg.contains('not found'));
        if (staleAuthCallback) {
          debugPrint('Ignored stale web auth callback: $error');
          return true;
        }
        FirebaseCrashlytics.instance
            .recordError(error, stack, fatal: !_isBenignExpectedError(error));
        debugPrint('Global Dispatcher Error: $error');
        debugPrint('Stack: $stack');
        return true;
      };
    } catch (e) {
      debugPrint('Firebase init error (non-fatal): $e');
    }

    // In-app error reporting (COA-visible). Augments Crashlytics.
    await ErrorReporter.instance.init();
    ErrorReporter.instance.attachGlobal();
    
    if (!Env.isSupabaseConfigured) {
      debugPrint(
        'FATAL: SUPABASE_URL/SUPABASE_ANON_KEY are missing or placeholder '
        '(your-project.supabase.co). This build was made without a real .env — '
        'sign-in would fail with "you\'re offline". Blocking startup.',
      );
      runApp(const _EnvConfigErrorApp());
      return;
    }

    // 2. Initialize performance detection early
    await PerformanceService.instance.init();
    debugPrint('PerformanceService initialized (lowEndDevice: ${PerformanceService.instance.isLowEndDevice}).');

    // 3. Start background services without blocking runApp()
    unawaited(_initBackgroundServices());
    
    // 4. Block only on Supabase (critical path)
    await SupabaseService.initialize().catchError((e) {
      debugPrint('Supabase init error: $e');
    });

    // Web OAuth callbacks are recovered manually (detectSessionInUri is disabled
    // on web). This prevents noisy unhandled "Code verifier could not be found in
    // local storage" exceptions when a stale callback URL is opened/refreshed or
    // the PKCE verifier was cleared.
    if (kIsWeb) {
      final uri = Uri.base;
      final hasAuthCallback = uri.queryParameters.containsKey('code') ||
          uri.queryParameters.containsKey('error') ||
          uri.queryParameters.containsKey('error_description') ||
          uri.fragment.contains('access_token=') ||
          uri.fragment.contains('refresh_token=');
      if (hasAuthCallback) {
        try {
          await Supabase.instance.client.auth.getSessionFromUrl(uri);
        } on AuthException catch (e) {
          debugPrint('Web auth callback ignored: ${e.message}');
        } catch (e) {
          debugPrint('Web auth callback recovery failed: $e');
        }
      }
    }

    debugPrint('Services initialized successfully.');

    runApp(
      UncontrolledProviderScope(
        // Bounded retry policy (2026-12-09): the Riverpod default retries a
        // failing provider up to 10× — against a dead/rate-limited session
        // that became a 401+429 storm (every surface failing at once).
        // Auth failures are NEVER auto-retried here (session recovery is the
        // auth listener's job); everything else caps at 3 backoff retries.
        container: ProviderContainer(
          retry: (retryCount, error) {
            final msg = error.toString().toLowerCase();
            final isAuthError = error is AuthException ||
                (error is PostgrestException &&
                    (error.code == '401' ||
                        error.code == '429' ||
                        error.code == 'PGRST301')) ||
                msg.contains('session missing') ||
                msg.contains('"code":"401"') ||
                msg.contains('401 (unauthorized)');
            // A rate-limited (429) request must not be retried by the provider
            // layer: each retry extends the Supabase Auth limit window (the
            // refresh-token 429 storm). Also never retry malformed-UUID errors
            // (`22P02`, e.g. `user_id=eq.` for a blank id) — retrying cannot
            // change the input.
            final isRateLimited = msg.contains('429') ||
                msg.contains('rate limit') ||
                msg.contains('over_request_rate_limit') ||
                msg.contains('too many requests');
            final isBadUuid = (error is PostgrestException &&
                    error.code == '22P02') ||
                msg.contains('invalid input syntax for type uuid');
            if (isAuthError || isRateLimited || isBadUuid) return null;
            if (retryCount >= 3) return null;
            return Duration(seconds: 1 << retryCount);
          },
        ),
        child: const ChurchOnApp(),
      ),
    );
  }, (error, stack) {
    final msg = error.toString().toLowerCase();
    final staleAuthCallback = msg.contains('code verifier') &&
        (msg.contains('could not be found') || msg.contains('not found'));
    if (staleAuthCallback) {
      debugPrint('Ignored stale web auth callback: $error');
      return;
    }
    FirebaseCrashlytics.instance.recordError(error, stack, fatal: true);
    debugPrint('Unhandled async error: $error');
    debugPrint('Stack: $stack');
  });
}

Future<void> _initBackgroundServices() async {
  try {
    await AudioService.init(
      builder: () => MyAudioHandler(),
      config: const AudioServiceConfig(
        androidNotificationChannelId: 'com.churchonapp.channel.audio',
        androidNotificationChannelName: 'Radio',
        androidNotificationOngoing: false,
        androidStopForegroundOnPause: true,
      ),
    ).then((handler) {
      ap.audioHandler = handler;
    }).catchError((e) {
      debugPrint('AudioService init error: $e');
    });

    // Create foreground notification channels for media, location, data sync
    await ForegroundServiceHelper.createNotificationChannels();

    // Screenshot detection → offer a "share instead" sheet (Android only).
    try {
      final screenshots = ScreenshotService();
      await screenshots.start();
      screenshots.onScreenshot.listen((_) {
        final ctx = NavigationService.navigatorKey.currentContext;
        if (ctx == null || !ctx.mounted) return;
        showScreenshotShareSheet(
          ctx,
          shareText: 'Church On App',
          shareUrl: DeepLinks.base,
        );
      });
    } catch (e) {
      debugPrint('Screenshot service error: $e');
    }
  } catch (e) {
    debugPrint('Background service error: $e');
  }
}

class ChurchOnApp extends ConsumerStatefulWidget {
  const ChurchOnApp({super.key});

  @override
  ConsumerState<ChurchOnApp> createState() => _ChurchOnAppState();
}

class _ChurchOnAppState extends ConsumerState<ChurchOnApp> with WidgetsBindingObserver {
  bool _notificationsInitialized = false;
  bool _deepLinksInitialized = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initNotifications();
    _initDeepLinks();
    ref.read(appLanguageProvider.notifier).load();
    // Opt into edge-to-edge via the NON-deprecated API. Android 15 (targetSdk 35)
    // enforces edge-to-edge anyway; this keeps transparent bars on older Androids.
    // IMPORTANT (Google Play compliance): NEVER pass statusBarColor /
    // systemNavigationBarColor in SystemUiOverlayStyle — they map to the
    // deprecated Window.setStatusBarColor / setNavigationBarColor and Google
    // Play flags the release ("deprecated APIs or parameters for edge-to-edge").
    // Use icon brightness only, and let SafeArea handle the padding.
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _updateOverlayStyle(ref.read(themeModeProvider));
    });
  }

  void _updateOverlayStyle(ThemeMode mode) {
    final brightness = WidgetsBinding.instance.platformDispatcher.platformBrightness;
    final isDark = mode == ThemeMode.dark || (mode == ThemeMode.system && brightness == Brightness.dark);
    SystemChrome.setSystemUIOverlayStyle(SystemUiOverlayStyle(
      statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
      systemNavigationBarIconBrightness: Brightness.light,
    ));
  }

  void _initDeepLinks() {
    if (_deepLinksInitialized) return;
    _deepLinksInitialized = true;

    final appLinks = AppLinks();

    appLinks.getInitialLink().then((uri) {
      if (uri != null && mounted) {
        _handleDeepLink(uri);
      }
    });

    appLinks.uriLinkStream.listen((uri) {
      if (mounted) {
        _handleDeepLink(uri);
      }
    });

    // Password recovery: supabase_flutter establishes the recovery session
    // itself (web: from the `#type=recovery` URL fragment; Android: from the
    // `io.supabase.churchonapp://login-callback` deep link) and emits
    // `passwordRecovery`. Without this listener the session was set but the
    // user was left wherever they were - there was no new-password screen at
    // all, so reset links could never complete.
    Supabase.instance.client.auth.onAuthStateChange.listen((data) {
      if (data.event == AuthChangeEvent.passwordRecovery && mounted) {
        ref.read(routerProvider).go('/reset-password');
      }
    });
  }

  void _handleDeepLink(Uri uri) {
    final router = ref.read(routerProvider);

    // Handle Firebase Dynamic Links — extract inner link
    if (uri.host == 'churchonapp.page.link' || uri.host == 'churchonapp.app.link' || uri.host == 'churchonapp.carpsosolutions.store' || uri.host == 'www.churchonapp.carpsosolutions.store') {
      // carpsosolutions host is handled as normal web deep link below when no dynamic-link wrapper is present.
    }
    if (uri.host == 'churchonapp.page.link' || uri.host == 'churchonapp.app.link') {
      final inner = uri.queryParameters['link'];
      if (inner != null && inner.isNotEmpty) {
        uri = Uri.parse(inner);
      } else {
        return;
      }
    }

    // Handle Supabase OAuth redirect (Google Sign-In).
    //
    // The SDK owns this callback: supabase_flutter's deep-link listener
    // exchanges the code and emits the session, which _RouterRefresh turns
    // into a redirect re-run. Navigating here ourselves raced that exchange
    // (router.go('/') with no session yet → /login → auth event → home …),
    // which is the "routing to and from" bounce reported after picking a
    // Google account.
    if (uri.scheme == 'io.supabase.churchonapp') {
      return;
    }

    // Map / navigation intents — the Android manifest registers `geo:` and
    // `google.navigation` so Android's app chooser offers "Church On App"
    // alongside Google Maps / Waze. Resolve the destination and open the
    // in-app turn-by-turn navigation screen.
    if (uri.scheme == 'geo' || uri.scheme == 'google.navigation') {
      unawaited(_openMapNavigation(uri));
      return;
    }

    if (uri.scheme == 'churchonapp' ||
        DeepLinks.knownHosts.contains(uri.host)) {
      // `churchonapp://pay?ref=...` parses "pay" as the HOST with an EMPTY
      // path (authority component), so a plain uri.path would route to "/".
      // Treat a non-domain host as the first path segment.
      var path = uri.path;
      final domainHosts = DeepLinks.knownHosts.toSet();
      if (path.isEmpty) {
        path = (uri.host.isNotEmpty && !domainHosts.contains(uri.host))
            ? '/${uri.host}'
            : '/';
      }
      if (uri.queryParameters.isNotEmpty) {
        final queryString = uri.query;
        router.go('$path?$queryString');
      } else {
        router.go(path);
      }
    }
  }

  /// Parses a `geo:` / `google.navigation:` URI and opens `/navigate`.
  ///
  /// Supported shapes:
  ///  - `geo:0,0?q=<lat>,<lng>(Label)`   (Google Maps "Directions to …")
  ///  - `geo:<lat>,<lng>`                (plain coordinate pair)
  ///  - `geo:0,0?q=<free-form address>`  (forward-geocoded first)
  ///  - `google.navigation:q=<lat>,<lng>` (nav "start" intent)
  Future<void> _openMapNavigation(Uri uri) async {
    double? lat;
    double? lng;
    String? label;

    // google.navigation URIs keep everything in `path` ("q=lat,lng"), not in
    // `query`, because the scheme part carries no '?'.
    final rawQuery = uri.scheme == 'google.navigation'
        ? uri.path
        : uri.queryParameters['q'];

    if (rawQuery != null && rawQuery.isNotEmpty) {
      String q = rawQuery;
      try {
        q = Uri.decodeQueryComponent(rawQuery);
      } catch (_) {
        // keep the raw value
      }
      // lat,lng with an optional "(Label)" suffix.
      final match = RegExp(
        r'^\s*(-?\d{1,3}(?:\.\d+)?)\s*,\s*(-?\d{1,3}(?:\.\d+)?)\s*(?:\(([^)]*)\))?\s*$',
      ).firstMatch(q);
      if (match != null) {
        lat = double.tryParse(match.group(1)!);
        lng = double.tryParse(match.group(2)!);
        label = match.group(3)?.trim();
      } else if (!q.contains('place_id:')) {
        // Free-form address — resolve it server-side before navigating.
        try {
          final point = await GeocodingService.forward(q);
          lat = point?.lat;
          lng = point?.lng;
          label = point?.label.isNotEmpty == true ? point!.label : q;
        } catch (e) {
          debugPrint('map navigation geocode failed: $e');
        }
      }
    } else {
      // Plain `geo:lat,lng` (optional ?z=zoom is ignored).
      final match = RegExp(
        r'^\s*(-?\d{1,3}(?:\.\d+)?)\s*,\s*(-?\d{1,3}(?:\.\d+)?)\s*$',
      ).firstMatch(uri.path);
      if (match != null) {
        final parsedLat = double.tryParse(match.group(1)!);
        final parsedLng = double.tryParse(match.group(2)!);
        // `geo:0,0` is Google's "no coordinates, query only" placeholder —
        // never navigate to null island.
        if (parsedLat != 0.0 || parsedLng != 0.0) {
          lat = parsedLat;
          lng = parsedLng;
        }
      }
    }

    // NOTE: deliberately NOT gated on `mounted`. `appLinks.getInitialLink()`
    // resolves very early on a cold start - often before the first frame - and
    // the old `|| !mounted` check made the handler return silently, dropping the
    // whole intent. `router.go` does not need a mounted widget, so the check
    // only ever threw away a valid navigation destination.
    if (lat == null || lng == null) {
      debugPrint('unresolved map navigation intent: $uri');
      return;
    }
    ref.read(routerProvider).go(
          '/navigate?lat=$lat&lng=$lng'
          '${label == null || label.isEmpty ? '' : '&label=${Uri.encodeComponent(label)}'}',
        );
  }

  Future<void> _initNotifications() async {
    if (_notificationsInitialized) return;
    _notificationsInitialized = true;

    final container = ProviderScope.containerOf(context, listen: false);

    // Google Play "Prominent Disclosure and Consent": the in-app
    // "Stay Connected" disclosure must appear BEFORE any notification
    // permission request (notifService.init / FcmService.init trigger
    // OS permission dialogs).
    final notificationsAllowed =
        await ensureNotificationPermissionConsent(context);

    final notifService = container.read(notificationServiceProvider);
    if (notificationsAllowed) {
      try {
        await notifService.init();
      } catch (e) {
        // Notification bootstrap must never take the app down at startup.
        debugPrint('Notification init failed (non-fatal): $e');
      }
    }

    // SharedPreferences for providers that must survive a restart.
    //
    // SelectedCityNotifier needs this or an explicitly picked weather city is
    // forgotten on every cold start and the app silently reverts to exact
    // location. It previously claimed in a comment that the notification
    // bootstrap already did it — nothing did, so the persistence was dead.
    try {
      final prefs = await SharedPreferences.getInstance();
      SelectedCityNotifier.attachPrefs(prefs);
    } catch (e) {
      debugPrint('SharedPreferences init failed (non-fatal): $e');
    }

    if (!kIsWeb && notificationsAllowed) {
      // Always init FCM (token + background handler) regardless of permission —
      // token needed even if user hasn't granted display permission yet.
      // The permission request (if any) was gated by the in-app
      // "Stay Connected" disclosure shown above.
      try {
        final fcm = FcmService(ref);
        await fcm.init();
        fcmInstance = fcm;
        WakeService.wakeScreen();
      } catch (e) {
        debugPrint('FCM init error: $e');
      }
    }

    // Start Realtime listeners once the user is authenticated
    final user = Supabase.instance.client.auth.currentUser;
    if (user != null && notificationsAllowed) {
      final tenant = container.read(currentTenantProvider);
      final tenantId = tenant?.id ?? user.id;
      notifService.startListening(user.id, tenantId);
    }

    // Also listen for future auth state changes (e.g. after login)
    Supabase.instance.client.auth.onAuthStateChange.listen((event) {
      if (event.event == AuthChangeEvent.signedIn && event.session?.user != null) {
        final u = event.session!.user;
        if (notificationsAllowed) {
          final tenant = container.read(currentTenantProvider);
          notifService.startListening(u.id, tenant?.id ?? u.id);
          // Persist the FCM token now that we have a session (init ran pre-login).
          fcmInstance?.syncToken();
        }
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.detached) {
      ap.audioHandler?.stop();
    } else if (state == AppLifecycleState.paused || state == AppLifecycleState.inactive) {
      // Ship buffered product-analytics events before the OS suspends us.
      unawaited(ref.read(analyticsServiceProvider).flush());
    } else if (state == AppLifecycleState.resumed) {
      // Re-sync the FCM token on resume — covers a token rotation that happened
      // while the app was backgrounded/killed.
      fcmInstance?.syncToken();

      // NOTE: the "update available" prompt was removed entirely (owner
      // request, 2026-12-29) — no resume-time release check.
    }
  }

  @override
  Widget build(BuildContext context) {
    final appTheme = ref.watch(appThemeProvider);
    final router = ref.watch(routerProvider);

    // Initialize tenant data
    ref.watch(tenantInitializerProvider);
    // Observe global config
    ref.watch(globalStateProvider);

    // Initialize core service providers once (read, not watch — no rebuilds)
    ref.read(emailServiceProvider);
    ref.read(payoutServiceProvider);
    ref.read(securityServiceProvider);
    ref.read(sessionGuardProvider);
    ref.read(smartPrefetchProvider);
    ref.read(tutorialServiceProvider);
    ref.read(serviceRatingServiceProvider);

    // Listen for theme mode changes to update system UI overlay
    ref.listen<ThemeMode>(themeModeProvider, (prev, next) {
      _updateOverlayStyle(next);
    });

    return MaterialApp.router(
      title: AppConstants.appName,
      theme: appTheme.light,
      darkTheme: appTheme.dark,
      themeMode: appTheme.mode,
      debugShowCheckedModeBanner: false,
      routerConfig: router,
      builder: (context, child) {
        return SafeArea(
          top: true,
          bottom: true,
          child: Responsive.wrap(
            NotificationOverlay(
              child: child ?? const SizedBox.shrink(),
            ),
          ),
        );
      },
    );
  }
}

/// Shown when the bundled `.env` is missing or still contains the
/// `your-project.supabase.co` placeholder. A placeholder build can NEVER
/// sign in (DNS failure → "you're offline"), so block startup loudly instead
/// of shipping a silently-broken app.
class _EnvConfigErrorApp extends StatelessWidget {
  const _EnvConfigErrorApp();

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        backgroundColor: const Color(0xFF0D1117),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(LucideIcons.alertTriangle, color: Color(0xFFFFDA03), size: 48),
                const SizedBox(height: 16),
                const Text(
                  'App is not configured',
                  style: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 12),
                const Text(
                  'This build was made without a real .env file '
                  '(Supabase URL/key missing or still the placeholder).\n'
                  'Please reinstall a build that includes the real configuration.',
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.white70, height: 1.5),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

