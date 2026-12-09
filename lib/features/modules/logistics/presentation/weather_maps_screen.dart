import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:latlong2/latlong.dart';
import 'package:church_on_app/core/widgets/church_map.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:geolocator/geolocator.dart';
import 'package:church_on_app/core/utils/location_permission_helper.dart';
import 'package:go_router/go_router.dart';
import 'package:church_on_app/core/services/tenant_service.dart';
import 'package:church_on_app/features/connect/presentation/audio_call_screen.dart';
import '../data/weather_model.dart';
import '../data/weather_service.dart';
import '../data/logistics_model.dart';
import 'providers/weather_provider.dart';

class WeatherMapsScreen extends ConsumerStatefulWidget {
  const WeatherMapsScreen({super.key});

  @override
  ConsumerState<WeatherMapsScreen> createState() => _WeatherMapsScreenState();
}

class _WeatherMapsScreenState extends ConsumerState<WeatherMapsScreen> {
  LatLng? _userPosition;
  bool _locating = false;

  @override
  void initState() {
    super.initState();
    _fetchUserPosition();
  }

  Future<void> _fetchUserPosition() async {
    setState(() => _locating = true);
    try {
      if (!mounted) return;
      final allowed = await LocationPermissionHelper.showDisclosureIfNeeded(
        context,
        purpose: 'showing local weather for your current area',
      );
      if (!allowed) {
        if (mounted) setState(() => _locating = false);
        return;
      }
      final pos = await Geolocator.getCurrentPosition();
      if (mounted) {
        setState(() {
          _userPosition = LatLng(pos.latitude, pos.longitude);
          _locating = false;
        });
      }
      return;
    } catch (e) {
      debugPrint('WeatherMaps: location fetch failed: $e');
    }
    // Fallback to the user's church coordinates, then Lusaka centre.
    final tenant = ref.read(currentTenantProvider);
    if (mounted) {
      setState(() {
        _userPosition = LatLng(
          tenant?.latitude ?? -15.3875,
          tenant?.longitude ?? 28.3228,
        );
        _locating = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final weatherAsync = ref.watch(refreshableWeatherProvider);
    final busesAsync = ref.watch(refreshableBusesProvider);
    final trafficAsync = ref.watch(refreshableTrafficAlertsProvider);
    final parkingAsync = ref.watch(refreshableParkingZonesProvider);
    final routesAsync = ref.watch(refreshableQuickRoutesProvider);

    final bgGradient = weatherAsync.when(
      data: (w) => w.theme.backgroundGradient,
      loading: () => const LinearGradient(
        colors: [Color(0xFF0284C7), Color(0xFF075985)],
      ),
      error: (_, __) => const LinearGradient(
        colors: [Color(0xFF0284C7), Color(0xFF075985)],
      ),
    );

    return Scaffold(
      body: Container(
        decoration: BoxDecoration(gradient: bgGradient),
        child: SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Top Header Bar
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    IconButton(
                      icon: const Icon(LucideIcons.arrowLeft, color: Colors.white),
                      onPressed: () => Navigator.of(context).maybePop(),
                    ),
                    const Text(
                      "Weather & Logistics",
                      style: TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 18,
                      ),
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          icon: const Icon(LucideIcons.bellRing, color: Colors.white, size: 20),
                          tooltip: 'Weather alerts',
                          onPressed: () => context.push('/weather-alerts'),
                        ),
                        IconButton(
                          icon: const Icon(LucideIcons.refreshCw, color: Colors.white, size: 20),
                          onPressed: () {
                            ref.read(weatherRefreshProvider.notifier).refresh();
                          },
                        ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 15),

                // City Preset Selector Chips
                SizedBox(
                  height: 38,
                  child: ListView.builder(
                    scrollDirection: Axis.horizontal,
                    // +1 for the leading "My location" chip.
                    itemCount: WeatherService.cityPresets.length + 1,
                    itemBuilder: (context, index) {
                      final selectedCity = ref.watch(selectedCityPresetProvider);

                      // Index 0 is "use my exact location" (the default);
                      // the rest are the explicit city presets.
                      final isMyLocation = index == 0;
                      final city = isMyLocation
                          ? null
                          : WeatherService.cityPresets[index - 1];
                      final isSelected = isMyLocation
                          ? selectedCity == null
                          : selectedCity?.name == city!.name;

                      return GestureDetector(
                        onTap: () {
                          final notifier =
                              ref.read(selectedCityPresetProvider.notifier);
                          if (isMyLocation) {
                            notifier.useExactLocation();
                          } else {
                            notifier.selectCity(city!);
                          }
                        },
                        child: Container(
                          margin: const EdgeInsets.only(right: 8),
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                          decoration: BoxDecoration(
                            color: isSelected
                                ? Colors.white
                                : Colors.white.withValues(alpha: 0.15),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                              color: isSelected
                                  ? Colors.white
                                  : Colors.white.withValues(alpha: 0.3),
                            ),
                          ),
                          child: Text(
                            isMyLocation
                                ? 'My location'
                                : city!.name.split(',')[0],
                            style: TextStyle(
                              color: isSelected ? Colors.black : Colors.white,
                              fontWeight: isSelected ? FontWeight.bold : FontWeight.w500,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
                const SizedBox(height: 20),

                // Weather Main Card
                weatherAsync.when(
                  data: (weather) => _buildWeatherCard(context, weather),
                  loading: () => _buildWeatherShimmer(context),
                  error: (e, _) => _buildWeatherFallback(context),
                ),
                const SizedBox(height: 35),

                const Text(
                  "Live Church Bus Tracking",
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Colors.white),
                ),
                const SizedBox(height: 15),
                busesAsync.when(
                  data: (buses) => buses.isEmpty
                      ? _buildEmptyState("No buses running")
                      : _buildBusTrackingSection(context, buses, ref),
                  loading: () => _buildBusShimmer(),
                  error: (e, _) => _buildEmptyState("Bus tracking unavailable right now"),
                ),
                const SizedBox(height: 30),
                const Text(
                  "Traffic & Parking Alerts",
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Colors.white),
                ),
                const SizedBox(height: 15),
                trafficAsync.when(
                  data: (alerts) => _buildTrafficSection(context, alerts),
                  loading: () => const SizedBox(height: 150, child: Center(child: CircularProgressIndicator(color: Colors.white))),
                  error: (e, _) => _buildTrafficSection(context, []),
                ),
                const SizedBox(height: 20),
                const Text(
                  "Parking Zones",
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Colors.white),
                ),
                const SizedBox(height: 15),
                parkingAsync.when(
                  data: (zones) => Column(
                    children: zones.map((z) => _buildParkingCard(context, z)).toList(),
                  ),
                  loading: () => const SizedBox(height: 150, child: Center(child: CircularProgressIndicator(color: Colors.white))),
                  error: (e, _) => Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(
                      "Parking data unavailable right now. Pull to refresh.",
                      style: TextStyle(color: Colors.white.withValues(alpha: 0.7)),
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                const Text(
                  "Quick Routes",
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Colors.white),
                ),
                const SizedBox(height: 15),
                routesAsync.when(
                  data: (routes) => Column(
                    children: routes.map((r) => _buildRouteCard(context, r)).toList(),
                  ),
                  loading: () => const SizedBox(height: 150, child: Center(child: CircularProgressIndicator(color: Colors.white))),
                  error: (e, _) => const SizedBox.shrink(),
                ),
                const SizedBox(height: 30),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildWeatherCard(BuildContext context, WeatherData weather) {
    return Container(
      padding: const EdgeInsets.all(22),
      decoration: BoxDecoration(
        gradient: weather.theme.cardGradient,
        borderRadius: BorderRadius.circular(28),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.2),
            blurRadius: 20,
            offset: const Offset(0, 10),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    weather.location,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                      fontSize: 20,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    weather.isFallback
                        ? "Offline estimate (no live reading)"
                        : "Updated ${TimeOfDay.now().format(context)}",
                    style: TextStyle(color: weather.theme.subtextColor, fontSize: 12),
                  ),
                ],
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.2),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Row(
                  children: [
                    Icon(weather.theme.statusIcon, color: Colors.white, size: 16),
                    const SizedBox(width: 6),
                    Text(
                      weather.theme.statusBadge,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 25),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Text(
                "${weather.temperature.round()}°",
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w900,
                  fontSize: 64,
                  height: 1.0,
                ),
              ),
              const SizedBox(width: 15),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    weather.condition,
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                      fontSize: 18,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    "Feels like ${weather.feelsLike.round()}°C",
                    style: TextStyle(color: weather.theme.subtextColor, fontSize: 13),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 20),
          const Divider(color: Colors.white24, height: 20),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              _WeatherStat(
                icon: LucideIcons.wind,
                label: "${weather.windSpeed.round()} km/h",
                subLabel: "Wind",
              ),
              _WeatherStat(
                icon: LucideIcons.droplets,
                label: "${weather.humidity.round()}%",
                subLabel: "Humidity",
              ),
              _WeatherStat(
                icon: LucideIcons.umbrella,
                label: "${weather.precipitation.round()}%",
                subLabel: "Precip",
              ),
            ],
          ),
          const SizedBox(height: 20),

          // 24-Hour Forecast Breakdown
          const Text(
            "Hourly Breakdown",
            style: TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.bold,
              fontSize: 14,
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            height: 75,
            child: ListView.builder(
              scrollDirection: Axis.horizontal,
              itemCount: weather.hourly.length,
              itemBuilder: (context, index) {
                final h = weather.hourly[index];
                return Container(
                  width: 60,
                  margin: const EdgeInsets.only(right: 8),
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.spaceAround,
                    children: [
                      Text(
                        h.time,
                        style: const TextStyle(color: Colors.white70, fontSize: 11),
                      ),
                      Text(
                        WeatherService.weatherEmoji(h.weatherCode),
                        style: const TextStyle(fontSize: 14),
                      ),
                      Text(
                        "${h.temperature.round()}°",
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 20),

          // 7-Day Weekly Forecast
          const Text(
            "7-Day Weekly Forecast",
            style: TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.bold,
              fontSize: 14,
            ),
          ),
          const SizedBox(height: 10),
          Column(
            children: weather.daily.map((d) {
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    SizedBox(
                      width: 70,
                      child: Text(
                        d.dayName,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                          fontSize: 13,
                        ),
                      ),
                    ),
                    Text(
                      WeatherService.weatherEmoji(d.weatherCode),
                      style: const TextStyle(fontSize: 16),
                    ),
                    Row(
                      children: [
                        Text(
                          "${d.maxTemp.round()}°",
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                            fontSize: 13,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          "${d.minTemp.round()}°",
                          style: const TextStyle(
                            color: Colors.white60,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              );
            }).toList(),
          ),
          const SizedBox(height: 18),

          // Weather Scripture Reflection Card
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.2),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: Colors.white.withValues(alpha: 0.2)),
            ),
            child: Row(
              children: [
                const Icon(LucideIcons.bookOpen, color: Colors.amber, size: 20),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    weather.scriptureVerse,
                    style: const TextStyle(
                      color: Colors.white,
                      fontStyle: FontStyle.italic,
                      fontSize: 11.5,
                      height: 1.3,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWeatherShimmer(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(25),
      decoration: BoxDecoration(
        gradient: const LinearGradient(begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [Color(0xFF4FACFE), Color(0xFF00F2FE)]),
        borderRadius: BorderRadius.circular(30),
      ),
      child: const Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text("Loading...", style: TextStyle(color: Colors.white70, fontSize: 18)),
                Text("Please wait", style: TextStyle(color: Colors.white38, fontSize: 12)),
              ]),
            ],
          ),
          SizedBox(height: 40),
          Center(child: CircularProgressIndicator(color: Colors.white)),
        ],
      ),
    );
  }

  Widget _buildWeatherFallback(BuildContext context) {
    return _buildWeatherCard(context, WeatherData(
      temperature: 28,
      feelsLike: 30,
      humidity: 45,
      windSpeed: 12,
      precipitation: 5,
      weatherCode: 0,
      isFallback: true,
    ));
  }

  Widget _buildBusTrackingSection(BuildContext context, List<BusInfo> buses, WidgetRef ref) {
    final userPos = _userPosition ?? const LatLng(-15.3875, 28.3228);
    LatLng? center;
    for (final b in buses) {
      if (b.currentPosition != null) {
        center = b.currentPosition;
        break;
      }
    }

    // All live bus positions on one map (falls back to route start).
    final busMarkers = buses.map((b) {
      final point = b.currentPosition ??
          (b.path.isNotEmpty ? b.path.first : (b.stops.isNotEmpty ? b.stops.first.position : userPos));
      return buildBusMarker(point: point, name: b.name);
    }).toList();

    // Bus stop markers from every bus.
    final stopMarkers = buses
        .expand((b) => b.stops)
        .map((s) => buildBusStopMarker(point: s.position, name: s.name))
        .toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(25),
          child: SizedBox(
            height: 310,
            child: Stack(
              children: [
                ChurchMap(
                  center: center ?? userPos,
                  zoom: 13,
                  markers: [
                    ...busMarkers,
                    ...stopMarkers,
                    buildUserMarker(point: userPos),
                  ],
                  path: buses.isNotEmpty ? buses.first.path : null,
                ),
                if (_locating)
                  const Positioned(
                    top: 15,
                    left: 15,
                    child: SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    ),
                  ),
                Positioned(
                  top: 15,
                  right: 15,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.55),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(LucideIcons.bus, color: Colors.amber, size: 14),
                        const SizedBox(width: 6),
                        Text(
                          '${buses.length} ${buses.length == 1 ? 'bus' : 'buses'} live',
                          style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold),
                        ),
                      ],
                    ),
                  ),
                ),
                Positioned(
                  bottom: 15,
                  left: 15,
                  child: GestureDetector(
                    onTap: () => _fetchUserPosition(),
                    child: Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        shape: BoxShape.circle,
                        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.15), blurRadius: 8)],
                      ),
                      child: const Icon(LucideIcons.crosshair, color: Colors.blue, size: 18),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 15),
        // Carpso Ride CTA — connect tracking to booking.
        GestureDetector(
          onTap: () => context.push('/ride'),
          child: Container(
            width: double.infinity,
            margin: const EdgeInsets.only(bottom: 12),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFFE8C547),
              borderRadius: BorderRadius.circular(16),
              boxShadow: [BoxShadow(color: const Color(0xFFE8C547).withValues(alpha: 0.3), blurRadius: 10)],
            ),
            child: const Row(
              children: [
                Icon(LucideIcons.car, color: Colors.black, size: 20),
                SizedBox(width: 10),
                Expanded(
                  child: Text(
                    "Need a lift? Book a Carpso Ride to church",
                    style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold, fontSize: 13),
                  ),
                ),
                Icon(LucideIcons.chevronRight, color: Colors.black, size: 18),
              ],
            ),
          ),
        ),
        ...buses.map((b) => _buildBusInfoCard(context, b)),
      ],
    );
  }

  Widget _buildBusInfoCard(BuildContext context, BusInfo bus) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 10)],
      ),
      child: Column(
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFDA03).withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: const Icon(LucideIcons.bus, color: Color(0xFFB8860B), size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text("${bus.name} → ${bus.route}", style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Icon(LucideIcons.clock, size: 12, color: Colors.grey.shade500),
                        const SizedBox(width: 4),
                        Text("ETA: ${bus.eta}", style: TextStyle(color: Colors.grey.shade600, fontSize: 12)),
                        const SizedBox(width: 12),
                        Icon(LucideIcons.mapPin, size: 12, color: Colors.grey.shade500),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text("Next: ${bus.nextStop}", style: TextStyle(color: Colors.grey.shade600, fontSize: 12), overflow: TextOverflow.ellipsis),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (bus.driverPhone != null && bus.driverPhone!.isNotEmpty) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: _buildContactButton(
                    icon: LucideIcons.phone,
                    label: 'In-App Call',
                    color: Colors.green,
                    onTap: () => _contactDriver(context, bus, method: 'call'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _buildContactButton(
                    icon: LucideIcons.smartphone,
                    label: 'Cellular',
                    color: Colors.blue,
                    onTap: () => _contactDriver(context, bus, method: 'cellular'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _buildContactButton(
                    icon: LucideIcons.messageCircle,
                    label: 'Chat',
                    color: Colors.orange,
                    onTap: () => _contactDriver(context, bus, method: 'chat'),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildContactButton({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 8),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: color.withValues(alpha: 0.3)),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, color: color, size: 14),
            const SizedBox(width: 4),
            Text(label, style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.bold)),
          ],
        ),
      ),
    );
  }

  void _contactDriver(BuildContext context, BusInfo bus, {required String method}) async {
    final phone = bus.driverPhone;
    if (phone == null || phone.isEmpty) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Driver contact not available")),
        );
      }
      return;
    }

    if (method == 'call' || method == 'chat') {
      String? driverId;
      try {
        final profile = await Supabase.instance.client
            .from('profiles')
            .select('id')
            .eq('phone_number', phone)
            .maybeSingle();
        driverId = profile?['id'] as String?;
      } catch (_) {}
      if (context.mounted && driverId != null) {
        if (method == 'call') {
          Navigator.push(
            context,
            MaterialPageRoute(
              builder: (_) => AudioCallScreen(
                userName: bus.driverName ?? 'Driver',
                userAvatar: '',
                recipientId: driverId,
              ),
            ),
          );
        } else {
          context.push('/chat/$driverId');
        }
        return;
      }
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Driver isn't on Church On App — use Cellular")),
        );
      }
      return;
    }

    final uri = Uri(scheme: 'tel', path: phone);
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } else {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Could not launch phone dialer")),
        );
      }
    }
  }

  Widget _buildBusShimmer() {
    return ClipRRect(
      borderRadius: BorderRadius.circular(25),
      child: Container(
        height: 250,
        color: Colors.grey[200],
        child: const Center(child: CircularProgressIndicator()),
      ),
    );
  }

  Widget _buildTrafficSection(BuildContext context, List<TrafficAlert> alerts) {
    final activeAlerts = alerts.where((a) => a.severity != 'low').toList();
    final badges = alerts.take(3).toList();

    return Column(
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(20),
          child: SizedBox(
            height: 180,
            child: Stack(
              children: [
                const ChurchMap(
                  center: LatLng(-15.3900, 28.3100),
                  zoom: 13,
                ),
                Positioned.fill(
                  child: Container(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Colors.transparent, Colors.black.withValues(alpha: 0.6)],
                      ),
                    ),
                  ),
                ),
                Positioned(
                  bottom: 12, left: 12, right: 12,
                  child: Row(
                    children: badges.map((a) {
                      final color = a.severity == 'high' ? Colors.red : a.severity == 'medium' ? Colors.orange : Colors.green;
                      return Expanded(
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 2),
                          child: Container(
                            padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 8),
                            decoration: BoxDecoration(color: color.withValues(alpha: 0.9), borderRadius: BorderRadius.circular(10)),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(a.road, style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold)),
                                Text(a.status, style: const TextStyle(color: Colors.white70, fontSize: 11)),
                              ],
                            ),
                          ),
                        ),
                      );
                    }).toList(),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 15),
        if (alerts.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 8),
            child: Text(
              'No active traffic alerts right now.',
              style: TextStyle(color: Colors.white.withValues(alpha: 0.8), fontSize: 12),
            ),
          ),
        ...activeAlerts.map((a) {
          final color = a.severity == 'high' ? Colors.red : a.severity == 'medium' ? Colors.orange : Colors.green;
          final icon = a.severity == 'high' ? LucideIcons.alertTriangle : a.severity == 'medium' ? LucideIcons.trendingUp : LucideIcons.checkCircle;
          return Container(
            margin: const EdgeInsets.only(bottom: 15),
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(20), boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.02), blurRadius: 10)]),
            child: Row(
              children: [
                Container(padding: const EdgeInsets.all(10), decoration: BoxDecoration(color: color.withValues(alpha: 0.1), shape: BoxShape.circle), child: Icon(icon, color: color, size: 18)),
                const SizedBox(width: 15),
                Expanded(child: Text(a.description, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13))),
              ],
            ),
          );
        }),
      ],
    );
  }

  Widget _buildParkingCard(BuildContext context, ParkingZone zone) {
    final statusColor = zone.isFull ? Colors.red : zone.isLow ? Colors.amber : Colors.green;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(20)),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: statusColor.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(12)),
            child: Icon(LucideIcons.car, color: statusColor, size: 20),
          ),
          const SizedBox(width: 15),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(zone.name, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                Text("${zone.available} of ${zone.total} spots available", style: TextStyle(color: Colors.grey[600], fontSize: 12)),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(color: statusColor.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(8)),
            child: Text(
              zone.status,
              style: TextStyle(color: statusColor, fontSize: 11, fontWeight: FontWeight.w900),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRouteCard(BuildContext context, QuickRoute route) {
    final iconMap = {
      'home': LucideIcons.home,
      'shoppingBag': LucideIcons.shoppingBag,
      'plane': LucideIcons.plane,
    };
    final colorMap = {
      'home': Colors.blue,
      'shoppingBag': Colors.purple,
      'plane': Colors.green,
    };
    final icon = iconMap[route.iconName] ?? LucideIcons.navigation;
    final color = colorMap[route.iconName] ?? Colors.blue;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(20)),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(12)),
            child: Icon(icon, color: color, size: 20),
          ),
          const SizedBox(width: 15),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(route.title, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                Text(route.via, style: TextStyle(color: Colors.grey[600], fontSize: 12)),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            decoration: BoxDecoration(color: color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(12)),
            child: Text(route.time, style: TextStyle(color: color, fontWeight: FontWeight.bold, fontSize: 13)),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(String message) {
    return Container(
      height: 250,
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(25)),
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(LucideIcons.bus, size: 48, color: Colors.grey),
            const SizedBox(height: 12),
            Text(message, style: const TextStyle(color: Colors.grey, fontSize: 16)),
          ],
        ),
      ),
    );
  }
}

class _WeatherStat extends StatelessWidget {
  final IconData icon;
  final String label;
  final String subLabel;
  const _WeatherStat({required this.icon, required this.label, required this.subLabel});

  @override
  Widget build(BuildContext context) {
    return Column(children: [
      Icon(icon, color: Colors.white70, size: 20),
      const SizedBox(height: 5),
      Text(label, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 14)),
      Text(subLabel, style: const TextStyle(color: Colors.white54, fontSize: 11)),
    ]);
  }
}
