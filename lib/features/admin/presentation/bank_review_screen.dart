import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// Bank account review (COA team). Tenants submit a bank account on the
/// Payment Accounts screen; the row lands with `bank_status='pending'`.
/// This screen lists every pending bank for churches and bookshops so the
/// COA team can approve or reject it. Every decision is written to
/// `audit_logs`.
class BankReviewScreen extends ConsumerStatefulWidget {
  const BankReviewScreen({super.key});

  @override
  ConsumerState<BankReviewScreen> createState() => _BankReviewScreenState();
}

class _BankReviewScreenState extends ConsumerState<BankReviewScreen> {
  final _client = Supabase.instance.client;
  List<Map<String, dynamic>>? _entries;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadEntries();
  }

  Future<void> _loadEntries() async {
    setState(() {
      _error = null;
      _entries = null;
    });
    try {
      final results = <Map<String, dynamic>>[];
      for (final table in ['churches', 'bookshops']) {
        try {
          final rows = await _client
              .from(table)
              .select(
                  'id, tenant_id, bank_name, bank_account_name, bank_account_number, bank_status, bank_rejection_reason')
              .eq('bank_status', 'pending');
          for (final r in rows) {
            results.add({'table': table, ...(r as Map)});
          }
        } catch (e) {
          // One table may not exist yet (e.g. bookshops before the bank
          // columns migration); never let that hide the other table.
          debugPrint('Bank review query failed for $table: $e');
        }
      }
      if (mounted) setState(() => _entries = results);
    } catch (e) {
      debugPrint('Bank review load failed: $e');
      if (mounted) setState(() => _error = e.toString());
    }
  }

  Future<void> _review(Map entry, String status, String? reason) async {
    try {
      final user = _client.auth.currentUser ??
          _client.auth.currentSession?.user;
      final now = DateTime.now().toIso8601String();
      final entityId = entry['id'].toString();
      final payload = <String, dynamic>{
        'bank_status': status,
        'bank_reviewed_by': user?.id,
        'bank_reviewed_at': now,
        'bank_rejection_reason': (reason != null && reason.isNotEmpty) ? reason : null,
      };
      await _client.from(entry['table']).update(payload).eq('id', entry['id']);

      // Audit trail for the review decision.
      await _client.from('audit_logs').insert({
        'action': status == 'approved' ? 'bank_account_approved' : 'bank_account_rejected',
        'entity_type': entry['table'],
        'entity_id': entityId,
        'user_id': user?.id,
        'details': {
          'entity_id': entityId,
          'table': entry['table'],
          'bank_name': entry['bank_name']?.toString(),
          'status': status,
          if (reason != null && reason.isNotEmpty) 'rejection_reason': reason,
        },
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(status == 'approved' ? 'Bank account approved' : 'Bank account rejected'),
            backgroundColor: Colors.green,
          ),
        );
      }
      _loadEntries();
    } catch (e) {
      debugPrint('Bank review update failed: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to review: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  Future<void> _reject(Map entry) async {
    final confirmed = await showDialog<String>(
      context: context,
      builder: (ctx) {
        final ctrl = TextEditingController();
        return AlertDialog(
          title: const Text('Rejection Reason'),
          content: TextField(
            controller: ctrl,
            maxLines: 3,
            decoration: const InputDecoration(
              hintText: 'Why was this bank account rejected?',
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
        );
      },
    );
    if (confirmed == null || confirmed.isEmpty) return;
    await _review(entry, 'rejected', confirmed);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      backgroundColor: theme.colorScheme.surface,
      appBar: AppBar(
        title: const Text('Bank Account Review'),
        backgroundColor: theme.colorScheme.surface,
        foregroundColor: theme.colorScheme.onSurface,
        elevation: 0,
        actions: [
          IconButton(icon: const Icon(LucideIcons.refreshCw), onPressed: _loadEntries),
        ],
      ),
      body: _buildBody(theme),
    );
  }

  Widget _buildBody(ThemeData theme) {
    if (_error != null) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(LucideIcons.alertTriangle, size: 48, color: theme.colorScheme.error),
            const SizedBox(height: 16),
            const Text('Failed to load bank reviews'),
            const SizedBox(height: 8),
            TextButton(onPressed: _loadEntries, child: const Text('Retry')),
          ],
        ),
      );
    }
    if (_entries == null) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_entries!.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(LucideIcons.checkCircle, size: 56, color: theme.colorScheme.onSurface.withValues(alpha: 0.2)),
            const SizedBox(height: 16),
            const Text('No pending bank accounts'),
            const SizedBox(height: 6),
            const Text('Bank accounts submitted by tenants will appear here for COA approval.', style: TextStyle(color: Colors.grey)),
          ],
        ),
      );
    }
    return RefreshIndicator(
      onRefresh: _loadEntries,
      child: ListView.builder(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(16),
        itemCount: _entries!.length,
        itemBuilder: (context, index) => _buildEntryCard(theme, _entries![index]),
      ),
    );
  }

  Widget _buildEntryCard(ThemeData theme, Map<String, dynamic> entry) {
    final table = entry['table']?.toString() ?? 'churches';
    final id = entry['id']?.toString() ?? '';
    final bankName = entry['bank_name']?.toString() ?? 'Unknown entity';
    final accountName = entry['bank_account_name']?.toString() ?? '';
    final accountNumber = entry['bank_account_number']?.toString() ?? '';
    final rejectionReason = entry['bank_rejection_reason']?.toString() ?? '';
    final entityLabel = table == 'bookshops' ? 'Bookshop' : 'Church';
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.3),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: theme.dividerColor),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(LucideIcons.landmark, color: theme.colorScheme.primary, size: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Text(bankName, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(color: theme.colorScheme.primary.withValues(alpha: 0.15), borderRadius: BorderRadius.circular(20)),
                child: Text('PENDING', style: TextStyle(color: theme.colorScheme.primary, fontSize: 10, fontWeight: FontWeight.bold)),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text('$entityLabel #$id', style: TextStyle(fontSize: 12, color: theme.colorScheme.onSurface.withValues(alpha: 0.6))),
          if (accountName.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text('Account: $accountName', style: TextStyle(fontSize: 13, color: theme.colorScheme.onSurface.withValues(alpha: 0.7))),
          ],
          if (accountNumber.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text('Account number: $accountNumber', style: TextStyle(fontSize: 13, color: theme.colorScheme.onSurface.withValues(alpha: 0.7))),
          ],
          if (rejectionReason.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text('Previous rejection: $rejectionReason', style: TextStyle(fontSize: 12, color: theme.colorScheme.error)),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              OutlinedButton(
                onPressed: () => _review(entry, 'approved', null),
                style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 12), minimumSize: const Size(0, 36)),
                child: const Text('APPROVE', style: TextStyle(fontSize: 12)),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed: () => _reject(entry),
                style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 12), minimumSize: const Size(0, 36)),
                child: const Text('REJECT', style: TextStyle(fontSize: 12, color: Colors.red)),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
