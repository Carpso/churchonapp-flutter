import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:latlong2/latlong.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:church_on_app/core/services/geocoding_service.dart';
import 'package:church_on_app/core/widgets/app_image.dart';
import 'dart:async';
import 'package:universal_io/io.dart';
import 'package:image_picker/image_picker.dart';
import 'package:church_on_app/core/providers/profile_provider.dart';
import 'package:church_on_app/core/services/tenant_service.dart';
import 'package:church_on_app/core/services/r2_service.dart';
import 'package:church_on_app/core/theme/app_theme.dart';
import 'package:church_on_app/features/finance/presentation/lipila_payment_gateway.dart';
import 'package:geolocator/geolocator.dart';
import 'package:church_on_app/core/utils/location_permission_helper.dart';
import '../data/transport_service.dart';
import '../data/ride_request_model.dart';
import '../data/ride_pricing_provider.dart';
import '../data/delivery_model.dart';
import 'active_ride_tracking_screen.dart';
import 'widgets/ride_map_view.dart';
import 'widgets/pickup_dropoff_inputs.dart';
import 'widgets/vehicle_selection_sheet.dart';

class RideRequestScreen extends ConsumerStatefulWidget {
  final String mode;

  /// Optional prefilled destination (from a saved place / map pin).
  final String? initialDropoffAddress;
  final double? initialDropoffLat;
  final double? initialDropoffLng;

  const RideRequestScreen({
    super.key,
    this.mode = 'ride',
    this.initialDropoffAddress,
    this.initialDropoffLat,
    this.initialDropoffLng,
  });

  @override
  ConsumerState<RideRequestScreen> createState() => _RideRequestScreenState();
}

class _RideRequestScreenState extends ConsumerState<RideRequestScreen> {
  final _pickupController = TextEditingController();
  final _dropoffController = TextEditingController();
  final _itemDescController = TextEditingController();
  String? _pinModeFor = 'pickup';
  LatLng? _pickupLatLng;
  LatLng? _destLatLng;
  StreamSubscription? _acceptanceSub;
  StreamSubscription? _deliverySub;
  bool _isLocating = false;

  @override
  void initState() {
    super.initState();
    final initialCategory = widget.mode == 'delivery' ? 'marketplace' : 'people';
    WidgetsBinding.instance.addPostFrameCallback((_) {
      ref.read(ridePricingProvider.notifier).setCategory(initialCategory);
      // Prefill a saved place / dropped pin as the destination so it flows
      // straight into pricing + the courier's route.
      if (widget.initialDropoffAddress != null &&
          widget.initialDropoffAddress!.trim().isNotEmpty) {
        _dropoffController.text = widget.initialDropoffAddress!;
        if (widget.initialDropoffLat != null && widget.initialDropoffLng != null) {
          _destLatLng = LatLng(widget.initialDropoffLat!, widget.initialDropoffLng!);
        }
      }
      _loadPreferences();
      _detectCurrentLocation();
      _resumeActiveRequest();
    });
  }

  /// One tap: destination = my church (the tenant's registered map pin), so a
  /// member does not have to find the church on the map to book a ride to it.
  Future<void> _useMyChurchAsDestination() async {
    final tenant = ref.read(currentTenantProvider);
    final lat = tenant?.latitude;
    final lng = tenant?.longitude;
    if (tenant == null || lat == null || lng == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('Your church has no location on the map yet.')));
      }
      return;
    }
    final point = LatLng(lat, lng);
    final token = ++_pinResolveToken; // cancel any stale reverse-geocode
    setState(() {
      _destLatLng = point;
      _dropoffController.text = tenant.name;
    });
    try {
      final street = await _resolvePlaceName(point);
      if (mounted && token == _pinResolveToken && street.isNotEmpty) {
        setState(() => _dropoffController.text = '${tenant.name} · $street');
      }
    } catch (e) {
      debugPrint('Could not resolve the church address: $e');
    }
  }

  Future<void> _resumeActiveRequest() async {
    if (_pendingRequestId != null) return;
    final service = ref.read(transportServiceProvider);
    try {
      final ride = await service.getMyActiveRideRequest();
      if (!mounted || _pendingRequestId != null) return;
      if (ride != null) {
        setState(() {
          _pendingRequestId = ride.id;
          _pendingIsDelivery = false;
          _trackingOpenedForId = null;
        });
        _listenForAcceptance(ride.id);
        if (ride.status == 'accepted' && ride.paymentStatus == 'paid') {
          if (_trackingOpenedForId == ride.id) return;
          _trackingOpenedForId = ride.id;
          if (mounted) setState(() => _pendingRequestId = null);
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (context) => ActiveRideTrackingScreen(
                startPos: _pickupLatLng ?? ride.pickup,
                destPos: _destLatLng ?? ride.destination,
                requestId: ride.id,
                type: 'ride',
              ),
            ),
          );
        } else if (ride.status == 'accepted' && ride.paymentStatus != 'paid') {
          _payForRide(ride, false);
        } else if (ride.status == 'pending' &&
            ride.negotiationStatus == 'driver_countered' &&
            ride.negotiatedFare != null) {
          _counterShownRideRound = ride.negotiationRound;
          _showCounterOfferDialog(ride);
        }
        return;
      }

      final delivery = await service.getMyActiveDeliveryRequest();
      if (!mounted || _pendingRequestId != null) return;
      if (delivery != null) {
        setState(() {
          _pendingRequestId = delivery.id;
          _pendingIsDelivery = true;
          _trackingOpenedForId = null;
        });
        _listenForDeliveryAcceptance(delivery.id);
        if (delivery.status == 'accepted' && delivery.paymentStatus == 'paid') {
          if (_trackingOpenedForId == delivery.id) return;
          _trackingOpenedForId = delivery.id;
          if (mounted) setState(() => _pendingRequestId = null);
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (context) => ActiveRideTrackingScreen(
                startPos: _pickupLatLng ?? delivery.pickup,
                destPos: _destLatLng ?? delivery.destination,
                requestId: delivery.id,
                type: 'delivery',
              ),
            ),
          );
        } else if (delivery.status == 'accepted' && delivery.paymentStatus != 'paid') {
          if (_paymentSheetOpen) return;
          _paymentSheetOpen = true;
          showModalBottomSheet(
            context: context,
            isScrollControlled: true,
            backgroundColor: Colors.transparent,
            builder: (sheetCtx) => LipilaPaymentGateway(
              amount: delivery.currentFare,
              description: 'Carpso Cargo Delivery',
              category: 'ride',
              paymentReason: 'Carpso Delivery Fare',
              onComplete: (success, txId) {
                Navigator.pop(sheetCtx);
                _paymentSheetOpen = false;
                if (success && txId != null) {
                  _confirmAndTrack(delivery.id, delivery.pickup, delivery.destination, txId, true);
                }
              },
            ),
          );
        } else if (delivery.status == 'pending' &&
            delivery.negotiationStatus == 'driver_countered' &&
            delivery.negotiatedFare != null) {
          _counterShownDeliveryRound = delivery.negotiationRound;
          _showDeliveryCounterDialog(delivery);
        }
      }
    } catch (e) {
      debugPrint('resume active request failed: $e');
    }
  }

  /// Smart pickup: auto-detect the rider's GPS location and reverse-geocode
  /// it into a readable address so the pickup is pre-filled.
  Future<void> _detectCurrentLocation() async {
    if (_pickupLatLng != null || _isLocating) return;
    setState(() => _isLocating = true);
    try {
      if (!await Geolocator.isLocationServiceEnabled()) return;
      // Prominent disclosure before requesting location (Google Play User Data policy).
      if (!mounted) return;
      final allowed = await LocationPermissionHelper.showDisclosureIfNeeded(
        context,
        purpose: 'detecting your pickup location for this ride',
      );
      if (!allowed) return;
      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 10),
        ),
      );
      if (!mounted) return;
      final point = LatLng(pos.latitude, pos.longitude);
      var label = '${pos.latitude.toStringAsFixed(4)}, ${pos.longitude.toStringAsFixed(4)}';
      try {
        // GeocodingService works on every platform (the `geocoding` plugin
        // needs a Google key on web and silently returned coordinates).
        final name = await GeocodingService.reverse(pos.latitude, pos.longitude);
        if (name != null && name.trim().isNotEmpty) label = name;
      } catch (e) {
        debugPrint('Reverse geocode failed (using coords): $e');
      }
      if (!mounted) return;
      setState(() {
        _pickupLatLng = point;
        _pickupController.text = label;
        if (_pinModeFor == 'pickup') _pinModeFor = null;
      });
      if (_pickupLatLng != null && _destLatLng != null) {
        ref.read(ridePricingProvider.notifier).calculatePrice(_pickupLatLng!, _destLatLng!);
      }
    } catch (e) {
      debugPrint('Location detection failed: $e');
    } finally {
      if (mounted) setState(() => _isLocating = false);
    }
  }

  Future<String> _resolvePlaceName(LatLng point) async {
    try {
      final name =
          await GeocodingService.reverse(point.latitude, point.longitude);
      if (name != null && name.trim().isNotEmpty) return name;
    } catch (e) {
      debugPrint('Reverse geocode failed: $e');
    }
    return '${point.latitude.toStringAsFixed(4)}, ${point.longitude.toStringAsFixed(4)}';
  }

  /// True only when the Supabase singleton is initialized. Guards the
  /// preference loaders so the screen renders (offline/test/no-backend)
  /// instead of crashing in initState's post-frame callback.
  bool get _supabaseReady {
    try {
      Supabase.instance;
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _loadPreferences() async {
    if (!_supabaseReady) return;
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;
    try {
      final data = await Supabase.instance.client
          .from('ride_preferences')
          .select('gospel_music, quiet_ride, ac_on')
          .eq('user_id', user.id)
          .maybeSingle();
      if (data != null && mounted) {
        setState(() {
          _prefGospelMusic = data['gospel_music'] ?? true;
          _prefQuietRide = data['quiet_ride'] ?? false;
          _prefAcOn = data['ac_on'] ?? false;
        });
      }
    } catch (e) {
      debugPrint('Error loading ride preferences: $e');
    }
  }

  Future<void> _savePreferences() async {
    if (!_supabaseReady) return;
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;
    try {
      await Supabase.instance.client.from('ride_preferences').upsert({
        'user_id': user.id,
        'gospel_music': _prefGospelMusic,
        'quiet_ride': _prefQuietRide,
        'ac_on': _prefAcOn,
        'updated_at': DateTime.now().toIso8601String(),
      });
    } catch (e) {
      debugPrint('Failed to save ride preferences: $e');
    }
  }

  @override
  void dispose() {
    _pickupController.dispose();
    _dropoffController.dispose();
    _itemDescController.dispose();
    _acceptanceSub?.cancel();
    _deliverySub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pricing = ref.watch(ridePricingProvider);

    return Scaffold(
      body: Stack(
        children: [
          RideMapView(
            pickupLatLng: _pickupLatLng,
            destLatLng: _destLatLng,
            pinModeFor: _pinModeFor,
            onPinChanged: (point) async {
              final token = ++_pinResolveToken;
              if (_pinModeFor == 'pickup') {
                setState(() {
                  _pickupLatLng = point;
                  _pickupController.text = 'Locating address...';
                });
                final name = await _resolvePlaceName(point);
                if (mounted && token == _pinResolveToken && _pinModeFor == 'pickup') {
                  setState(() => _pickupController.text = name);
                }
              } else if (_pinModeFor == 'destination') {
                setState(() {
                  _destLatLng = point;
                  _dropoffController.text = 'Locating address...';
                });
                final name = await _resolvePlaceName(point);
                if (mounted && token == _pinResolveToken && _pinModeFor == 'destination') {
                  setState(() => _dropoffController.text = name);
                }
              }
            },
            onMapTapped: (point) async {
              if (_pinModeFor == null) {
                final token = ++_pinResolveToken;
                setState(() {
                  _pinModeFor = 'pickup';
                  _pickupLatLng = point;
                  _pickupController.text = 'Locating address...';
                });
                final name = await _resolvePlaceName(point);
                if (mounted && token == _pinResolveToken && _pinModeFor == 'pickup') {
                  setState(() => _pickupController.text = name);
                }
              }
            },
            onAddressSelected: (address) {
              _pinResolveToken++; // cancel stale reverse-geocode
              _searchAndSetLocation(address);
            },
          ),
          if (_pinModeFor == null) _buildTopOverlay(pricing),
          if (_pinModeFor != null)
            _buildConfirmLocationOverlay()
          else
            _buildBottomSheet(pricing),
        ],
      ),
    );
  }

  Widget _buildConfirmLocationOverlay() {
    final theme = Theme.of(context);
    final isPickup = _pinModeFor == 'pickup';
    final targetText = isPickup ? "Pickup Location" : "Destination";
    final point = isPickup ? _pickupLatLng : _destLatLng;
    final String coordText = point != null
        ? '${point.latitude.toStringAsFixed(5)}, ${point.longitude.toStringAsFixed(5)}'
        : 'Tap map to place pin...';

    return Align(
      alignment: Alignment.bottomCenter,
      child: Container(
        margin: const EdgeInsets.all(20),
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: theme.colorScheme.surface,
          borderRadius: BorderRadius.circular(30),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.15),
              blurRadius: 20,
              offset: const Offset(0, -5),
            ),
          ],
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(
                  isPickup ? LucideIcons.mapPin : LucideIcons.flagTriangleRight,
                  color: isPickup ? Colors.green : Colors.red,
                  size: 24,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text("Set $targetText",
                          style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 16,
                              color: theme.colorScheme.onSurface)),
                      const SizedBox(height: 4),
                      Text(coordText,
                          style: TextStyle(
                              color: theme.colorScheme.onSurface
                                  .withValues(alpha: 0.5),
                              fontSize: 13),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            ElevatedButton(
              onPressed: point == null
                  ? null
                  : () {
                      setState(() {
                        _pinModeFor = null;
                        if (_pickupLatLng != null && _destLatLng != null) {
                          ref
                              .read(ridePricingProvider.notifier)
                              .calculatePrice(_pickupLatLng!, _destLatLng!);
                        }
                      });
                    },
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.platformPrimary,
                foregroundColor: AppTheme.onPlatformPrimary,
                minimumSize: const Size(double.infinity, 56),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(18)),
                elevation: 0,
              ),
              child: Text("Confirm $targetText",
                  style: const TextStyle(
                      fontWeight: FontWeight.bold, fontSize: 15)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildTopOverlay(RidePricingState pricing) {
    final categoryInfo = {
      'people': {'label': 'CARPSO RIDE', 'icon': LucideIcons.car, 'color': const Color(0xFF6366F1)},
      'bus': {'label': 'CARPSO BUS', 'icon': LucideIcons.bus, 'color': const Color(0xFFF59E0B)},
      'marketplace': {'label': 'CARPSO CARGO', 'icon': LucideIcons.shoppingBag, 'color': const Color(0xFF10B981)},
      'bookshop': {'label': 'CARPSO BOOKS', 'icon': LucideIcons.bookOpen, 'color': const Color(0xFFEC4899)},
    };
    final info = categoryInfo[pricing.selectedCategory] ?? categoryInfo['people']!;
    final theme = Theme.of(context);

    return Positioned(
      top: MediaQuery.of(context).padding.top + 10,
      left: 20,
      right: 20,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          _glassButton(icon: LucideIcons.arrowLeft, onTap: () => Navigator.pop(context), theme: theme),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            decoration: BoxDecoration(
              color: theme.colorScheme.surface.withValues(alpha: 0.92),
              borderRadius: BorderRadius.circular(20),
              boxShadow: [BoxShadow(color: (info['color'] as Color).withValues(alpha: 0.25), blurRadius: 16, offset: const Offset(0, 4))],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(info['icon'] as IconData, size: 14, color: info['color'] as Color),
                const SizedBox(width: 6),
                Text(info['label'] as String, style: TextStyle(fontWeight: FontWeight.w800, fontSize: 11, color: info['color'] as Color, letterSpacing: 0.5)),
              ],
            ),
          ),
          _glassButton(icon: LucideIcons.user, onTap: _showRiderProfile, theme: theme),
        ],
      ),
    );
  }

  Widget _glassButton({required IconData icon, required VoidCallback onTap, required ThemeData theme}) {
    return Container(
      decoration: BoxDecoration(
        color: theme.colorScheme.surface.withValues(alpha: 0.88),
        shape: BoxShape.circle,
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.08), blurRadius: 12)],
      ),
      child: IconButton(icon: Icon(icon, color: theme.colorScheme.onSurface), onPressed: onTap),
    );
  }

  Widget _buildBottomSheet(RidePricingState pricing) {
    final theme = Theme.of(context);
    final screenH = MediaQuery.of(context).size.height;
    final sheetH = (screenH * 0.65).clamp(400.0, screenH - 120.0);
    return Align(
      alignment: Alignment.bottomCenter,
      child: Container(
        height: sheetH,
        decoration: BoxDecoration(
          color: theme.colorScheme.surface,
          borderRadius:
              const BorderRadius.vertical(top: Radius.circular(40)),
          boxShadow: [
            BoxShadow(
                color: Colors.black.withValues(alpha: 0.1),
                blurRadius: 20)
          ],
        ),
        child: SafeArea(
          top: false,
          child: Column(
            children: [
              Container(
                margin: const EdgeInsets.symmetric(vertical: 15),
                width: 50,
                height: 5,
                decoration: BoxDecoration(
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              if (_pendingRequestId != null) _buildCancelBanner(),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 25),
                  child: Column(
                    children: [
                      _buildCategoryToggle(pricing),
                      const SizedBox(height: 15),
                      Expanded(
                        child: SingleChildScrollView(
                          child: Column(
                            children: [
                              Align(
                                alignment: Alignment.centerLeft,
                                child: ActionChip(
                                  avatar: const Icon(LucideIcons.church,
                                      size: 14),
                                  label: const Text('To my church',
                                      style: TextStyle(fontSize: 11)),
                                  onPressed: _useMyChurchAsDestination,
                                ),
                              ),
                              const SizedBox(height: 8),
                              PickupDropoffInputs(                                pickupController: _pickupController,
                                dropoffController: _dropoffController,
                                itemDescController: _itemDescController,
                                selectedCategory: pricing.selectedCategory,
                                selectedWeight: pricing.selectedWeight,
                                pinModeFor: _pinModeFor,
                                onWeightChanged: (w) => ref
                                    .read(ridePricingProvider.notifier)
                                    .setWeight(w),
                                onPickupTap: () =>
                                    setState(() => _pinModeFor = 'pickup'),
                                onDropoffTap: () =>
                                    setState(() => _pinModeFor = 'destination'),
                                onUseMyLocation: _detectCurrentLocation,
                                isLocating: _isLocating,
                              ),
                              const SizedBox(height: 10),
                              if (pricing.estimatedPrice != null && _pickupLatLng != null && _destLatLng != null)
                                VehicleSelectionSheet(
                                  pickupLatLng: _pickupLatLng!,
                                  destLatLng: _destLatLng!,
                                  onRequestRide: () => _createRideRequest(),
                                ),
                            ],
                          ),
                        ),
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

  Widget _buildCancelBanner() {
    return Container(
      margin: const EdgeInsets.fromLTRB(25, 0, 25, 12),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: Colors.red.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.red.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          const Icon(LucideIcons.clock, color: Colors.red, size: 16),
          const SizedBox(width: 10),
          const Expanded(
            child: Text(
              "Waiting for a driver...",
              style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
            ),
          ),
          TextButton(
            onPressed: _isCancelling ? null : _cancelPendingRequest,
            style: TextButton.styleFrom(
              foregroundColor: Colors.red,
              visualDensity: VisualDensity.compact,
            ),
            child: Text(_isCancelling ? "Cancelling..." : "Cancel"),
          ),
        ],
      ),
    );
  }

  Future<void> _cancelPendingRequest() async {
    final id = _pendingRequestId;
    if (id == null || _isCancelling) return;
    setState(() => _isCancelling = true);
    try {
      if (_pendingIsDelivery) {
        await ref.read(transportServiceProvider).cancelDelivery(id);
      } else {
        await ref.read(transportServiceProvider).cancelRide(id);
      }
    } catch (e) {
      debugPrint('Cancel ride failed: $e');
    } finally {
      if (mounted) {
        setState(() {
          _isCancelling = false;
          _pendingRequestId = null;
        });
      }
    }
  }

  Widget _buildCategoryToggle(RidePricingState pricing) {
    final theme = Theme.of(context);
    final categories = [
      {'id': 'people', 'label': 'Ride', 'icon': LucideIcons.car},
      {'id': 'bus', 'label': 'Bus', 'icon': LucideIcons.bus},
      {'id': 'marketplace', 'label': 'Market', 'icon': LucideIcons.shoppingBag},
      {'id': 'bookshop', 'label': 'Books', 'icon': LucideIcons.bookOpen},
    ];

    return Container(
      padding: const EdgeInsets.all(5),
      decoration: BoxDecoration(
        color: theme.colorScheme.onSurface.withValues(alpha: 0.05),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        children: categories.map((cat) {
          final isSelected = pricing.selectedCategory == cat['id'];
          return Expanded(
            child: GestureDetector(
              onTap: () {
                ref
                    .read(ridePricingProvider.notifier)
                    .setCategory(cat['id'] as String);
              },
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 200),
                padding:
                    const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
                decoration: BoxDecoration(
                  color: isSelected
                      ? theme.colorScheme.secondary
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(15),
                  boxShadow: isSelected
                      ? [
                          BoxShadow(
                            color: Colors.black.withValues(alpha: 0.1),
                            blurRadius: 6,
                            offset: const Offset(0, 2),
                          ),
                        ]
                      : [],
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      cat['icon'] as IconData,
                      color: isSelected
                          ? AppTheme.platformPrimary
                          : theme.colorScheme.onSurface.withValues(alpha: 0.5),
                      size: 18,
                    ),
                    const SizedBox(height: 3),
                    Text(
                      cat['label'] as String,
                      style: TextStyle(
                        color: isSelected
                            ? theme.colorScheme.onSecondary
                            : theme.colorScheme.onSurface
                                .withValues(alpha: 0.5),
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }

  bool _isRequesting = false;
  bool _paymentSheetOpen = false;
  bool _isCancelling = false;
  int? _counterShownRideRound;
  int? _counterShownDeliveryRound;
  String? _pendingRequestId;
  String? _trackingOpenedForId;
  int _pinResolveToken = 0;
  bool _pendingIsDelivery = false;
  bool _pendingRecoveryRetry = false;

  /// Request the ride FIRST (no payment). The driver negotiates / accepts, and
  /// only after the fare is agreed does the passenger pay to start the trip.
  Future<void> _createRideRequest() async {
    if (_isRequesting) return;
    final pricing = ref.read(ridePricingProvider);
    if (pricing.estimatedPrice == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Please set pickup and destination to calculate fare"), backgroundColor: Colors.orange));
      }
      return;
    }
    if (_pickupLatLng == null || _destLatLng == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Please set both pickup and destination on the map"), backgroundColor: Colors.orange));
      }
      return;
    }
    if (_pickupLatLng!.latitude == _destLatLng!.latitude && _pickupLatLng!.longitude == _destLatLng!.longitude) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Pickup and destination cannot be the same"), backgroundColor: Colors.orange));
      }
      return;
    }
    final fare = pricing.displayPrice;
    final isDelivery = pricing.selectedCategory == 'marketplace' ||
        pricing.selectedCategory == 'bookshop';
    final pickup = _pickupLatLng!;
    final dest = _destLatLng!;
    final pickupLabel = _pickupController.text.trim().isEmpty ? null : _pickupController.text.trim();
    final destLabel = _dropoffController.text.trim().isEmpty ? null : _dropoffController.text.trim();

    setState(() => _isRequesting = true);
    try {
      String? requestId;
      if (isDelivery) {
        requestId = await ref.read(transportServiceProvider).requestDelivery(
              pickup: pickup,
              dest: dest,
              desc: _itemDescController.text,
              category: pricing.selectedCategory,
              weight: pricing.selectedWeight,
              fare: fare,
              pickupLabel: pickupLabel,
              destLabel: destLabel,
            );
      } else {
        requestId = await ref.read(transportServiceProvider)
            .requestRide(pickup, dest, fare, pickupLabel: pickupLabel, destLabel: destLabel);
      }

      if (!mounted) return;
      if (requestId == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text("Could not request a ride. Please sign in and try again."),
            backgroundColor: Colors.red,
          ),
        );
        return;
      }

      setState(() {
        _pendingRequestId = requestId;
        _trackingOpenedForId = null;
        _pendingIsDelivery = isDelivery;
        _counterShownRideRound = null;
        _counterShownDeliveryRound = null;
      });
      _listenForAcceptance(requestId);
      _listenForDeliveryAcceptance(requestId);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            isDelivery
                ? "Delivery requested! Waiting for a courier to negotiate/confirm..."
                : "Ride requested! Waiting for a driver to negotiate/confirm...",
          ),
          backgroundColor: AppTheme.platformPrimary,
        ),
      );
    } catch (e) {
      debugPrint('Ride request failed: $e');
      if (!mounted) return;
      if (e is ActiveRideException) {
        _pendingRecoveryRetry =
            await _showActiveRideRecovery(e, isDelivery: isDelivery);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text("Failed to request ride: $e"), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _isRequesting = false);
    }
    // Retry AFTER the busy flag is cleared (otherwise the guard would no-op).
    if (_pendingRecoveryRetry) {
      _pendingRecoveryRetry = false;
      if (mounted) _createRideRequest();
    }
  }

  /// Offers to clear an abandoned/stale active ride instead of a dead end.
  /// Returns true when the user cancelled it and wants to request again.
  Future<bool> _showActiveRideRecovery(ActiveRideException e,
      {required bool isDelivery}) async {
    final age = e.createdAt == null
        ? null
        : DateTime.now().difference(e.createdAt!);
    final ageText = age == null
        ? ''
        : age.inHours >= 1
            ? ' (started ${age.inHours}h ago)'
            : ' (started ${age.inMinutes}m ago)';
    final cancel = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text(isDelivery ? 'Active delivery in progress' : 'Active ride in progress'),
        content: Text(
          'You already have an ${e.status == 'accepted' ? 'accepted' : 'unmatched'} '
          '${isDelivery ? 'delivery' : 'ride'}$ageText.\n\n'
          'If this trip is no longer active, cancel it and request again.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('KEEP'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('CANCEL IT'),
          ),
        ],
      ),
    );
    if (cancel != true || !mounted) return false;
    try {
      await ref.read(transportServiceProvider).cancelActiveRide(e.rideId);
      if (!mounted) return false;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Previous request cancelled. Requesting again...')),
      );
      return true;
    } catch (err) {
      debugPrint('Active ride recovery cancel failed: $err');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not cancel the previous ride. Please try again.'),
            backgroundColor: Colors.red,
          ),
        );
      }
      return false;
    }
  }

  /// Opens the Lipila payment sheet for the CURRENT (possibly negotiated) fare.
  /// On success marks the ride paid and opens live tracking.
  void _payForRide(RideRequest ride, bool isDelivery) {
    if (_paymentSheetOpen) return;
    _paymentSheetOpen = true;
    final amount = ride.currentFare;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetCtx) => LipilaPaymentGateway(
        amount: amount,
        description: isDelivery ? 'Carpso Cargo Delivery' : 'Carpso Ride',
        category: 'ride',
        paymentReason: isDelivery ? 'Carpso Delivery Fare' : 'Carpso Ride Fare',
        onComplete: (success, txId) {
          Navigator.pop(sheetCtx);
          _paymentSheetOpen = false;
          if (success && txId != null) {
            _confirmAndTrack(ride.id, ride.pickup, ride.destination, txId, isDelivery);
          }
        },
      ),
    );
  }

  Future<void> _confirmAndTrack(
      String requestId, LatLng pickup, LatLng dest, String txId, bool isDelivery) async {
    try {
      final service = ref.read(transportServiceProvider);
      if (isDelivery) {
        await service.confirmDeliveryPayment(requestId, txId);
      } else {
        await service.confirmRidePayment(requestId, txId);
      }
      if (!mounted) return;
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => ActiveRideTrackingScreen(
            startPos: _pickupLatLng ?? pickup,
            destPos: _destLatLng ?? dest,
            requestId: requestId,
            type: isDelivery ? 'delivery' : 'ride',
          ),
        ),
      );
    } catch (e) {
      debugPrint('Payment confirm failed: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text("Payment recorded but tracking failed: $e"), backgroundColor: Colors.red),
        );
      }
    }
  }

  void _listenForAcceptance([String? expectedRequestId]) {
    _acceptanceSub?.cancel();
    final service = ref.read(transportServiceProvider);
    _acceptanceSub = service.getMyRideRequestStream().listen((ride) {
      if (!mounted) return;
      final matches = expectedRequestId == null || ride?.id == expectedRequestId;
      if (ride == null || !matches) return;

      if (ride.status == 'cancelled') {
        if (mounted) setState(() => _pendingRequestId = null);
        final byMe = ride.cancelledBy != null &&
            ride.cancelledBy == (Supabase.instance.client.auth.currentUser ?? Supabase.instance.client.auth.currentSession?.user)?.id;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(byMe ? "Request cancelled." : "This request was cancelled."),
            backgroundColor: byMe ? null : Colors.red,
          ),
        );
        return;
      }

      // Driver counter-offered → show accept/decline/counter dialog (once per
      // negotiation round — NOT per fare value, so repeat offers are caught).
      if (ride.status == 'pending' &&
          ride.negotiationStatus == 'driver_countered' &&
          ride.negotiatedFare != null &&
          ride.negotiationRound != _counterShownRideRound) {
        _counterShownRideRound = ride.negotiationRound;
        _showCounterOfferDialog(ride);
        return;
      }

      // Driver accepted the request (at any agreed fare) → pay to start.
      if (ride.status == 'accepted' && ride.paymentStatus != 'paid') {
        if (mounted) setState(() => _pendingRequestId = null);
        _payForRide(ride, false);
        return;
      }

      // Paid �+' go to live tracking.
      if (ride.status == 'accepted' && ride.paymentStatus == 'paid') {
        if (_trackingOpenedForId == ride.id) return;
        _trackingOpenedForId = ride.id;
        if (mounted) setState(() => _pendingRequestId = null);
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => ActiveRideTrackingScreen(
              startPos: _pickupLatLng ?? ride.pickup,
              destPos: _destLatLng ?? ride.destination,
              requestId: ride.id,
              type: 'ride',
            ),
          ),
        );
      }    });
  }

  void _showCounterOfferDialog(RideRequest ride) {
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) => AlertDialog(
        title: const Text("Driver Counter-Offer"),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              "The driver proposed a fare of K${ride.negotiatedFare!.toStringAsFixed(0)} "
              "(your estimate was K${ride.fare.toStringAsFixed(0)}).",
            ),
            const SizedBox(height: 8),
            Text(
              "Accept the fare and pay now, counter with your own fare, or decline to keep waiting for other drivers.",
              style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6), fontSize: 12),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () async {
              Navigator.pop(dialogCtx);
              await ref.read(transportServiceProvider).declineCounterOffer(ride.id);
            },
            child: const Text("Decline"),
          ),
          TextButton(
            onPressed: () => _counterDriverOffer(ride),
            child: const Text("Counter"),
          ),
          FilledButton(
            onPressed: () async {
              Navigator.pop(dialogCtx);
              final service = ref.read(transportServiceProvider);
              await service.acceptCounterOffer(ride.id);
              // acceptCounterOffer flips status to accepted → stream fires →
              // _payForRide opens the payment sheet for the negotiated fare.
            },
            child: const Text("Accept & Pay"),
          ),
        ],
      ),
    );
  }

  /// Rider re-counters the driver's offer (inDrive-style back-and-forth).
  Future<void> _counterDriverOffer(RideRequest ride) async {
    final controller = TextEditingController(text: ride.negotiatedFare!.toStringAsFixed(0));
    final amount = await showDialog<double>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text("Your Counter-Offer"),
        content: TextField(
          controller: controller,
          keyboardType: TextInputType.number,
          autofocus: true,
          decoration: const InputDecoration(
            prefixText: "K ",
            labelText: "Your fare",
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogCtx), child: const Text("Cancel")),
          FilledButton(
            onPressed: () {
              final v = double.tryParse(controller.text.trim());
              if (v == null || v <= 0) return;
              Navigator.pop(dialogCtx, v);
            },
            child: const Text("Send Offer"),
          ),
        ],
      ),
    );
    if (amount == null) return;
    try {
      await ref.read(transportServiceProvider).passengerCounterFare(ride.id, amount);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text("Counter-offer K${amount.toInt()} sent — waiting for the driver")),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text("Error: $e")));
      }
    }
  }

  /// Delivery mirror of [_listenForAcceptance] using the sender's delivery stream.
  void _listenForDeliveryAcceptance([String? expectedRequestId]) {
    _deliverySub?.cancel();
    final service = ref.read(transportServiceProvider);
    _deliverySub = service.getMyDeliveryStream().listen((delivery) {
      if (!mounted) return;
      final matches = expectedRequestId == null || delivery?.id == expectedRequestId;
      if (delivery == null || !matches) return;

      if (delivery.status == 'cancelled') {
        if (mounted) setState(() => _pendingRequestId = null);
        final byMe = delivery.cancelledBy != null &&
            delivery.cancelledBy == (Supabase.instance.client.auth.currentUser ?? Supabase.instance.client.auth.currentSession?.user)?.id;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(byMe ? "Request cancelled." : "This cargo request was cancelled."),
            backgroundColor: byMe ? null : Colors.red,
          ),
        );
        return;
      }

      // Courier counter-offered → accept/decline/counter (once per round).
      if (delivery.status == 'pending' &&
          delivery.negotiationStatus == 'driver_countered' &&
          delivery.negotiatedFare != null &&
          delivery.negotiationRound != _counterShownDeliveryRound) {
        _counterShownDeliveryRound = delivery.negotiationRound;
        _showDeliveryCounterDialog(delivery);
        return;
      }

      // Courier accepted → pay to start.
      if (delivery.status == 'accepted' && delivery.paymentStatus != 'paid') {
        if (mounted) setState(() => _pendingRequestId = null);
        if (_paymentSheetOpen) return;
        _paymentSheetOpen = true;
        showModalBottomSheet(
          context: context,
          isScrollControlled: true,
          backgroundColor: Colors.transparent,
          builder: (sheetCtx) => LipilaPaymentGateway(
            amount: delivery.currentFare,
            description: 'Carpso Cargo Delivery',
            category: 'ride',
            paymentReason: 'Carpso Delivery Fare',
            onComplete: (success, txId) {
              Navigator.pop(sheetCtx);
              _paymentSheetOpen = false;
              if (success && txId != null) {
                _confirmAndTrack(delivery.id, delivery.pickup, delivery.destination, txId, true);
              }
            },
          ),
        );
        return;
      }

      // Paid �+' live tracking.
      if (delivery.status == 'accepted' && delivery.paymentStatus == 'paid') {
        if (_trackingOpenedForId == delivery.id) return;
        _trackingOpenedForId = delivery.id;
        if (mounted) setState(() => _pendingRequestId = null);
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => ActiveRideTrackingScreen(
              startPos: _pickupLatLng ?? delivery.pickup,
              destPos: _destLatLng ?? delivery.destination,
              requestId: delivery.id,
              type: 'delivery',
            ),
          ),
        );
      }    });
  }

  void _showDeliveryCounterDialog(DeliveryRequest delivery) {
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogCtx) => AlertDialog(
        title: const Text("Courier Counter-Offer"),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              "The courier proposed a fare of K${delivery.negotiatedFare!.toStringAsFixed(0)} "
              "(your estimate was K${delivery.fare.toStringAsFixed(0)}).",
            ),
            const SizedBox(height: 8),
            Text(
              "Accept the fare and pay now, counter with your own fare, or decline to keep waiting for other couriers.",
              style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6), fontSize: 12),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () async {
              Navigator.pop(dialogCtx);
              await ref.read(transportServiceProvider).declineDeliveryCounterOffer(delivery.id);
            },
            child: const Text("Decline"),
          ),
          TextButton(
            onPressed: () => _counterCourierOffer(delivery),
            child: const Text("Counter"),
          ),
          FilledButton(
            onPressed: () async {
              Navigator.pop(dialogCtx);
              await ref.read(transportServiceProvider).acceptDeliveryCounterOffer(delivery.id);
            },
            child: const Text("Accept & Pay"),
          ),
        ],
      ),
    );
  }

  /// Sender re-counters the courier's offer (inDrive-style back-and-forth).
  Future<void> _counterCourierOffer(DeliveryRequest delivery) async {
    final controller = TextEditingController(text: delivery.negotiatedFare!.toStringAsFixed(0));
    final amount = await showDialog<double>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text("Your Counter-Offer"),
        content: TextField(
          controller: controller,
          keyboardType: TextInputType.number,
          autofocus: true,
          decoration: const InputDecoration(
            prefixText: "K ",
            labelText: "Your fare",
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogCtx), child: const Text("Cancel")),
          FilledButton(
            onPressed: () {
              final v = double.tryParse(controller.text.trim());
              if (v == null || v <= 0) return;
              Navigator.pop(dialogCtx, v);
            },
            child: const Text("Send Offer"),
          ),
        ],
      ),
    );
    if (amount == null) return;
    try {
      await ref.read(transportServiceProvider).senderCounterFare(delivery.id, amount);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text("Counter-offer K${amount.toInt()} sent — waiting for the courier")),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text("Error: $e")));
      }
    }
  }

  Future<void> _searchAndSetLocation(String address) async {
    try {
      // Map search already places the pin and calls onPinChanged with coords.
      // Avoid a second geocode race; only resolve coords when no pin was set.
      LatLng? point;
      if (_pinModeFor == 'pickup') point = _pickupLatLng;
      if (_pinModeFor == 'destination') point = _destLatLng;
      if (point == null) {
        final hit = await GeocodingService.forward(address);
        if (hit != null) {
          point = LatLng(hit.lat, hit.lng);
        }
      }

      if (!mounted) return;
      if (point == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not find that address. Try a nearby landmark.')),
        );
        return;
      }

      setState(() {
        if (_pinModeFor == 'pickup') {
          _pickupLatLng = point;
          _pickupController.text = address;
        } else if (_pinModeFor == 'destination') {
          _destLatLng = point;
          _dropoffController.text = address;
        }
        _pinModeFor = null;
      });

      if (_pickupLatLng != null && _destLatLng != null) {
        ref
            .read(ridePricingProvider.notifier)
            .calculatePrice(_pickupLatLng!, _destLatLng!);
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not find address: $e')),
        );
      }
    }
  }

  void _showRiderProfile() {
    final theme = Theme.of(context);
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => Container(
        height: MediaQuery.of(context).size.height * 0.7,
        decoration: BoxDecoration(
          color: theme.colorScheme.surface,
          borderRadius:
              const BorderRadius.vertical(top: Radius.circular(30)),
        ),
        child: Consumer(
          builder: (context, ref, child) {
            final user = Supabase.instance.client.auth.currentUser;
            final profileAsync = ref.watch(profileProvider);
            final profile = profileAsync.value;
            final userName = user?.userMetadata?['full_name'] ??
                profile?.name ??
                'Rider';
            final email = user?.email ?? '';
            final avatarUrl = profile?.avatarUrl ?? '';
            final isVerified = profile?.isVerified ?? false;

            return ListView(
              padding: const EdgeInsets.all(25),
              children: [
                Center(
                  child: Container(
                    width: 50,
                    height: 5,
                    margin: const EdgeInsets.only(bottom: 20),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.onSurface
                          .withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
                Center(
                  child: Text("Carpso Ride Profile",
                      style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                          color: theme.colorScheme.onSurface)),
                ),
                const SizedBox(height: 25),
                Stack(
                  children: [
                    CircleAvatar(
                      radius: 45,
                      backgroundColor:
                          AppTheme.platformPrimary.withValues(alpha: 0.1),
                      child: avatarUrl.isNotEmpty
                          ? ClipOval(child: AppImage(avatarUrl, width: 90, height: 90, fit: BoxFit.cover))
                          : Text(
                              userName.isNotEmpty
                                  ? userName[0].toUpperCase()
                                  : "R",
                              style: TextStyle(
                                  fontSize: 36,
                                  fontWeight: FontWeight.bold,
                                  color: AppTheme.platformPrimary),
                            ),
                    ),
                    if (isVerified)
                      Positioned(
                        bottom: 0,
                        right: 0,
                        child: Container(
                          padding: const EdgeInsets.all(4),
                          decoration: BoxDecoration(
                            color: AppTheme.platformPrimary,
                            shape: BoxShape.circle,
                            border: Border.fromBorderSide(BorderSide(
                                color: AppTheme.onPlatformPrimary, width: 2)),
                          ),
                          child: Icon(Icons.verified,
                              color: AppTheme.onPlatformPrimary, size: 16),
                        ),
                      ),
                    Positioned(
                      bottom: 0,
                      left: 0,
                      child: GestureDetector(
                        onTap: () => _pickCarpsoAvatar(),
                        child: Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: AppTheme.platformPrimary,
                            shape: BoxShape.circle,
                          ),
                          child: Icon(LucideIcons.camera,
                              color: AppTheme.onPlatformPrimary, size: 16),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 15),
                Center(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(userName,
                          style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                              color: theme.colorScheme.onSurface)),
                      if (isVerified) ...[
                        const SizedBox(width: 6),
                        Icon(Icons.verified,
                            color: AppTheme.platformPrimary, size: 18),
                      ],
                    ],
                  ),
                ),
                Center(
                    child: Text(email,
                        style: TextStyle(
                            color: theme.colorScheme.onSurface
                                .withValues(alpha: 0.6),
                            fontSize: 12))),
                const SizedBox(height: 10),
                Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 6),
                    decoration: BoxDecoration(
                      color: AppTheme.platformPrimary.withValues(alpha: 0.1),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                            isVerified
                                ? Icons.verified
                                : LucideIcons.shieldCheck,
                            size: 14,
                            color: AppTheme.platformPrimary),
                        const SizedBox(width: 6),
                        Text(
                            isVerified ? "Verified Rider" : "Church Member",
                            style: TextStyle(
                                color: AppTheme.platformPrimary,
                                fontWeight: FontWeight.bold,
                                fontSize: 12)),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 25),
                FutureBuilder<Map<String, String>>(
                  future: _loadRiderStats(),
                  builder: (context, snapshot) {
                    final stats = snapshot.data ?? const {};
                    return Column(
                      children: [
                        _buildProfileStatRow("Total Carpso Rides",
                            stats['total'] ?? "--"),
                        _buildProfileStatRow("Carpso Rides This Month",
                            stats['month'] ?? "--"),
                        _buildProfileStatRow("Favorite Route",
                            stats['route'] ?? "--"),
                        _buildProfileStatRow("Member Since",
                            stats['since'] ?? "--"),
                      ],
                    );
                  },
                ),
                const SizedBox(height: 20),
                Divider(
                    color: theme.colorScheme.onSurface
                        .withValues(alpha: 0.1)),
                ListTile(
                  leading: Icon(LucideIcons.sliders,
                      color: AppTheme.platformPrimary),
                  title: Text("Ride Preferences",
                      style: TextStyle(
                          color: theme.colorScheme.onSurface)),
                  trailing: Icon(LucideIcons.chevronRight,
                      size: 18,
                      color: theme.colorScheme.onSurface
                          .withValues(alpha: 0.5)),
                  onTap: () {
                    Navigator.pop(context);
                    _showPreferencesSheet();
                  },
                ),
                ListTile(
                  leading: Icon(LucideIcons.shield,
                      color: AppTheme.platformPrimary),
                  title: Text("Safety Settings",
                      style: TextStyle(
                          color: theme.colorScheme.onSurface)),
                  trailing: Icon(LucideIcons.chevronRight,
                      size: 18,
                      color: theme.colorScheme.onSurface
                          .withValues(alpha: 0.5)),
                  onTap: () {
                    Navigator.pop(context);
                    _showSafetySettingsSheet();
                  },
                ),
                ListTile(
                  leading: Icon(LucideIcons.helpCircle,
                      color: AppTheme.platformPrimary),
                  title: Text("Help & Support",
                      style: TextStyle(
                          color: theme.colorScheme.onSurface)),
                  trailing: Icon(LucideIcons.chevronRight,
                      size: 18,
                      color: theme.colorScheme.onSurface
                          .withValues(alpha: 0.5)),
                  onTap: () {
                    Navigator.pop(context);
                    _showHelpSupportSheet();
                  },
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildProfileStatRow(String label, String value) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label,
              style: TextStyle(
                  color: theme.colorScheme.onSurface
                      .withValues(alpha: 0.6))),
          Text(value,
              style: TextStyle(
                  fontWeight: FontWeight.bold,
                  color: theme.colorScheme.onSurface)),
        ],
      ),
    );
  }

  Future<Map<String, String>> _loadRiderStats() async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return const {};
    try {
      final client = Supabase.instance.client;
      final now = DateTime.now();
      final monthStart = DateTime(now.year, now.month, 1).toIso8601String();

      final completed = await client
          .from('ride_requests')
          .select('id')
          .eq('rider_id', user.id)
          .eq('status', 'completed');
      final month = await client
          .from('ride_requests')
          .select('id')
          .eq('rider_id', user.id)
          .gte('created_at', monthStart);

      final profile = await client
          .from('profiles')
          .select('created_at')
          .eq('id', user.id)
          .maybeSingle();
      final created = DateTime.tryParse(profile?['created_at']?.toString() ?? '');
      final since = created != null
          ? '${created.month}/${created.year}'
          : '--';

      return {
        'total': completed.length.toString(),
        'month': month.length.toString(),
        'route': '--',
        'since': since,
      };
    } catch (e) {
      debugPrint('Error loading rider stats: $e');
      return const {};
    }
  }

  bool _prefGospelMusic = true;
  bool _prefQuietRide = false;
  bool _prefAcOn = false;
  final _emergencyNameCtrl = TextEditingController();
  final _emergencyPhoneCtrl = TextEditingController();

  void _showPreferencesSheet() {
    final theme = Theme.of(context);
    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (context) => StatefulBuilder(
        builder: (context, setSheetState) => Container(
          padding: const EdgeInsets.all(25),
          decoration: BoxDecoration(
            color: theme.colorScheme.surface,
            borderRadius:
                const BorderRadius.vertical(top: Radius.circular(30)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 50,
                  height: 5,
                  margin: const EdgeInsets.only(bottom: 20),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.onSurface
                        .withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
              Text("Carpso Ride Preferences",
                  style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                      color: theme.colorScheme.onSurface)),
              const SizedBox(height: 10),
              Text("Customize your travel settings with drivers.",
                  style: TextStyle(
                      color: theme.colorScheme.onSurface
                          .withValues(alpha: 0.6),
                      fontSize: 13)),
              const SizedBox(height: 20),
              SwitchListTile(
                activeThumbColor: AppTheme.platformPrimary,
                title: Text("Prefer Gospel Music / Sermons",
                    style: TextStyle(color: theme.colorScheme.onSurface)),
                subtitle: Text("Drivers will try to play uplifting audio",
                    style: TextStyle(
                        color: theme.colorScheme.onSurface
                            .withValues(alpha: 0.5))),
                value: _prefGospelMusic,
                onChanged: (v) {
                  setSheetState(() => _prefGospelMusic = v);
                },
              ),
              SwitchListTile(
                activeThumbColor: AppTheme.platformPrimary,
                title: Text("Quiet / Silent Ride",
                    style: TextStyle(color: theme.colorScheme.onSurface)),
                subtitle: Text("Drivers will minimize conversation",
                    style: TextStyle(
                        color: theme.colorScheme.onSurface
                            .withValues(alpha: 0.5))),
                value: _prefQuietRide,
                onChanged: (v) {
                  setSheetState(() => _prefQuietRide = v);
                },
              ),
              SwitchListTile(
                activeThumbColor: AppTheme.platformPrimary,
                title: Text("Air Conditioning (AC)",
                    style: TextStyle(color: theme.colorScheme.onSurface)),
                subtitle: Text("Request temperature control",
                    style: TextStyle(
                        color: theme.colorScheme.onSurface
                            .withValues(alpha: 0.5))),
                value: _prefAcOn,
                onChanged: (v) {
                  setSheetState(() => _prefAcOn = v);
                },
              ),
              const SizedBox(height: 20),
              ElevatedButton(
                onPressed: () {
                  _savePreferences();
                  Navigator.pop(context);
                },
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.platformPrimary,
                  foregroundColor: AppTheme.onPlatformPrimary,
                  minimumSize: const Size(double.infinity, 56),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(18)),
                ),
                child: const Text("SAVE PREFERENCES",
                    style: TextStyle(fontWeight: FontWeight.bold)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  void _showSafetySettingsSheet() async {
    final theme = Theme.of(context);
    final user = Supabase.instance.client.auth.currentUser;
    if (user != null) {
      try {
        final data = await Supabase.instance.client
            .from('profiles')
            .select('emergency_contact_name, emergency_contact_phone')
            .eq('id', user.id)
            .maybeSingle();
        if (data != null && mounted) {
          _emergencyNameCtrl.text =
              data['emergency_contact_name']?.toString() ?? '';
          _emergencyPhoneCtrl.text =
              data['emergency_contact_phone']?.toString() ?? '';
        }
      } catch (e) {
        debugPrint('Error loading emergency contact: $e');
      }
    }
    if (!mounted) return;
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => Padding(
        padding:
            EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
        child: Container(
          padding: const EdgeInsets.all(25),
          decoration: BoxDecoration(
            color: theme.colorScheme.surface,
            borderRadius:
                const BorderRadius.vertical(top: Radius.circular(30)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 50,
                  height: 5,
                  margin: const EdgeInsets.only(bottom: 20),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.onSurface
                        .withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
              Text("Safety Settings & SOS",
                  style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.bold,
                      color: theme.colorScheme.onSurface)),
              const SizedBox(height: 10),
              Text(
                  "Add a trusted contact to share ride tracking details automatically.",
                  style: TextStyle(
                      color: theme.colorScheme.onSurface
                          .withValues(alpha: 0.6),
                      fontSize: 13)),
              const SizedBox(height: 20),
              TextField(
                controller: _emergencyNameCtrl,
                decoration: InputDecoration(
                  labelText: "Contact Name",
                  prefixIcon: const Icon(LucideIcons.user),
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(15)),
                ),
              ),
              const SizedBox(height: 15),
              TextField(
                controller: _emergencyPhoneCtrl,
                keyboardType: TextInputType.phone,
                decoration: InputDecoration(
                  labelText: "Phone Number",
                  prefixIcon: const Icon(LucideIcons.phone),
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(15)),
                ),
              ),
              const SizedBox(height: 25),
              ElevatedButton(
                onPressed: _saveEmergencyContact,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.platformPrimary,
                  foregroundColor: AppTheme.onPlatformPrimary,
                  minimumSize: const Size(double.infinity, 56),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(18)),
                ),
                child: const Text("CONFIRM EMERGENCY CONTACT",
                    style: TextStyle(fontWeight: FontWeight.bold)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _saveEmergencyContact() async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;
    try {
      await Supabase.instance.client.from('profiles').update({
        'emergency_contact_name': _emergencyNameCtrl.text.trim(),
        'emergency_contact_phone': _emergencyPhoneCtrl.text.trim(),
        'updated_at': DateTime.now().toIso8601String(),
      }).eq('id', user.id);
      if (mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text("Emergency Contact saved successfully!"),
              backgroundColor: Colors.green),
        );
      }
    } catch (e) {
      debugPrint('Failed to save emergency contact: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text("Failed to save: $e"), backgroundColor: Colors.red),
        );
      }
    }
  }

  void _showHelpSupportSheet() {
    final theme = Theme.of(context);
    final faqs = [
      {
        "q": "What is Carpso?",
        "a": "Carpso is our secure, church-only ride-sharing network connecting verified drivers and riders from the parish."
      },
      {
        "q": "How does pricing work?",
        "a": "Rides: K15 base + K10/km — you can negotiate the final fare with your driver. Deliveries: fixed rate (K7.50 base + K5/km) — no negotiation, the price shown is final. Processing fee: 1% COA (min K3) + K0.48 gateway. Minimum fare: K30 for both rides and deliveries."
      },
      {
        "q": "Is it safe?",
        "a": "Yes! All drivers are verified church members vetted by the Bishop and leadership team."
      },
    ];

    showModalBottomSheet(
      context: context,
      backgroundColor: Colors.transparent,
      builder: (context) => Container(
        padding: const EdgeInsets.all(25),
        decoration: BoxDecoration(
          color: theme.colorScheme.surface,
          borderRadius:
              const BorderRadius.vertical(top: Radius.circular(30)),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                width: 50,
                height: 5,
                margin: const EdgeInsets.only(bottom: 20),
                decoration: BoxDecoration(
                  color: theme.colorScheme.onSurface
                      .withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),
            Text("Help & Support",
                style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                    color: theme.colorScheme.onSurface)),
            const SizedBox(height: 15),
            Expanded(
              child: ListView(
                children: [
                  ...faqs.map((faq) => Card(
                        elevation: 0,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(15),
                          side: BorderSide(
                              color: theme.colorScheme.outlineVariant),
                        ),
                        margin: const EdgeInsets.only(bottom: 10),
                        child: ExpansionTile(
                          shape: const Border(),
                          title: Text(faq['q']?.toString() ?? 'Question',
                              style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 13,
                                  color: theme.colorScheme.onSurface)),
                          children: [
                            Padding(
                              padding: const EdgeInsets.all(16.0),
                              child: Text(faq['a']?.toString() ?? '',
                                  style: TextStyle(
                                      color: theme.colorScheme.onSurface
                                          .withValues(alpha: 0.6),
                                      fontSize: 12)),
                            )
                          ],
                        ),
                      )),
                  const SizedBox(height: 15),
                  ElevatedButton.icon(
                    onPressed: () {
                      Navigator.pop(context);
                      // Navigate to support hub for COA Team contact
                      context.push('/support');
                    },
                    icon: const Icon(LucideIcons.headphones),
                    label: const Text("CONTACT COA TEAM"),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppTheme.platformPrimary,
                      foregroundColor: AppTheme.onPlatformPrimary,
                      minimumSize: const Size(double.infinity, 56),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(18)),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _pickCarpsoAvatar() async {
    final picker = ImagePicker();
    final picked = await picker.pickImage(
        source: ImageSource.gallery, imageQuality: 70, maxWidth: 512, maxHeight: 512);
    if (picked == null) return;

    try {
      final file = File(picked.path);
      final fileName =
          "carpso_avatar_${DateTime.now().millisecondsSinceEpoch}.jpg";
      final r2 = R2Service(Supabase.instance.client);
      final url = await r2.uploadFile(file, "avatars/$fileName");

      final user = Supabase.instance.client.auth.currentUser;
      if (user != null) {
        await Supabase.instance.client.from('profiles').update({
          'avatar_url': url,
          'updated_at': DateTime.now().toIso8601String(),
        }).eq('id', user.id);
      }

      ref.invalidate(profileProvider);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text("Profile picture updated!"),
              backgroundColor: Colors.green),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text("Upload failed: $e"),
              backgroundColor: Colors.red),
        );
      }
    }
  }
}
