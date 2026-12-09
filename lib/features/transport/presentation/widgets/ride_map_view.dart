import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:latlong2/latlong.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:church_on_app/core/config/app_constants.dart';
import 'package:church_on_app/core/widgets/church_map.dart';
import 'package:church_on_app/core/theme/app_theme.dart';
import 'package:church_on_app/features/transport/data/route_service.dart';
import 'package:church_on_app/features/transport/data/transport_service.dart';

/// The Carpso booking map (pickup / destination / nearby drivers / route).
///
/// Behaves like a rider map: the route is a real road route with a white casing
/// and direction chevrons, the straight-line fallback is DASHED so it never
/// pretends to be a road route, pins are tail-anchored (the tip - not the middle
/// of the marker - sits on the actual coordinate) and the camera has
/// zoom / fit-trip controls. Theming stays the churchonapp sunflower palette,
/// not any other product's colours.
class RideMapView extends ConsumerStatefulWidget {
  final LatLng? pickupLatLng;
  final LatLng? destLatLng;
  final String? pinModeFor;
  final ValueChanged<LatLng> onPinChanged;
  final ValueChanged<LatLng> onMapTapped;
  final ValueChanged<String>? onAddressSelected;
  final MapController? mapController;

  const RideMapView({
    super.key,
    this.pickupLatLng,
    this.destLatLng,
    this.pinModeFor,
    required this.onPinChanged,
    required this.onMapTapped,
    this.onAddressSelected,
    this.mapController,
  });

  @override
  ConsumerState<RideMapView> createState() => _RideMapViewState();
}

class _RideMapViewState extends ConsumerState<RideMapView> {
  List<LatLng> _routePoints = [];
  RouteResult? _route;
  bool _loadingRoute = false;

  /// Guards against out-of-order responses: a fast pickup-to-destination change
  /// fires several requests and an older, slower one must not overwrite the
  /// current route.
  int _requestSeq = 0;

  @override
  void initState() {
    super.initState();
    final from = widget.pickupLatLng;
    final to = widget.destLatLng;
    if (from != null && to != null) _loadRoute(from, to);
  }

  @override
  void didUpdateWidget(covariant RideMapView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final from = widget.pickupLatLng;
    final to = widget.destLatLng;
    final changed =
        oldWidget.pickupLatLng != from || oldWidget.destLatLng != to;
    if (!changed) return;

    if (from != null && to != null) {
      _loadRoute(from, to);
    } else if (mounted) {
      // One pin removed: drop the route instead of drawing a line to a spot the
      // rider has just cleared.
      setState(() {
        _routePoints = [];
        _route = null;
        _loadingRoute = false;
      });
    }
  }

  Future<void> _loadRoute(LatLng from, LatLng to) async {
    final seq = ++_requestSeq;
    setState(() => _loadingRoute = true);
    final result = await RouteService.fetchRoute(from: from, to: to);
    if (!mounted || seq != _requestSeq) return;
    setState(() {
      _loadingRoute = false;
      _route = result;
      // A fallback (straight-line) result is kept as the two pins only, so the
      // map draws a single dashed line rather than an unrealistic fake route.
      _routePoints =
          result.isFallback ? <LatLng>[] : List<LatLng>.of(result.points);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Consumer(
      builder: (context, ref, _) {
        final driversAsync = ref.watch(activeDriversStreamProvider);

        final pickup = widget.pickupLatLng;
        final dest = widget.destLatLng;

        final markers = <Marker>[
          if (pickup != null)
            buildTripPinMarker(
              point: pickup,
              label: 'PICKUP',
              color: const Color(0xFF1E8E3E),
              glyph: LucideIcons.circleDot,
            ),
          if (dest != null)
            buildTripPinMarker(
              point: dest,
              label: 'DESTINATION',
              color: AppTheme.platformPrimary,
              glyph: LucideIcons.flag,
            ),
          ...driversAsync.when(
            data: (drivers) => drivers.map(
              (d) => Marker(
                // A vehicle icon is centred on its position - it is not a pin,
                // so it must NOT be anchored by a tail.
                point: LatLng(d.lat, d.lng),
                width: 44,
                height: 44,
                child: Container(
                  padding: const EdgeInsets.all(7),
                  decoration: BoxDecoration(
                    color: AppTheme.platformPrimary,
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 2),
                    boxShadow: [
                      BoxShadow(
                        color: AppTheme.platformPrimary.withValues(alpha: 0.4),
                        blurRadius: 10,
                      ),
                    ],
                  ),
                  child: Icon(LucideIcons.car,
                      color: AppTheme.onPlatformPrimary, size: 17),
                ),
              ),
            ),
            loading: () => const [],
            error: (e, s) => const [],
          ),
        ];

        // Real road route when both pins are set; otherwise a straight dashed
        // line between them (never presented as a road route).
        final path = _routePoints.length >= 2
            ? _routePoints
            : <LatLng>[if (pickup != null) pickup, if (dest != null) dest];
        final isStraightLine = _routePoints.length < 2;

        return Stack(
          children: [
            ChurchMap(
              showPin: widget.pinModeFor != null,
              initialPinPosition: widget.pinModeFor == 'pickup'
                  ? widget.pickupLatLng
                  : widget.destLatLng,
              onPinChanged: widget.onPinChanged,
              // Saved places layer: tapping a place drops the pin on it, so
              // riders can set pickup/dropoff from Home / Work / landmarks.
              showPlaces: true,
              // Nearby POI search + crowd-sourced live traffic.
              showNearby: true,
              showTraffic: true,
              showAddressSearch: widget.pinModeFor != null,
              addressSearchHint: widget.pinModeFor == 'pickup'
                  ? 'Search pickup address...'
                  : 'Search destination address...',
              onAddressSelected: widget.onAddressSelected ?? (address) {},
              markers: markers,
              path: path.length >= 2 ? path : null,
              // Dashed when it is only "as the crow flies".
              pathIsStraightLine: isStraightLine,
              // Chevrons so the rider can see which way the trip runs.
              showRouteArrows: true,
              // Zoom in / out / fit-trip down the left edge.
              showRouteControls: true,
              onMapTapped: widget.onMapTapped,
              mapController: widget.mapController,
            ),

            // Trip summary (distance + ETA) - small, non-blocking, and clear of
            // the left-hand camera controls.
            if (_route != null && _route!.distanceMetres > 0)
              Positioned(
                left: 16,
                bottom: 240,
                child: _routeSummaryPill(_route!),
              ),

            // Routing in flight: say so instead of leaving a blank line.
            if (_loadingRoute)
              Positioned(
                left: 16,
                bottom: 240,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(20),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.15),
                        blurRadius: 6,
                      ),
                    ],
                  ),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SizedBox(
                        width: 11,
                        height: 11,
                        child: CircularProgressIndicator(strokeWidth: 1.8),
                      ),
                      SizedBox(width: 7),
                      Text(
                        'Finding the best route...',
                        style: TextStyle(
                            fontSize: 11, fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _routeSummaryPill(RouteResult route) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withValues(alpha: 0.15), blurRadius: 8),
        ],
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(LucideIcons.navigation,
              size: 14, color: AppConstants.primaryDark),
          const SizedBox(width: 6),
          Text(
            route.distanceText,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w900,
              color: AppConstants.primaryDark,
            ),
          ),
          Container(
            width: 3,
            height: 3,
            margin: const EdgeInsets.symmetric(horizontal: 6),
            decoration: const BoxDecoration(
              color: Colors.black26,
              shape: BoxShape.circle,
            ),
          ),
          Text(
            route.etaText,
            style: const TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w700,
              color: AppConstants.primaryDark,
            ),
          ),
          if (route.isFallback) ...[
            const SizedBox(width: 6),
            const Text(
              '- straight line',
              style: TextStyle(fontSize: 10, color: Colors.black54),
            ),
          ],
        ],
      ),
    );
  }
}
