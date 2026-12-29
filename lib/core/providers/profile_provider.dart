import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'auth_provider.dart';
import 'package:church_on_app/core/services/tenant_service.dart';
import 'package:church_on_app/core/services/code_generator_service.dart';

class UserProfile {
  final String id;
  final String name;
  final String role;
  final int coins;
  final int streakCount;
  final DateTime? lastReadAt;
  final bool isWorkMode;
  final String? driverStatus;
  final double lat;
  final double lng;
  final double balanceCc;
  final double balanceZmw;
  final String? phoneNumber;
  final String? avatarUrl;
  final String? tenantId;
  final String? organizationId;
  final bool isVerified;
  final String? walletId;
  final String? membershipId;
  final DateTime? dateOfBirth;
  final DateTime? createdAt;

  UserProfile({
    required this.id,
    required this.name,
    this.role = 'member',
    this.coins = 0,
    this.streakCount = 0,
    this.lastReadAt,
    this.isWorkMode = false,
    this.driverStatus,
    this.lat = 0.0,
    this.lng = 0.0,
    this.balanceCc = 0.0,
    this.balanceZmw = 0.0,
    this.phoneNumber,
    this.avatarUrl,
    this.tenantId,
    this.organizationId,
    this.isVerified = false,
    this.walletId,
    this.membershipId,
    this.dateOfBirth,
    this.createdAt,
  });

  /// Parses a `date`/timestamptz column into a local `DateTime`.
  /// `DateTime.parse('2020-05-01')` already yields midnight local, which is
  /// what birthday/age maths expects.
  static DateTime? _parseDate(Object? value) {
    if (value == null) return null;
    final text = value.toString().trim();
    if (text.isEmpty) return null;
    return DateTime.tryParse(text);
  }

  factory UserProfile.fromMap(Map<String, dynamic> map) {
    return UserProfile(
      id: map['id']?.toString() ?? '',
      name:
          (map['full_name'] ?? map['name'] ?? map['displayName'] ?? 'Believer')
              .toString(),
      role: (map['role'] ?? map['user_role'] ?? 'member').toString(),
      coins: int.tryParse(map['coins']?.toString() ?? '0') ?? 0,
      streakCount: int.tryParse(map['streak_count']?.toString() ?? '0') ?? 0,
      lastReadAt: map['last_read_at'] != null
          ? DateTime.tryParse(map['last_read_at'].toString())
          : null,
      isWorkMode: map['is_work_mode'] == true,
      driverStatus: map['driver_status']?.toString(),
      lat: (map['lat'] as num?)?.toDouble() ?? 0.0,
      lng: (map['lng'] as num?)?.toDouble() ?? 0.0,
      balanceCc: (map['balance_cc'] as num?)?.toDouble() ?? 0.0,
      balanceZmw: (map['balance_zmw'] as num?)?.toDouble() ?? 0.0,
      phoneNumber: map['phone_number']?.toString() ?? map['phone']?.toString(),
      avatarUrl: map['avatar_url']?.toString() ?? map['avatar']?.toString(),
      tenantId: map['tenant_id']?.toString(),
      organizationId: map['organization_id']?.toString(),
      isVerified: map['is_verified'] == true,
      walletId: map['wallet_id']?.toString(),
      membershipId: map['membership_id']?.toString(),
      dateOfBirth:
          _parseDate(map['birthday']) ?? _parseDate(map['date_of_birth']),
      createdAt: map['created_at'] != null
          ? DateTime.tryParse(map['created_at'].toString())
          : null,
    );
  }

  // `super_admin` and `employee` are the LEGACY spellings of superadmin and
  // coa_employee (renamed in 20260848). The server's is_platform_staff() still
  // accepts them, so the client must too - otherwise a legacy COA account is
  // treated as a plain member and every staff action (e.g. deleting a social
  // post) disappears from the UI while the database would allow it.
  bool get isSuperadmin => role == 'superadmin' || role == 'super_admin';
  bool get isEmployee =>
      role == 'coa_employee' || role == 'employee' || isSuperadmin;
  bool get isBishopOrHigher =>
      role == 'bishop' ||
      role == 'apostle' ||
      role == 'superadmin' ||
      role == 'coa_employee';
  bool get isPastorOrHigher =>
      isBishopOrHigher ||
      role == 'pastor' ||
      role == 'prophet' ||
      role == 'general_secretary';
  bool get isAdminOrHigher =>
      isPastorOrHigher ||
      role == 'admin' ||
      role == 'leader' ||
      (role.endsWith('_employee') && role != 'coa_employee');
  bool get isTenantAdmin => isAdminOrHigher;
  bool get isLedgerManager =>
      isAdminOrHigher || role == 'usher' || role == 'treasurer';
  bool get isOnboardingOfficer =>
      isSuperadmin || role == 'coa_employee' || role == 'bishop';
  bool get isBishop => role == 'bishop' || role == 'apostle';
  bool get isPastor => role == 'pastor';
  bool get isUsher => role == 'usher';
  bool get isBookshopOwner =>
      role == 'bookshop_owner' || role == 'store_manager' || role == 'vendor';
  bool get isStoreManager =>
      role == 'store_manager' || role == 'bookshop_owner';
  bool get isBookshopStaff => [
    'bookshop_owner',
    'store_manager',
    'assistant',
    'cashier',
  ].contains(role);
  /// Any role that sells through the marketplace / a bookshop. Used to decide
  /// whether to offer the seller surfaces at all - it is NOT verification (see
  /// `verifiedSellerIdsProvider` for that).
  bool get isSeller =>
      isBookshopStaff || role == 'vendor' || role == 'merchant';
  bool get isLeadershipTeam =>
      isAdminOrHigher || role == 'leader' || role == 'department_leader';
  /// Roles the `klips` INSERT policy allows — "Church leaders can create
  /// klips" in `supabase/migrations/20261208_klips_is_audio_and_post_policy.sql`.
  ///
  /// Keep this list in sync with that policy: the UI gate must never hide the
  /// composer from a role the server accepts (that mismatch meant
  /// `worship_leader`, `praise_team_leader`, `treasurer`, `general_treasurer`,
  /// `super_admin` and legacy `employee` accounts could not post at all).
  static const Set<String> _klipPosterRoles = {
    'superadmin',
    'super_admin',
    'coa_employee',
    'employee',
    'pastor',
    'bishop',
    'apostle',
    'prophet',
    'general_secretary',
    'general_treasurer',
    'treasurer',
    'admin',
    'leader',
    'department_leader',
    'worship_leader',
    'praise_team_leader',
  };

  bool get canPostKlips =>
      _klipPosterRoles.contains(role) || isLeadershipTeam || isEmployee;
  bool get isPraiseTeam =>
      role == 'praise_team_leader' ||
      role == 'worship_leader' ||
      role == 'praise_team_member';
  bool get isWorshipLeader =>
      role == 'worship_leader' || role == 'praise_team_leader';
  bool get isExecutiveOffice =>
      isBishop ||
      role == 'general_secretary' ||
      role == 'general_treasurer' ||
      isSuperadmin;
  bool get canWork => role == 'driver' || role == 'rider';
  bool get isBirthdayToday =>
      dateOfBirth != null &&
      dateOfBirth!.month == DateTime.now().month &&
      dateOfBirth!.day == DateTime.now().day;
  int get age =>
      dateOfBirth == null ? 0 : DateTime.now().year - dateOfBirth!.year;
}

class ProfileNotifier extends Notifier<AsyncValue<UserProfile?>> {
  int _fetchSeq = 0;
  UserProfile? _lastProfile;

  @override
  AsyncValue<UserProfile?> build() {
    final auth = ref.watch(authProvider);
    // Watch only the tenant ID. Watching the whole Tenant object meant a
    // pull-to-refresh (which swaps in a fresh Tenant instance with the same
    // id) rebuilt this provider as `loading`, flashing the whole home header.
    ref.watch(currentTenantProvider.select((t) => t?.id));

    final user = auth.user;
    if (user == null) {
      _lastProfile = null;
      return const AsyncValue.data(null);
    }

    _fetchProfile(user.id, user.email);
    // Keep the previously loaded profile visible while re-fetching instead of
    // dropping to a loading state.
    return _lastProfile != null
        ? AsyncValue.data(_lastProfile)
        : const AsyncValue.loading();
  }

  SupabaseClient get _client => Supabase.instance.client;

  /// Explicit column list, deliberately NOT `select()`.
  ///
  /// A star select on `profiles` is fragile in a project that ships ~400
  /// migrations: PostgREST answers HTTP 400 ("column ... not found in the
  /// schema cache") whenever a migration adds a column and the API's schema
  /// cache has not reloaded yet. That surfaced in the console as
  /// `profiles?id=eq... 400` and, because this is the app's own profile fetch,
  /// it broke the header/greeting for the signed-in user.
  ///
  /// Naming the columns makes the read immune to schema-cache lag and to future
  /// column additions.
  ///
  /// `date_of_birth` is deliberately NOT listed: it does not exist on
  /// `profiles` (verified against information_schema). The real column is
  /// `birthday` (date). Naming a column that isn't there is itself a 400, and
  /// that 400 used to take the entire profile fetch down (null profile ->
  /// header greeting + router guards breaking). [UserProfile.fromMap] also
  /// accepts `date_of_birth` defensively for older row shapes.
  ///
  /// Keep in sync with [UserProfile.fromMap].
  static const _profileColumns =
      'id, full_name, role, coins, streak_count, '
      'last_read_at, is_work_mode, driver_status, lat, lng, balance_cc, '
      'balance_zmw, phone_number, avatar_url, tenant_id, organization_id, '
      'is_verified, wallet_id, membership_id, birthday, created_at';

  /// Last-resort column set: only columns that have existed since the first
  /// `profiles` migration. Used when PostgREST reports 42703 (undefined_column)
  /// so a single drifted column can never take the whole profile/header down
  /// for a signed-in user.
  static const _minimalProfileColumns =
      'id, full_name, role, coins, avatar_url, tenant_id, organization_id, '
      'wallet_id, membership_id, is_verified, created_at';

  /// Reads the signed-in user's profile row with a graceful downgrade.
  ///
  /// Some deployments have a `profiles` table that lags the client's column
  /// list (e.g. `42703 column profiles.date_of_birth does not exist`). That
  /// used to make the whole profile read fail with HTTP 400, which in turn
  /// left `profileProvider` null and could bounce the router (profile tab ->
  /// splash/select-church). On 42703 we retry with the minimal column set.
  Future<Map<String, dynamic>?> _selectProfileRow(String userId) async {
    try {
      return await _client
          .from('profiles')
          .select(_profileColumns)
          .eq('id', userId)
          .maybeSingle();
    } on PostgrestException catch (e) {
      final missingColumn =
          e.code == '42703' ||
          e.message.contains('does not exist') ||
          e.message.contains('schema cache');
      if (!missingColumn) rethrow;
      debugPrint(
        'Profile select hit a missing column (${e.message}); '
        'retrying with the minimal column set.',
      );
      return await _client
          .from('profiles')
          .select(_minimalProfileColumns)
          .eq('id', userId)
          .maybeSingle();
    }
  }

  Future<void> _fetchProfile(String userId, String? email) async {
    final seq = ++_fetchSeq;
    try {
      final res = await _selectProfileRow(userId);

      Map<String, dynamic>? profileData;

      final selectedTenant = ref.read(currentTenantProvider);
      if (res == null) {
        // No row visible is NOT proof of a new user: it also happens during a
        // token refresh/expiry (every read is anon, so RLS hides the row). Never
        // write placeholder role/wallet/membership IDs in that state, and keep
        // the last good profile instead.
        if ((_client.auth.currentUser ?? _client.auth.currentSession?.user) == null) {
          throw StateError('profile row unreadable without a session');
        }
        final user = ref.read(authProvider).user;
        final metadata = user?.userMetadata;

        String country = 'Zambia';
        if (selectedTenant != null) {
          try {
            final church = await _client
                .from('churches')
                .select('country')
                .eq('tenant_id', selectedTenant.id)
                .maybeSingle();
            if (church != null && church['country'] != null) {
              country = church['country'].toString();
            }
          } catch (e) {
            debugPrint('Error fetching church country: $e');
          }
        }

        final codeGen = ref.read(codeGeneratorProvider);
        final walletId = await codeGen.generateWalletId(country);
        final membershipId = await codeGen.generateMembershipId(country);

        profileData = {
          'id': userId,
          'full_name':
              metadata?['full_name'] ?? metadata?['name'] ?? 'Believer',
          'role': 'member',
          'coins': 0,
          'is_work_mode': false,
          'avatar_url': metadata?['avatar_url'] ?? metadata?['picture'],
          if (selectedTenant != null) 'tenant_id': selectedTenant.id,
          'wallet_id': walletId,
          'membership_id': membershipId,
        };
        // Insert-only: never overwrite an existing row (role/coins/IDs).
        await _client
            .from('profiles')
            .upsert(profileData, onConflict: 'id', ignoreDuplicates: true);

        final iso = CodeGeneratorService.countryToISO(country);
        await codeGen.registerCode(
          codeType: 'wallet',
          codeValue: walletId,
          countryIso: iso,
          userId: userId,
        );
        await codeGen.registerCode(
          codeType: 'membership',
          codeValue: membershipId,
          countryIso: iso,
          userId: userId,
        );
      } else {
        // Use existing data, but ensure it's modifiable if we need to update it
        profileData = Map<String, dynamic>.from(res);

        // Sync local selected tenant with DB profile
        final dbTenantId = profileData['tenant_id']?.toString();

        if (dbTenantId != null &&
            dbTenantId.isNotEmpty &&
            (selectedTenant == null || selectedTenant.id != dbTenantId)) {
          // NEVER flip an explicit, in-progress selection back to the DB row.
          // A fetch can race a user's tenant switch (or start before the
          // profiles.tenant_id write lands): it reads the OLD tenant, and
          // adopting it here re-wrote the DB, re-triggered this fetch and
          // oscillated church <-> bookshop forever (the router bounced
          // /bookshop <-> / on every flip). While the switch is fresh the
          // LOCAL choice wins; stale restores (loadTenant) never set the
          // flag, so they still adopt the DB tenant.
          final midSwitch =
              selectedTenant != null &&
              ref.read(currentTenantProvider.notifier).isExplicitSwitchFresh;
          if (!midSwitch) {
            try {
              final service = ref.read(tenantServiceProvider);
              final tenant = await service.getTenantById(dbTenantId);
              if (tenant != null) {
                await ref
                    .read(currentTenantProvider.notifier)
                    .adoptTenant(tenant);
              }
            } catch (e) {
              debugPrint('Error syncing tenant from DB profile: $e');
            }
          }
        } else if (selectedTenant != null && dbTenantId != selectedTenant.id) {
          // The profile belongs to NO church while this device has a stored
          // selection. That selection was RESTORED by loadTenant(), not made
          // by this user - writing it into the profile silently dropped a
          // brand-new member into a church they never chose (and hid the
          // "choose your church" step). Only an explicit, in-session choice
          // may be persisted; otherwise the stale restore is cleared.
          final isExplicit =
              ref.read(currentTenantProvider.notifier).isExplicitSwitchFresh;
          if (!isExplicit) {
            await ref.read(currentTenantProvider.notifier).adoptTenant(null);
            profileData['tenant_id'] = null;
          } else {
            try {
              await _client
                  .from('profiles')
                  .update({
                    'tenant_id': selectedTenant.id,
                    'organization_id': selectedTenant.organizationId,
                  })
                  .eq('id', userId);
              profileData['tenant_id'] = selectedTenant.id;
              profileData['organization_id'] = selectedTenant.organizationId;
            } catch (e) {
              debugPrint('Error updating profile tenant_id in sync: $e');
            }
          }
        }

        // DERIVE ROLE FROM role_assignments FOR CURRENT TENANT
        // This ensures a user's role is scoped to their current tenant.
        // If Pastor John switches from Tenant1 to Tenant2, his role is
        // recalculated from Tenant2's role_assignments, not carried over.
        final effectiveTenantId =
            selectedTenant?.id ?? profileData['tenant_id']?.toString();
        // role_assignments.tenant_id is a uuid column — only query it with valid
        // UUIDs, otherwise PostgREST returns 400 and kills the whole profile.
        final isUuidTenant = RegExp(
          r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
        ).hasMatch(effectiveTenantId ?? '');
        // Platform-level roles (superadmin / coa_employee) are global — they
        // must NEVER be overridden or demoted by tenant-scoped role_assignments.
        final isPlatformRole =
            profileData['role'] == 'superadmin' ||
            profileData['role'] == 'super_admin' ||
            profileData['role'] == 'coa_employee' ||
            profileData['role'] == 'employee';
        if (!isPlatformRole &&
            effectiveTenantId != null &&
            effectiveTenantId.isNotEmpty &&
            isUuidTenant) {
          try {
            final assignment = await _client
                .from('role_assignments')
                .select('role_name')
                .eq('user_id', userId)
                .eq('tenant_id', effectiveTenantId)
                .eq('status', 'approved')
                .order('created_at', ascending: false)
                .maybeSingle();

            final assignedRole = assignment?['role_name'] as String?;
            if (assignedRole != null &&
                assignedRole.isNotEmpty &&
                assignedRole != profileData['role']) {
              profileData['role'] = assignedRole;
              try {
                await _client
                    .from('profiles')
                    .update({'role': assignedRole})
                    .eq('id', userId);
              } catch (e) {
                debugPrint('Error syncing role cache: $e');
              }
            } else if (assignedRole == null) {
              // Per-tenant scoping: if no approved role_assignments row for
              // THIS tenant, user is plain member here (even if pastor
              // elsewhere). Platform roles are global and never demoted.
              final currentRole = profileData['role'] as String?;
              if (currentRole != null &&
                  currentRole != 'member' &&
                  currentRole.isNotEmpty) {
                profileData['role'] = 'member';
                // NOTE: we deliberately do NOT write this back to `profiles`.
                // Role changes are guarded server-side ("Only superadmins and
                // employees can change roles"), so this update ALWAYS failed
                // and only spammed the console on every profile load. The
                // per-tenant role is already correct in the local map, and
                // the next role_assignments sync will persist a real change
                // through the audited path.
              } else if (currentRole == null || currentRole.isEmpty) {
                profileData['role'] = 'member';
              }
            }
          } catch (e) {
            debugPrint('Error deriving role from role_assignments: $e');
          }
        } else if (!isPlatformRole &&
            effectiveTenantId != null &&
            effectiveTenantId.isNotEmpty &&
            !isUuidTenant) {
          final currentRole = profileData['role'] as String?;
          if (currentRole != null &&
              currentRole != 'member' &&
              currentRole.isNotEmpty) {
            profileData['role'] = 'member';
            try {
              await _client
                  .from('profiles')
                  .update({'role': 'member'})
                  .eq('id', userId);
            } catch (_) {}
          }
        }
      }

      if (seq == _fetchSeq) {
        Map<String, dynamic> effective = profileData;

        // Self-heal: every member must have a real, stable membership code for
        // recognition (profile card / QR / check-in). Older rows may be null.
        final existingMemberId =
            profileData['membership_id']?.toString().trim() ?? '';
        final sessionUserId = (_client.auth.currentUser ?? _client.auth.currentSession?.user)?.id;
        final canSelfHealMembership =
            sessionUserId != null &&
            sessionUserId == profileData['id']?.toString();
        if (existingMemberId.isEmpty && canSelfHealMembership) {
          try {
            // Re-read to avoid racing another writer (tithe card/service).
            final fresh = await _client
                .from('profiles')
                .select('membership_id')
                .eq('id', profileData['id'])
                .maybeSingle();
            final freshId = fresh?['membership_id']?.toString().trim() ?? '';
            if (freshId.isNotEmpty) {
              effective = {...profileData, 'membership_id': freshId};
            } else {
              final codeGen = CodeGeneratorService(_client);
              final country = await _resolveCountryForCode(profileData);
              final membershipId = await codeGen.generateMembershipId(country);
              // Only write if still null to avoid overwriting a concurrent assignment.
              final updated = await _client
                  .from('profiles')
                  .update({'membership_id': membershipId})
                  .eq('id', profileData['id'])
                  .filter('membership_id', 'is', null)
                  .select('membership_id')
                  .maybeSingle();
              final resolved = updated?['membership_id']?.toString().trim();
              if (resolved != null && resolved.isNotEmpty) {
                try {
                  await codeGen.registerCode(
                    codeType: 'membership',
                    codeValue: resolved,
                    countryIso: CodeGeneratorService.countryToISO(country),
                    userId: profileData['id']?.toString(),
                  );
                } catch (_) {}
                effective = {...profileData, 'membership_id': resolved};
              } else {
                // Another writer won the race; use their value.
                final winner = await _client
                    .from('profiles')
                    .select('membership_id')
                    .eq('id', profileData['id'])
                    .maybeSingle();
                final winnerId = winner?['membership_id']?.toString().trim();
                if (winnerId != null && winnerId.isNotEmpty) {
                  effective = {...profileData, 'membership_id': winnerId};
                }
              }
            }
          } catch (e) {
            debugPrint('ProfileNotifier: membership_id self-heal failed: $e');
          }
        }

        final profile = UserProfile.fromMap(effective);
        _lastProfile = profile;
        state = AsyncValue.data(profile);
      }
    } catch (e, st) {
      debugPrint("ProfileNotifier Error: $e");
      debugPrint("PROFILE FETCH ERROR: $e\n$st");
      if (seq == _fetchSeq && _lastProfile == null) {
        state = AsyncValue.error(e, st);
      }
    }
  }

  Future<String> _resolveCountryForCode(
    Map<String, dynamic> profileData,
  ) async {
    try {
      final tenantId = profileData['tenant_id']?.toString();
      if (tenantId != null && tenantId.isNotEmpty) {
        final tenant = await _client
            .from('tenants')
            .select('country')
            .filter('id::text', 'eq', tenantId)
            .maybeSingle();
        final c = tenant?['country']?.toString().trim();
        if (c != null && c.isNotEmpty) return c;
      }
    } catch (_) {}
    return 'Zambia';
  }

  /// Re-fetch the current profile WITHOUT dropping the value we already have.
  /// Used by home pull-to-refresh so the header never flashes a loading state.
  Future<void> refresh() async {
    final user = ref.read(authProvider).user;
    if (user == null) return;
    await _fetchProfile(user.id, user.email);
  }

  Future<void> updateRole(String userId, String newRole) async {
    final currentUser = ref.read(authProvider).user;
    if (currentUser == null) return;
    final profile = state.value;
    if (profile == null) return;
    if (!profile.isSuperadmin && !profile.isEmployee) {
      throw Exception("Only superadmins and COA employees can change roles");
    }
    await _client.from('profiles').update({'role': newRole}).eq('id', userId);
    ref.invalidateSelf();
  }

  Future<void> toggleWorkMode() async {
    final profile = state.value;
    if (profile == null) return;
    await _client
        .from('profiles')
        .update({'is_work_mode': !profile.isWorkMode})
        .eq('id', profile.id);
    ref.invalidateSelf();
  }

  Future<void> addCoins(int amount) async {
    final profile = state.value;
    if (profile == null) return;
    // Server-owned balance. This was a read-modify-write against a CACHED
    // Riverpod snapshot, so it could double-credit from a stale value and it
    // bypassed the +/-100,000 cap on add_coins entirely. The `coins` column
    // UPDATE grant is now revoked (migration 20261255), so the RPC is also the
    // only path that works.
    try {
      await _client.rpc(
        'add_coins',
        params: {'user_id': profile.id, 'amount': amount},
      );
    } catch (e) {
      debugPrint('ProfileNotifier.addCoins failed: $e');
    }
    ref.invalidateSelf();
  }

  Future<void> updateReadingStreak() async {
    final profile = state.value;
    if (profile == null) return;

    try {
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);

      if (profile.lastReadAt != null) {
        final lastRead = profile.lastReadAt!.toLocal();
        final lastReadDate = DateTime(
          lastRead.year,
          lastRead.month,
          lastRead.day,
        );
        final difference = today.difference(lastReadDate).inDays;

        if (difference == 1) {
          await _client
              .from('profiles')
              .update({
                'streak_count': profile.streakCount + 1,
                'last_read_at': now.toIso8601String(),
              })
              .eq('id', profile.id);
        } else if (difference > 1) {
          await _client
              .from('profiles')
              .update({
                'streak_count': 1,
                'last_read_at': now.toIso8601String(),
              })
              .eq('id', profile.id);
        }
      } else {
        await _client
            .from('profiles')
            .update({'streak_count': 1, 'last_read_at': now.toIso8601String()})
            .eq('id', profile.id);
      }
      ref.invalidateSelf();
    } catch (e) {
      debugPrint("Error updating reading streak: $e");
    }
  }
}

final profileProvider =
    NotifierProvider<ProfileNotifier, AsyncValue<UserProfile?>>(
      ProfileNotifier.new,
    );
