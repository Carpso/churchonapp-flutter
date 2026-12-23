import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:church_on_app/core/widgets/shimmer_loader.dart';
import 'package:church_on_app/core/widgets/premium_toast.dart';
import 'package:church_on_app/core/widgets/app_image.dart';

class CarpsoDriverApprovalScreen extends ConsumerStatefulWidget {
  const CarpsoDriverApprovalScreen({super.key});

  @override
  ConsumerState<CarpsoDriverApprovalScreen> createState() => _CarpsoDriverApprovalScreenState();
}

class _CarpsoDriverApprovalScreenState extends ConsumerState<CarpsoDriverApprovalScreen> {
  List<Map<String, dynamic>> _applications = [];
  bool _isLoading = true;
  String? _busyId;
  String _filter = 'pending';

  static const String _columns =
      'id, user_id, tenant_id, full_name, phone, email, vehicle_type, '
      'vehicle_make_model, vehicle_color, license_plate, vehicle_photo_url, '
      'drivers_license_url, national_id_url, payout_operator, payout_number, '
      'requested_role, status, rejection_reason, created_at';

  @override
  void initState() {
    super.initState();
    _fetchApplications();
  }

  Future<void> _fetchApplications() async {
    setState(() => _isLoading = true);
    try {
      final supabase = Supabase.instance.client;
      final data = await supabase
          .from('driver_applications')
          .select(_columns)
          .order('created_at', ascending: false);
      final rows = (data as List).cast<Map<String, dynamic>>();

      final userIds = rows
          .map((r) => r['user_id']?.toString())
          .whereType<String>()
          .where((id) => id.isNotEmpty)
          .toSet()
          .toList();
      Map<String, Map<String, dynamic>> profiles = {};
      if (userIds.isNotEmpty) {
        try {
          final res = await supabase
              .from('profiles')
              .select('id, full_name, phone_number')
              .inFilter('id', userIds);
          profiles = {
            for (final p in (res as List).cast<Map<String, dynamic>>())
              p['id'].toString(): p,
          };
        } catch (e) {
          debugPrint('Driver approvals: profiles fetch error: $e');
        }
      }
      for (final r in rows) {
        final uid = r['user_id']?.toString();
        if (uid != null) r['profiles'] = profiles[uid];
      }
      _applications = rows;
    } catch (e) {
      debugPrint('Failed to fetch driver applications: $e');
    }
    if (mounted) setState(() => _isLoading = false);
  }

  /// One server-side decision: the RPC writes the application status, the
  /// ride registration, the role (only when it would not demote leadership)
  /// and the applicant's notification in ONE transaction.
  Future<void> _approveDriver(Map<String, dynamic> app) async {
    setState(() => _busyId = app['id']?.toString());
    try {
      final res = await Supabase.instance.client.rpc(
        'review_driver_application',
        params: {'p_application_id': app['id'], 'p_approve': true},
      );
      final data = res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
      if (data['ok'] != true) {
        final reason = data['reason']?.toString() ?? 'unknown_error';
        throw Exception(reason == 'already_reviewed'
            ? 'This application was already reviewed.'
            : reason.replaceAll('_', ' '));
      }
      if (mounted) {
        PremiumToast.showSuccess(
            context, '${(data['requested_role'] ?? 'driver').toString().toUpperCase()} approved');
        await _fetchApplications();
      }
    } catch (e) {
      debugPrint('Failed to approve driver: $e');
      if (mounted) PremiumToast.showError(context, 'Failed to approve: $e');
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  Future<void> _rejectDriver(Map<String, dynamic> app) async {
    final ctrl = TextEditingController();
    final reason = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Reject Application'),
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
    if (reason == null) return;

    setState(() => _busyId = app['id']?.toString());
    try {
      final res = await Supabase.instance.client.rpc(
        'review_driver_application',
        params: {
          'p_application_id': app['id'],
          'p_approve': false,
          'p_reason': reason,
        },
      );
      final data = res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
      if (data['ok'] != true) {
        throw Exception((data['reason'] ?? 'unknown_error').toString().replaceAll('_', ' '));
      }
      if (mounted) {
        PremiumToast.showSuccess(context, 'Application rejected');
        await _fetchApplications();
      }
    } catch (e) {
      debugPrint('Failed to reject driver: $e');
      if (mounted) PremiumToast.showError(context, 'Failed to reject: $e');
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final visible = _filter == 'all'
        ? _applications
        : _applications
            .where((a) => (a['status'] ?? 'pending').toString() == _filter)
            .toList();
    final pendingCount = _applications
        .where((a) => (a['status'] ?? 'pending').toString() == 'pending')
        .length;
    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        title: const Text("Carpso Driver Applications", style: TextStyle(fontWeight: FontWeight.bold)),
      ),
      body: _isLoading
          ? const Center(child: ListSkeleton())
          : Column(
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  child: Row(
                    children: [
                      for (final f in const ['pending', 'approved', 'rejected', 'all'])
                        Padding(
                          padding: const EdgeInsets.only(right: 8),
                          child: ChoiceChip(
                            label: Text(
                              f == 'pending' ? 'PENDING ($pendingCount)' : f.toUpperCase(),
                              style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                            ),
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
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(LucideIcons.car, size: 80, color: Colors.grey.shade300),
                      const SizedBox(height: 20),
                      Text(
                        _filter == 'pending' ? "No pending driver applications" : "Nothing here",
                        style: TextStyle(color: Colors.grey.shade600, fontSize: 16),
                      ),
                    ],
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _fetchApplications,
                  child: ListView.builder(
                    padding: const EdgeInsets.all(16),
                    itemCount: visible.length,
                    itemBuilder: (context, index) {
                      final app = visible[index];
                      final status = app['status'] as String? ?? 'pending';
                      final profile = app['profiles'] as Map<String, dynamic>?;
                      final name = profile?['full_name'] ?? app['full_name'] ?? 'Unknown';
                      final phone = profile?['phone_number'] ?? app['phone'] ?? '';
                      return Card(
                        margin: const EdgeInsets.only(bottom: 12),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
                        elevation: 0,
                        color: Colors.white,
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  CircleAvatar(
                                    backgroundColor: theme.primaryColor.withValues(alpha: 0.1),
                                    child: Icon(LucideIcons.user, color: theme.primaryColor),
                                  ),
                                  const SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(name, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
                                        if (phone.isNotEmpty)
                                          Text(phone, style: TextStyle(color: Colors.grey.shade600, fontSize: 12)),
                                      ],
                                    ),
                                  ),
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                                    decoration: BoxDecoration(
                                      color: status == 'approved'
                                          ? Colors.green.shade50
                                          : status == 'rejected'
                                              ? Colors.red.shade50
                                              : Colors.orange.shade50,
                                      borderRadius: BorderRadius.circular(20),
                                    ),
                                    child: Text(
                                      status.toUpperCase(),
                                      style: TextStyle(
                                        color: status == 'approved'
                                            ? Colors.green
                                            : status == 'rejected'
                                                ? Colors.red
                                                : Colors.orange,
                                        fontSize: 11,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 12),
                              if (app['vehicle_type'] != null && app['vehicle_type'].toString().isNotEmpty)
                                _infoRow(LucideIcons.truck, 'Vehicle Type', app['vehicle_type']),
                              if (app['vehicle_make_model'] != null && app['vehicle_make_model'].toString().isNotEmpty)
                                _infoRow(LucideIcons.settings, 'Make/Model', app['vehicle_make_model']),
                              if (app['license_plate'] != null && app['license_plate'].toString().isNotEmpty)
                                _infoRow(LucideIcons.hash, 'License Plate', app['license_plate']),
                              if (app['vehicle_color'] != null && app['vehicle_color'].toString().isNotEmpty)
                                _infoRow(LucideIcons.palette, 'Color', app['vehicle_color']),
                              _infoRow(
                                LucideIcons.badge,
                                'Applying as',
                                (app['requested_role'] ?? 'driver').toString().toUpperCase(),
                              ),
                              if ((app['payout_number'] ?? '').toString().isNotEmpty)
                                _infoRow(
                                  LucideIcons.smartphone,
                                  'Payout',
                                  '${app['payout_number']} (${(app['payout_operator'] ?? '').toString().toUpperCase()})',
                                ),
                              if (status == 'rejected' && (app['rejection_reason'] ?? '').toString().isNotEmpty)
                                _infoRow(LucideIcons.info, 'Reason', app['rejection_reason']),
                              const SizedBox(height: 8),
                              Row(
                                children: [
                                  if (app['vehicle_photo_url'] != null)
                                    Expanded(
                                      child: GestureDetector(
                                        onTap: () => _showImage(context, app['vehicle_photo_url'], 'Vehicle Photo'),
                                        child: AppImage(app['vehicle_photo_url'], height: 80, fit: BoxFit.cover, borderRadius: BorderRadius.circular(8)),
                                      ),
                                    ),
                                  if (app['vehicle_photo_url'] != null && app['drivers_license_url'] != null)
                                    const SizedBox(width: 8),
                                  if (app['drivers_license_url'] != null)
                                    Expanded(
                                      child: GestureDetector(
                                        onTap: () => _showImage(context, app['drivers_license_url'], "Driver's License"),
                                        child: AppImage(app['drivers_license_url'], height: 80, fit: BoxFit.cover, borderRadius: BorderRadius.circular(8)),
                                      ),
                                    ),
                                  if (app['national_id_url'] != null) ...[
                                    if (app['vehicle_photo_url'] != null || app['drivers_license_url'] != null)
                                      const SizedBox(width: 8),
                                    Expanded(
                                      child: GestureDetector(
                                        onTap: () => _showImage(context, app['national_id_url'], 'National ID'),
                                        child: AppImage(app['national_id_url'], height: 80, fit: BoxFit.cover, borderRadius: BorderRadius.circular(8)),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                              if (status == 'pending') ...[
                                const SizedBox(height: 16),
                                Row(
                                  children: [
                                    Expanded(
                                      child: ElevatedButton.icon(
                                        onPressed: _busyId == null ? () => _approveDriver(app) : null,
                                        icon: _busyId == app['id']
                                            ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                                            : const Icon(LucideIcons.check, size: 16),
                                        label: const Text("APPROVE"),
                                        style: ElevatedButton.styleFrom(
                                          backgroundColor: Colors.green,
                                          foregroundColor: Colors.white,
                                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: OutlinedButton.icon(
                                        onPressed: _busyId == null ? () => _rejectDriver(app) : null,
                                        icon: const Icon(LucideIcons.x, size: 16),
                                        label: const Text("REJECT"),
                                        style: OutlinedButton.styleFrom(
                                          foregroundColor: Colors.red,
                                          side: const BorderSide(color: Colors.red),
                                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
                ),
              ],
            ),
    );
  }

  Widget _infoRow(IconData icon, String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        children: [
          Icon(icon, size: 14, color: Colors.grey.shade500),
          const SizedBox(width: 8),
          Text("$label: ", style: TextStyle(color: Colors.grey.shade500, fontSize: 12)),
          Text(value, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500)),
        ],
      ),
    );
  }

  void _showImage(BuildContext context, String url, String title) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: AppImage(url),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text("CLOSE")),
        ],
      ),
    );
  }
}
