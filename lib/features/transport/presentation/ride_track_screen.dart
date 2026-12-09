import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:latlong2/latlong.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'active_ride_tracking_screen.dart';

class RideTrackScreen extends ConsumerStatefulWidget {
  final String requestId;
  const RideTrackScreen({super.key, required this.requestId});

  @override
  ConsumerState<RideTrackScreen> createState() => _RideTrackScreenState();
}

class _RideTrackScreenState extends ConsumerState<RideTrackScreen> {
  String? _error;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  Future<void> _resolve() async {
    try {
      final client = Supabase.instance.client;
      final ride = await client
          .from('ride_requests')
          .select('id, pickup_lat, pickup_lng, dest_lat, dest_lng, driver_id, status')
          .eq('id', widget.requestId)
          .maybeSingle();
      if (ride != null) {
        if (!mounted) return;
        final start = (ride['pickup_lat'] != null && ride['pickup_lng'] != null)
            ? LatLng((ride['pickup_lat'] as num).toDouble(), (ride['pickup_lng'] as num).toDouble())
            : const LatLng(-15.4167, 28.2833);
        final dest = (ride['dest_lat'] != null && ride['dest_lng'] != null)
            ? LatLng((ride['dest_lat'] as num).toDouble(), (ride['dest_lng'] as num).toDouble())
            : start;
        Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => ActiveRideTrackingScreen(
          requestId: ride['id']?.toString(),
          type: 'ride',
          driverId: ride['driver_id']?.toString(),
          startPos: start,
          destPos: dest,
        )));
        return;
      }
      final delivery = await client
          .from('delivery_requests')
          .select('id, pickup_lat, pickup_lng, dest_lat, dest_lng, driver_id, status')
          .eq('id', widget.requestId)
          .maybeSingle();
      if (delivery != null) {
        if (!mounted) return;
        final start = (delivery['pickup_lat'] != null && delivery['pickup_lng'] != null)
            ? LatLng((delivery['pickup_lat'] as num).toDouble(), (delivery['pickup_lng'] as num).toDouble())
            : const LatLng(-15.4167, 28.2833);
        final dest = (delivery['dest_lat'] != null && delivery['dest_lng'] != null)
            ? LatLng((delivery['dest_lat'] as num).toDouble(), (delivery['dest_lng'] as num).toDouble())
            : start;
        Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => ActiveRideTrackingScreen(
          requestId: delivery['id']?.toString(),
          type: 'delivery',
          driverId: delivery['driver_id']?.toString(),
          startPos: start,
          destPos: dest,
        )));
        return;
      }
      if (mounted) setState(() => _error = 'Ride not found.');
    } catch (e) {
      if (mounted) setState(() => _error = 'Could not open ride tracking.');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Ride Tracking')),
      body: Center(
        child: _error == null
            ? const CircularProgressIndicator()
            : Padding(
                padding: const EdgeInsets.all(24),
                child: Text(_error!, textAlign: TextAlign.center),
              ),
      ),
    );
  }
}
