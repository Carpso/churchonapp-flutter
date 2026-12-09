import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:share_plus/share_plus.dart';
import 'package:church_on_app/core/services/tenant_service.dart';
import 'package:church_on_app/core/widgets/qr_code_with_logo.dart';
import 'package:church_on_app/core/providers/profile_provider.dart';
import 'package:church_on_app/core/widgets/app_error_view.dart';

class MembershipCardScreen extends ConsumerWidget {
  const MembershipCardScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tenant = ref.watch(currentTenantProvider);
    final profileAsync = ref.watch(profileProvider);
    
    return Scaffold(
      backgroundColor: const Color(0xFFFFD700),
      appBar: AppBar(
        title: const Text("Digital ID", style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold)),
        backgroundColor: Colors.transparent,
        elevation: 0,
        foregroundColor: Colors.black,
        actions: [
          IconButton(
            icon: const Icon(LucideIcons.share2, color: Colors.black),
            onPressed: () {
              final profile = profileAsync.value;
              final name = profile?.name ?? 'Believer';
              final memberId = (profile?.membershipId?.trim().isNotEmpty ?? false)
                  ? profile!.membershipId!.trim()
                  : null;
              SharePlus.instance.share(
                ShareParams(
                  text: 'Church On App Digital ID\n\n'
                      'Name: $name\n'
                      'Member ID: ${memberId ?? 'Not assigned yet'}\n'
                      'Church: ${tenant?.name ?? 'Church On App'}\n\n'
                      'Join me on Church On App!',
                ),
              );
            },
          ),
        ],
      ),
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            return SingleChildScrollView(
              physics: const BouncingScrollPhysics(),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: constraints.maxHeight),
                child: profileAsync.when(
                  data: (profile) {
                    final name = profile?.name ?? "Believer";
                    final memberId = (profile?.membershipId?.trim().isNotEmpty ?? false)
                        ? profile!.membershipId!.trim()
                        : null;
                    final memberSince = profile?.createdAt;

                    return Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 30, vertical: 24),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          _buildCard(context, tenant, name, memberId, memberSince),
                          const SizedBox(height: 32),
                          const Text("SHOW THIS QR FOR CHECK-IN", style: TextStyle(fontWeight: FontWeight.bold, letterSpacing: 1.5, fontSize: 12)),
                          const SizedBox(height: 16),
                          Container(
                            padding: const EdgeInsets.all(16),
                            decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(30)),
                            child: memberId != null
                                ? QrCodeWithLogo(
                                    data: memberId,
                                    size: 170,
                                    logoSize: 34,
                                  )
                                : SizedBox(
                                    width: 170,
                                    height: 170,
                                    child: Center(
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          const Icon(LucideIcons.badgeAlert, size: 36, color: Colors.black45),
                                          const SizedBox(height: 10),
                                          const Text(
                                            'Member code not assigned yet',
                                            textAlign: TextAlign.center,
                                            style: TextStyle(color: Colors.black54, fontSize: 12),
                                          ),
                                          const SizedBox(height: 10),
                                          TextButton(
                                            onPressed: () => ref.invalidate(profileProvider),
                                            child: const Text('Refresh'),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                          ),
                          const SizedBox(height: 28),
                          Text(
                            memberId != null
                                ? "This ID identifies you as a verified member of ${tenant?.name ?? 'the church'}."
                                : "Your member code is being assigned. Tap Refresh or reopen this screen if it does not appear.",
                            textAlign: TextAlign.center,
                            style: const TextStyle(fontSize: 12, color: Colors.black54),
                          ),
                        ],
                      ),
                    );
                  },
                  loading: () => const Center(child: CircularProgressIndicator()),
                  error: (e, s) => AppErrorView(error: e),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _buildCard(BuildContext context, Tenant? tenant, String name, String? memberId, DateTime? memberSince) {
    final memberSinceLabel = memberSince != null
        ? DateFormat('MMM yyyy').format(memberSince).toUpperCase()
        : '—';
    final displayMemberId = memberId ?? 'NOT ASSIGNED';
    final verified = memberId != null;
    return Container(
      height: 220,
      width: double.infinity,
      decoration: BoxDecoration(
        color: const Color(0xFF1A1A1A),
        borderRadius: BorderRadius.circular(30),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.3), blurRadius: 20, offset: const Offset(0, 10))],
      ),
      child: Stack(
        children: [
          Positioned(
            right: -50,
            top: -50,
            child: Icon(LucideIcons.flame, size: 200, color: Colors.white.withValues(alpha: 0.05)),
          ),
          Padding(
            padding: const EdgeInsets.all(30),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    CircleAvatar(
                      radius: 20,
                      backgroundColor: const Color(0xFFFFD700),
                      child: Text(tenant != null && tenant.name.isNotEmpty ? tenant.name.substring(0,1) : "K", style: const TextStyle(color: Colors.black, fontWeight: FontWeight.bold)),
                    ),
                    const SizedBox(width: 15),
                    Expanded(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: Alignment.centerLeft,
                        child: Text(
                          tenant?.name ?? "CHURCH",
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                            fontSize: 15,
                          ),
                          maxLines: 1,
                        ),
                      ),
                    ),
                  ],
                ),
                const Spacer(),
                Text(name.toUpperCase(), style: const TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.w900, letterSpacing: 1.2)),
                const SizedBox(height: 5),
                Text("MEMBER ID: $displayMemberId", style: TextStyle(color: const Color(0xFFFFD700).withValues(alpha: 0.8), fontSize: 11, fontWeight: FontWeight.bold)),
                const SizedBox(height: 15),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text("MEMBER SINCE", style: TextStyle(color: Colors.white54, fontSize: 11)),
                        Text(memberSinceLabel, style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold)),
                      ],
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      decoration: BoxDecoration(
                        color: verified ? Colors.green : Colors.orange.shade700,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        verified ? "VERIFIED" : "PENDING",
                        style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

