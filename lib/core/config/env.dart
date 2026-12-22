import 'package:flutter_dotenv/flutter_dotenv.dart';

class Env {
  /// Reads a key from the bundled `.env` WITHOUT ever throwing.
  ///
  /// `dotenv.env` throws `NotInitializedError` when `dotenv.load()` has not run
  /// yet. That is not just a test concern: anything that reads `Env` before
  /// `main()` finishes loading `.env` (an early error screen, a widget built by
  /// a recovered route, or a unit/widget test) used to CRASH the widget that
  /// touched it. `AppImage.initState` → `R2Service.resolveReadUrl` →
  /// `Env.r2PublicDomain` is exactly how a single image tore down an entire
  /// screen in tests (fixed 2026-12-11). Every getter must degrade to its
  /// documented fallback instead.
  static String? _get(String key) {
    try {
      return dotenv.env[key];
    } catch (_) {
      return null;
    }
  }

  // Compile-time fallbacks for the PUBLIC Supabase config. On web the `.env`
  // is a runtime asset fetch: one connection reset used to leave the app
  // blocking at startup with "SUPABASE_URL/SUPABASE_ANON_KEY are missing".
  // `--dart-define=SUPABASE_URL=...` bakes the same public values into the
  // bundle, so a failed asset fetch degrades instead of bricking the app.
  // NEVER put a secret here: dart-defines ship inside the build.
  static const String _definedSupabaseUrl =
      String.fromEnvironment('SUPABASE_URL');
  static const String _definedSupabaseAnonKey =
      String.fromEnvironment('SUPABASE_ANON_KEY');

  static String get supabaseUrl {
    final v = _get('SUPABASE_URL');
    if (v != null && v.trim().isNotEmpty) return v;
    return _definedSupabaseUrl;
  }

  static String get supabaseAnonKey {
    final v = _get('SUPABASE_ANON_KEY');
    if (v != null && v.trim().isNotEmpty) return v;
    return _definedSupabaseAnonKey;
  }

  /// True only when the bundled .env carries REAL Supabase credentials.
  ///
  /// Guards against placeholder builds (e.g. `.env.example` copied by CI or a
  /// stale `.env`) that would otherwise silently break sign-in with a
  /// "you're offline" error against `https://your-project.supabase.co`.
  static bool get isSupabaseConfigured {
    final url = supabaseUrl.trim();
    if (url.isEmpty) return false;
    if (url.contains('your-project') || url.contains('YOUR_PROJECT')) return false;
    final key = supabaseAnonKey.trim();
    if (key.isEmpty || !key.startsWith('eyJ')) return false;
    return true;
  }
  
  /// Base (country/regional) PMTiles archive — z0–15, always matches.
  ///
  /// The fallback is the R2 dev domain: the lapsed `maps.carpsosolutions.store`
  /// custom host is DEAD (DNS 000), and a build without a real `.env` must
  /// never fall back to it or the map hangs on its loading state forever.
  static String get mapsZambiaUrl =>
      _get('MAPS_ZAMBIA_URL') ??
      'https://maps.carpsosolutions.store/region-zm-zw-mw-mz.pmtiles';

  /// Optional second country archive. Skipped automatically when it equals
  /// [mapsZambiaUrl] (the current regional build covers Zimbabwe too).
  static String get mapsZimbabweUrl =>
      _get('MAPS_ZIMBABWE_URL') ??
      'https://maps.carpsosolutions.store/region-zm-zw-mw-mz.pmtiles';

  /// Raw `MAPS_EXTRA_SOURCES` value: a JSON array of high-detail city archives
  /// the basemap switches to when the camera is inside one and zoomed in far
  /// enough, e.g.
  ///
  /// ```json
  /// [{"name":"lusaka",
  ///   "bbox":[-15.78,27.66,-15.02,28.62],
  ///   "minZoom":16,"maxZoom":19,
  ///   "url":"https://maps.carpsosolutions.store/tiles/lusaka-z13-19.pmtiles"}]
  /// ```
  ///
  /// `bbox` is `[south, west, north, east]`. Build these with
  /// `scripts/map/build-city-tiles.ps1` (or `.sh`).
    static String get mapsExtraSources => _get('MAPS_EXTRA_SOURCES') ?? '';

    /// Raster basemap template, e.g.
    /// `https://maps.carpsosolutions.store/raster/{z}/{x}/{y}.png`.
    ///
    /// Empty by default. This is what makes the map work on WEB, where the
    /// vector-tile executor cannot run (`Unsupported operation: ReceivePort`
    /// from `executor_lib`'s isolate `PoolExecutor` branch, which is only
    /// bypassed under `kDebugMode`). It must point at tiles WE host — do not
    /// point this at OpenStreetMap's public raster servers: a browser cannot set
    /// a compliant User-Agent, and OSM answers non-compliant requests with
    /// HTTP 200 carrying a "403 Access blocked" tile, so the map appears to load
    /// while showing no roads or labels.
    static String get rasterBaseUrl =>
        _get('MAPS_RASTER_BASE_URL') ?? '';
  
  static String get r2PublicDomain =>
      _get('R2_PUBLIC_DOMAIN') ?? 'media.carpsosolutions.store';

  /// Turn-by-turn routing endpoint (OSRM-compatible).
  ///
  /// Defaults to the public OSRM demo server, which is rate-limited and has no
  /// SLA — point `OSRM_BASE_URL` at your own OSRM/Valhalla instance before the
  /// ride/delivery volume grows.
  static String get osrmBaseUrl =>
      _get('OSRM_BASE_URL') ?? 'https://router.project-osrm.org/route/v1/driving';

  /// Optional self-hosted / paid forward-geocoding endpoint. When set it is
  /// tried FIRST by GeocodingService. Expected response: Nominatim-compatible
  /// JSON array.
  static String get geocodingBaseUrl => _get('GEOCODING_BASE_URL') ?? '';

  /// Optional live-traffic RASTER tile template (e.g.
  /// `https://.../{z}/{x}/{y}.png`). Compile-time only — pass it with
  /// `--dart-define=TRAFFIC_TILES_URL=...`. When empty (the default) the map
  /// falls back to the crowd-sourced driver-speed overlay instead.
  static const String trafficTilesUrl =
      String.fromEnvironment('TRAFFIC_TILES_URL');

  // Public OAuth web client ID (safe to ship — Google publishes it in web
  // bundles; it is NOT a secret).
  static String get googleWebClientId => _get('GOOGLE_WEB_CLIENT_ID') ?? '';

  // NOTE: Server-side secrets (R2 keys, Cloudflare token, Gemini/HuggingFace
  // keys, Resend, Lipila) are NEVER read in the app — they live only in the
  // Edge Function environment (Deno.env.get). Never add them here: any value
  // in this file that is bundled as an asset ships inside every release APK/AAB.

  // The custom host `supabase.churchonapp.com` stopped resolving when the
  // domain registration lapsed, so the fallback is the project's own Supabase
  // URL - which is what SUPABASE_URL already points at and what every other
  // Edge call in the app uses. Once the domain is renewed, setting
  // LIPILA_WEBHOOK_URL in .env restores the pretty host without a code change.
  static String get lipilaWebhookUrl =>
      _get('LIPILA_WEBHOOK_URL') ??
      '$supabaseBase/functions/v1/lipila-webhook';
  static String get lipilaPayoutWebhookUrl =>
      _get('LIPILA_PAYOUT_WEBHOOK_URL') ??
      '$supabaseBase/functions/v1/lipila-webhook';

  /// Base for Edge Function URLs built from configuration rather than a
  /// hardcoded vanity host. Trailing slash stripped so concatenation is safe.
  static String get supabaseBase =>
      supabaseUrl.replaceAll(RegExp(r'/+$'), '');

  static String get coaTreasuryPhone => _get('COA_TREASURY_PHONE') ?? '2609776847775';
  static String get coaMoMoNumber => _get('COA_MOMO_NUMBER') ?? '0976847775';
  static String get coaMoMoName => _get('COA_MOMO_NAME') ?? 'Church On App Official';
  static String get treasuryId => _get('TREASURY_ID') ?? '';
}

