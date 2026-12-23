import 'package:church_on_app/core/services/supabase_service.dart';
import 'package:church_on_app/features/events/data/event_service.dart' show AuthRequiredException;
import 'package:flutter_riverpod/flutter_riverpod.dart';

class WriterApplication {
  final String id;
  final String userId;
  final String fullName;
  final String? email;
  final String? phone;
  final String? reason;
  final String? writingSamplesUrl;
  final String status;
  final String? reviewedBy;
  final DateTime? reviewedAt;
  final String? rejectionReason;
  final DateTime createdAt;

  WriterApplication({
    required this.id,
    required this.userId,
    required this.fullName,
    this.email,
    this.phone,
    this.reason,
    this.writingSamplesUrl,
    this.status = 'pending',
    this.reviewedBy,
    this.reviewedAt,
    this.rejectionReason,
    required this.createdAt,
  });

  factory WriterApplication.fromMap(Map<String, dynamic> map) {
    return WriterApplication(
      id: map['id'] as String,
      userId: map['user_id'] as String,
      fullName: map['full_name'] as String,
      email: map['email'] as String?,
      phone: map['phone'] as String?,
      reason: map['reason'] as String?,
      writingSamplesUrl: map['writing_samples_url'] as String?,
      status: map['status'] as String? ?? 'pending',
      reviewedBy: map['reviewed_by'] as String?,
      reviewedAt: map['reviewed_at'] != null ? DateTime.parse(map['reviewed_at'] as String) : null,
      rejectionReason: map['rejection_reason'] as String?,
      createdAt: DateTime.parse(map['created_at'] as String),
    );
  }
}

class WriterApprovalService {
  final SupabaseService _supabase;

  WriterApprovalService(this._supabase);

  Future<List<WriterApplication>> getPendingApplications() async {
    final result = await _supabase.client
        .from('writer_applications')
        .select('id, user_id, full_name, email, phone, reason, writing_samples_url, status, reviewed_by, reviewed_at, rejection_reason, created_at')
        .eq('status', 'pending')
        .order('created_at', ascending: false);
    return (result as List).map((e) => WriterApplication.fromMap(e)).toList();
  }

  Future<WriterApplication?> getMyApplication() async {
    final user = _supabase.client.auth.currentUser;
    if (user == null) throw Exception("Not authenticated");
    final userId = user.id;
    final result = await _supabase.client
        .from('writer_applications')
        .select('id, user_id, full_name, email, phone, reason, writing_samples_url, status, reviewed_by, reviewed_at, rejection_reason, created_at')
        .eq('user_id', userId)
        .maybeSingle();
    if (result == null) return null;
    return WriterApplication.fromMap(result);
  }

  Future<void> applyAsWriter({
    required String fullName,
    String? email,
    String? phone,
    String? reason,
    String? writingSamplesUrl,
    int? termsVersion,
  }) async {
    final user = _supabase.client.auth.currentUser;
    if (user == null) throw AuthRequiredException('Sign in to apply');
    final userId = user.id;
    await _supabase.client.from('writer_applications').insert({
      'user_id': userId,
      'full_name': fullName,
      'email': email,
      'phone': phone,
      'reason': reason,
      'writing_samples_url': writingSamplesUrl,
      // Which version of the terms the applicant actually agreed to.
      'terms_version': termsVersion,
      'terms_accepted_at': DateTime.now().toUtc().toIso8601String(),
    });
  }

  Future<void> approveApplication(String applicationId) async {
    final user = _supabase.client.auth.currentUser;
    if (user == null) throw Exception("Not authenticated");
    final adminId = user.id;

    // The approval is the WHOLE verification: writer status is derived from
    // `writer_applications.status = 'approved'` (see `verifiedWriterIdsProvider`
    // and the `verified_writer_ids()` RPC). Never write `profiles.role` here -
    // that used to turn a seller (vendor/merchant/bookshop_owner) into a
    // 'writer' and take their seller dashboard away. The DB trigger
    // `notify_writer_approved()` had the same bug and is fixed too.
    await _supabase.client.from('writer_applications').update({
      'status': 'approved',
      'reviewed_by': adminId,
      'reviewed_at': DateTime.now().toUtc().toIso8601String(),
    }).eq('id', applicationId);
  }

  Future<void> rejectApplication(String applicationId, {String? reason}) async {
    final user = _supabase.client.auth.currentUser;
    if (user == null) throw Exception("Not authenticated");
    final userId = user.id;
    await _supabase.client.from('writer_applications').update({
      'status': 'rejected',
      'reviewed_by': userId,
      'reviewed_at': DateTime.now().toUtc().toIso8601String(),
      'rejection_reason': reason,
    }).eq('id', applicationId);
  }
}

final writerApprovalServiceProvider = Provider<WriterApprovalService>((ref) {
  final supabase = ref.read(supabaseServiceProvider);
  return WriterApprovalService(supabase);
});

final pendingWriterApplicationsProvider = FutureProvider<List<WriterApplication>>((ref) async {
  return ref.read(writerApprovalServiceProvider).getPendingApplications();
});

/// True when the signed-in user is a VERIFIED writer, i.e. their own
/// `writer_applications.status = 'approved'`. Reuses the existing writer
/// approval flow — no separate verification mechanism.
final isVerifiedWriterProvider = FutureProvider<bool>((ref) async {
  // ONE request: derive from the application provider instead of fetching the
  // same row again (two independent fetches flashed different states).
  try {
    final app = await ref.watch(myWriterApplicationProvider.future);
    return app?.status == 'approved';
  } catch (_) {
    return false;
  }
}, retry: (_, __) => null);

/// The signed-in user's own writer application (null when they never applied).
/// Lets the UI hide "Apply as Writer" while one is pending instead of inviting
/// a duplicate application.
final myWriterApplicationProvider = FutureProvider<WriterApplication?>((ref) async {
  try {
    return await ref.read(writerApprovalServiceProvider).getMyApplication();
  } catch (_) {
    return null;
  }
});

/// user_ids of every approved writer, used to badge their marketplace
/// listings. Calls the `verified_writer_ids()` RPC which returns ONLY user_ids
/// (raw writer rows are owner/admin-only under RLS, so no PII is exposed).
final verifiedWriterIdsProvider = FutureProvider<Set<String>>((ref) async {
  try {
    final client = ref.read(supabaseServiceProvider).client;
    final rows = await client.rpc('verified_writer_ids');
    return (rows as List)
        .map((r) => (r is Map ? r['user_id'] : r)?.toString() ?? '')
        .where((e) => e.isNotEmpty)
        .toSet();
  } catch (_) {
    return <String>{};
  }
});

/// user_ids of every VERIFIED SELLER (verified identity + a seller role or
/// listings, or the owner of a verified bookshop). Distinct from writers: a
/// writer badge on a seller's listing is exactly the misplacement this fixes.
final verifiedSellerIdsProvider = FutureProvider<Set<String>>((ref) async {
  try {
    final client = ref.read(supabaseServiceProvider).client;
    final rows = await client.rpc('verified_seller_ids');
    return (rows as List)
        .map((r) => (r is Map ? r['user_id'] : r)?.toString() ?? '')
        .where((e) => e.isNotEmpty)
        .toSet();
  } catch (_) {
    return <String>{};
  }
});
