import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Where a seller's money is sent.
///
/// Every ENTITY has its own number: the person (`profiles`) and the shop
/// (`bookshops`). A church's treasury number is never used for a seller payout -
/// that was the old behaviour and it paid the wrong entity.
class PayoutAccount {
  final String? momoNumber;
  final String? network;
  /// Only meaningful for a bookshop row: whether COA verified the shop.
  final bool? isVerified;

  const PayoutAccount({this.momoNumber, this.network, this.isVerified});

  bool get isConfigured => (momoNumber ?? '').trim().isNotEmpty;

  String get display =>
      isConfigured ? '${momoNumber!.trim()}${network != null ? ' · ${network!.toUpperCase()}' : ''}' : 'Not set';

  PayoutAccount copyWith({String? momoNumber, String? network, bool? isVerified}) =>
      PayoutAccount(
        momoNumber: momoNumber ?? this.momoNumber,
        network: network ?? this.network,
        isVerified: isVerified ?? this.isVerified,
      );
}

/// Reads/writes the per-entity payout number.
///
/// Writes are plain table updates: `profiles_update_own` (self) and the
/// bookshop owner/staff policies already allow them, and a tenant member can
/// only ever change their OWN receiving number.
class PayoutAccountService {
  final SupabaseClient _client;
  PayoutAccountService(this._client);

  Future<PayoutAccount> myPayout() async {
    final user = _client.auth.currentUser ?? _client.auth.currentSession?.user;
    if (user == null) return const PayoutAccount();
    final row = await _client
        .from('profiles')
        .select('payout_momo_number, payout_network')
        .eq('id', user.id)
        .maybeSingle();
    return PayoutAccount(
      momoNumber: row?['payout_momo_number']?.toString(),
      network: row?['payout_network']?.toString(),
    );
  }

  Future<void> saveMyPayout({String? momoNumber, String? network}) async {
    final user = _client.auth.currentUser ?? _client.auth.currentSession?.user;
    if (user == null) throw StateError('Not authenticated');
    final trimmed = (momoNumber ?? '').trim();
    await _client.from('profiles').update({
      'payout_momo_number': trimmed.isEmpty ? null : trimmed,
      'payout_network': trimmed.isEmpty ? null : network,
    }).eq('id', user.id);
  }

  Future<PayoutAccount> bookshopPayout(String tenantId) async {
    final row = await _client
        .from('bookshops')
        .select('payout_momo_number, payout_network, is_verified')
        .eq('tenant_id', tenantId)
        .maybeSingle();
    return PayoutAccount(
      momoNumber: row?['payout_momo_number']?.toString(),
      network: row?['payout_network']?.toString(),
      isVerified: row?['is_verified'] == true,
    );
  }

  Future<void> saveBookshopPayout(
    String tenantId, {
    String? momoNumber,
    String? network,
  }) async {
    final trimmed = (momoNumber ?? '').trim();
    await _client.from('bookshops').update({
      'payout_momo_number': trimmed.isEmpty ? null : trimmed,
      'payout_network': trimmed.isEmpty ? null : network,
    }).eq('tenant_id', tenantId);
  }
}

final payoutAccountServiceProvider = Provider<PayoutAccountService>(
  (ref) => PayoutAccountService(Supabase.instance.client),
);

/// The signed-in person's own payout number.
final myPayoutAccountProvider = FutureProvider<PayoutAccount>(
  (ref) => ref.watch(payoutAccountServiceProvider).myPayout(),
);

/// One bookshop's payout number, keyed by its TENANT id (a plain String, so
/// the family key has value equality).
final bookshopPayoutAccountProvider =
    FutureProvider.family<PayoutAccount, String>(
  (ref, tenantId) => ref.watch(payoutAccountServiceProvider).bookshopPayout(tenantId),
);
