import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:intl/intl.dart';

import 'package:church_on_app/core/widgets/app_feedback.dart';
import 'package:church_on_app/core/widgets/premium_toast.dart';
import 'package:church_on_app/core/widgets/shimmer_loader.dart';

/// One row of the server recycle bin.
class RecycleBinEntry {
  final String id;
  final String sourceTable;
  final String sourceId;
  final String? label;
  final String? reason;
  final String? deletedBy;
  final String? deleterName;
  final DateTime? deletedAt;
  final DateTime? restoredAt;
  final DateTime? purgedAt;

  const RecycleBinEntry({
    required this.id,
    required this.sourceTable,
    required this.sourceId,
    this.label,
    this.reason,
    this.deletedBy,
    this.deleterName,
    this.deletedAt,
    this.restoredAt,
    this.purgedAt,
  });

  bool get isActive => restoredAt == null && purgedAt == null;
  bool get isRestored => restoredAt != null;
  bool get isPurged => purgedAt != null;
}

/// COA-only server recycle bin: everything the COA team deletes is kept here
/// (the full row, server-side) until it is restored or purged.
final recycleBinProvider = FutureProvider.autoDispose<List<RecycleBinEntry>>((ref) async {
  final client = Supabase.instance.client;
  final rows = await client
      .from('content_recycle_bin')
      .select('id, source_table, source_id, label, reason, deleted_by, deleted_at, restored_at, purged_at')
      .order('deleted_at', ascending: false)
      .limit(200);

  final list = (rows as List).cast<Map<String, dynamic>>();
  final ids = list.map((r) => r['deleted_by']?.toString()).whereType<String>().toSet().toList();
  final names = <String, String>{};
  if (ids.isNotEmpty) {
    try {
      final profiles = await client.from('profiles').select('id, full_name').inFilter('id', ids);
      for (final p in (profiles as List)) {
        names[p['id'].toString()] = (p['full_name'] ?? '').toString();
      }
    } catch (e) {
      debugPrint('[RecycleBin] deleter lookup failed: $e');
    }
  }

  return list
      .map((r) => RecycleBinEntry(
            id: r['id'].toString(),
            sourceTable: (r['source_table'] ?? '').toString(),
            sourceId: (r['source_id'] ?? '').toString(),
            label: r['label']?.toString(),
            reason: r['reason']?.toString(),
            deletedBy: r['deleted_by']?.toString(),
            deleterName: names[r['deleted_by']?.toString()],
            deletedAt: DateTime.tryParse(r['deleted_at']?.toString() ?? ''),
            restoredAt: DateTime.tryParse(r['restored_at']?.toString() ?? ''),
            purgedAt: DateTime.tryParse(r['purged_at']?.toString() ?? ''),
          ))
      .toList();
});

/// The COA team's trash can for deleted content. Restores are real re-inserts
/// of the stored row, so a restore brings the record back intact.
class RecycleBinScreen extends ConsumerStatefulWidget {
  const RecycleBinScreen({super.key});

  @override
  ConsumerState<RecycleBinScreen> createState() => _RecycleBinScreenState();
}

class _RecycleBinScreenState extends ConsumerState<RecycleBinScreen> {
  String _filter = 'active';
  String? _busyId;

  Future<void> _act(String id, {required bool restore}) async {
    setState(() => _busyId = id);
    try {
      final res = await Supabase.instance.client.rpc(
        restore ? 'restore_from_bin' : 'purge_from_bin',
        params: {'p_bin_id': id},
      );
      final map = res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
      if (map['ok'] != true) {
        throw Exception((map['reason'] ?? 'failed').toString());
      }
      ref.invalidate(recycleBinProvider);
      if (mounted) {
        PremiumToast.showSuccess(context, restore ? 'Restored' : 'Deleted permanently');
      }
    } catch (e) {
      if (mounted) {
        showAppSnackBar(context, 'Action failed: $e', status: AppStatus.error);
      }
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _emptyBin() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Empty the recycle bin?'),
        content: const Text('Every item will be permanently deleted. This cannot be undone.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('CANCEL')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('EMPTY', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      final n = await Supabase.instance.client.rpc('empty_recycle_bin');
      ref.invalidate(recycleBinProvider);
      if (mounted) {
        PremiumToast.showSuccess(context, 'Emptied ($n items)');
      }
    } catch (e) {
      if (mounted) showAppSnackBar(context, 'Could not empty: $e', status: AppStatus.error);
    }
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(recycleBinProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Recycle Bin', style: TextStyle(fontWeight: FontWeight.bold)),
        actions: [
          IconButton(
            tooltip: 'Empty bin',
            icon: const Icon(LucideIcons.trash2),
            onPressed: _emptyBin,
          ),
          IconButton(
            icon: const Icon(LucideIcons.refreshCw),
            onPressed: () => ref.invalidate(recycleBinProvider),
          ),
        ],
      ),
      body: async.when(
        loading: () => const Padding(
          padding: EdgeInsets.all(20),
          child: Column(children: [
            ShimmerLoader.rectangular(height: 70, width: double.infinity),
            SizedBox(height: 10),
            ShimmerLoader.rectangular(height: 70, width: double.infinity),
          ]),
        ),
        error: (e, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Icon(LucideIcons.wifiOff, size: 40, color: Colors.grey),
              const SizedBox(height: 10),
              Text('Could not load the recycle bin\n$e', textAlign: TextAlign.center, style: const TextStyle(color: Colors.grey)),
              const SizedBox(height: 14),
              ElevatedButton(
                onPressed: () => ref.invalidate(recycleBinProvider),
                child: const Text('RETRY'),
              ),
            ]),
          ),
        ),
        data: (entries) {
          final visible = entries.where((e) {
            switch (_filter) {
              case 'restored':
                return e.isRestored;
              case 'purged':
                return e.isPurged;
              case 'all':
                return true;
              default:
                return e.isActive;
            }
          }).toList();

          return Column(
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                child: Row(
                  children: [
                    for (final f in const ['active', 'restored', 'purged', 'all'])
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: ChoiceChip(
                          label: Text(f.toUpperCase(), style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold)),
                          selected: _filter == f,
                          onSelected: (_) => setState(() => _filter = f),
                        ),
                      ),
                  ],
                ),
              ),
              Expanded(
                child: visible.isEmpty
                    ? Center(
                        child: Text(
                          _filter == 'active' ? 'The recycle bin is empty' : 'Nothing here',
                          style: TextStyle(color: Colors.grey.shade600),
                        ),
                      )
                    : RefreshIndicator(
                        onRefresh: () async => ref.invalidate(recycleBinProvider),
                        child: ListView.builder(
                          padding: const EdgeInsets.all(16),
                          itemCount: visible.length,
                          itemBuilder: (context, i) => _entryCard(visible[i]),
                        ),
                      ),
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _entryCard(RecycleBinEntry entry) {
    final busy = _busyId == entry.id;
    final theme = Theme.of(context);
    final statusColor = entry.isRestored
        ? Colors.green
        : entry.isPurged
            ? Colors.red
            : Colors.orange;
    final status = entry.isRestored ? 'RESTORED' : entry.isPurged ? 'DELETED' : 'IN BIN';
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.grey.withValues(alpha: 0.2)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(LucideIcons.archive, size: 18, color: theme.primaryColor),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  entry.label ?? entry.sourceId,
                  style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(status,
                    style: TextStyle(fontSize: 9, fontWeight: FontWeight.bold, color: statusColor)),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '${entry.sourceTable} · ${entry.deletedAt == null ? '' : DateFormat.yMMMd().add_jm().format(entry.deletedAt!.toLocal())}'
            '${(entry.deleterName ?? '').isNotEmpty ? ' · by ${entry.deleterName}' : ''}',
            style: TextStyle(fontSize: 11, color: Colors.grey.shade600),
          ),
          if ((entry.reason ?? '').isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text('Reason: ${entry.reason}',
                  style: TextStyle(fontSize: 11, color: Colors.grey.shade600)),
            ),
          if (entry.isActive) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: busy ? null : () => _act(entry.id, restore: true),
                    icon: const Icon(LucideIcons.rotateCcw, size: 15),
                    label: const Text('RESTORE', style: TextStyle(fontSize: 11)),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: busy ? null : () => _act(entry.id, restore: false),
                    icon: const Icon(LucideIcons.trash2, size: 15),
                    label: const Text('DELETE FOREVER', style: TextStyle(fontSize: 11)),
                    style: OutlinedButton.styleFrom(foregroundColor: Colors.red),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
