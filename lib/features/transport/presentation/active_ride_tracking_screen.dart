import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/widgets/church_map.dart';
import '../../../core/services/voice_direction_service.dart';
import 'package:church_on_app/core/widgets/live_tracking_sheet.dart';
import 'package:church_on_app/features/connect/presentation/chat_messenger_screen.dart';
import 'package:church_on_app/features/connect/presentation/audio_call_screen.dart';
import '../data/transport_service.dart';
import '../data/route_service.dart';
import '../data/navigation_controller.dart';
import 'widgets/navigation_banner.dart';
import 'widgets/route_steps_sheet.dart';
import 'widgets/proof_of_delivery_sheet.dart';

/// Alignment that puts the driver marker's CIRCLE centre (not the box centre)
/// on the driver's coordinate.
///
/// The marker box is [label 24] + [gap 2] + [circle 34] = 60, so the circle's
/// centre sits 43 px from the box top. flutter_map places a box with
/// `top = point.y - 0.5 * height * (1 + y)`, hence `y = 2 * 43 / 60 - 1`.
const Alignment _kDriverMarkerAlignment = Alignment(0, (2 * 43 / 60) - 1);

class ActiveRideTrackingScreen extends ConsumerStatefulWidget {
  final LatLng startPos;
  final LatLng destPos;
  final String? requestId;
  final String? deliveryId;
  final String type;
  final String? driverName;
  final String? driverId;

  const ActiveRideTrackingScreen({
    super.key,
    required this.startPos,
    required this.destPos,
    this.requestId,
    this.deliveryId,
    this.type = 'ride',
    this.driverName,
    this.driverId,
  });

  @override
  ConsumerState<ActiveRideTrackingScreen> createState() =>
      _ActiveRideTrackingScreenState();
}

class _ActiveRideTrackingScreenState
    extends ConsumerState<ActiveRideTrackingScreen>
    with SingleTickerProviderStateMixin {
  String _driverName = "";
  String _driverId = "";
  late LatLng _driverPos;
  LatLng? _prevDriverPos;
  StreamSubscription? _statusSub;
  StreamSubscription? _locationSub;
  String? _vehicleInfo;
  final bool _followDriver = true;
  late AnimationController _animController;
  Animation<LatLng>? _driverAnim;
  String _rideStatusText = "En Route";
  double _distanceToPickup = 0;
  double _distanceToDest = 0;
  bool _pickupAnnounced = false;
  bool _destAnnounced = false;
  List<LatLng> _routePoints = [];
  String _etaText = '...';
  String _distanceText = '';
  // Real turn-by-turn routing. Guidance starts on the pickup leg, then
  // switches to `_destRoute` once the pickup is reached.
  RouteResult? _destRoute;
  bool _switchedToDest = false;
  final StreamController<LatLng> _posController =
      StreamController<LatLng>.broadcast();

  @override
  void initState() {
    super.initState();
    _driverName = widget.driverName ?? "Driver";
    _driverId = widget.driverId ?? "";
    _driverPos = widget.startPos;
    _animController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 800),
    )..addListener(() {
        if (_driverAnim != null && mounted) {
          setState(() => _driverPos = _driverAnim!.value);
        }
      });
    _fetchRoute();
    _initTracking();
  }

  Future<void> _fetchRoute() async {
    final pickupRoute =
        await RouteService.fetchRoute(from: _driverPos, to: widget.startPos);
    final destRoute = await RouteService.fetchRoute(
      from: widget.startPos,
      to: widget.destPos,
    );
    if (!mounted) return;
    setState(() {
      _destRoute = destRoute;
      if (pickupRoute.hasGuidance && destRoute.hasGuidance) {
        _routePoints = [...pickupRoute.points, ...destRoute.points.skip(1)];
      } else {
        _routePoints = [widget.startPos, widget.destPos];
      }
      _etaText = destRoute.etaText;
      _distanceText = destRoute.distanceText;
    });

    // Start guidance towards the pickup (falls back to proximity alerts when
    // OSRM returned a straight line).
    ref.read(navigationProvider.notifier).start(
          route: pickupRoute,
          destination: widget.startPos,
          origin: _driverPos,
          positions: _posController.stream,
        );
  }

  /// Once the driver reaches the pickup, real guidance switches to the
  /// destination leg.
  void _maybeSwitchToDestRoute() {
    if (_switchedToDest || _destRoute == null) return;
    if (_distanceToPickup > 40) return;
    _switchedToDest = true;
    ref.read(navigationProvider.notifier).start(
          route: _destRoute!,
          destination: widget.destPos,
          origin: _driverPos,
          positions: _posController.stream,
        );
  }

  void _initTracking() {
    final id = widget.requestId ?? widget.deliveryId;
    if (id == null || id.isEmpty) return;
    final isDelivery = widget.type == 'delivery';
    final table = isDelivery ? 'delivery_requests' : 'ride_requests';

    // Watch the specific request by id (works for rider, driver, and /track/:id).
    _statusSub = Supabase.instance.client
        .from(table)
        .stream(primaryKey: ['id'])
        .eq('id', id)
        .limit(1)
        .listen((rows) {
      if (!mounted || rows.isEmpty) return;
      final row = rows.first;
      final driverId = row['driver_id']?.toString();
      if (driverId != null && driverId.isNotEmpty) {
        _listenToDriver(driverId);
        _fetchDriverProfile(driverId);
      }
    });
  }

  void _listenToDriver(String driverId) {
    _locationSub?.cancel();
    _locationSub =
        ref.read(transportServiceProvider).watchDriverLocation(driverId).listen(
      (pos) {
        if (pos != null && mounted) {
          _prevDriverPos = _driverPos;
          _driverAnim = Tween<LatLng>(begin: _prevDriverPos, end: pos).animate(
            CurvedAnimation(parent: _animController, curve: Curves.easeInOut),
          );
          _animController.forward(from: 0.0);
          // Feed the live driver position to the navigation controller (real
          // guidance) and keep the proximity fallback in sync.
          if (!_posController.isClosed) _posController.add(pos);
          _updateVoiceDirections(pos);
        }
      },
    );
  }

  void _updateVoiceDirections(LatLng driverPos) {
    final Distance distance = Distance();
    _distanceToPickup = distance(driverPos, widget.startPos);
    _distanceToDest = distance(driverPos, widget.destPos);

    // Update dynamic status text
    if (mounted) {
      setState(() {
        if (_distanceToPickup < 100) {
          _rideStatusText = "Arriving at Pickup";
        } else if (_distanceToDest < 300) {
          _rideStatusText = "Approaching Destination";
        } else {
          _rideStatusText = "En Route";
        }
      });
    }

    // Switch guidance to the destination leg once the pickup is reached.
    _maybeSwitchToDestRoute();

    // With real guidance the navigation controller owns the voice
    // announcements; only use the legacy proximity alerts on a fallback route.
    if (ref.read(navigationProvider).hasGuidance) return;
    if (ref.read(voiceMuteProvider)) return;

    // Voice direction: announce as driver approaches pickup / destination
    if (!_pickupAnnounced && _distanceToPickup < 300) {
      _pickupAnnounced = true;
      VoiceDirectionService.speak(
        VoiceDirectionService.buildDirection(
          distanceMetres: _distanceToPickup,
          approaching: true,
        ),
      );
    }
    // Approaching destination (within 300m, not yet announced)
    if (!_destAnnounced && _distanceToDest < 300) {
      _destAnnounced = true;
      VoiceDirectionService.speak(
        VoiceDirectionService.buildDirection(
          distanceMetres: _distanceToDest,
          approaching: true,
        ),
      );
    }
  }

  Future<void> _fetchDriverProfile(String driverId) async {
    try {
      final client = Supabase.instance.client;
      final profile = await client
          .from('profiles')
          .select('full_name, avatar_url, vehicle_info')
          .eq('id', driverId)
          .maybeSingle();
      if (profile != null && mounted) {
        setState(() {
          _driverName = profile['full_name'] ?? _driverName;
          _vehicleInfo = profile['vehicle_info'];
          _driverId = driverId;
        });
      }
    } catch (e) {
      debugPrint('Error fetching driver info: $e');
    }
  }

  void _showLiveTrackingSheet() {
    final steps = [
      LiveTrackingStep(title: 'Driver Assigned', description: '$_driverName is on the way', isCompleted: true, isCurrent: false),
      LiveTrackingStep(title: 'Pickup', description: 'Driver arriving at pickup point', isCompleted: false, isCurrent: true),
      LiveTrackingStep(title: 'En Route', description: 'Heading to destination', isCompleted: false, isCurrent: false),
      LiveTrackingStep(title: 'Arrived', description: 'Reached destination', isCompleted: false, isCurrent: false),
    ];
    LiveTrackingSheet.show(
      context,
      title: widget.type == 'ride' ? 'Ride Tracking' : 'Delivery Tracking',
      subtitle: _distanceText.isNotEmpty ? '$_distanceText away' : 'From pickup to destination',
      statusText: 'Active',
      statusColor: Colors.green,
      driverName: _driverName,
      vehicleInfo: _vehicleInfo,
      etaText: _etaText,
      steps: steps,
    );
  }

  @override
  void dispose() {
    VoiceDirectionService.stop();
    _animController.dispose();
    _statusSub?.cancel();
    _locationSub?.cancel();
    // Closing the stream ends the navigation controller's subscription without
    // mutating providers mid-teardown.
    _posController.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final navState = ref.watch(navigationProvider);
    final muted = ref.watch(voiceMuteProvider);
    return Scaffold(
      body: Stack(
        children: [
          ChurchMap(
            center: _followDriver ? _driverPos : widget.startPos,
            zoom: 16,
            // Nearby services (fuel, food, ATMs) around the trip.
            showNearby: true,
            markers: [
              // Pickup pin — tail-anchored, so the tip (not the middle of the
              // marker) sits on the actual pickup coordinate.
              buildTripPinMarker(
                point: widget.startPos,
                label: 'PICKUP',
                color: const Color(0xFF1E8E3E),
                glyph: LucideIcons.circleDot,
              ),
              // Driver marker with vehicle label. The label sits ABOVE the
              // vehicle, and the alignment is solved so the CIRCLE's centre
              // lands on the driver's real position (a car must not be drawn
              // 15 px up the road because of its caption).
              Marker(
                point: _driverPos,
                width: 130,
                height: 60,
                alignment: _kDriverMarkerAlignment,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      height: 24,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: theme.primaryColor,
                        borderRadius: BorderRadius.circular(9),
                        boxShadow: const [
                          BoxShadow(color: Colors.black26, blurRadius: 4)
                        ],
                      ),
                      child: Text(
                        _vehicleInfo ?? _driverName,
                        style: const TextStyle(
                            color: Colors.white,
                            fontSize: 10,
                            fontWeight: FontWeight.bold),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Container(
                      width: 34,
                      height: 34,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: theme.primaryColor,
                        shape: BoxShape.circle,
                        border: Border.all(color: Colors.white, width: 2),
                        boxShadow: [
                          BoxShadow(
                              color:
                                  theme.primaryColor.withValues(alpha: 0.4),
                              blurRadius: 12),
                        ],
                      ),
                      child: const Icon(LucideIcons.car,
                          color: Colors.white, size: 18),
                    ),
                  ],
                ),
              ),
              // Destination pin.
              buildTripPinMarker(
                point: widget.destPos,
                label: 'DESTINATION',
                color: const Color(0xFFD32F2F),
                glyph: LucideIcons.flag,
              ),
            ],
            path: _routePoints.length >= 2
                ? _routePoints
                : [widget.startPos, _driverPos, widget.destPos],
            // No road route yet: draw the connector DASHED so a rider can tell
            // it is "as the crow flies" rather than a real driving route.
            pathIsStraightLine: _routePoints.length < 2,
            // Direction chevrons + zoom / fit-trip controls.
            showRouteArrows: true,
            showRouteControls: true,
          ),
          Positioned(
            top: MediaQuery.of(context).padding.top + 10,
            left: 20,
            child: CircleAvatar(
              backgroundColor: Colors.white,
              child: IconButton(
                icon: const Icon(LucideIcons.arrowLeft, color: Colors.black),
                onPressed: () => Navigator.pop(context),
              ),
            ),
          ),
          // Voice direction toggle
          Positioned(
            top: MediaQuery.of(context).padding.top + 10,
            left: 70,
            child: CircleAvatar(
              backgroundColor:
                  muted ? Colors.white : Theme.of(context).primaryColor,
              child: IconButton(
                icon: Icon(
                  muted ? LucideIcons.volumeX : LucideIcons.volume2,
                  color: muted ? Colors.black : Colors.white,
                ),
                onPressed: () {
                  final nowMuted = !muted;
                  ref.read(voiceMuteProvider.notifier).setMuted(nowMuted);
                  if (nowMuted) {
                    VoiceDirectionService.stop();
                  } else {
                    VoiceDirectionService.speak(navState.hasGuidance
                        ? 'Voice directions enabled. I will announce each turn.'
                        : 'Voice directions enabled. I will announce as the driver approaches.');
                  }
                },
              ),
            ),
          ),
          // Real turn-by-turn guidance banner (hidden on straight-line routes).
          Positioned(
            top: MediaQuery.of(context).padding.top + 66,
            left: 12,
            right: 12,
            child: NavigationBanner(
              state: navState,
              muted: muted,
              onToggleMute: () {
                final nowMuted = !muted;
                ref.read(voiceMuteProvider.notifier).setMuted(nowMuted);
                if (nowMuted) {
                  VoiceDirectionService.stop();
                } else {
                  VoiceDirectionService.speak('Voice directions enabled.');
                }
              },
              onShowSteps: navState.route != null &&
                      navState.route!.steps.isNotEmpty
                  ? () => showRouteStepsSheet(
                        context,
                        route: navState.route!,
                        currentIndex: navState.stepIndex,
                      )
                  : null,
            ),
          ),
          Align(
            alignment: Alignment.bottomCenter,
            child: Container(
              margin: const EdgeInsets.all(20),
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(30),
                boxShadow: const [
                  BoxShadow(color: Colors.black12, blurRadius: 20)
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      CircleAvatar(
                        radius: 30,
                        backgroundColor:
                            Theme.of(context).primaryColor.withValues(alpha: 0.1),
                        child: Text(
                          _driverName.isNotEmpty
                              ? _driverName[0].toUpperCase()
                              : "D",
                          style: TextStyle(
                            fontSize: 24,
                            fontWeight: FontWeight.bold,
                            color: Theme.of(context).primaryColor,
                          ),
                        ),
                      ),
                      const SizedBox(width: 15),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(_driverName,
                                style: const TextStyle(
                                    fontWeight: FontWeight.bold, fontSize: 18)),
                            if (_vehicleInfo != null)
                              Text(_vehicleInfo!,
                                  style: const TextStyle(
                                      color: Colors.grey, fontSize: 12)),
                          ],
                        ),
                      ),
                      CircleAvatar(
                        backgroundColor:
                            Colors.green.withValues(alpha: 0.1),
                        child: IconButton(
                          icon: const Icon(LucideIcons.phone,
                              color: Colors.green),
                          onPressed: () {
                            if (_driverId.isEmpty) {
                              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Driver not assigned yet")));
                              return;
                            }
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (context) => AudioCallScreen(
                                  userName: _driverName,
                                  userAvatar: '',
                                  recipientId: _driverId,
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      CircleAvatar(
                        backgroundColor:
                            Theme.of(context).primaryColor.withValues(alpha: 0.1),
                        child: IconButton(
                          icon: const Icon(LucideIcons.messageCircle,
                              color: Colors.black87),
                          onPressed: () {
                            if (_driverId.isEmpty) {
                              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Driver not assigned yet")));
                              return;
                            }
                            Navigator.push(
                              context,
                              MaterialPageRoute(
                                builder: (context) => ChatMessengerScreen(
                                  userName: _driverName,
                                  userAvatar: '',
                                  receiverId: _driverId,
                                ),
                              ),
                            );
                          },
                        ),
                      ),
                      const SizedBox(width: 8),
                      CircleAvatar(
                        backgroundColor:
                            Theme.of(context).primaryColor.withValues(alpha: 0.1),
                        child: IconButton(
                          icon: const Icon(LucideIcons.info,
                              color: Colors.black87),
                          onPressed: () => _showLiveTrackingSheet(),
                        ),
                      ),
                      const SizedBox(width: 8),
                      CircleAvatar(
                        backgroundColor:
                            Colors.amber.withValues(alpha: 0.1),
                        child: IconButton(
                          icon: const Icon(LucideIcons.share2,
                              color: Colors.amber),
                          onPressed: () async {
                            final id = widget.requestId ?? widget.deliveryId ?? '';
                            final shortId = id.length > 8 ? id.substring(0, 8).toUpperCase() : id.toUpperCase();
                            final String tripMessage =
                                'My Carpso ride is in progress${shortId.isNotEmpty ? ' (Ref: $shortId)' : ''}. Open Church On App: https://churchonapp.carpsosolutions.store/ride';
                            await Clipboard.setData(
                                ClipboardData(text: tripMessage));
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                    content: Text(
                                        "Ride status message copied to clipboard.")),
                              );
                            }
                          },
                        ),
                      ),
                    ],
                  ),
                  const Divider(height: 30),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _vehicleInfo ?? "Standard Vehicle",
                            style: const TextStyle(
                                fontWeight: FontWeight.bold, fontSize: 16),
                          ),
                        ],
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 16, vertical: 8),
                        decoration: BoxDecoration(
                          color: Theme.of(context).primaryColor,
                          borderRadius: BorderRadius.circular(15),
                        ),
                        child: Text(
                          _rideStatusText,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.secondary,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  Row(
                    children: [
                      Expanded(
                        child: ElevatedButton.icon(
                          onPressed: () => _refuseRide(),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.red.shade100,
                            foregroundColor: Colors.red,
                          ),
                          icon:
                              const Icon(LucideIcons.xCircle, size: 16),
                          label: const Text("Refuse Carpso Ride"),
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: ElevatedButton.icon(
                          onPressed: () => _finishRide(),
                          style: ElevatedButton.styleFrom(
                            backgroundColor:
                                Theme.of(context).primaryColor,
                            foregroundColor: Colors.white,
                          ),
                          icon: const Icon(LucideIcons.checkCircle,
                              size: 16),
                          label: Text(widget.type == 'ride'
                              ? "Finish & Rate"
                              : "Complete Mission"),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _refuseRide() {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text("Cancel Carpso Ride?"),
        content: const Text(
            "Are you sure you want to cancel this ride? The driver will be notified."),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text("BACK")),
          ElevatedButton(
            onPressed: () async {
              // Capture the navigator before the async gap — using `context`
              // afterwards is unsafe (and this previously double-popped).
              final nav = Navigator.of(context);
              nav.pop(); // close the confirm dialog
              try {
                final service = ref.read(transportServiceProvider);
                if (widget.type == 'ride' && widget.requestId != null) {
                  await service.updateRideStatus(widget.requestId!, 'cancelled');
                } else if (widget.type == 'delivery' && widget.deliveryId != null) {
                  await service.updateDeliveryStatus(widget.deliveryId!, 'cancelled');
                }
              } catch (e) {
                debugPrint('Ride cancel failed: $e');
              }
              if (mounted) nav.pop(); // leave the tracking screen
            },
            style: ElevatedButton.styleFrom(
                backgroundColor: Colors.red,
                foregroundColor: Colors.white),
            child: const Text("CANCEL RIDE"),
          ),
        ],
      ),
    );
  }

  void _finishRide() {
    int rating = 5;
    final reviewCtrl = TextEditingController();
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) {
          return AlertDialog(
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(20)),
            title: const Text("Rate Your Driver",
                textAlign: TextAlign.center),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CircleAvatar(
                  radius: 40,
                  backgroundColor:
                      Theme.of(context).primaryColor.withValues(alpha: 0.1),
                  child: Text(
                    _driverName.isNotEmpty
                        ? _driverName[0].toUpperCase()
                        : "D",
                    style: TextStyle(
                      fontSize: 32,
                      fontWeight: FontWeight.bold,
                      color: Theme.of(context).primaryColor,
                    ),
                  ),
                ),
                const SizedBox(height: 15),
                Text(
                  "How was your trip with $_driverName?",
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 20),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: List.generate(
                    5,
                    (index) => IconButton(
                      icon: Icon(
                        LucideIcons.star,
                        color: index < rating
                            ? Colors.orange
                            : Colors.grey.shade300,
                        size: 30,
                      ),
                      onPressed: () =>
                          setDialogState(() => rating = index + 1),
                    ),
                  ).toList(),
                ),
                const SizedBox(height: 15),
                TextField(
                  controller: reviewCtrl,
                  decoration: InputDecoration(
                    hintText: "Leave a review...",
                    border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(15)),
                  ),
                  maxLines: 2,
                ),
              ],
            ),
            actions: [
              // Proof of delivery — photo + GPS at the drop-off point, stored on
              // the request so last-mile handovers are evidenced.
              TextButton.icon(
                icon: const Icon(LucideIcons.camera, size: 16),
                label: const Text('PROOF'),
                onPressed: () async {
                  final proof = await showProofOfDeliverySheet(context,
                      photoRequired: true, destination: widget.destPos);
                  if (proof == null || !context.mounted) return;
                  final table = widget.type == 'ride'
                      ? 'ride_requests'
                      : 'delivery_requests';
                  final id = widget.type == 'ride'
                      ? widget.requestId
                      : widget.deliveryId;
                  if (id == null) return;
                  try {
                    await Supabase.instance.client.from(table).update({
                      'proof_photo_url': proof.photoUrl,
                      'proof_lat': proof.lat,
                      'proof_lng': proof.lng,
                      'proof_note': proof.note.isEmpty ? null : proof.note,
                    }).eq('id', id);
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                        content: Text('Proof of delivery captured.'),
                        backgroundColor: Colors.green,
                      ));
                    }
                  } catch (e) {
                    debugPrint('Proof of delivery save failed: $e');
                    if (context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                        content: Text('Could not save proof: $e'),
                        backgroundColor: Colors.red,
                      ));
                    }
                  }
                },
              ),
              ElevatedButton(
                onPressed: () async {
                  final service = ref.read(transportServiceProvider);
                  if (widget.type == 'ride' && widget.requestId != null) {
                    await service.updateRideStatus(
                        widget.requestId!, 'completed');
                  } else if (widget.type == 'delivery' &&
                      widget.deliveryId != null) {
                    await service.updateDeliveryStatus(
                        widget.deliveryId!, 'delivered');
                  }

                  // Save rating to service_ratings
                  try {
                    final user = Supabase.instance.client.auth.currentUser;
                    if (user != null && widget.driverId != null) {
                      await Supabase.instance.client.from('service_ratings').upsert({
                        'rater_id': user.id,
                        'rated_id': widget.driverId,
                        'rating': rating,
                        'review': reviewCtrl.text.trim().isNotEmpty ? reviewCtrl.text.trim() : null,
                        'context': widget.type,
                        'context_id': widget.requestId ?? widget.deliveryId,
                      }, onConflict: 'rater_id,context,context_id');
                    }
                  } catch (e) {
                    debugPrint('Rating save failed: $e');
                  }

                  if (!context.mounted) return;
                  Navigator.pop(context);
                  Navigator.pop(context);
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                        content: Text(
                            "Ride complete! Thank you for riding with Carpso.")),
                  );
                },
                style: ElevatedButton.styleFrom(
                  minimumSize: const Size(double.infinity, 50),
                  backgroundColor: Theme.of(context).primaryColor,
                  foregroundColor: Colors.white,
                ),
                child: const Text("SUBMIT & SETTLE"),
              ),
            ],
          );
        },
      ),
    );
  }
}
