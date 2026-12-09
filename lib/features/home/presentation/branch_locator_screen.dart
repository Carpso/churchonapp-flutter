import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:go_router/go_router.dart';
import 'package:church_on_app/core/utils/location_permission_helper.dart';
import 'package:latlong2/latlong.dart';
import 'package:lucide_icons/lucide_icons.dart';
import '../../../core/services/tenant_service.dart';
import '../../../core/widgets/church_map.dart';

class BranchLocatorScreen extends ConsumerStatefulWidget {
  const BranchLocatorScreen({super.key});

  @override
  ConsumerState<BranchLocatorScreen> createState() => _BranchLocatorScreenState();
}

class _BranchLocatorScreenState extends ConsumerState<BranchLocatorScreen> {
  List<Tenant> _churches = [];
  bool _loading = true;
  Position? _currentPosition;
  LatLng? _pinPosition;

  @override
  void initState() {
    super.initState();
    _initRadar();
  }

  Future<void> _initRadar() async {
    setState(() => _loading = true);
    try {
      // Prominent disclosure before requesting location (Google Play User Data policy).
      final allowed = await LocationPermissionHelper.showDisclosureIfNeeded(
        context,
        purpose: 'finding nearby church branches on the map',
      );
      if (!allowed) {
        // Still show churches (unranked) even without location.
        final churches = await ref.read(tenantServiceProvider).getAllTenants();
        if (!mounted) return;
        setState(() {
          _churches = churches
              .where((m) => (m['type'] ?? 'church') == 'church')
              .map((m) => Tenant.fromMap({...m, 'type': 'church'}))
              .toList();
          _loading = false;
        });
        return;
      }

      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        if (mounted) {
          setState(() => _loading = false);
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Turn on location services to find nearby branches.')),
          );
        }
        await _loadWithoutLocation();
        return;
      }

      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.medium),
      );
      if (!mounted) return;
      setState(() => _currentPosition = pos);

      final churches = await ref
          .read(tenantServiceProvider)
          .getNearbyChurches(pos.latitude, pos.longitude);
      final list = churches.isNotEmpty ? churches : await _allChurches();

      if (mounted) {
        setState(() {
          _churches = list;
          _loading = false;
        });
      }
    } catch (e) {
      debugPrint('Error in radar: $e');
      await _loadWithoutLocation();
    }
  }

  Future<List<Tenant>> _allChurches() async {
    final all = await ref.read(tenantServiceProvider).getAllTenants();
    return all
        .where((m) => (m['type'] ?? 'church') == 'church')
        .map((m) => Tenant.fromMap({...m, 'type': 'church'}))
        .toList();
  }

  Future<void> _loadWithoutLocation() async {
    try {
      final list = await _allChurches();
      if (mounted) {
        setState(() {
          _churches = list;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      backgroundColor: theme.colorScheme.surface,
      appBar: AppBar(
        title: Text("Branches", style: TextStyle(fontWeight: FontWeight.bold, color: theme.colorScheme.onSurface)),
        backgroundColor: theme.colorScheme.surface,
        elevation: 0,
        iconTheme: IconThemeData(color: theme.colorScheme.onSurface),
      ),
      body: Stack(
        children: [
          ChurchMap(
            showPin: true,
            initialPinPosition: _pinPosition,
            onPinChanged: (point) {
              setState(() => _pinPosition = point);
            },
            // Nearby POI search + crowd-sourced live traffic (controls sit
            // top-right so the bottom sheet never covers them).
            showNearby: true,
            showTraffic: true,
            showAddressSearch: true,
            addressSearchHint: "Search for a branch location...",
            markers: _churches.map((church) {
              return buildChurchMarker(
                point: LatLng(church.latitude ?? -15.38, church.longitude ?? 28.32),
                name: church.name,
                color: theme.primaryColor,
                logoUrl: church.logoUrl,
              );
            }).toList() + [
              if (_currentPosition != null)
                buildUserMarker(point: LatLng(_currentPosition!.latitude, _currentPosition!.longitude)),
            ],
          ),
          DraggableScrollableSheet(
            initialChildSize: 0.4,
            minChildSize: 0.4,
            maxChildSize: 0.9,
            builder: (context, scrollController) {
              return Container(
                decoration: BoxDecoration(
                  color: theme.colorScheme.surface,
                  borderRadius: const BorderRadius.vertical(top: Radius.circular(40)),
                  boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.1), blurRadius: 20)],
                ),
                child: _loading 
                  ? Center(child: CircularProgressIndicator(color: theme.primaryColor))
                  : ListView.builder(
                      controller: scrollController,
                      padding: const EdgeInsets.all(25),
                      itemCount: _churches.isEmpty ? 2 : _churches.length + 1,
                      itemBuilder: (context, index) {
                        if (index == 0) {
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Center(child: Container(width: 40, height: 4, decoration: BoxDecoration(color: theme.colorScheme.onSurface.withValues(alpha: 0.2), borderRadius: BorderRadius.circular(2)))),
                              const SizedBox(height: 25),
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      _currentPosition == null ? "Church Branches" : "Branches Near You",
                                      style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold, color: theme.colorScheme.onSurface),
                                    ),
                                  ),
                                  if (_churches.isNotEmpty)
                                    Text(
                                      '${_churches.length}',
                                      style: TextStyle(color: theme.colorScheme.onSurface.withValues(alpha: 0.5), fontWeight: FontWeight.w700),
                                    ),
                                ],
                              ),
                              if (_currentPosition == null)
                                Padding(
                                  padding: const EdgeInsets.only(top: 6),
                                  child: Text(
                                    'Turn on location to sort by distance.',
                                    style: TextStyle(fontSize: 12, color: theme.colorScheme.onSurface.withValues(alpha: 0.55)),
                                  ),
                                ),
                              const SizedBox(height: 20),
                            ],
                          );
                        }
                        if (_churches.isEmpty) {
                          return Padding(
                            padding: const EdgeInsets.only(top: 20),
                            child: Text(
                              _currentPosition == null
                                  ? 'Enable location to find nearby branches.'
                                  : 'No nearby branches found yet.',
                              style: TextStyle(color: theme.colorScheme.onSurface.withValues(alpha: 0.6)),
                            ),
                          );
                        }
                        final church = _churches[index - 1];
                        final distance = _distanceLabel(church);
                        return _buildBranchTile(
                          church,
                          distance,
                        );
                      },
                    ),
              );
            },
          ),
        ],
      ),
    );
  }

  String _distanceLabel(Tenant church) {
    final pos = _currentPosition;
    final lat = church.latitude;
    final lng = church.longitude;
    if (pos == null || lat == null || lng == null) return 'Location on map';
    final km = _distanceKm(pos.latitude, pos.longitude, lat, lng);
    if (km < 1) return '${(km * 1000).round()} m away';
    return '${km.toStringAsFixed(km < 10 ? 1 : 0)} km away';
  }

  double _distanceKm(double lat1, double lon1, double lat2, double lon2) {
    const r = 6371.0;
    final dLat = _deg(lat2 - lat1);
    final dLon = _deg(lon2 - lon1);
    final a = math.sin(dLat / 2) * math.sin(dLat / 2) +
        math.cos(_deg(lat1)) * math.cos(_deg(lat2)) * math.sin(dLon / 2) * math.sin(dLon / 2);
    return r * 2 * math.atan2(math.sqrt(a), math.sqrt(1 - a));
  }

  double _deg(double d) => d * math.pi / 180.0;

  void _openDirections(Tenant church) {
    final lat = church.latitude;
    final lng = church.longitude;
    if (lat == null || lng == null) return;
    final name = church.name;
    context.push(
      '/navigate?lat=$lat&lng=$lng${name.isEmpty ? '' : '&label=${Uri.encodeComponent(name)}'}',
    );
  }

  Widget _buildBranchTile(Tenant church, String distance) {
    final theme = Theme.of(context);
    final hasCoords = church.latitude != null && church.longitude != null;
    final subtitle = hasCoords
        ? '${church.latitude!.toStringAsFixed(4)}, ${church.longitude!.toStringAsFixed(4)}'
        : 'Location not available';
    return InkWell(
      onTap: hasCoords ? () => _openDirections(church) : null,
      borderRadius: BorderRadius.circular(25),
      child: Container(
        margin: const EdgeInsets.only(bottom: 15),
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: theme.primaryColor.withValues(alpha: 0.05),
          borderRadius: BorderRadius.circular(25),
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(color: theme.colorScheme.surface, shape: BoxShape.circle),
              child: Icon(LucideIcons.mapPin, color: theme.primaryColor, size: 24),
            ),
            const SizedBox(width: 20),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(church.name, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15, color: theme.colorScheme.onSurface)),
                  Text(subtitle, style: TextStyle(color: theme.colorScheme.onSurface.withValues(alpha: 0.6), fontSize: 11)),
                  const SizedBox(height: 5),
                  Text(distance, style: TextStyle(color: theme.primaryColor, fontSize: 11, fontWeight: FontWeight.bold)),
                ],
              ),
            ),
            Icon(LucideIcons.navigation, size: 18, color: hasCoords ? theme.colorScheme.onSurface.withValues(alpha: 0.5) : theme.colorScheme.onSurface.withValues(alpha: 0.2)),
          ],
        ),
      ),
    );
  }
}

