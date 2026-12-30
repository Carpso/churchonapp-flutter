import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'plan_service.dart';

/// True for a value PostgREST can compare against a uuid column. Legacy seed
/// ids (`zm_1`) would make the whole request 400, so they must not be sent.
final RegExp _uuidPattern = RegExp(
  r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
);
bool _isUuid(String? v) => v != null && _uuidPattern.hasMatch(v);

class Tenant {
  final String id;
  final String slug;
  final String? organizationId;
  final String name;
  final String type;

  final String? logoUrl;
  final String? bannerUrl;
  final Color primaryColor;
  final Color accentColor;
  final Color surfaceColor;
  final String fontFamily;
  final String darkMode;
  final double? latitude;
  final double? longitude;
  final Map<String, dynamic>? settings;
  final String? treasurerPhone;
  final String? pastorPhone;
  final String? contactPhone;
  final DateTime? subscriptionEndsAt;
  final String? paymentReference;
  final DateTime? paymentSubmittedAt;
  final TenantPlan plan;
  final bool onboardingFeePaid;
  final DateTime? promotionPlatinumUntil;
  final double onboardingBalanceDue;

  Tenant({
    required this.id,
    required this.slug,
    this.organizationId,
    required this.name,
    this.type = 'church',

    this.logoUrl,
    this.bannerUrl,
    required this.primaryColor,
    required this.accentColor,
    required this.surfaceColor,
    required this.fontFamily,
    required this.darkMode,
    this.settings,
    this.latitude,
    this.longitude,
    this.treasurerPhone,
    this.pastorPhone,
    this.contactPhone,
    this.subscriptionEndsAt,
    this.paymentReference,
    this.paymentSubmittedAt,
    this.plan = TenantPlan.silver,
    this.onboardingFeePaid = false,
    this.promotionPlatinumUntil,
    this.onboardingBalanceDue = 0,
  });

  bool get isChurch => type == 'church';
  bool get isBookshop => type == 'bookshop';

  ThemeMode get themeMode {
    switch (darkMode) {
      case 'dark':
        return ThemeMode.dark;
      case 'system':
        return ThemeMode.system;
      default:
        return ThemeMode.light;
    }
  }

  /// The effective plan.
  ///
  /// A paid plan only lasts while it is paid: once `subscription_ends_at` has
  /// passed (plus the 7-day grace the server's stream entitlement also uses)
  /// the church is back on free Silver. Without this an expired Gold church
  /// kept Gold limits forever.
  TenantPlan get effectivePlan {
    if (promotionPlatinumUntil != null &&
        DateTime.now().isBefore(promotionPlatinumUntil!)) {
      return TenantPlan.platinum;
    }
    final ends = subscriptionEndsAt;
    if (plan != TenantPlan.silver &&
        ends != null &&
        DateTime.now().isAfter(ends.add(const Duration(days: 7)))) {
      return TenantPlan.silver;
    }
    return plan;
  }

  PlanLimits get limits => PlanLimits.forPlan(effectivePlan);

  factory Tenant.fromMap(Map<String, dynamic> map) {
    final rawId = (map['tenant_id'] ?? map['id'] ?? map['slug'] ?? '').toString().trim();
    final rawSlug = (map['slug'] ?? map['id'] ?? '').toString().trim();
    final isBookshop = map['type']?.toString() == 'bookshop';
    return Tenant(
      id: rawId.isNotEmpty ? rawId : 'zm_1',
      slug: rawSlug.isNotEmpty ? rawSlug : 'rock-of-ages-kabulonga',
      organizationId: map['organization_id']?.toString(),
      name: (map['name'] ?? (isBookshop ? 'Bookshop' : 'Church On App')).toString().trim(),
      type: map['type']?.toString() ?? 'church',
      logoUrl: (map['logo_url'] ?? map['logo'])?.toString(),
      bannerUrl: map['banner_url']?.toString(),
      primaryColor: _parseColor(
        map['primary_color']?.toString(),
        isBookshop ? const Color(0xFF1D4ED8) : const Color(0xFFFFD700),
      ),
      accentColor: _parseColor(
        map['accent_color']?.toString(),
        isBookshop ? const Color(0xFF0F172A) : const Color(0xFF1A1A1A),
      ),
      surfaceColor: _parseColor(
        map['surface_color']?.toString(),
        isBookshop ? const Color(0xFFF8FAFC) : const Color(0xFFFFFAEB),
      ),
      fontFamily: map['font_family']?.toString() ?? 'Plus Jakarta Sans',
      darkMode: map['dark_mode']?.toString() ?? 'light',
      settings: (map['settings'] is Map<String, dynamic>)
          ? Map<String, dynamic>.from(map['settings'] as Map)
          : null,
      latitude: _parseDouble(map['latitude']),
      longitude: _parseDouble(map['longitude']),
      treasurerPhone: map['treasurer_phone']?.toString(),
      pastorPhone: map['pastor_phone']?.toString(),
      contactPhone: map['contact_phone']?.toString(),
      subscriptionEndsAt:
          _parseDateTime(map['subscription_ends_at']) ??
          (map['seed_ref'] != null ||
                  map['slug'] == 'rock-of-ages-kabulonga' ||
                  rawId.startsWith('zm_') ||
                  rawId.startsWith('zw_')
              ? DateTime.now().add(const Duration(days: 3650))
              : null),
      paymentReference: map['payment_reference']?.toString(),
      paymentSubmittedAt: _parseDateTime(map['payment_submitted_at']),
      plan: PlanLimits.fromString(map['plan']?.toString()),
      onboardingFeePaid: map['onboarding_fee_paid'] == true,
      promotionPlatinumUntil:
          _parseDateTime(map['promotion_platinum_until']),
      onboardingBalanceDue:
          (map['onboarding_balance_due'] as num?)?.toDouble() ?? 0,
    );
  }

  String? get announcement => settings?['announcement']?.toString();

  /// Trial period starts when church is created (14 days / 2 weeks).
  bool get isInTrialPeriod {
    if (subscriptionEndsAt == null) return false;
    return DateTime.now().isBefore(subscriptionEndsAt!);
  }

  /// Subscription is expired only AFTER trial + any paid period.
  bool get isSubscriptionExpired {
    if (subscriptionEndsAt == null) return false;
    return DateTime.now().isAfter(subscriptionEndsAt!);
  }

  bool isFeatureEnabled(String featureKey) {
    if (settings == null) return true;
    return (settings?[featureKey] as bool?) ?? true;
  }

  static DateTime? _parseDateTime(dynamic val) {
    if (val == null) return null;
    if (val is DateTime) return val;
    final str = val.toString().trim();
    if (str.isEmpty) return null;
    try {
      return DateTime.parse(str);
    } catch (_) {
      return null;
    }
  }

  static double? _parseDouble(dynamic val) {
    if (val == null) return null;
    if (val is num) return val.toDouble();
    if (val is String) return double.tryParse(val.trim());
    return null;
  }

  static Color _parseColor(String? colorString, Color fallback) {
    if (colorString == null || colorString.isEmpty) return fallback;
    try {
      final cleanHex = colorString.replaceFirst('#', '');
      final hex = cleanHex.length == 6 ? 'ff$cleanHex' : cleanHex;
      return Color(int.parse(hex, radix: 16));
    } catch (e) {
      return fallback;
    }
  }
}

class TenantService {
  final SupabaseClient _client;
  TenantService(this._client);

  // Empty by design: churches are loaded from the database only. No church is
  // hardcoded as a default for users — registration/verification data decides.
  static final List<Map<String, dynamic>> fallbackChurches = [];

  /// Resolve a tenant by slug. Queries the `tenants` table first,
  /// then joins to `churches` for church-specific fields.
  Future<Tenant?> resolveTenant(String slug) async {
    try {
      // Try to find via tenants table (works for all tenant types)
      final tenantData = await _client
          .from('tenants')
          .select('id, name, type')
          .eq('id', slug) // slug might be the tenant id
          .maybeSingle();

      if (tenantData != null) {
        return Tenant.fromMap(tenantData);
      }

      // Fallback: query churches table by slug
      final data = await _client
          .from('churches')
          .select(
            // `onboarding_balance_due` MUST be selected: without it
            // Tenant.onboardingBalanceDue always parsed to 0 and the paywall's
            // "outstanding installment balance" banner could never render, even
            // though the row held a real balance.
            'id, slug, name, logo_url, logo, banner_url, primary_color, accent_color, surface_color, font_family, dark_mode, settings, latitude, longitude, treasurer_phone, subscription_ends_at, payment_reference, payment_submitted_at, plan, onboarding_fee_paid, onboarding_balance_due, promotion_platinum_until',
          )
          .eq('slug', slug.toLowerCase())
          .maybeSingle();

      if (data != null) {
        return Tenant.fromMap({...data, 'type': 'church'});
      }
    } catch (e) {
      debugPrint('Error resolving tenant: $e');
    }

    // Fallback
    final fallback = fallbackChurches
        .where((c) => c['slug'] == slug)
        .firstOrNull;
    if (fallback != null) return Tenant.fromMap(fallback);
    return null;
  }

  /// Get a tenant by ID. Queries tenants table first, then churches.
  Future<Tenant?> getTenantById(String id) async {
    try {
      // First try tenants table (works for all types)
      final tenantData = await _client
          .from('tenants')
          .select('id, name, type')
          .eq('id', id)
          .maybeSingle();

      if (tenantData != null) {
        final type = tenantData['type']?.toString() ?? 'church';

        // If church type, also fetch church-specific fields
        if (type == 'church') {
          // `churches.id` is NOT always the tenancy id (5 churches differ), so
          // look the row up by tenancy first and fall back to its own id.
          const churchCols =
              'id, slug, name, logo_url, logo, banner_url, primary_color, accent_color, surface_color, font_family, dark_mode, settings, latitude, longitude, treasurer_phone, subscription_ends_at, payment_reference, payment_submitted_at, plan, onboarding_fee_paid, onboarding_balance_due, promotion_platinum_until, organization_id';
          dynamic q = _client.from('churches').select(churchCols).eq('tenant_id', id);
          if (!_isUuid(id)) q = _client.from('churches').select(churchCols).eq('id', id);
          var churchData = await q.maybeSingle();
          if (churchData == null && _isUuid(id)) {
            // Older rows may have been stored under churches.id only.
            churchData = await _client
                .from('churches')
                .select(churchCols)
                .eq('id', id)
                .maybeSingle();
          }

          if (churchData != null) {
            return Tenant.fromMap({...churchData, 'type': 'church'});
          }
        }

        if (type == 'bookshop') {
          try {
            var shop = await _client
                .from('bookshops')
                .select()
                .eq('tenant_id', id)
                .maybeSingle();
            shop ??= await _client
                .from('bookshops')
                .select()
                .eq('id', id)
                .maybeSingle();
            if (shop != null) {
              return Tenant.fromMap({
                ...tenantData,
                ...Map<String, dynamic>.from(shop),
                'id': id,
                'tenant_id': id,
                'type': 'bookshop',
              });
            }
          } catch (e) {
            debugPrint('Error loading bookshop branding: $e');
          }
          // Preserve bookshop type even if the detail row is missing.
          return Tenant.fromMap({
            ...tenantData,
            'id': id,
            'tenant_id': id,
            'slug': id,
            'type': 'bookshop',
          });
        }

        return Tenant.fromMap({...tenantData, 'id': id, 'slug': id, 'type': type});
      }

      // Repair old installations that persisted bookshops.id instead of the
      // canonical tenants.id. Resolve the child row and retry its parent.
      final shop = await _client
          .from('bookshops')
          .select()
          .eq('id', id)
          .maybeSingle();
      if (shop != null) {
        final parentId = shop['tenant_id']?.toString();
        if (parentId != null && parentId.isNotEmpty && parentId != id) {
          final parent = await _client
              .from('tenants')
              .select('id, name, type')
              .eq('id', parentId)
              .maybeSingle();
          return Tenant.fromMap({
            ...(parent == null ? <String, dynamic>{} : Map<String, dynamic>.from(parent)),
            ...Map<String, dynamic>.from(shop),
            'id': parentId,
            'tenant_id': parentId,
            'type': 'bookshop',
          });
        }
      }

      // Fallback: query churches table directly
      final data = await _client
          .from('churches')
          .select(
            'id, slug, name, logo_url, logo, banner_url, primary_color, accent_color, surface_color, font_family, dark_mode, settings, latitude, longitude, treasurer_phone, subscription_ends_at, payment_reference, payment_submitted_at, plan, onboarding_fee_paid, onboarding_balance_due, promotion_platinum_until',
          )
          .eq('id', id)
          .maybeSingle();

      if (data != null) {
        return Tenant.fromMap({...data, 'type': 'church'});
      }
    } catch (e) {
      debugPrint('Error getting tenant by ID: $e');
    }

    // Fallback for hardcoded ones
    final fallback = fallbackChurches.where((c) => c['id'] == id).firstOrNull;
    if (fallback != null) return Tenant.fromMap(fallback);
    return null;
  }

  /// Get all tenants (churches + bookshops) for the select screen
  /// Website fix: churches and bookshops are fetched independently so a
  /// bookshops RLS/404 on anon (web pre-auth) never wipes the church list.
  /// Falls back to empty church list only if churches themselves fail — the
  /// select screen then shows "No tenants found" with retry instead of a
  /// blank map.
  Future<List<Map<String, dynamic>>> _safeSelect(
    String table, {
    required String fullColumns,
    required String minimalColumns,
    String? orderBy,
  }) async {
    // Try the full column list first; on schema drift (42703 column does not
    // exist) retry with a minimal list so one missing column never wipes the
    // whole map/listing. This is the root cause of "map listing has no
    // churches and bookshops".
    try {
      dynamic q = _client.from(table).select(fullColumns);
      if (orderBy != null) q = q.order(orderBy, ascending: true);
      final raw = await q;
      return List<Map<String, dynamic>>.from(
        (raw as List).map((e) => Map<String, dynamic>.from(e as Map)),
      );
    } catch (e) {
      debugPrint('TenantService $table full select failed, retrying minimal: $e');
    }
    try {
      dynamic q = _client.from(table).select(minimalColumns);
      if (orderBy != null) {
        try {
          q = q.order(orderBy, ascending: true);
        } catch (_) {}
      }
      final raw = await q;
      return List<Map<String, dynamic>>.from(
        (raw as List).map((e) => Map<String, dynamic>.from(e as Map)),
      );
    } catch (e) {
      debugPrint('Error fetching $table for all-tenants: $e');
      return [];
    }
  }

  Future<List<Map<String, dynamic>>> getAllTenants() async {
    final churches = await _safeSelect(
      'churches',
      fullColumns:
          'id, slug, name, logo_url, primary_color, latitude, longitude, address, country, is_verified, subscription_ends_at',
      minimalColumns: 'id, name',
      orderBy: 'name',
    );

    final shops = await _safeSelect(
      'bookshops',
      fullColumns:
          'id, name, logo_url, latitude, longitude, address, country, is_active, tenant_id, subscription_ends_at, plan, onboarding_fee_paid',
      minimalColumns: 'id, name',
    );

    final result = <Map<String, dynamic>>[];

    for (final map in churches) {
      result.add({
        ...map,
        'type': 'church',
        // `_registered` means "this tenant is in OUR database and may be
        // selected". It used to mean `is_verified`, which made a church that
        // had just registered (still pending COA approval) look like it was NOT
        // on the platform: every tile/pin for it opened "Register This Church"
        // and created a DUPLICATE row at the same address. Verification is a
        // separate badge (`_verified`) — selectable does not mean verified.
        '_registered': true,
        '_verified': map['is_verified'] == true,
      });
    }

    for (final map in shops) {
      final canonicalId = (map['tenant_id'] ?? map['id'])?.toString() ?? '';
      result.add({
        ...map,
        'id': canonicalId,
        'tenant_id': canonicalId,
        'bookshop_record_id': map['id'],
        'type': 'bookshop',
        '_registered': true,
        '_verified': map['is_active'] == true,
      });
    }

    if (result.isEmpty) {
      if (fallbackChurches.isNotEmpty) {
        return fallbackChurches
            .map(
              (c) => {
                ...c,
                // Hardcoded seed entries, not live rows — they are still
                // selectable, so mark them registered (and verified, since
                // they are the built-in seeds).
                '_registered': true,
                '_verified': true,
              },
            )
            .toList();
      }
      // Explicit empty — caller shows retry UI instead of infinite loader.
      return [];
    }
    return result;
  }

  Future<List<Tenant>> getNearbyChurches(
    double lat,
    double lng, {
    double radiusKm = 50,
  }) async {
    // Resilient: full select first, then minimal. Never return [] just because
    // an optional column (plan, settings, treasurer_phone...) is missing on
    // the live DB — that blanked the Expansion Map.
    List<Map<String, dynamic>> rows = [];
    try {
      final data = await _client
          .from('churches')
          .select(
            'id, slug, name, logo_url, logo, banner_url, primary_color, accent_color, surface_color, font_family, dark_mode, settings, latitude, longitude, treasurer_phone, subscription_ends_at, payment_reference, payment_submitted_at, onboarding_fee_paid, onboarding_balance_due, promotion_platinum_until, organization_id',
          )
          .not('latitude', 'is', null);
      rows = List<Map<String, dynamic>>.from(
        (data as List).map((e) => Map<String, dynamic>.from(e as Map)),
      );
    } catch (e) {
      debugPrint('getNearbyChurches full select failed, retrying minimal: $e');
      try {
        final data = await _client
            .from('churches')
            .select('id, name, latitude, longitude');
        rows = List<Map<String, dynamic>>.from(
          (data as List).map((e) => Map<String, dynamic>.from(e as Map)),
        );
      } catch (e2) {
        debugPrint('Error fetching nearby churches: $e2');
      }
    }
    if (rows.isEmpty) {
      // Last resort: reuse the listing query (no lat filter) so the map still
      // shows churches that lack coordinates in the count, instead of 0.
      final all = await getAllTenants();
      return all
          .where((m) => (m['type'] ?? 'church') == 'church')
          .map((map) => Tenant.fromMap({...map, 'type': 'church'}))
          .toList();
    }
    return rows
        .map((map) => Tenant.fromMap({...map, 'type': 'church'}))
        .toList();
  }
}

final tenantServiceProvider = Provider(
  (ref) => TenantService(Supabase.instance.client),
);

class CurrentTenantNotifier extends Notifier<Tenant?> {
  DateTime? _lastExplicitSwitchAt;

  @override
  Tenant? build() {
    return null;
  }

  /// True for a short window after the user explicitly picked a tenant
  /// (select-church, join, switch buttons). Within this window the LOCAL
  /// choice is authoritative: ProfileNotifier must not "correct" it back to
  /// whatever `profiles.tenant_id` still says, or a fetch racing the switch
  /// flips the selection back, re-writes the DB, and the app oscillates
  /// church <-> bookshop forever. `loadTenant()` restores never set this
  /// flag, so stale restores still adopt the DB tenant as before.
  bool get isExplicitSwitchFresh =>
      _lastExplicitSwitchAt != null &&
      // Keep the window generous: _fetchProfile can take several seconds (role
      // derivation + membership self-heal) and must not "correct" a freshly
      // chosen tenant back to the stale DB row just because the window expired
      // mid-flight. 60 s is long enough for any realistic fetch.
      DateTime.now().difference(_lastExplicitSwitchAt!) <
          const Duration(seconds: 60);

  Future<void> loadTenant() async {
    final prefs = await SharedPreferences.getInstance();
    final tenantId = prefs.getString('selected_tenant_id');
    if (tenantId != null) {
      // Try DB first for fresh data.
      final service = ref.read(tenantServiceProvider);
      final tenant = await service.getTenantById(tenantId);
      if (tenant != null) {
        state = tenant;
        // Cache the tenant map so future reloads work even when the DB is
        // briefly unreachable (web reload before auth restores).
        await prefs.setString(
          'selected_tenant_cache',
          tenant.id, // minimal — full restore via getTenantById
        );
        return;
      }
      // DB returned null (RLS not ready yet on web reload) — don't clear
      // the stored ID. The router waits for authState.isLoading to finish
      // and then this provider re-runs when auth is ready.
      //
      // If we have a cached tenant name at least render something instead
      // of bouncing to /select-church.
      final cachedName = prefs.getString('selected_tenant_name');
      if (cachedName != null && cachedName.isNotEmpty) {
        state = Tenant.fromMap({
          'id': tenantId,
          'slug': tenantId,
          'name': cachedName,
          'type': prefs.getString('selected_tenant_type') ?? 'church',
          '_cached': true,
        });
      }
    }
  }

  /// Re-fetch the currently selected tenant WITHOUT clearing state first.
  /// Pull-to-refresh on the home tab must not bounce the router to
  /// /select-church (invalidating the provider resets state to null and the
  /// router redirect kicks in). The old tenant stays visible until the
  /// refreshed one arrives.
  Future<void> reload() async {
    final current = state;
    final prefs = await SharedPreferences.getInstance();
    final tenantId = prefs.getString('selected_tenant_id') ?? current?.id;
    if (tenantId == null) return;
    try {
      final service = ref.read(tenantServiceProvider);
      final tenant = await service.getTenantById(tenantId);
      if (tenant != null) state = tenant;
    } catch (e) {
      debugPrint('Error reloading tenant: $e');
    }
  }

  Future<void> setTenant(Tenant? tenant) async {
    // Stamp the explicit-switch window and publish state SYNCHRONOUSLY so the
    // UI/router react immediately instead of waiting on SharedPreferences
    // (which on web can take a few event-loop turns and is what made the switch
    // look "frozen"). Prefs/server sync happen afterwards, best-effort.
    if (tenant != null) _lastExplicitSwitchAt = DateTime.now();
    state = tenant;

    final prefs = await SharedPreferences.getInstance();
    if (tenant != null) {
      await prefs.setString('selected_tenant_id', tenant.id);
      await prefs.setString('selected_tenant_name', tenant.name);
      await prefs.setString('selected_tenant_type', tenant.type);
    } else {
      await prefs.remove('selected_tenant_id');
      await prefs.remove('selected_tenant_type');
      await prefs.remove('selected_tenant_name');
    }

    // Best-effort server sync (never block selection/navigation on it).
    if (tenant != null) {
      final user = Supabase.instance.client.auth.currentUser;
      if (user != null && tenant.id.isNotEmpty) {
        unawaited(Future<void>(() async {
          try {
            final isUuid = RegExp(
              r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
            ).hasMatch(tenant.id);
            if (isUuid) {
              final res = await Supabase.instance.client
                  .rpc('set_active_tenant', params: {'p_tenant_id': tenant.id})
                  .timeout(const Duration(seconds: 10));
              debugPrint('[Tenant] active tenant switched: $res');
            } else {
              await Supabase.instance.client
                  .from('profiles')
                  .update({'tenant_id': tenant.id})
                  .eq('id', user.id);
            }
          } catch (e) {
            debugPrint('Error updating profile tenant_id on setTenant: $e');
          }
        }));
      }
    }
  }

  /// Adopt a tenant that came from the SERVER (e.g. syncing
  /// `profiles.tenant_id` during a profile fetch). This publishes state and
  /// persists prefs but does NOT stamp the explicit-switch window, so a later
  /// sync cannot re-arm the window and block legitimate corrections.
  Future<void> adoptTenant(Tenant? tenant) async {
    state = tenant;
    final prefs = await SharedPreferences.getInstance();
    if (tenant != null) {
      await prefs.setString('selected_tenant_id', tenant.id);
      await prefs.setString('selected_tenant_name', tenant.name);
      await prefs.setString('selected_tenant_type', tenant.type);
    } else {
      await prefs.remove('selected_tenant_id');
      await prefs.remove('selected_tenant_type');
      await prefs.remove('selected_tenant_name');
    }
  }
}

final currentTenantProvider = NotifierProvider<CurrentTenantNotifier, Tenant?>(
  () => CurrentTenantNotifier(),
);

final tenantInitializerProvider = FutureProvider<void>((ref) async {
  final notifier = ref.read(currentTenantProvider.notifier);
  await notifier.loadTenant();
});
