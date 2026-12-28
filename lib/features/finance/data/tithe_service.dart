import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:church_on_app/core/services/code_generator_service.dart';
import 'tithe_models.dart';

class TitheService {
  final SupabaseClient _client;
  final CodeGeneratorService _codeGenerator;
  TitheService(this._client, this._codeGenerator);

  static final RegExp _uuidPattern = RegExp(
      r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$');

  /// Returns the user's tithe card for [tenantId], provisioning one when missing.
  ///
  /// The member code is synced to the canonical profile `membership_id` so the
  /// same real member code is recognized across profile card / tithe card / QR.
  Future<TitheCard?> getTitheCard(String tenantId, String userId) async {
    try {
      final user = _client.auth.currentUser ?? _client.auth.currentSession?.user;
      if (user == null) return null;

      final profile = await _client
          .from('profiles')
          .select('full_name, email, phone_number, membership_id, tenant_id')
          .eq('id', userId)
          .maybeSingle();

      // `tithe_cards.tenant_id` is a uuid. A legacy seed tenant id ('zm_1')
      // made every query fail with a cast error, which was swallowed and shown
      // as "Tithe Card Not Ready" - so fall back to the profile's tenant.
      final effectiveTenantId = _uuidPattern.hasMatch(tenantId)
          ? tenantId
          : (profile?['tenant_id']?.toString() ?? '');
      if (!_uuidPattern.hasMatch(effectiveTenantId)) {
        throw StateError(
            'Your church is not linked to an account yet, so a tithe card cannot be issued.');
      }

      final canonicalMemberId = await _resolveCanonicalMemberId(
        userId: userId,
        tenantId: effectiveTenantId,
        profile: profile,
      );

      final existing = await _client
          .from('tithe_cards')
          .select()
          .eq('tenant_id', effectiveTenantId)
          .eq('user_id', userId)
          .maybeSingle();

      Map<String, dynamic>? card = existing == null
          ? null
          : Map<String, dynamic>.from(existing as Map);

      if (card == null) {
        card = await _provisionCard(
          tenantId: effectiveTenantId,
          userId: userId,
          memberId: canonicalMemberId,
          profile: profile,
        );
      } else if (canonicalMemberId != null &&
          canonicalMemberId.isNotEmpty &&
          card['member_id']?.toString().trim() != canonicalMemberId) {
        // Sync stale/mismatched tithe card code to the real member code.
        try {
          final updated = await _client
              .from('tithe_cards')
              .update({
                'member_id': canonicalMemberId,
                'updated_at': DateTime.now().toIso8601String(),
              })
              .eq('tenant_id', effectiveTenantId)
              .eq('user_id', userId)
              .select()
              .maybeSingle();
          if (updated != null) {
            card = Map<String, dynamic>.from(updated as Map);
          } else {
            card = {...card, 'member_id': canonicalMemberId};
          }
        } catch (e) {
          debugPrint('TitheService: member_id sync failed: $e');
          card = {...?card, 'member_id': canonicalMemberId};
        }
      }

      if (card == null) {
        // Never fall through to a silent `null` - the screen renders that as
        // "Tithe Card Not Ready" with no reason and no way forward.
        throw StateError(
            'Could not issue your tithe card (no card row and provisioning '
            'was refused). Please retry, or contact your church admin.');
      }

      final records = await _client
          .from('tithe_records')
          .select()
          .eq('user_id', userId)
          .eq('tenant_id', effectiveTenantId)
          .order('given_at', ascending: false)
          .limit(10);

      final titheRecords =
          (records as List?)?.map((r) => TitheRecord.fromMap(r)).toList() ?? [];
      return TitheCard.fromMap(card, recentTithes: titheRecords);
    } catch (e) {
      // Do NOT swallow: the screen has a real error state with a retry, and a
      // silent null was indistinguishable from "no card".
      debugPrint('TitheService.getTitheCard error: $e');
      rethrow;
    }
  }

  Future<String?> _resolveCanonicalMemberId({
    required String userId,
    required String tenantId,
    Map<String, dynamic>? profile,
  }) async {
    final fromProfile = profile?['membership_id']?.toString().trim();
    if (fromProfile != null && fromProfile.isNotEmpty) return fromProfile;

    // Fallback: generate and persist a real member code (same format as profile).
    try {
      final country = await _resolveCountry(tenantId);
      final memberId = await _codeGenerator.generateMembershipId(country);
      final updated = await _client
          .from('profiles')
          .update({'membership_id': memberId})
          .eq('id', userId)
          .filter('membership_id', 'is', null)
          .select('membership_id')
          .maybeSingle();
      final resolved = updated?['membership_id']?.toString().trim();
      final finalId = (resolved != null && resolved.isNotEmpty) ? resolved : memberId;
      // If we lost a race, prefer the winner.
      if (resolved == null || resolved.isEmpty) {
        final winner = await _client
            .from('profiles')
            .select('membership_id')
            .eq('id', userId)
            .maybeSingle();
        final winnerId = winner?['membership_id']?.toString().trim();
        if (winnerId != null && winnerId.isNotEmpty) return winnerId;
      }
      try {
        await _codeGenerator.registerCode(
          codeType: 'membership',
          codeValue: finalId,
          countryIso: CodeGeneratorService.countryToISO(country),
          userId: userId,
        );
      } catch (_) {}
      return finalId;
    } catch (e) {
      debugPrint('TitheService: canonical member id generation failed: $e');
      return null;
    }
  }

  Future<String> _resolveCountry(String tenantId) async {
    try {
      final church = await _client
          .from('churches')
          .select('country')
          .eq('tenant_id', tenantId)
          .maybeSingle();
      final country = church?['country']?.toString().trim();
      if (country != null && country.isNotEmpty) return country;
    } catch (_) {}
    try {
      final tenant = await _client
          .from('tenants')
          .select('country')
          .eq('id', tenantId)
          .maybeSingle();
      final country = tenant?['country']?.toString().trim();
      if (country != null && country.isNotEmpty) return country;
    } catch (_) {}
    return 'Zambia';
  }

  Future<Map<String, dynamic>?> _provisionCard({
    required String tenantId,
    required String userId,
    required String? memberId,
    Map<String, dynamic>? profile,
  }) async {
    if (memberId == null || memberId.isEmpty) {
      throw StateError(
          'Your member code could not be resolved, so a tithe card cannot be issued. Please retry.');
    }
    final name = (profile?['full_name']?.toString().trim().isNotEmpty ?? false)
        ? profile!['full_name'].toString().trim()
        : (_client.auth.currentUser?.userMetadata?['full_name']?.toString() ??
            _client.auth.currentUser?.email ??
            'Member');
    final email = profile?['email']?.toString() ?? _client.auth.currentUser?.email;
    final phone = profile?['phone_number']?.toString();

    final payload = <String, dynamic>{
      'tenant_id': tenantId,
      'user_id': userId,
      'member_id': memberId,
      'member_name': name,
      'member_email': email,
      'member_phone': phone,
      'total_tithe_amount': 0,
      'tithe_count': 0,
      'frequency': 'irregular',
      'qr_data': 'coa://tithe/$tenantId/$memberId',
      'updated_at': DateTime.now().toIso8601String(),
    };

    Object? insertError;
    try {
      final created = await _client
          .from('tithe_cards')
          .insert(payload)
          .select()
          .maybeSingle();
      if (created != null) return Map<String, dynamic>.from(created as Map);
    } catch (e) {
      // Race/unique-conflict safe: fetch the row if another path created it.
      insertError = e;
      debugPrint('TitheService: provision insert failed, refetching: $e');
    }

    final existing = await _client
        .from('tithe_cards')
        .select()
        .eq('tenant_id', tenantId)
        .eq('user_id', userId)
        .maybeSingle();
    if (existing != null) return Map<String, dynamic>.from(existing as Map);

    // Surface WHY instead of returning null (the screen showed "Not Ready").
    throw StateError('Could not create your tithe card: $insertError');
  }

  Future<List<TitheRecord>> getTitheHistory(String userId, {int limit = 20}) async {
    final records = await _client
        .from('tithe_records')
        .select()
        .eq('user_id', userId)
        .order('given_at', ascending: false)
        .limit(limit);

    return (records as List).map((r) => TitheRecord.fromMap(r)).toList();
  }

  Future<List<TitheRecord>> getTitheHistoryByTenant(String tenantId, String userId, {int limit = 20}) async {
    final records = await _client
        .from('tithe_records')
        .select()
        .eq('user_id', userId)
        .eq('tenant_id', tenantId)
        .order('given_at', ascending: false)
        .limit(limit);

    return (records as List).map((r) => TitheRecord.fromMap(r)).toList();
  }

  /// Canonical member code for recognition (profile membership id).
  Future<String?> getMemberId(String tenantId, String userId) async {
    final existing = await _client
        .from('tithe_cards')
        .select('member_id')
        .eq('tenant_id', tenantId)
        .eq('user_id', userId)
        .maybeSingle();
    final existingId = existing?['member_id']?.toString().trim();
    if (existingId != null && existingId.isNotEmpty) return existingId;

    final profile = await _client
        .from('profiles')
        .select('membership_id, tenant_id')
        .eq('id', userId)
        .maybeSingle();
    return _resolveCanonicalMemberId(
      userId: userId,
      tenantId: tenantId,
      profile: profile,
    );
  }

  Future<void> giveTithe(double amount, String paymentMethod, {bool isAnonymous = false}) async {
    final user = _client.auth.currentUser ?? _client.auth.currentSession?.user;
    if (user == null) return;

    String? tenantId;
    try {
      final profile = await _client.from('profiles').select('tenant_id').eq('id', user.id).maybeSingle();
      tenantId = profile?['tenant_id']?.toString();
    } catch (_) {}

    await _client.from('tithe_records').insert({
      'user_id': user.id,
      if (tenantId != null) 'tenant_id': tenantId,
      'amount': amount,
      'payment_method': paymentMethod,
      'is_anonymous': isAnonymous,
    });
  }

  Future<List<TitheRecord>> getTitheHistoryFiltered(
    String userId, {
    DateTime? startDate,
    DateTime? endDate,
    double? minAmount,
    double? maxAmount,
  }) async {
    final records = await _client.rpc('get_filtered_tithe_records', params: {
      'p_user_id': userId,
      if (startDate != null) 'p_start_date': startDate.toIso8601String(),
      if (endDate != null) 'p_end_date': endDate.toIso8601String(),
      if (minAmount != null) 'p_min_amount': minAmount,
      if (maxAmount != null) 'p_max_amount': maxAmount,
    });
    return (records as List).map((r) => TitheRecord.fromMap(r)).toList();
  }
}

final titheServiceProvider = Provider<TitheService>((ref) {
  final codeGenerator = ref.watch(codeGeneratorProvider);
  return TitheService(Supabase.instance.client, codeGenerator);
});