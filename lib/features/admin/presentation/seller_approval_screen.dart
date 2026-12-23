import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:intl/intl.dart';

import 'package:church_on_app/core/widgets/app_feedback.dart';
import 'package:church_on_app/core/widgets/premium_toast.dart';
import 'package:church_on_app/core/widgets/shimmer_loader.dart';

/// Every seller application, newest first, with the applicant's name.
final sellerApplicationsProvider =
    FutureProvider.autoDispose<List<Map<String, dynamic>>>((ref) async {
  final client = Supabase.instance.client;
  final rows = await client
      .from('seller_applications')
      .select('id, user_id, business_name, seller_type, phone, payout_momo_number, '
          'payout_network, notes, status, rejection_reason, terms_version, created_at')
      .order('created_at', ascending: false)
      .limit(100);
  final list = (rows as List).cast<Map<String, dynamic>>();

  final ids = list.map((r) => r['user_id']?.toString()).whereType<String>().toSet().toList();
  final names = <String, String>{};
  if (ids.isNotEmpty) {
    try {
      final profiles = await client.from('profiles').select('id, full_name').inFilter('id', ids);
      for (final p in (profiles as List)) {
        names[p['id'].toString()] = (p['full_name'] ?? '').toString();
      }
    } catch (e) {
      debugPrint('[SellerApproval] profile lookup failed: $e');
    }
  }

  return list
      .map((r) => {...r, 'applicant_name': names[r['user_id']?.toString()] ?? ''})
      .toList();
}, retry: (_, __) => null);

/// COA review of seller verification applications.
class SellerApprovalScreen extends ConsumerStatefulWidget {
  const SellerApprovalScreen({super.key});

  @override
  ConsumerState<SellerApprovalScreen> createState() => _SellerApprovalScreenState();
}

class _SellerApprovalScreenState extends ConsumerState<SellerApprovalScreen> {
  String _filter = 'pending';
  String? _busyId;

  Future<void> _review(Map<String, dynamic> app, {required bool approve}) async {
    String? reason;
    if (!approve) {
      final ctrl = TextEditingController();
      reason = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Reject application'),
          content: TextField(
            controller: ctrl,
            maxLines: 3,
            decoration: const InputDecoration(
              hintText: 'Why? (the applicant is told this)',
              border: OutlineInputBorder(),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('CANCEL')),
            TextButton(
              onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
              child: const Text('REJECT', style: TextStyle(color: Colors.red)),
            ),
          ],
        ),
      );
      ctrl.dispose();
      if (reason == null) return;
    }

    setState(() => _busyId = app['id'].toString());
    try {
      final res = await Supabase.instance.client.rpc(
        'review_seller_application',
        params: {
          'p_application_id': app['id'],
          'p_approve': approve,
          'p_reason': reason,
        },
      );
      final map = res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
      if (map['ok'] != true) {
        throw Exception((map['reason'] ?? 'failed').toString().replaceAll('_', ' '));
      }
      ref.invalidate(sellerApplicationsProvider);
      if (mounted) PremiumToast.showSuccess(context, approve ? 'Seller verified' : 'Application rejected');
    } catch (e) {
      if (mounted) showAppSnackBar(context, 'Review failed: $e', status: AppStatus.error);
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(sellerApplicationsProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Seller Verification', style: TextStyle(fontWeight: FontWeight.bold)),
        actions: [
          IconButton(
            icon: const Icon(LucideIcons.refreshCw),
            onPressed: () => ref.invalidate(sellerApplicationsProvider),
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
              Text('Could not load applications\n$e',
                  textAlign: TextAlign.center, style: const TextStyle(color: Colors.grey)),
              const SizedBox(height: 16),
              ElevatedButton(
                onPressed: () => ref.invalidate(sellerApplicationsProvider),
                child: const Text('RETRY'),
              ),
            ]),
          ),
        ),
        data: (apps) {
          final visible = _filter == 'all'
              ? apps
              : apps.where((a) => (a['status'] ?? 'pending') == _filter).toList();
          final pending = apps.where((a) => a['status'] == 'pending').length;
          return Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
              child: Row(children: [
                for (final f in const ['pending', 'approved', 'rejected', 'all'])
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(f == 'pending' ? 'PENDING ($pending)' : f.toUpperCase(),
                          style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                      selected: _filter == f,
                      onSelected: (_) => setState(() => _filter = f),
                    ),
                  ),
              ]),
            ),
            Expanded(
              child: visible.isEmpty
                  ? Center(
                      child: Text('Nothing here', style: TextStyle(color: Colors.grey.shade600)))
                  : RefreshIndicator(
                      onRefresh: () async => ref.invalidate(sellerApplicationsProvider),
                      child: ListView.builder(
                        padding: const EdgeInsets.all(16),
                        itemCount: visible.length,
                        itemBuilder: (context, i) => _card(visible[i]),
                      ),
                    ),
            ),
          ]);
        },
      ),
    );
  }

  Widget _card(Map<String, dynamic> app) {
    final status = (app['status'] ?? 'pending').toString();
    final busy = _busyId == app['id'].toString();
    final color = status == 'approved'
        ? Colors.green
        : status == 'rejected'
            ? Colors.red
            : Colors.orange;
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.grey.withValues(alpha: 0.2)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(LucideIcons.store, size: 18, color: Theme.of(context).primaryColor),
          const SizedBox(width: 8),
          Expanded(
            child: Text((app['business_name'] ?? 'Seller').toString(),
                style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
                color: color.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(8)),
            child: Text(status.toUpperCase(),
                style: TextStyle(fontSize: 9, fontWeight: FontWeight.bold, color: color)),
          ),
        ]),
        const SizedBox(height: 6),
        Text(
          '${(app['applicant_name'] ?? '').toString().isNotEmpty ? app['applicant_name'] : app['user_id']}'
          ' · ${(app['seller_type'] ?? 'individual').toString().toUpperCase()}'
          ' · ${app['created_at'] == null ? '' : DateFormat.yMMMd().format(DateTime.parse(app['created_at'].toString()).toLocal())}',
          style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
        ),
        if ((app['phone'] ?? '').toString().isNotEmpty)
          _row(LucideIcons.phone, app['phone'].toString()),
        if ((app['payout_momo_number'] ?? '').toString().isNotEmpty)
          _row(LucideIcons.smartphone,
              'Payout: ${app['payout_momo_number']} (${(app['payout_network'] ?? '').toString().toUpperCase()})'),
        if ((app['notes'] ?? '').toString().isNotEmpty) _row(LucideIcons.fileText, app['notes'].toString()),
        if ((app['rejection_reason'] ?? '').toString().isNotEmpty)
          _row(LucideIcons.info, 'Reason: ${app['rejection_reason']}'),
        if (status == 'pending') ...[
          const SizedBox(height: 12),
          Row(children: [
            Expanded(
              child: ElevatedButton.icon(
                onPressed: busy ? null : () => _review(app, approve: true),
                icon: const Icon(LucideIcons.check, size: 16),
                label: const Text('VERIFY'),
                style: ElevatedButton.styleFrom(backgroundColor: Colors.green, foregroundColor: Colors.white),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: busy ? null : () => _review(app, approve: false),
                icon: const Icon(LucideIcons.x, size: 16),
                label: const Text('REJECT'),
                style: OutlinedButton.styleFrom(foregroundColor: Colors.red),
              ),
            ),
          ]),
        ],
      ]),
    );
  }

  Widget _row(IconData icon, String text) => Padding(
        padding: const EdgeInsets.only(top: 3),
        child: Row(children: [
          Icon(icon, size: 13, color: Colors.grey.shade500),
          const SizedBox(width: 8),
          Expanded(
            child: Text(text, style: const TextStyle(fontSize: 12), overflow: TextOverflow.ellipsis),
          ),
        ]),
      );
}
