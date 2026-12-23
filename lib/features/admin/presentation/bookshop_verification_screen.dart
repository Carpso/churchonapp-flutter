import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:church_on_app/core/widgets/app_feedback.dart';
import 'package:church_on_app/core/widgets/premium_toast.dart';
import 'package:church_on_app/core/widgets/shimmer_loader.dart';

/// One row of the verification list: the shop plus its owner's name.
class BookshopVerificationRow {
  final String id;
  final String name;
  final String? ownerId;
  final String? ownerName;
  final String? contact;
  final String? payoutMomo;
  final String? address;
  final bool isVerified;
  final bool isActive;

  const BookshopVerificationRow({
    required this.id,
    required this.name,
    this.ownerId,
    this.ownerName,
    this.contact,
    this.payoutMomo,
    this.address,
    required this.isVerified,
    required this.isActive,
  });
}

/// Every bookshop with its verification state.
///
/// `bookshops.is_verified` is the seller-verification signal the badges and
/// `verified_seller_ids()` read, but until now nothing in the app could set it.
final bookshopsForVerificationProvider =
    FutureProvider<List<BookshopVerificationRow>>((ref) async {
  final client = Supabase.instance.client;
  final rows = await client
      .from('bookshops')
      .select('id, name, owner_id, contact, payout_momo_number, address, is_verified, is_active')
      .order('name', ascending: true);

  final list = (rows as List).cast<Map<String, dynamic>>();
  final ownerIds = list
      .map((r) => r['owner_id']?.toString())
      .whereType<String>()
      .toSet()
      .toList();

  final owners = <String, String>{};
  if (ownerIds.isNotEmpty) {
    try {
      final profiles = await client
          .from('profiles')
          .select('id, full_name')
          .inFilter('id', ownerIds);
      for (final p in (profiles as List)) {
        owners[p['id'].toString()] = (p['full_name'] ?? '').toString();
      }
    } catch (e) {
      debugPrint('[BookshopVerification] owner lookup failed: $e');
    }
  }

  return list.map((r) {
    final ownerId = r['owner_id']?.toString();
    return BookshopVerificationRow(
      id: r['id'].toString(),
      name: (r['name'] ?? 'Unnamed shop').toString(),
      ownerId: ownerId,
      ownerName: ownerId == null ? null : owners[ownerId],
      contact: r['contact']?.toString(),
      payoutMomo: r['payout_momo_number']?.toString(),
      address: r['address']?.toString(),
      isVerified: r['is_verified'] == true,
      isActive: r['is_active'] == true,
    );
  }).toList();
});

/// COA verifies (or un-verifies) a bookshop. The write goes through
/// `set_bookshop_verified` - a staff-checked SECURITY DEFINER RPC - so a shop
/// can never verify itself.
class BookshopVerificationScreen extends ConsumerStatefulWidget {
  const BookshopVerificationScreen({super.key});

  @override
  ConsumerState<BookshopVerificationScreen> createState() => _BookshopVerificationScreenState();
}

class _BookshopVerificationScreenState extends ConsumerState<BookshopVerificationScreen> {
  String _query = '';
  bool _onlyUnverified = false;
  String? _busyId;

  Future<void> _toggle(BookshopVerificationRow shop) async {
    setState(() => _busyId = shop.id);
    try {
      final res = await Supabase.instance.client.rpc(
        'set_bookshop_verified',
        params: {'p_bookshop_id': shop.id, 'p_verified': !shop.isVerified},
      );
      final data = res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
      if (data['ok'] != true) {
        throw Exception((data['reason'] ?? 'unknown_error').toString().replaceAll('_', ' '));
      }
      ref.invalidate(bookshopsForVerificationProvider);
      if (mounted) {
        PremiumToast.showSuccess(
          context,
          shop.isVerified ? 'Verification removed' : '${shop.name} verified',
        );
      }
    } catch (e) {
      if (mounted) {
        showAppSnackBar(context, 'Could not update verification: $e', status: AppStatus.error);
      }
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(bookshopsForVerificationProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Bookshop Verification', style: TextStyle(fontWeight: FontWeight.bold)),
        actions: [
          IconButton(
            icon: const Icon(LucideIcons.refreshCw),
            onPressed: () => ref.invalidate(bookshopsForVerificationProvider),
          ),
        ],
      ),
      body: async.when(
        loading: () => const Padding(
          padding: EdgeInsets.all(20),
          child: Column(children: [
            ShimmerLoader.rectangular(height: 90, width: double.infinity),
            SizedBox(height: 12),
            ShimmerLoader.rectangular(height: 90, width: double.infinity),
          ]),
        ),
        error: (e, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Icon(LucideIcons.wifiOff, size: 44, color: Colors.grey),
              const SizedBox(height: 12),
              Text('Could not load bookshops\n$e', textAlign: TextAlign.center, style: const TextStyle(color: Colors.grey)),
              const SizedBox(height: 16),
              ElevatedButton(
                onPressed: () => ref.invalidate(bookshopsForVerificationProvider),
                child: const Text('RETRY'),
              ),
            ]),
          ),
        ),
        data: (shops) {
          final q = _query.trim().toLowerCase();
          final visible = shops.where((s) {
            if (_onlyUnverified && s.isVerified) return false;
            if (q.isEmpty) return true;
            return s.name.toLowerCase().contains(q) ||
                (s.ownerName ?? '').toLowerCase().contains(q) ||
                (s.contact ?? '').contains(q);
          }).toList();

          return Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: TextField(
                decoration: const InputDecoration(
                  hintText: 'Search shop, owner or contact',
                  prefixIcon: Icon(LucideIcons.search, size: 18),
                  isDense: true,
                ),
                onChanged: (v) => setState(() => _query = v),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
              child: Row(children: [
                FilterChip(
                  label: Text('UNVERIFIED ONLY', style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                  selected: _onlyUnverified,
                  onSelected: (v) => setState(() => _onlyUnverified = v),
                ),
                const Spacer(),
                Text('${shops.where((s) => s.isVerified).length}/${shops.length} verified',
                    style: TextStyle(fontSize: 11, color: Colors.grey.shade600, fontWeight: FontWeight.bold)),
              ]),
            ),
            Expanded(
              child: visible.isEmpty
                  ? Center(child: Text('No bookshops match', style: TextStyle(color: Colors.grey.shade600)))
                  : RefreshIndicator(
                      onRefresh: () async => ref.invalidate(bookshopsForVerificationProvider),
                      child: ListView.builder(
                        padding: const EdgeInsets.all(16),
                        itemCount: visible.length,
                        itemBuilder: (context, i) => _shopCard(visible[i]),
                      ),
                    ),
            ),
          ]);
        },
      ),
    );
  }

  Widget _shopCard(BookshopVerificationRow shop) {
    final busy = _busyId == shop.id;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: shop.isVerified ? Colors.blue.withValues(alpha: 0.4) : Colors.grey.withValues(alpha: 0.2),
        ),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(shop.isVerified ? LucideIcons.badgeCheck : LucideIcons.bookOpen,
              color: shop.isVerified ? Colors.blue : Colors.grey, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(shop.name, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
              Text(
                shop.ownerName?.isNotEmpty == true ? 'Owner: ${shop.ownerName}' : 'No owner linked',
                style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
              ),
            ]),
          ),
          if (!shop.isActive)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(color: Colors.red.shade50, borderRadius: BorderRadius.circular(8)),
              child: const Text('INACTIVE', style: TextStyle(fontSize: 9, fontWeight: FontWeight.bold, color: Colors.red)),
            ),
        ]),
        const SizedBox(height: 10),
        if ((shop.contact ?? '').isNotEmpty)
          _row(LucideIcons.phone, shop.contact!),
        if ((shop.payoutMomo ?? '').isNotEmpty)
          _row(LucideIcons.smartphone, 'Payout: ${shop.payoutMomo}'),
        if ((shop.address ?? '').isNotEmpty)
          _row(LucideIcons.mapPin, shop.address!),
        const SizedBox(height: 12),
        SizedBox(
          width: double.infinity,
          child: shop.isVerified
              ? OutlinedButton.icon(
                  onPressed: busy ? null : () => _toggle(shop),
                  icon: busy
                      ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(LucideIcons.x, size: 16),
                  label: const Text('REMOVE VERIFICATION'),
                  style: OutlinedButton.styleFrom(foregroundColor: Colors.red, side: const BorderSide(color: Colors.red)),
                )
              : ElevatedButton.icon(
                  onPressed: busy ? null : () => _toggle(shop),
                  icon: busy
                      ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                      : const Icon(LucideIcons.check, size: 16),
                  label: const Text('VERIFY BOOKSHOP'),
                  style: ElevatedButton.styleFrom(backgroundColor: Colors.blue, foregroundColor: Colors.white),
                ),
        ),
      ]),
    );
  }

  Widget _row(IconData icon, String text) => Padding(
        padding: const EdgeInsets.only(bottom: 3),
        child: Row(children: [
          Icon(icon, size: 13, color: Colors.grey.shade500),
          const SizedBox(width: 8),
          Expanded(
            child: Text(text, style: const TextStyle(fontSize: 12), overflow: TextOverflow.ellipsis),
          ),
        ]),
      );
}
