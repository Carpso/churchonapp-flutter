import 'package:church_on_app/core/routes/app_router.dart';
import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:vector_map_tiles/vector_map_tiles.dart';
import 'package:vector_map_tiles_pmtiles/vector_map_tiles_pmtiles.dart';
import 'package:latlong2/latlong.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:geocoding/geocoding.dart';
import 'package:geolocator/geolocator.dart';
import 'package:church_on_app/core/utils/location_permission_helper.dart';
import 'package:church_on_app/core/config/app_constants.dart';
import 'package:church_on_app/core/config/env.dart';
import 'package:church_on_app/core/services/geocoding_service.dart';
import 'package:church_on_app/core/services/nearby_places_service.dart';
import 'package:church_on_app/core/widgets/maps/offline_map_store.dart';
import 'package:church_on_app/core/widgets/maps/offline_maps_screen.dart';
import 'package:church_on_app/features/transport/data/traffic_service.dart';
import 'package:church_on_app/features/transport/presentation/saved_places_sheet.dart';
import 'package:url_launcher/url_launcher.dart';
import 'maps/business_poi_layers.dart';
import 'maps/map_sources.dart';
import 'maps/protomaps_light_v4_layers.dart';
import 'maps/protomaps_dark_v4_layers.dart';
import 'nearby_places_sheet.dart';
import 'app_image.dart';

/// Protomaps v4 "light" theme with **self-hosted** glyphs + sprites.
///
/// The package's `ProtomapsThemes.lightV4()` hardcodes protomaps.github.io for
/// font glyphs and does not expose the URL, so we build the theme from our own
/// copy of the v4 layer list (see `maps/protomaps_light_v4_layers.dart`) and
/// point glyphs/sprites at assets in OUR OWN R2 bucket (the
/// `church-on-app-maps` bucket's dev domain — the same origin that serves the
/// PMTiles basemap). The lapsed `maps.carpsosolutions.store` host is DEAD: with
/// glyphs unresolvable the vector layer could not draw labels and the map
/// appeared to hang on its loading spinner forever.
final _brandLightMapTheme = ProtomapsThemes(
  glyphs:
      'https://pub-f3c14b5846eb4de487b036d5a6d6a760.r2.dev/map-assets/fonts/{fontstack}/{range}.pbf',
  sprites:
      'https://pub-f3c14b5846eb4de487b036d5a6d6a760.r2.dev/map-assets/sprites/v4/light',
).build([
  ...kProtomapsLightV4Layers,
  // Business/amenity POI labels appended after every stock layer so existing
  // street/place labels keep their placement priority.
  businessPoiLayer(dark: false),
]);

/// Protomaps v4 "dark" theme with **self-hosted** glyphs + sprites (mirrors the
/// light theme above). Labels are drawn with local Flutter fonts by the current
/// renderer, but the local layer list + self-hosted asset URLs keep dark mode
/// free of any `protomaps.github.io` dependency and offline-capable.
final _brandDarkMapTheme = ProtomapsThemes(
  glyphs:
      'https://pub-f3c14b5846eb4de487b036d5a6d6a760.r2.dev/map-assets/fonts/{fontstack}/{range}.pbf',
  sprites:
      'https://pub-f3c14b5846eb4de487b036d5a6d6a760.r2.dev/map-assets/sprites/v4/dark',
).build([
  ...kProtomapsDarkV4Layers,
  businessPoiLayer(dark: true),
]);

/// A reusable map widget: self-hosted Protomaps basemap, optional pin
/// placement + save, saved-places layer, address search, and theme awareness.
class ChurchMap extends ConsumerStatefulWidget {
  final LatLng center;
  final double zoom;
  final List<Marker> markers;
  final List<LatLng>? path;
  final bool darkMode;
  final String? pmtilesUrl;

  /// True when [path] is only a straight line between two points (the routing
  /// engine failed), not a real road route. Drawn DASHED so a rider can tell a
  /// real turn-by-turn route from a "as the crow flies" fallback instead of
  /// being shown a confident-looking line that ignores the road network.
  final bool pathIsStraightLine;

  /// Draws chevrons along [path] showing travel direction (rider maps).
  final bool showRouteArrows;

  /// Colour of the route polyline / arrows. Defaults to the theme's primary.
  final Color? routeColor;

  /// Shows zoom in / zoom out / fit-route controls down the left edge. Used by
  /// rider and navigation maps where the user needs one-handed camera control.
  final bool showRouteControls;

  // Pin placement mode
  final bool showPin;
  final LatLng? initialPinPosition;
  final ValueChanged<LatLng>? onPinChanged;
  /// When true (and [showPin] is on), a "SAVE THIS PIN" action appears once a
  /// pin is dropped — it reverse-geocodes the point into a street name and
  /// stores it in the server-side `saved_places` table so it is reusable for
  /// last-mile delivery on any device.
  final bool showSavePin;

  // Saved-places layer (own places + tenant landmarks from `saved_places`).
  /// Show the places layer initially (a toggle button lets the user hide it).
  final bool showPlaces;
  /// Called when a place marker is tapped (e.g. set it as the destination).
  final ValueChanged<SavedPlace>? onPlaceTap;

  // Address search
  final bool showAddressSearch;
  final String? addressSearchHint;
  final ValueChanged<String>? onAddressSelected;

  /// Enables the "Nearby" search panel (OSM Overpass: fuel, food, banks,
  /// pharmacies, hotels...) as an extra map control. Default false so existing
  /// maps are unchanged.
  final bool showNearby;

  /// Enables the live-traffic overlay + toggle. Uses a real raster traffic tile
  /// source when `TRAFFIC_TILES_URL` is defined, otherwise crowd-sourced speed
  /// segments from `driver_locations`. Default false.
  final bool showTraffic;

  // Interaction
  final ValueChanged<LatLng>? onMapTapped;

  /// Extra flutter_map layers drawn between the basemap and the place/pin
  /// markers — e.g. a `CircleLayer` for heatmaps or a `MarkerLayer`.
  final List<Widget> extraLayers;

  /// When true, shows a "located me" style recenter control.
  final bool showLocateButton;

  /// When true, shows a "download this area" control that pre-caches the
  /// current view (across zoom levels) so it keeps working without signal.
  final bool showOfflineButton;

  /// Warm the basemap toward the brand sunflower yellow (a very light multiply
  /// over the tiles). Purely cosmetic; set false if you want a neutral basemap.
  final bool brandTint;

  /// Extra vertical inset (logical px) applied to the top-right Nearby/Traffic
  /// controls and the traffic legend. Set this when the host screen draws its
  /// own top overlay (e.g. the select-entity search bar) so the map controls
  /// never sit underneath it.
  final double topInset;

  // Optional external controller (for programmatic map movement)
  final MapController? mapController;

  const ChurchMap({
    super.key,
    this.center = const LatLng(-15.3875, 28.3228),
    this.zoom = 14,
    this.markers = const [],
    this.path,
    this.darkMode = false,
    this.pmtilesUrl,
    this.pathIsStraightLine = false,
    this.showRouteArrows = false,
    this.routeColor,
    this.showRouteControls = false,
    this.showPin = false,
    this.initialPinPosition,
    this.onPinChanged,
    this.showSavePin = true,
    this.showPlaces = false,
    this.onPlaceTap,
    this.showAddressSearch = false,
    this.addressSearchHint,
    this.onAddressSelected,
    this.showNearby = false,
    this.showTraffic = false,
    this.onMapTapped,
    this.extraLayers = const [],
    this.showLocateButton = true,
    this.showOfflineButton = true,
    this.brandTint = true,
    this.topInset = 0,
    this.mapController,
  });

  @override
  ConsumerState<ChurchMap> createState() => _ChurchMapState();
}

class _ChurchMapState extends ConsumerState<ChurchMap> {
  final MapController _mapController = MapController();

  /// Returns whether the self-hosted Protomaps PMTiles **vector** basemap can
  /// render on this platform.
  ///
  /// The vector pipeline (`vector_map_tiles` + `executor_lib` + its
  /// `path_provider`/`dart:io` disk cache) cannot run on Flutter web:
  /// `executor_lib.newExecutor` only checks `kDebugMode`, so a **release** web
  /// build takes the isolate `PoolExecutor` branch (`Unsupported operation:
  /// ReceivePort`) and every tile job hangs; even in debug the disk cache
  /// throws on web because `getTemporaryDirectory()`/`dart:io` are unavailable.
  /// Either way the basemap renders blank with no error. Web therefore uses the
  /// raster basemap (the upstream-documented workaround) and native keeps the
  /// self-hosted Protomaps vector basemap.
  /// This was briefly `true` on the theory that the vector executor had been
  /// fixed for web — it had not: a release web build still takes the isolate
  /// `PoolExecutor` branch and every tile job dies with `Unsupported
  /// operation: ReceivePort.sendPort`, leaving the map blank. The vector
  /// basemap is therefore NATIVE ONLY; web always uses the raster fallback
  /// (see [_needsRasterBasemap] and the raster `TileLayer`).
  static bool get _supportsVectorBasemap => !kIsWeb;

  /// Whether the self-hosted RASTER basemap should be drawn beneath the
  /// vector layer.
  ///
  /// True on web, where the vector executor cannot run, and on native whenever
  /// a raster base URL is configured — so the first paint shows real geography
  /// instead of grey while vector tiles are still being fetched.
  ///
  /// Never true without `Env.rasterBaseUrl` (checked at the call site), so an
  /// unconfigured build behaves exactly as before.
  static bool get _needsRasterBasemap => kIsWeb || Env.rasterBaseUrl.isNotEmpty;

  /// Cached PMTiles readers keyed by archive URL. Opening an archive reads a
  /// bounded header + root directory, so sharing the reader avoids re-fetching
  /// it for every map instance.
  static final Map<String, Future<PmTilesVectorTileProvider>> _providerCache = {};

  /// Null on web (vector basemap unsupported) and while no archive URL is set.
  Future<PmTilesVectorTileProvider>? _tileProvider;

  /// Source table (world base + optional country + city archives). Built once
  /// in `_initializeProvider`; see `maps/map_sources.dart`.
  List<MapSourceRegion> _sourceTable = const [];

  /// Currently-resolved source. Null on web / before the first resolve.
  MapSourceRegion? _activeSource;

  /// URL currently open — drives the `ValueKey` on [VectorTileLayer] so a
  /// switch tears the old tile layer down instead of painting stale tiles.
  String _activeUrl = '';

  /// Zoom of the last resolve (read on every position change).
  double _lastResolvedZoom = 0;
  MapLatLng _lastResolvedCenter = const MapLatLng(0, 0);

  /// True when the self-hosted basemap archive could not be opened, so the map
  /// is showing the raster fallback and a visible RETRY affordance is offered.
  bool _basemapFailed = false;
  // The actual failure from the last archive open, shown on the retry chip
  // so a device-side map failure is diagnosable from a screenshot.
  String? _basemapError;
  // One automatic retry per open cycle (see the onError handler).
  bool _retryAttempted = false;

  /// Pending automatic basemap retry. Held so `dispose()` can cancel it: a
  /// bare Future.delayed left a live timer after the widget tree was gone
  /// (widget tests fail with "A Timer is still pending…", and in production it
  /// could call setState on a disposed map).
  Timer? _retryTimer;

  LatLng? _pinPosition;
  bool _savingPin = false;
  bool _placesVisible = false;
  bool _downloading = false;
  bool _trafficVisible = false;
  TrafficBounds? _trafficBounds;
  NearbyPlace? _nearbySelected;
  // Full result list from the last Nearby search — rendered as category-
  // coloured teardrop pins on the map, not just the one tapped place.
  List<NearbyPlace> _nearbyResults = const [];
  double _zoom = 14;
  final TextEditingController _searchCtrl = TextEditingController();

  /// Grid-based marker clustering. When there are many markers at a low zoom,
  /// nearby pins are merged into a single count badge; tapping a cluster zooms
  /// in. Keeps dense maps (a whole town of churches) readable without pulling in
  /// a clustering dependency.
  static const int _clusterThreshold = 8;

  List<Marker> _clusterMarkers(List<Marker> markers, ThemeData theme) {
    if (_zoom >= 15 || markers.length <= _clusterThreshold) return markers;

    // Cell size in degrees: ~84px at the equator at this zoom, so the grouping
    // radius stays visually constant as you zoom.
    final cell = 84.375 / math.pow(2, _zoom);
    if (cell <= 0 || !cell.isFinite) return markers;

    final buckets = <String, List<Marker>>{};
    for (final m in markers) {
      final key =
          '${(m.point.latitude / cell).floor()}:${(m.point.longitude / cell).floor()}';
      buckets.putIfAbsent(key, () => []).add(m);
    }

    final result = <Marker>[];
    for (final group in buckets.values) {
      if (group.length == 1) {
        result.add(group.first);
      } else {
        final lat =
            group.fold<double>(0, (s, m) => s + m.point.latitude) / group.length;
        final lng = group.fold<double>(0, (s, m) => s + m.point.longitude) /
            group.length;
        result.add(_buildClusterMarker(LatLng(lat, lng), group.length, theme));
      }
    }
    return result;
  }

  Marker _buildClusterMarker(LatLng point, int count, ThemeData theme) {
    return Marker(
      point: point,
      width: 54,
      height: 54,
      child: GestureDetector(
        onTap: () {
          final next = (_zoom + 2).clamp(3.0, 18.0);
          _controller.move(point, next);
        },
        child: Container(
          decoration: BoxDecoration(
            color: theme.primaryColor,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white, width: 2.5),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.25),
                blurRadius: 6,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          alignment: Alignment.center,
          child: Text(
            '$count',
            style: const TextStyle(
              color: Colors.black,
              fontWeight: FontWeight.w900,
              fontSize: 15,
            ),
          ),
        ),
      ),
    );
  }

  /// Pre-caches the current view for offline use.
  ///
  /// Walks the camera through the useful zoom levels around the current centre
  /// so the vector tile layer fetches and (disk) caches every tile for this
  /// area — those tiles then render with no signal (90-day cache).
  Future<void> _downloadArea() async {
    if (_downloading) return;
    final cam = _controller.camera;
    final center = cam.center;
    final originalZoom = cam.zoom;
    setState(() => _downloading = true);
    var ok = true;
    // Cache the whole zoom range the active archive is built for, not just
    // the regional z0–15 — a city file is only useful offline if its z16–19
    // detail is cached too.
    final top = (_activeSource?.maxZoom ?? 15).clamp(13, 22).toInt();
    try {
      for (var z = 13; z <= top; z++) {
        _controller.move(center, z.toDouble());
        await Future.delayed(const Duration(milliseconds: 1200));
      }
    } catch (e) {
      ok = false;
      debugPrint('download area failed: $e');
    } finally {
      _controller.move(center, originalZoom);
      if (mounted) setState(() => _downloading = false);
    }
    if (ok) {
      // Remember what was cached so it can be seen and reclaimed later.
      await OfflineMapStore.add(OfflineMapArea(
        id: '${center.latitude.toStringAsFixed(4)}_${center.longitude.toStringAsFixed(4)}',
        lat: center.latitude,
        lng: center.longitude,
        minZoom: 13,
        maxZoom: top,
        savedAt: DateTime.now(),
      ));
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(ok
            ? 'This area is cached — it now works offline.'
            : 'Could not cache this area. Check your connection and retry.'),
        backgroundColor: ok ? Colors.green : Colors.red,
        action: SnackBarAction(
          label: 'MANAGE',
          textColor: Colors.white,
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => const OfflineMapsScreen()),
          ),
        ),
      ));
    }
  }

  /// Reverse-geocodes the dropped pin into a street name and stores it in the
  /// server-side `saved_places` table (reusable for last-mile delivery).
  Future<void> _savePin() async {
    final point = _pinPosition;
    if (point == null) return;
    setState(() => _savingPin = true);

    var address =
        '${point.latitude.toStringAsFixed(5)}, ${point.longitude.toStringAsFixed(5)}';
    try {
      final places =
          await placemarkFromCoordinates(point.latitude, point.longitude);
      if (places.isNotEmpty) {
        final p = places.first;
        final street = [p.street, p.subLocality]
            .where((s) => s != null && s.isNotEmpty)
            .join(', ');
        final area = [p.locality, p.subAdministrativeArea]
            .where((s) => s != null && s.isNotEmpty)
            .join(', ');
        final label = [street, area].where((s) => s.isNotEmpty).join(', ');
        if (label.isNotEmpty) address = label;
      }
    } catch (e) {
      debugPrint('save pin: geocode failed (non-fatal): $e');
    }

    if (!mounted) return;
    try {
      // Ask for a name + scope before saving so couriers can reuse shared
      // landmarks ("Main Gate", "Depot") across the church.
      final labelCtrl = TextEditingController(text: 'Pinned location');
      final share = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Save this place'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(address,
                  style: const TextStyle(fontSize: 12, color: Colors.grey)),
              const SizedBox(height: 12),
              TextField(
                controller: labelCtrl,
                decoration: const InputDecoration(
                  labelText: 'Name',
                  hintText: 'e.g. Main Gate, Home, Depot',
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('JUST ME'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('SHARE WITH CHURCH'),
            ),
          ],
        ),
      );
      if (share == null) return; // cancelled

      final label = labelCtrl.text.trim().isEmpty
          ? 'Pinned location'
          : labelCtrl.text.trim();
      await SavedPlacesService().add(
        label,
        address,
        isPublic: share,
        lat: point.latitude,
        lng: point.longitude,
      );
      ref.invalidate(savedPlacesProvider);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(share
                  ? 'Shared with your church: $label'
                  : 'Pin saved: $label')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not save pin: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _savingPin = false);
    }
  }

  @override
  void initState() {
    super.initState();
    _pinPosition = widget.initialPinPosition;
    _placesVisible = widget.showPlaces;
    _trafficVisible = widget.showTraffic;
    _zoom = widget.zoom;
    _initializeProvider();
  }

  @override
  void didUpdateWidget(ChurchMap oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.pmtilesUrl != widget.pmtilesUrl) {
      _initializeProvider();
    }
    if (oldWidget.initialPinPosition != widget.initialPinPosition) {
      _pinPosition = widget.initialPinPosition;
    }
    if (oldWidget.showPlaces != widget.showPlaces) {
      _placesVisible = widget.showPlaces;
    }
    if (oldWidget.showTraffic != widget.showTraffic) {
      _trafficVisible = widget.showTraffic;
    }
  }

  @override
  void dispose() {
    _retryTimer?.cancel();
    _retryTimer = null;
    _searchCtrl.dispose();
    super.dispose();
  }

  /// Base archive URL (what the map falls back to). An explicit
  /// [ChurchMap.pmtilesUrl] pins the map to that single archive — the caller is
  /// overriding source selection, so no switching is attempted.
  String get _baseSourceUrl =>
      widget.pmtilesUrl?.trim() ?? Env.mapsZambiaUrl.trim();

  /// Highest zoom any source in the table is built for (never below 18 so the
  /// map stays usable without city archives).
  int get _tableMaxZoom {
    var max = 18;
    for (final r in _sourceTable) {
      if (r.maxZoom > max) max = r.maxZoom;
    }
    return max;
  }

  void _initializeProvider() {
    _basemapFailed = false;
    _activeSource = null;
    _activeUrl = '';
    _lastResolvedZoom = widget.zoom;
    _lastResolvedCenter = MapLatLng(widget.center.latitude, widget.center.longitude);

    // Web can never use the vector basemap (see [_supportsVectorBasemap]):
    // leaving the future null makes the builder render the raster basemap.
    if (!_supportsVectorBasemap) {
      _tileProvider = null;
      _sourceTable = const [];
      return;
    }

    final base = _baseSourceUrl;
    if (base.isEmpty) {
      _tileProvider = null;
      _sourceTable = const [];
      return;
    }

    // Explicit override = single-source table (the caller knows better).
    _sourceTable = widget.pmtilesUrl != null
        ? [MapSourceRegion(
            name: 'override',
            url: base,
            minLat: -90,
            minLng: -180,
            maxLat: 90,
            maxLng: 180,
            minZoom: 0,
            maxZoom: 15,
            isBase: true,
          )]
        : buildMapSourceTable(
            primaryUrl: base,
            zimbabweUrl: Env.mapsZimbabweUrl,
            extraJson: Env.mapsExtraSources,
          );

    _openResolved(forceBaseOnFailure: false);
  }

  /// Resolves the source for the current camera and opens it if it changed.
  /// Called from `onPositionChanged` (cheap: table lookup only, no I/O).
  ///
  /// When [forceBaseOnFailure] the source may not switch away from base — used
  /// after a base open failed so the RETRY chip can't be preempted.
  void _openResolved({required bool forceBaseOnFailure}) {
    if (!_supportsVectorBasemap || _sourceTable.isEmpty) return;
    final resolved = resolveMapSource(
      _sourceTable,
      _lastResolvedCenter,
      _lastResolvedZoom,
      // Mobile: prefer the small city archive at any zoom (see map_sources).
      preferSmallOnMobile: false,
    );
    if (resolved == null) return;
    final url = forceBaseOnFailure && _activeUrl.isEmpty
        ? _baseSourceUrl
        : resolved.url;
    if (url == _activeUrl && _tileProvider != null) return;

    _activeSource = resolved;
    _activeUrl = url;
    final provider = _openProvider(url);
    _tileProvider = provider;
    provider.then(
      (_) {
        // A settled provider must repaint: the FutureBuilder captured the old
        // future when we swapped it inside this microtask.
        if (mounted) setState(() {});
      },
      onError: (Object err, StackTrace st) {
        if (!mounted) return;
        // A named/city archive that fails falls back to the base archive
        // silently — losing street labels beats a blank map. The base itself
        // failing is a real fault and shows the RETRY chip.
        final isBase = url == _baseSourceUrl || resolved.isBase;
        if (isBase) {
          // One automatic retry: transient r2.dev throttling and mobile-data
          // hiccups recover within seconds; only a second failure surfaces the
          // chip (with the OSM fallback behind it).
          if (!_retryAttempted) {
            _retryAttempted = true;
            _retryTimer?.cancel();
            _retryTimer = Timer(const Duration(milliseconds: 2500), () {
              if (mounted) _openResolved(forceBaseOnFailure: true);
            });
            return;
          }
          setState(() {
            _basemapFailed = true;
            _basemapError = err.toString();
          });
        } else {
          debugPrint('map source "$url" failed — falling back to base');
          final base = _sourceTable.firstWhere(
            (r) => r.isBase,
            orElse: () => resolved,
          );
          final baseFuture = _openProvider(base.url);
          setState(() {
            _activeSource = base;
            _activeUrl = base.url;
            _tileProvider = baseFuture;
          });
          baseFuture.then(
            (_) { if (mounted) setState(() {}); },
            onError: (Object err, StackTrace st) {
              if (!mounted) return;
              setState(() {
                _basemapFailed = true;
                _basemapError = err.toString();
              });
            },
          );
        }
      },
    );
  }

  /// Opens a PMTiles archive, reusing the cached reader for the same URL.
  /// Failed opens are evicted so [retryBasemap] can try again.
  ///
  /// A 20s ceiling: on a bad connection an archive open could otherwise hang
  /// indefinitely and the map would sit on its loading state forever — a
  /// timeout surfaces the RETRY chip instead.
  static Future<PmTilesVectorTileProvider> _openProvider(String url) {
    final cached = _providerCache[url];
    if (cached != null) return cached;

    final future = PmTilesVectorTileProvider.fromSource(url)
        .timeout(const Duration(seconds: 20));
    _providerCache[url] = future;
    future.then(
      (_) {},
      onError: (Object _, StackTrace __) {
        if (identical(_providerCache[url], future)) _providerCache.remove(url);
      },
    );
    return future;
  }

  /// Retries opening the self-hosted basemap after a failure.
  void retryBasemap() {
    final url = _baseSourceUrl;
    if (url.isNotEmpty) _providerCache.remove(url);
    setState(_initializeProvider);
  }

  void _onMapTap(TapPosition tapPosition, LatLng point) {
    if (widget.showPin) {
      setState(() => _pinPosition = point);
      widget.onPinChanged?.call(point);
    }
    widget.onMapTapped?.call(point);
  }

  Future<void> _searchAddress() async {
    final query = _searchCtrl.text.trim();
    if (query.isEmpty) return;

    try {
      // Resilient chain (cache → self-hosted/Nominatim → Photon).
      final hit = await GeocodingService.forward(query);
      if (hit == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('No location found for that address')),
          );
        }
        return;
      }

      final point = LatLng(hit.lat, hit.lng);
      _controller.move(point, 16);

      if (widget.showPin) {
        setState(() => _pinPosition = point);
        widget.onPinChanged?.call(point);
      }
      widget.onAddressSelected?.call(query);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Search failed: $e')),
        );
      }
    }
  }

  Future<void> _goToCurrentLocation() async {
    try {
      if (!mounted) return;
      final allowed = await LocationPermissionHelper.showDisclosureIfNeeded(
        context,
        purpose: 'showing your current position on the map',
      );
      if (!allowed) return;
      final pos = await Geolocator.getCurrentPosition();
      final point = LatLng(pos.latitude, pos.longitude);
      _controller.move(point, 16);

      if (widget.showPin) {
        setState(() => _pinPosition = point);
        widget.onPinChanged?.call(point);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not get current location')),
        );
      }
    }
  }

  /// The controller actually driving this map (external one wins when given).
  MapController get _controller => widget.mapController ?? _mapController;

  /// Refreshes the coarse (~1 km) bounds used to query the traffic overlay.
  /// Called on map ready and after each position change; the 2-dp rounding keeps
  /// the Riverpod family key stable so camera pans don't refetch continuously.
  void _updateTrafficBounds() {
    if (!widget.showTraffic || !_trafficVisible) return;
    try {
      final b = _controller.camera.visibleBounds;
      final next = (
        minLat: _round2(b.south),
        maxLat: _round2(b.north),
        minLng: _round2(b.west),
        maxLng: _round2(b.east),
      );
      if (next != _trafficBounds && mounted) {
        setState(() => _trafficBounds = next);
      }
    } catch (_) {
      // Camera not attached yet — harmless, retried on the next event.
    }
  }

  static double _round2(double v) => (v * 100).roundToDouble() / 100;

  /// Route colour — brand sunflower by default (this app's theme), overridable
  /// per screen.
  Color _routeColor(ThemeData theme) =>
      widget.routeColor ?? AppConstants.sunflowerYellow;

  /// Chevrons spaced along the route showing the direction of travel.
  ///
  /// Spacing is by GROUND distance (so it stays constant while zooming) and the
  /// count is capped, so a 40 km intercity route does not create hundreds of
  /// markers.
  List<Marker> _routeArrowMarkers(List<LatLng> path, Color color) {
    const spacingMeters = 160.0;
    const maxArrows = 26;
    const distance = Distance();

    final arrows = <Marker>[];
    // Offset the first arrow by half a spacing so it does not sit on the origin.
    var sinceLast = spacingMeters / 2;

    for (var i = 0; i < path.length - 1; i++) {
      final a = path[i];
      final b = path[i + 1];
      final leg = distance.as(LengthUnit.Meter, a, b);
      if (!leg.isFinite || leg <= 0) continue;

      var consumed = 0.0;
      while (sinceLast + (leg - consumed) >= spacingMeters) {
        final step = spacingMeters - sinceLast;
        consumed += step;
        final t = (consumed / leg).clamp(0.0, 1.0);
        arrows.add(_arrowMarker(
          LatLng(
            a.latitude + (b.latitude - a.latitude) * t,
            a.longitude + (b.longitude - a.longitude) * t,
          ),
          a,
          b,
          color,
        ));
        sinceLast = 0;
        if (arrows.length >= maxArrows) return arrows;
      }
      sinceLast += leg - consumed;
    }
    return arrows;
  }

  /// A chevron pointing along [from] → [to].
  Marker _arrowMarker(LatLng at, LatLng from, LatLng to, Color color) {
    // Planar bearing is accurate enough over one short leg and avoids having to
    // wrap atan2 results into the 0–360° range.
    final north = to.latitude - from.latitude;
    final east =
        (to.longitude - from.longitude) * math.cos(from.latitude * math.pi / 180);
    final angle = math.atan2(east, north);

    return Marker(
      point: at,
      width: 18,
      height: 18,
      child: Transform.rotate(
        angle: angle,
        child: Icon(
          LucideIcons.chevronUp,
          size: 18,
          color: color,
          shadows: const [
            Shadow(color: Colors.black45, blurRadius: 3),
          ],
        ),
      ),
    );
  }

  /// Zooms one step in/out around the current centre.
  void _zoomBy(double delta) {
    try {
      final cam = _controller.camera;
      final next = (cam.zoom + delta).clamp(3.0, _tableMaxZoom.toDouble());
      _controller.move(cam.center, next);
    } catch (e) {
      // Camera not attached yet — harmless.
      debugPrint('church_map: zoom failed: $e');
    }
  }

  /// Frames the whole route (both ends, with padding for the top search bar and
  /// bottom sheet) — the standard "fit my trip" action on a rider map.
  void _fitRoute() {
    final path = widget.path;
    if (path == null || path.length < 2) return;
    try {
      _controller.fitCamera(
        CameraFit.bounds(
          bounds: LatLngBounds.fromPoints(path),
          padding: const EdgeInsets.fromLTRB(48, 130, 48, 190),
          maxZoom: 17,
        ),
      );
    } catch (e) {
      debugPrint('church_map: fit route failed: $e');
    }
  }

  static Color _trafficColor(TrafficLevel level) {
    switch (level) {
      case TrafficLevel.slow:
        return const Color(0xFFE53935);
      case TrafficLevel.medium:
        return const Color(0xFFFFB300);
      case TrafficLevel.fast:
        return AppConstants.sunflowerYellow;
    }
  }

  /// Opens the Nearby panel around the current view (or the selected place) and,
  /// on selection, drops the pin + shows a name/address card with directions.
  Future<void> _openNearby() async {
    LatLng center;
    try {
      center = _nearbySelected != null
          ? LatLng(_nearbySelected!.lat, _nearbySelected!.lng)
          : _controller.camera.center;
    } catch (_) {
      center = widget.center;
    }

    final result = await showNearbyPlacesSheet(context, center: center);
    if (result == null || !mounted) return;

    final place = result.selected;
    if (place == null) return;
    final point = LatLng(place.lat, place.lng);
    _controller.move(point, 16);
    setState(() {
      // Every result becomes a pin on the map; the tapped one gets the
      // name/address card with directions.
      _nearbyResults = result.results;
      _nearbySelected = place;
      if (widget.showPin) _pinPosition = point;
    });
    if (widget.showPin) widget.onPinChanged?.call(point);
  }

  Future<void> _openDirections(NearbyPlace place) async {
    final label = place.name;
    // Open the app's OWN turn-by-turn navigation by default.
    //
    // This used to launch a Google Maps web URL with
    // `LaunchMode.externalApplication`, which meant (a) the app's own
    // navigation screen was unreachable from the map, and (b) on a device with
    // no browser/maps installed `launchUrl` can fail silently, leaving the user
    // tapping a pin with nothing happening.
    ref.read(routerProvider).go(
          '/navigate?lat=${place.lat}&lng=${place.lng}'
          '${label.isEmpty ? '' : '&label=${Uri.encodeComponent(label)}'}',
        );
  }

  /// Opens the destination in an EXTERNAL maps app instead of in-app
  /// navigation (offered as the secondary action on the directions sheet).
  Future<void> _openDirectionsExternally(NearbyPlace place) async {
    final uri = Uri.parse(
        'https://www.google.com/maps/dir/?api=1&destination=${place.lat},${place.lng}');
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (e) {
      debugPrint('church_map: external directions launch failed: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not open an external maps app')),
        );
      }
    }
  }

  Widget _buildNearbyCard(NearbyPlace place, ThemeData theme) {
    return Material(
      elevation: 6,
      borderRadius: BorderRadius.circular(16),
      color: theme.cardColor,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                color: AppConstants.sunflowerYellow.withValues(alpha: 0.25),
                shape: BoxShape.circle,
              ),
              child: Icon(nearbyCategoryIcon(place.category),
                  size: 19, color: AppConstants.primaryDark),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    place.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                        fontWeight: FontWeight.bold, fontSize: 14),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    place.address ?? place.category.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 11,
                      color: theme.textTheme.bodySmall?.color
                          ?.withValues(alpha: 0.7),
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Take me there',
              icon: Icon(LucideIcons.navigation,
                  size: 20, color: theme.primaryColor),
              onPressed: () => _openDirections(place),
            ),
            IconButton(
              tooltip: 'Open in another maps app',
              icon: Icon(LucideIcons.externalLink,
                  size: 18, color: theme.primaryColor),
              onPressed: () => _openDirectionsExternally(place),
            ),
            IconButton(
              tooltip: 'Close',
              icon: const Icon(LucideIcons.x, size: 18),
              onPressed: () =>
                  setState(() => _nearbySelected = null),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTrafficLegend(ThemeData theme, {required bool hasData}) {
    Widget row(Color color, String label) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                    color: color, shape: BoxShape.circle),
              ),
              const SizedBox(width: 6),
              Text(label,
                  style: const TextStyle(
                      fontSize: 10, fontWeight: FontWeight.w600)),
            ],
          ),
        );

    return Material(
      elevation: 4,
      borderRadius: BorderRadius.circular(12),
      color: theme.cardColor,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('TRAFFIC',
                style: TextStyle(
                    fontSize: 9,
                    fontWeight: FontWeight.w900,
                    letterSpacing: 1)),
            const SizedBox(height: 4),
            if (!hasData)
              // Never look broken: the overlay is crowd-sourced from on-duty
              // drivers, so an empty window is expected, not an error.
              const SizedBox(
                width: 132,
                child: Text(
                  'No live traffic yet — check back soon',
                  style: TextStyle(fontSize: 10, color: Colors.black54),
                ),
              )
            else ...[
              row(_trafficColor(TrafficLevel.slow), 'Slow'),
              row(_trafficColor(TrafficLevel.medium), 'Medium'),
              row(_trafficColor(TrafficLevel.fast), 'Fast'),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // Saved places (own + tenant landmarks) — only watched when the layer is on
    // so maps that don't want it pay nothing.
    final places = _placesVisible
        ? (ref.watch(savedPlacesProvider).value ?? const <SavedPlace>[])
        : const <SavedPlace>[];

    // Live traffic: prefer a configured raster tile source, else the
    // crowd-sourced speed segments for the current coarse bounds.
    final trafficActive = widget.showTraffic && _trafficVisible;
    final trafficSegments =
        trafficActive && Env.trafficTilesUrl.isEmpty && _trafficBounds != null
            ? (ref.watch(trafficOverlayProvider(_trafficBounds!)).value ??
                const <TrafficSegment>[])
            : const <TrafficSegment>[];

    return Stack(
      children: [
        // Map layer
        FutureBuilder<PmTilesVectorTileProvider>(
          future: _tileProvider,
          builder: (context, snapshot) {
            final vectorProvider = snapshot.data;
            // While the archive is opening (a network round trip) show a
            // LOADING state, not the failure UI — previously snapshot.data
            // was null during the wait, so every map open flashed or stuck on
            // "Map unavailable" and looked permanently broken on slow links.
            final waiting = _tileProvider != null &&
                snapshot.connectionState == ConnectionState.waiting;
            return FlutterMap(
              mapController: _controller,
              options: MapOptions(
                initialCenter: widget.center,
                initialZoom: widget.zoom,
                maxZoom: _tableMaxZoom.toDouble(),
                minZoom: 3,
                onTap: _onMapTap,
                onMapReady: _updateTrafficBounds,
                onPositionChanged: (camera, hasGesture) {
                  final z = camera.zoom;
                  final c = camera.center;
                  final zoomChanged = (z - _zoom).abs() >= 0.25;
                  final centerChanged =
                      (c.latitude - _lastResolvedCenter.latitude).abs() > 0.05 ||
                          (c.longitude - _lastResolvedCenter.longitude).abs() > 0.05;

                  _lastResolvedZoom = z;
                  _lastResolvedCenter = MapLatLng(c.latitude, c.longitude);
                  if (!zoomChanged && !centerChanged) return;

                  // Re-resolve the basemap source on real movement only. Both
                  // mutations happen inside setState so the layer (keyed by
                  // [_activeUrl]) swaps in the same frame the flag flips.
                  setState(() {
                    if (zoomChanged) _zoom = z;
                    _openResolved(forceBaseOnFailure: false);
                  });
                  _updateTrafficBounds();
                },
              ),
              children: [
                // Self-hosted Protomaps vector basemap (maps.carpsosolutions.store).
                // Carries street-name labels (roads/places layers) and needs no
                // third-party tile service.
                //
                // This is the ONLY basemap: the OpenStreetMap raster fallback
                // was removed on purpose. OSM enforces its usage policy by
                // User-Agent and answers a non-compliant request with HTTP 200
                // carrying a "403 Access blocked" placeholder tile rather than
                // an HTTP error, so a fallback silently rendered an empty,
                // name-less map (Flutter sends an okhttp-style UA on Android
                // and browsers forbid overriding it on the web). If our own
                // archive cannot be opened we now say so and offer a retry
                // instead of quietly showing a broken map.
                _brandTintWrap(
                  vectorProvider != null
                      ? VectorTileLayer(
                          // Keyed by archive URL so switching sources tears the
                          // old tile layer down instead of painting stale tiles
                          // from the previous region.
                          key: ValueKey(_activeUrl),
                          tileProviders: TileProviders({'protomaps': vectorProvider}),
                          theme: widget.darkMode
                              ? _brandDarkMapTheme
                              : _brandLightMapTheme,
                          // Over-zoom rather than stop requesting tiles.
                          //
                          // Both the regional and the city archives top out at
                          // z15, and this was pinned to the source's own max
                          // (15). Any screen that opens zoomed in further — ride
                          // tracking, drop-pin, navigation — therefore
                          // requested tiles ABOVE the archive's top zoom and
                          // got NOTHING back, so the basemap (labels included)
                          // simply vanished at close range. Letting the renderer
                          // stretch the z15 tile keeps roads AND place names
                          // drawn at every zoom the app actually uses.
                          maximumZoom: 19,
                          // Offline-friendly: tiles are cached to disk for 90
                          // days with a 250 MB budget, so an area a courier has
                          // already viewed keeps working with no signal.
                          fileCacheTtl: const Duration(days: 90),
                          fileCacheMaximumSizeInBytes: 250 * 1024 * 1024,
                        )
                      : (waiting
                          ? const _BasemapLoading()
                          : const SizedBox.shrink()),
                ),
                ...widget.extraLayers,
                // Live traffic — crowd-sourced speed segments (drawn semi-
                // transparent above the basemap, below routes/markers).
                if (trafficSegments.isNotEmpty)
                  PolylineLayer(
                    polylines: [
                      for (final s in trafficSegments)
                        Polyline(
                          points: s.points,
                          color: _trafficColor(s.level).withValues(alpha: 0.75),
                          strokeWidth: 6,
                          borderColor: Colors.white.withValues(alpha: 0.4),
                          borderStrokeWidth: 1,
                        ),
                    ],
                  ),
                if (trafficSegments.isNotEmpty)
                  CircleLayer(
                    circles: [
                      for (final s in trafficSegments)
                        CircleMarker(
                          point: s.midpoint,
                          radius: 150,
                          useRadiusInMeter: true,
                          color: _trafficColor(s.level).withValues(alpha: 0.18),
                          borderColor:
                              _trafficColor(s.level).withValues(alpha: 0.5),
                          borderStrokeWidth: 1,
                        ),
                    ],
                  ),
                // RASTER FALLBACK — the web basemap.
                //
                // The vector pipeline cannot run on Flutter web release builds:
                // `executor_lib.newExecutor` only branches on `kDebugMode`, so a
                // release web build takes the isolate `PoolExecutor` path and
                // throws `Unsupported operation: ReceivePort`, leaving every
                // tile job hung.
                //
                // Raster source priority on web:
                //  1. `Env.rasterBaseUrl` (self-hosted raster tiles from
                //     `maps.carpsosolutions.store` — none exist yet, but the knob is
                //     ready for when they do).
                //  2. OpenStreetMap raster tiles - CORS-open and works in
                //     browsers (real browser UAs are accepted by OSM).
                if (_needsRasterBasemap &&
                    (Env.rasterBaseUrl.isNotEmpty || kIsWeb))
                  TileLayer(
                    urlTemplate: Env.rasterBaseUrl.isNotEmpty
                        ? Env.rasterBaseUrl
                        : 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                    userAgentPackageName: 'com.churchonapp.churchonapp',
                    tileDisplay: const TileDisplay.fadeIn(),
                    // Buffer one ring of tiles so panning reveals cached tiles.
                    panBuffer: 1,
                  ),

                // LAST-RESORT RASTER FALLBACK (MOBILE ONLY): if the vector
                // pipeline failed on this device, still show a working road
                // map instead of a blank screen. OSM's usage policy requires a
                // User-Agent identifying the app — flutter_map sets one from
                // `userAgentPackageName` on mobile, which satisfies it. This
                // was previously removed wholesale because BROWSERS cannot set
                // a compliant UA (web keeps the strict no-fallback behaviour);
                // on Android/iOS the UA is settable, so a degraded-but-real
                // map beats a blank one while the RETRY chip is visible.
                if (_basemapFailed && !kIsWeb)
                  TileLayer(
                    urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                    userAgentPackageName: 'com.churchonapp.churchonapp',
                    tileDisplay: const TileDisplay.fadeIn(),
                    panBuffer: 1,
                  ),

                // Optional real traffic raster tiles (when configured).
                if (trafficActive && Env.trafficTilesUrl.isNotEmpty)
                  Opacity(
                    opacity: 0.6,
                    child: TileLayer(
                      urlTemplate: Env.trafficTilesUrl,
                      userAgentPackageName: 'com.churchonapp.flutter',
                      tileDisplay: const TileDisplay.fadeIn(),
                    ),
                  ),
                if (widget.path != null && widget.path!.isNotEmpty)
                  PolylineLayer(
                    polylines: [
                      if (widget.pathIsStraightLine)
                        // Routing failed — this is "as the crow flies", so it is
                        // DASHED to say so. No casing: a solid white border
                        // would read as a real road.
                        Polyline(
                          points: widget.path!,
                          color: _routeColor(theme).withValues(alpha: 0.85),
                          strokeWidth: 4,
                          pattern: StrokePattern.dashed(segments: [10, 8]),
                        )
                      else ...[
                        // White casing underneath so the route stays legible
                        // over dark roads, parks and water.
                        Polyline(
                          points: widget.path!,
                          color: Colors.white,
                          strokeWidth: 9,
                        ),
                        Polyline(
                          points: widget.path!,
                          color: _routeColor(theme),
                          strokeWidth: 5,
                        ),
                      ],
                    ],
                  ),
                // Direction chevrons along the route (rider maps): the way to
                // tell WHICH way along the line the vehicle is heading.
                if (widget.showRouteArrows &&
                    widget.path != null &&
                    widget.path!.length >= 2)
                  MarkerLayer(
                    markers: _routeArrowMarkers(
                      widget.path!,
                      _routeColor(theme),
                    ),
                  ),
                MarkerLayer(
                  markers: [
                    ..._clusterMarkers(widget.markers, theme),
                      // Nearby services (fuel, hotels, ATMs, restaurants...)
                      // from the last Nearby search - one branded mini-pin
                      // per result, colour-coded by category.
                      ..._nearbyResults.map(_buildPoiMarker),
                    // Saved places layer (own places + tenant landmarks).
                    ...places
                        .where((p) => p.lat != null && p.lng != null)
                        .map((p) => _buildPlaceMarker(p, theme)),
                    // Pin marker
                    if (widget.showPin && _pinPosition != null)
                      _buildPinMarker(_pinPosition!, theme),
                  ],
                ),
              ],
            );
          },
        ),

        // Address search bar
        if (widget.showAddressSearch) _buildSearchBar(theme),

        // Self-hosted basemap failed: make the fallback explicit instead of
        // silently showing the raster basemap, with a one-tap retry.
        // Sits ABOVE the left-hand camera controls so the two never overlap.
        if (_basemapFailed)
          Positioned(
            left: 16,
            bottom: widget.showRouteControls ? 240 : 80,
            child: _buildBasemapErrorChip(theme),
          ),

        // OSM attribution — required by the raster tile providers.
        Positioned(
          left: 12,
          bottom: 12,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.88),
              borderRadius: BorderRadius.circular(8),
            ),
            child: const Text(
              '© OpenStreetMap contributors',
              style: TextStyle(fontSize: 10, color: Colors.black87),
            ),
          ),
        ),

        // Map controls — each gets its own slot so they never overlap.
        // Slot 1: places layer toggle.
        Positioned(
          right: 16,
          bottom: 80,
          child: _buildFloatingButton(
            icon: _placesVisible ? LucideIcons.mapPin : LucideIcons.bookmark,
            color: AppConstants.primaryDark,
            filled: _placesVisible,
            onTap: () => setState(() => _placesVisible = !_placesVisible),
          ),
        ),
        // Slot 2: recenter on my location.
        if (widget.showLocateButton)
          Positioned(
            right: 16,
            bottom: 132,
            child: _buildFloatingButton(
              icon: LucideIcons.crosshair,
              color: theme.primaryColor,
              onTap: _goToCurrentLocation,
            ),
          ),
        // Slot 3: pre-cache this view for offline use. Native only — the web
        // raster basemap has no disk cache to warm.
        if (widget.showOfflineButton && _supportsVectorBasemap)
          Positioned(
            right: 16,
            bottom: 184,
            child: _buildFloatingButton(
              icon: _downloading ? LucideIcons.loader : LucideIcons.download,
              color: AppConstants.primaryDark,
              onTap: _downloading ? () {} : _downloadArea,
            ),
          ),

        // Camera controls down the LEFT edge (rider / navigation maps):
        // zoom in, zoom out, and frame the whole trip. Kept on the opposite
        // side from the layer buttons so nothing ever stacks on top of
        // something else.
        if (widget.showRouteControls) ...[
          Positioned(
            left: 16,
            bottom: 80,
            child: _buildFloatingButton(
              icon: LucideIcons.zoomIn,
              color: AppConstants.primaryDark,
              onTap: () => _zoomBy(1),
            ),
          ),
          Positioned(
            left: 16,
            bottom: 132,
            child: _buildFloatingButton(
              icon: LucideIcons.zoomOut,
              color: AppConstants.primaryDark,
              onTap: () => _zoomBy(-1),
            ),
          ),
          if (widget.path != null && widget.path!.length >= 2)
            Positioned(
              left: 16,
              bottom: 184,
              child: _buildFloatingButton(
                icon: LucideIcons.maximize2,
                color: AppConstants.primaryDark,
                onTap: _fitRoute,
              ),
            ),
        ],

        // Nearby & traffic controls — top-right so they stay clear of the
        // bottom controls and any bottom sheet on the host screen.
        if (widget.showNearby)
          Positioned(
            right: 16,
            top: MediaQuery.of(context).padding.top +
                (widget.showAddressSearch ? 74 : 14) +
                widget.topInset,
            child: _buildFloatingButton(
              icon: LucideIcons.compass,
              color: AppConstants.primaryDark,
              filled: _nearbySelected != null,
              onTap: _openNearby,
            ),
          ),
        if (widget.showTraffic)
          Positioned(
            right: 16,
            top: MediaQuery.of(context).padding.top +
                (widget.showAddressSearch ? 74 : 14) +
                (widget.showNearby ? 52 : 0) +
                widget.topInset,
            child: _buildFloatingButton(
              icon: LucideIcons.navigation,
              color: AppConstants.primaryDark,
              filled: _trafficVisible,
              onTap: () {
                setState(() => _trafficVisible = !_trafficVisible);
                if (_trafficVisible) _updateTrafficBounds();
              },
            ),
          ),
        if (widget.showTraffic && _trafficVisible)
          Positioned(
            left: 16,
            top: MediaQuery.of(context).padding.top +
                (widget.showAddressSearch ? 74 : 14) +
                widget.topInset,
            child: _buildTrafficLegend(
              theme,
              hasData:
                  trafficSegments.isNotEmpty || Env.trafficTilesUrl.isNotEmpty,
            ),
          ),
        // Selected nearby place: name/address card + "take me there".
        if (_nearbySelected != null)
          Positioned(
            left: 16,
            right: 16,
            bottom: (widget.showPin &&
                    widget.showSavePin &&
                    _pinPosition != null)
                ? 80
                : 16,
            child: _buildNearbyCard(_nearbySelected!, theme),
          ),

        // "Save this pin" — persists the dropped pin as a map place so it can
        // be reused for pickup/dropoff and last-mile delivery.
        if (widget.showPin && widget.showSavePin && _pinPosition != null)
          Positioned(
            left: 16,
            right: 16,
            bottom: 16,
            child: Material(
              elevation: 4,
              borderRadius: BorderRadius.circular(14),
              color: theme.primaryColor,
              child: InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: _savingPin ? null : _savePin,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (_savingPin)
                        const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                              strokeWidth: 2, color: Colors.white),
                        )
                      else
                        const Icon(LucideIcons.bookmark,
                            color: Colors.white, size: 18),
                      const SizedBox(width: 10),
                      Text(
                        _savingPin ? 'SAVING…' : 'SAVE THIS PIN',
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 1,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildSearchBar(ThemeData theme) {
    return Positioned(
      top: MediaQuery.of(context).padding.top + 12,
      left: 16,
      right: 16,
      child: Material(
        elevation: 4,
        borderRadius: BorderRadius.circular(14),
        color: theme.cardColor,
        child: TextField(
          controller: _searchCtrl,
          style: TextStyle(color: theme.textTheme.bodyLarge?.color),
          decoration: InputDecoration(
            hintText: widget.addressSearchHint ?? 'Search address…',
            hintStyle: TextStyle(color: theme.textTheme.bodySmall?.color?.withValues(alpha: 0.6)),
            prefixIcon: Icon(LucideIcons.search, color: theme.primaryColor, size: 20),
            suffixIcon: _searchCtrl.text.isNotEmpty
                ? IconButton(
                    icon: Icon(LucideIcons.x, color: theme.textTheme.bodySmall?.color, size: 18),
                    onPressed: () {
                      _searchCtrl.clear();
                      setState(() {});
                    },
                  )
                : null,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(14),
              borderSide: BorderSide.none,
            ),
            filled: true,
            fillColor: theme.cardColor,
            contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          ),
          textInputAction: TextInputAction.search,
          onSubmitted: (_) => _searchAddress(),
          onChanged: (_) => setState(() {}),
        ),
      ),
    );
  }

  /// Visible affordance shown when the self-hosted basemap archive failed to
  /// open (the map is then serving the raster fallback): tap to retry.
  Widget _buildBasemapErrorChip(ThemeData theme) {
    return Material(
      elevation: 4,
      borderRadius: BorderRadius.circular(12),
      color: theme.cardColor,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: retryBasemap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(LucideIcons.alertTriangle,
                  size: 15, color: Colors.orange),
              const SizedBox(width: 6),
              Text(
                _basemapError != null
                    ? 'Full map unavailable - basic map shown'
                    : 'Map data unavailable',
                style: const TextStyle(
                    fontSize: 11, fontWeight: FontWeight.w600),
              ),
              const SizedBox(width: 8),
              Text(
                'RETRY',
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w900,
                  color: theme.primaryColor,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Subtle brand warm-up of the basemap so the map matches the app's
  /// sunflower-yellow identity (light themes only; dark stays neutral).
  Widget _brandTintWrap(Widget child) {
    if (!widget.brandTint || widget.darkMode) return child;
    return ColorFiltered(
      colorFilter: const ColorFilter.mode(Color(0xFFFDF2C9), BlendMode.multiply),
      child: child,
    );
  }

  /// Marker for a saved place (own place or tenant landmark).
  /// Brand colour per nearby-service category — the pins read like a legend
  /// at a glance (fuel amber, food red, money green, health pink, stay
  /// violet, civic blue…).
  Color _poiColor(NearbyCategory c) {
    switch (c) {
      case NearbyCategory.fuel:
        return const Color(0xFFF59E0B);
      case NearbyCategory.restaurant:
        return const Color(0xFFEF4444);
      case NearbyCategory.cafe:
        return const Color(0xFF92400E);
      case NearbyCategory.bank:
        return const Color(0xFF059669);
      case NearbyCategory.hospital:
        return const Color(0xFFE11D48);
      case NearbyCategory.supermarket:
        return const Color(0xFF10B981);
      case NearbyCategory.hotel:
        return const Color(0xFF7C3AED);
      case NearbyCategory.church:
        return AppConstants.sunflowerYellow;
      case NearbyCategory.police:
        return const Color(0xFF2563EB);
      case NearbyCategory.busStation:
        return const Color(0xFF0D9488);
      case NearbyCategory.parking:
        return const Color(0xFF475569);
    }
  }

  /// A nearby-service result as a compact teardrop pin: circular head in the
  /// category colour with the category icon, tapered tail — the same pin
  /// language as the church markers, so POIs feel first-class on the map.
  /// Tapping selects the place (name/address card + directions).
  Marker _buildPoiMarker(NearbyPlace place) {
    final color = _poiColor(place.category);
    final onColor = place.category == NearbyCategory.church
        ? AppConstants.primaryDark
        : Colors.white;
    return Marker(
      point: LatLng(place.lat, place.lng),
      width: 40,
      height: 44,
      // Tail tip (the box's bottom edge) on the coordinate.
      alignment: Alignment.bottomCenter,
      child: GestureDetector(
        behavior: HitTestBehavior.deferToChild,
        onTap: () {
          setState(() => _nearbySelected = place);
          _controller.move(LatLng(place.lat, place.lng),
              _controller.camera.zoom);
        },
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              width: 34,
              height: 44,
              child: CustomPaint(
                painter: _TeardropPinPainter(color),
                child: Center(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Icon(nearbyCategoryIcon(place.category),
                        size: 14, color: onColor),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Marker _buildPlaceMarker(SavedPlace place, ThemeData theme) {
    final isLandmark = place.placeType == 'landmark' || place.isPublic;
    // Brand sunflower for personal places; dark for tenant landmarks so they
    // stay distinguishable while remaining on-brand.
    final color =
        isLandmark ? AppConstants.primaryDark : AppConstants.sunflowerYellow;
    final onColor = isLandmark ? Colors.white : AppConstants.primaryDark;
    return Marker(
      point: LatLng(place.lat!, place.lng!),
      width: 150,
      height: 38,
      // Bottom edge (the map-pin icon's tip) on the coordinate.
      alignment: Alignment.bottomCenter,
      child: GestureDetector(
        behavior: HitTestBehavior.deferToChild,
        // Tapping a place drops the pin on it (when pin mode is on) so it can be
        // used as the pickup/dropoff, then notifies the caller.
        onTap: () {
          final point = LatLng(place.lat!, place.lng!);
          if (widget.showPin) {
            setState(() => _pinPosition = point);
            widget.onPinChanged?.call(point);
          }
          _controller.move(point, _controller.camera.zoom);
          widget.onPlaceTap?.call(place);
        },
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              height: 20,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(10),
                boxShadow: [
                  BoxShadow(
                      color: Colors.black.withValues(alpha: 0.2), blurRadius: 4),
                ],
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(isLandmark ? LucideIcons.star : LucideIcons.bookmark,
                      size: 12, color: onColor),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      place.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          color: onColor,
                          fontSize: 10,
                          fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
            ),
            Icon(LucideIcons.mapPin, color: color, size: 18),
          ],
        ),
      ),
    );
  }

  Widget _buildFloatingButton({
    required IconData icon,
    required Color color,
    required VoidCallback onTap,
    bool filled = false,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 44,
        height: 44,
        decoration: BoxDecoration(
          // Active/selected controls are filled with the brand sunflower colour.
          color: filled ? AppConstants.sunflowerYellow : Colors.white,
          shape: BoxShape.circle,
          boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.15), blurRadius: 8, offset: const Offset(0, 2))],
        ),
        child: Icon(icon, color: filled ? AppConstants.primaryDark : color, size: 22),
      ),
    );
  }

  Marker _buildPinMarker(LatLng point, ThemeData theme) {
    return Marker(
      point: point,
      width: 60,
      height: 42,
      // The marker is the head + tail only; its bottom edge (the tail) must sit
      // on the dropped coordinate.
      alignment: Alignment.bottomCenter,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(
              color: AppConstants.sunflowerYellow,
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white, width: 3),
              boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.3), blurRadius: 6)],
            ),
            child: const Icon(LucideIcons.mapPin, size: 14, color: AppConstants.primaryDark),
          ),
          Container(
            width: 0,
            height: 14,
            decoration: BoxDecoration(
              border: Border(
                left: BorderSide(color: theme.primaryColor, width: 2),
                right: BorderSide(color: theme.primaryColor, width: 2),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Height of the teardrop pin graphic (head + tail). The tail tip is what must
/// sit on the map coordinate.
const double _kChurchPinHeight = 70;

/// A tail-anchored, named pin for trip maps (pickup / destination / waypoint).
///
/// The marker's BOTTOM edge — the pin tip — is what lands on [point], so the
/// label can be any width without dragging the tip off the coordinate. Theming
/// follows the caller's colour (the app's sunflower / brand tones).
Marker buildTripPinMarker({
  required LatLng point,
  required String label,
  required Color color,
  IconData glyph = LucideIcons.mapPin,
  double width = 116,
}) {
  return Marker(
    point: point,
    width: width,
    // label (18) + gap (2) + pin (36) — exact, because the MarkerLayer clips
    // overflow and the tip must be the bottom edge.
    height: 56,
    alignment: Alignment.bottomCenter,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          height: 18,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(9),
            boxShadow: [
              BoxShadow(
                  color: Colors.black.withValues(alpha: 0.25), blurRadius: 4),
            ],
          ),
          child: Text(
            label,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 9,
              fontWeight: FontWeight.w900,
              letterSpacing: 0.4,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const SizedBox(height: 2),
        SizedBox(
          width: 36,
          height: 36,
          child: Stack(
            alignment: Alignment.topCenter,
            children: [
              Icon(LucideIcons.mapPin,
                  size: 36,
                  color: color,
                  shadows: const [Shadow(color: Colors.black38, blurRadius: 4)]),
              Positioned(
                top: 7,
                child: Icon(glyph, size: 12, color: Colors.white),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

/// Gap between the pin and its name label.
const double _kChurchPinLabelGap = 2;

/// Height of the name label chip.
const double _kChurchPinLabelHeight = 18;

/// Full marker box = pin + gap + label. Kept exact so the alignment below can
/// place the tail tip — not the box centre — on the coordinate.
const double _kChurchMarkerHeight =
    _kChurchPinHeight + _kChurchPinLabelGap + _kChurchPinLabelHeight;

/// Marker alignment that anchors the teardrop TIP on the point.
///
/// flutter_map positions a marker with `top = point.y - 0.5*h*(1 + y)`, so a
/// centred (default) marker puts the point at the middle of the box. The pin
/// graphic sits at the TOP of this box (the name label is below it), so the tip
/// is `_kChurchPinHeight` from the box top and solving `top + pinHeight = point`
/// gives the alignment below.
///
/// Note the SIGN: `Alignment.topCenter` (y = −1) puts the box's top edge on the
/// point (the whole marker hangs BELOW the coordinate) — the opposite of what
/// flutter_map's own doc comment claims. A pin anchored with topCenter therefore
/// pointed at the wrong place; only y > 0 lifts the marker above the point.
const Alignment _kChurchPinAlignment =
    Alignment(0, (2 * _kChurchPinHeight / _kChurchMarkerHeight) - 1);

Marker buildChurchMarker({
  required LatLng point,
  required String name,
  required Color color,
  String? logoUrl,
  VoidCallback? onTap,
  bool isBookshop = false,
  bool animated = false,
}) {
  return Marker(
    point: point,
    width: 100,
    height: _kChurchMarkerHeight,
    // Anchor the tail tip, not the box centre (see _kChurchPinAlignment).
    alignment: _kChurchPinAlignment,
    child: _AnimatedPin(
      name: name,
      // Churches use the brand sunflower; bookshops a dark brand tone so the
      // two entity types stay visually distinct.
      color: isBookshop ? AppConstants.primaryDark : color,
      logoUrl: logoUrl,
      isBookshop: isBookshop,
      animated: animated,
      onTap: onTap,
    ),
  );
}

/// Shown in place of the basemap when the self-hosted vector archive could not
/// be opened at all.
///
/// There is deliberately no raster third-party fallback here: OpenStreetMap
/// answers a non-compliant User-Agent with HTTP 200 carrying a "403 Access
/// blocked" placeholder tile, which rendered as an empty map with no place
/// names while looking like a network error we could not see. Saying so
/// plainly and offering a retry is far better than a silently broken map.
/// Shown while the PMTiles archive is opening — a real loading state, so a
/// slow connection reads as "loading" instead of the failure UI flashing.
class _BasemapLoading extends StatelessWidget {
  const _BasemapLoading();

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: const Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(strokeWidth: 2.5),
            SizedBox(height: 14),
            Text('Loading map…',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          ],
        ),
      ),
    );
  }
}

class _AnimatedPin extends StatefulWidget {
  final String name;
  final Color color;
  final String? logoUrl;
  final bool isBookshop;
  final bool animated;
  final VoidCallback? onTap;

  const _AnimatedPin({required this.name, required this.color, this.logoUrl, this.isBookshop = false, this.animated = true, this.onTap});

  @override
  State<_AnimatedPin> createState() => _AnimatedPinState();
}

class _AnimatedPinState extends State<_AnimatedPin> with SingleTickerProviderStateMixin {
  late AnimationController _ctrl;
  late Animation<double> _bounce;

  @override
  void initState() {
    super.initState();
    if (widget.animated) {
      _ctrl = AnimationController(vsync: this, duration: const Duration(milliseconds: 800));
      _bounce = CurvedAnimation(parent: _ctrl, curve: Curves.elasticOut);
      _ctrl.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    if (widget.animated) _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Subtle "breathing" instead of a vertical bounce. A translate moved the
    // tail tip off its true coordinate every frame AND rebuilt this marker
    // continuously, which is what made a drag started on a church pin feel like
    // the map had been grabbed by the pin. Scaling from the BOTTOM CENTRE keeps
    // the tip perfectly anchored while still drawing the eye.
    final scale = widget.animated ? (0.94 + (_bounce.value * 0.06)) : 1.0;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // ONLY the pin graphic is tappable. The marker box is 100 wide but the
        // pin is 54, so keeping the hit area on the artwork (rather than the
        // whole box) means a drag that starts in the empty space around a
        // church marker still pans the map instead of being swallowed by the
        // pin's tap recognizer.
        GestureDetector(
          behavior: HitTestBehavior.deferToChild,
          onTap: widget.onTap,
          child: Transform.scale(
            scale: scale,
            alignment: Alignment.bottomCenter,
            child: SizedBox(
              width: 54,
              height: _kChurchPinHeight,
              child: Stack(
                alignment: Alignment.topCenter,
                children: [
                  CustomPaint(
                    size: const Size(54, _kChurchPinHeight),
                    painter: _TeardropPinPainter(widget.color),
                  ),
                  // Logo / icon seated inside the circular head.
                  Positioned(
                    top: 7,
                    child: Container(
                      width: 40,
                      height: 40,
                      decoration: const BoxDecoration(
                        shape: BoxShape.circle,
                        color: Colors.white,
                      ),
                      child: ClipOval(
                        child: (widget.logoUrl != null &&
                                widget.logoUrl!.trim().isNotEmpty)
                            ? AppImage(widget.logoUrl!,
                                width: 40,
                                height: 40,
                                fit: BoxFit.cover,
                                errorWidget: (_, __) => _fallbackIcon())
                            : _fallbackIcon(),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        // Name label (caption only — not part of the tap target).
        Container(
          margin: const EdgeInsets.only(top: _kChurchPinLabelGap),
          height: _kChurchPinLabelHeight,
          padding: const EdgeInsets.symmetric(horizontal: 6),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.75),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Text(widget.name, style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w700), maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      ],
    );
  }

  Widget _fallbackIcon() {
    // Default logo per entity type when no custom logo is set.
    return Image.asset(
      'assets/app_logo.png',
      width: 40,
      height: 40,
      fit: BoxFit.cover,
      errorBuilder: (_, __, ___) => Container(
        color: widget.color.withValues(alpha: 0.12),
        child: Icon(widget.isBookshop ? LucideIcons.store : LucideIcons.church,
            color: widget.color, size: 22),
      ),
    );
  }
}

/// A classic map "teardrop" pin: circular head + tapered tail as ONE continuous
/// outline (so the white border never shows a seam), with a drop shadow.
class _TeardropPinPainter extends CustomPainter {
  final Color color;
  _TeardropPinPainter(this.color);

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final r = w / 2;
    final cx = w / 2;

    // NB: `Path` must be qualified — flutter_map also exports a `Path` type.
    final head = ui.Path()
      ..addOval(Rect.fromCircle(center: Offset(cx, r), radius: r - 2));

    // Tail: sweeps from the head's lower flanks down to a point.
    final shoulder = r * 0.60;
    final tail = ui.Path()
      ..moveTo(cx - shoulder, r + shoulder)
      ..quadraticBezierTo(cx - shoulder * 0.35, size.height - 14, cx, size.height - 1)
      ..quadraticBezierTo(cx + shoulder * 0.35, size.height - 14, cx + shoulder, r + shoulder)
      ..close();

    final shape = ui.Path.combine(ui.PathOperation.union, head, tail);

    canvas.drawShadow(shape, Colors.black.withValues(alpha: 0.35), 5, false);
    canvas.drawPath(shape, Paint()..color = color..style = PaintingStyle.fill);
    canvas.drawPath(
      shape,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3
        ..color = Colors.white,
    );
  }

  @override
  bool shouldRepaint(covariant _TeardropPinPainter oldDelegate) =>
      oldDelegate.color != color;
}

Marker buildRideMarker({required LatLng point, Color? color}) {
  final c = color ?? Colors.blueAccent;
  return Marker(
    point: point,
    width: 50,
    height: 50,
    child: Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: c,
        shape: BoxShape.circle,
        border: Border.all(color: Colors.black, width: 2),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.2), blurRadius: 10)],
      ),
      child: Icon(LucideIcons.car, color: Colors.black, size: 20),
    ),
  );
}

Marker buildUserMarker({required LatLng point, Color? color}) {
  final c = color ?? Colors.blue;
  return Marker(
    point: point,
    width: 40,
    height: 40,
    child: Stack(
      alignment: Alignment.center,
      children: [
        Container(
          width: 30,
          height: 30,
          decoration: BoxDecoration(
            color: c.withValues(alpha: 0.2),
            shape: BoxShape.circle,
          ),
        ),
        Container(
          width: 15,
          height: 15,
          decoration: BoxDecoration(
            color: c,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white, width: 2),
          ),
        ),
      ],
    ),
  );
}

Marker buildCarpsoDestinationMarker({required LatLng point, required String label}) {
  return Marker(
    point: point,
    width: 80,
    height: 80,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: const Color(0xFFFFD700),
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white, width: 2),
            boxShadow: [BoxShadow(color: const Color(0xFFFFD700).withValues(alpha: 0.4), blurRadius: 8)],
          ),
          child: const Icon(LucideIcons.mapPin, color: Colors.black, size: 16),
        ),
        const SizedBox(height: 2),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
          decoration: BoxDecoration(
            color: Colors.black87,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            label,
            style: const TextStyle(color: Color(0xFFFFD700), fontSize: 11, fontWeight: FontWeight.bold),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    ),
  );
}

/// A live bus marker shown at the bus's current GPS position.
Marker buildBusMarker({required LatLng point, required String name, Color? color}) {
  final c = color ?? const Color(0xFFE8C547);
  return Marker(
    point: point,
    width: 80,
    height: 80,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: c,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white, width: 2),
            boxShadow: [BoxShadow(color: c.withValues(alpha: 0.4), blurRadius: 8)],
          ),
          child: const Icon(LucideIcons.bus, color: Colors.black, size: 16),
        ),
        const SizedBox(height: 2),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
          decoration: BoxDecoration(
            color: Colors.black87,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            name,
            style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    ),
  );
}

Marker buildBusStopMarker({required LatLng point, required String name, Color? color}) {
  final c = color ?? Colors.orange;
  return Marker(
    point: point,
    width: 80,
    height: 80,
    child: Column(
      children: [
        Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            color: c,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white, width: 2),
            boxShadow: [BoxShadow(color: c.withValues(alpha: 0.3), blurRadius: 8)],
          ),
          child: Icon(LucideIcons.bus, color: Colors.white, size: 16),
        ),
        const SizedBox(height: 2),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
          decoration: BoxDecoration(
            color: Colors.black87,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            name,
            style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    ),
  );
}
