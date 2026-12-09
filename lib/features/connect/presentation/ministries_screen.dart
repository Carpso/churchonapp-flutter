import 'package:flutter/material.dart';
import '../../../core/widgets/premium_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:church_on_app/core/services/tenant_service.dart';
import 'package:church_on_app/core/providers/profile_provider.dart';
import 'package:church_on_app/core/widgets/app_image.dart';
import 'package:church_on_app/features/admin/presentation/ministry_management_screen.dart';

final ministriesStreamProvider = StreamProvider<List<Map<String, dynamic>>>((ref) {
  final tenant = ref.watch(currentTenantProvider);
  if (tenant == null) return const Stream.empty();
  final client = Supabase.instance.client;
    return client
      .from('ministries')
      .stream(primaryKey: ['id'])
      .eq('tenant_id', tenant.id)
      .map((data) {
        final list = List<Map<String, dynamic>>.from(data);
        // Realtime streams must NOT use server-side .order() — sort client-side
        // to avoid refresh loops / disappearing content.
        list.sort((a, b) => (a['name']?.toString() ?? '').compareTo(b['name']?.toString() ?? ''));
        return list;
      });
});

final userMinistryMembershipsProvider = FutureProvider.autoDispose((ref) async {
  final profile = ref.watch(profileProvider).value;
  if (profile == null) return <String>[];
  final res = await Supabase.instance.client
      .from('ministry_members')
      .select('ministry_id')
      .eq('profile_id', profile.id);
  return (res as List).map((r) => r['ministry_id'].toString()).toList();
});

final ministryMembersCountProvider = FutureProvider.family.autoDispose<int, String>((ref, ministryId) async {
  final res = await Supabase.instance.client
      .from('ministry_members')
      .select('id')
      .eq('ministry_id', ministryId);
  return (res as List).length;
});

class MinistriesScreen extends ConsumerStatefulWidget {
  /// When [embedded] is true the screen renders body-only (no Scaffold/AppBar)
  /// so it can live inside the Connect tab's Communities view.
  const MinistriesScreen({super.key, this.embedded = false});

  final bool embedded;

  @override
  ConsumerState<MinistriesScreen> createState() => _MinistriesScreenState();
}

class _MinistriesScreenState extends ConsumerState<MinistriesScreen> {
  final _client = Supabase.instance.client;
  late Future<Set<String>> _joinedFuture;

  /// Who may create/edit ministries: platform staff + tenant leadership
  /// (admin, pastor, bishop, APOSTLE, prophet, general secretary, leaders).
  static bool _canManageMinistries(String? role) {
    if (role == null) return false;
    return const {
      'superadmin',
      'super_admin',
      'coa_employee',
      'employee',
      'admin',
      'pastor',
      'assistant_pastor',
      'bishop',
      'apostle',
      'prophet',
      'general_secretary',
      'general_treasurer',
      'leader',
      'department_leader',
    }.contains(role);
  }

  @override
  void initState() {
    super.initState();
    _joinedFuture = _loadJoinedMinistries();
  }

  Future<Set<String>> _loadJoinedMinistries() async {
    final profile = ref.read(profileProvider).value;
    if (profile == null) return <String>{};
    final res = await _client
        .from('ministry_members')
        .select('ministry_id')
        .eq('profile_id', profile.id);
    return (res as List).map((r) => r['ministry_id'].toString()).toSet();
  }

  Future<void> _toggleJoin(Map<String, dynamic> ministry) async {
    final profile = ref.read(profileProvider).value;
    if (profile == null) return;
    final ministryId = ministry['id'].toString();
    final joined = await _joinedFuture;
    if (!mounted) return;
    if (joined.contains(ministryId)) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Leave ${ministry['name'] ?? 'ministry'}?'),
          content: const Text('Are you sure you want to leave this ministry? You will no longer receive ministry updates.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              style: TextButton.styleFrom(foregroundColor: Colors.red),
              child: const Text('Leave'),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
      await _client
          .from('ministry_members')
          .delete()
          .eq('ministry_id', ministryId)
          .eq('profile_id', profile.id);
      setState(() {
        _joinedFuture = _loadJoinedMinistries();
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Left ${ministry['name'] ?? 'ministry'}'), backgroundColor: Colors.orange),
        );
      }
    } else {
      await _client.from('ministry_members').insert({
        'ministry_id': ministryId,
        'profile_id': profile.id,
        'tenant_id': profile.tenantId,
        'role': 'member',
        'joined_at': DateTime.now().toIso8601String(),
      });
      setState(() {
        _joinedFuture = _loadJoinedMinistries();
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Joined ${ministry['name'] ?? 'ministry'}!'), backgroundColor: Colors.green),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final tenant = ref.watch(currentTenantProvider);
    if (tenant == null) {
      return Center(child: Text('Select a church first'));
    }

    final profile = ref.watch(profileProvider).value;
    final isAdmin = _canManageMinistries(profile?.role);

    final body = RefreshIndicator(
      onRefresh: () async {
        ref.invalidate(ministriesStreamProvider);
        setState(() {
          _joinedFuture = _loadJoinedMinistries();
        });
      },
      child: ref.watch(ministriesStreamProvider).when(
        data: (ministries) {
          if (ministries.isEmpty) {
            return _buildEmptyState(context);
          }
          return FutureBuilder<Set<String>>(
            future: _joinedFuture,
            builder: (context, snapshot) {
              final joined = snapshot.data ?? <String>{};
              return ListView.builder(
                padding: EdgeInsets.fromLTRB(20, 10, 20, widget.embedded ? 40 : 100),
                itemCount: ministries.length,
                itemBuilder: (context, index) => _buildMinistryCard(ministries[index], joined, isAdmin),
              );
            },
          );
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => Center(child: Text('Error: $err')),
      ),
    );

    if (widget.embedded) return body;

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        title: const Text('Ministries'),
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        elevation: 0,
        foregroundColor: Colors.black87,
        actions: isAdmin
            ? [
                IconButton(
                  icon: const Icon(LucideIcons.plus),
                  onPressed: () => _navigateToManagement(context),
                ),
              ]
            : null,
      ),
      body: body,
    );
  }

  /// Shows what's INSIDE a ministry: leader, meeting info and the member list.
  /// (Previously tapping a ministry did nothing — you could only see a count.)
  Future<void> _showMinistryDetails(Map<String, dynamic> ministry) async {
    final ministryId = ministry['id'].toString();
    final leaderId = ministry['leader_id'] as String?;

    List<Map<String, dynamic>> members = [];
    String leaderName = 'No leader';
    String? leaderAvatar;

    try {
      final rows = await _client
          .from('ministry_members')
          .select('profile_id')
          .eq('ministry_id', ministryId);
      final ids = (rows as List)
          .map((r) => r['profile_id']?.toString() ?? '')
          .where((s) => s.isNotEmpty)
          .toList();
      if (ids.isNotEmpty) {
        final profs = await _client
            .from('profiles')
            .select('id, full_name, avatar_url, role')
            .inFilter('id', ids);
        members = List<Map<String, dynamic>>.from(profs as List);
      }
      if (leaderId != null && leaderId.isNotEmpty) {
        final leader = await _client
            .from('profiles')
            .select('full_name, avatar_url')
            .eq('id', leaderId)
            .maybeSingle();
        leaderName = leader?['full_name']?.toString() ?? 'No leader';
        leaderAvatar = leader?['avatar_url']?.toString();
      }
    } catch (e) {
      debugPrint('Ministry details load failed: $e');
    }

    if (!mounted) return;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => Container(
        height: MediaQuery.of(ctx).size.height * 0.75,
        decoration: BoxDecoration(
          color: Theme.of(ctx).scaffoldBackgroundColor,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        ),
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Center(
              child: Container(
                height: 5,
                width: 40,
                margin: const EdgeInsets.only(bottom: 14),
                decoration: BoxDecoration(
                  color: Colors.grey.shade300,
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
            ),
            Text(ministry['name']?.toString() ?? 'Ministry',
                style: const TextStyle(
                    fontWeight: FontWeight.w900, fontSize: 18)),
            const SizedBox(height: 6),
            if (ministry['description'] != null &&
                (ministry['description'] as String).isNotEmpty)
              Text(ministry['description'] as String,
                  style: const TextStyle(color: Colors.grey, fontSize: 13)),
            const SizedBox(height: 12),
            Row(
              children: [
                if (leaderAvatar != null && leaderAvatar.isNotEmpty)
                  AppImage(leaderAvatar, width: 20, height: 20,
                      fit: BoxFit.cover, borderRadius: BorderRadius.circular(10))
                else
                  const Icon(LucideIcons.user, size: 16, color: Colors.grey),
                const SizedBox(width: 6),
                Text('Leader: $leaderName',
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
              ],
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                const Icon(LucideIcons.clock, size: 14, color: Colors.grey),
                const SizedBox(width: 6),
                Text(
                  ministry['meeting_day'] != null
                      ? '${ministry['meeting_day']} • ${ministry['meeting_time'] ?? ''}'
                      : 'No meeting schedule set',
                  style: const TextStyle(color: Colors.grey, fontSize: 12),
                ),
              ],
            ),
            const SizedBox(height: 16),
            Text('MEMBERS (${members.length})',
                style: const TextStyle(
                    fontWeight: FontWeight.bold, fontSize: 12, letterSpacing: 1)),
            const SizedBox(height: 8),
            Expanded(
              child: members.isEmpty
                  ? const Center(
                      child: Text('No members yet — be the first to join.',
                          style: TextStyle(color: Colors.grey, fontSize: 13)))
                  : ListView.builder(
                      itemCount: members.length,
                      itemBuilder: (_, i) {
                        final m = members[i];
                        final name = m['full_name']?.toString() ?? 'Member';
                        final avatar = m['avatar_url']?.toString();
                        return ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: CircleAvatar(
                            backgroundColor: Colors.amber.withValues(alpha: 0.2),
                            child: avatar != null && avatar.isNotEmpty
                                ? ClipOval(
                                    child: AppImage(avatar,
                                        width: 40, height: 40, fit: BoxFit.cover))
                                : Text(name.isNotEmpty ? name[0].toUpperCase() : '?'),
                          ),
                          title: Text(name,
                              style: const TextStyle(
                                  fontWeight: FontWeight.bold, fontSize: 14)),
                          subtitle: Text(
                              (m['role'] ?? 'member').toString().replaceAll('_', ' '),
                              style: const TextStyle(fontSize: 11)),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  void _navigateToManagement(BuildContext context) {
    Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const MinistryManagementScreen()),
    );
  }

  Widget _buildMinistryCard(Map<String, dynamic> ministry, Set<String> joined, bool isAdmin) {
    final ministryId = ministry['id'].toString();
    final isJoined = joined.contains(ministryId);
    final isActive = ministry['is_active'] != false;
    final leaderId = ministry['leader_id'] as String?;

    return FutureBuilder<Map<String, dynamic>?>(
      future: leaderId != null
          ? _client.from('profiles').select('full_name,avatar_url').eq('id', leaderId).maybeSingle()
          : Future.value(null),
      builder: (context, leaderSnapshot) {
        final leaderName = leaderSnapshot.data?['full_name']?.toString() ?? 'No leader';
        final leaderAvatar = leaderSnapshot.data?['avatar_url']?.toString();
        return FutureBuilder(
          future: _client.from('ministry_members').select('id').eq('ministry_id', ministryId),
          builder: (context, countSnapshot) {
            final count = (countSnapshot.data as List?)?.length ?? 0;
            final theme = Theme.of(context);
            return PremiumCard(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(14),
              onTap: () => _showMinistryDetails(ministry),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 46,
                        height: 46,
                        decoration: BoxDecoration(
                          color: (isActive ? theme.colorScheme.primary : theme.colorScheme.onSurfaceVariant)
                              .withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Icon(
                          LucideIcons.church,
                          color: isActive ? theme.colorScheme.primary : theme.colorScheme.onSurfaceVariant,
                          size: 22,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              ministry['name']?.toString() ?? 'Unnamed Ministry',
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w800,
                                color: theme.colorScheme.onSurface,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            const SizedBox(height: 3),
                            Row(
                              children: [
                                if (leaderAvatar != null && leaderAvatar.isNotEmpty)
                                  AppImage(
                                    leaderAvatar,
                                    width: 16,
                                    height: 16,
                                    fit: BoxFit.cover,
                                    borderRadius: BorderRadius.circular(8),
                                  )
                                else
                                  Icon(LucideIcons.user, size: 13, color: theme.colorScheme.onSurfaceVariant),
                                const SizedBox(width: 5),
                                Expanded(
                                  child: Text(
                                    leaderName,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: theme.colorScheme.onSurfaceVariant,
                                      fontSize: 11.5,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      if (isAdmin)
                        IconButton(
                          tooltip: 'Manage ministries',
                          visualDensity: VisualDensity.compact,
                          icon: Icon(LucideIcons.settings2, size: 17, color: theme.colorScheme.onSurfaceVariant),
                          onPressed: () => _navigateToManagement(context),
                        ),
                    ],
                  ),
                  if ((ministry['description'] as String?)?.isNotEmpty ?? false) ...[
                    const SizedBox(height: 10),
                    Text(
                      ministry['description'] as String,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                        height: 1.35,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Flexible(
                        child: Wrap(
                          spacing: 6,
                          runSpacing: 6,
                          children: [
                            PremiumPill(
                              label: ministry['meeting_day'] != null
                                  ? '${ministry['meeting_day']} \u00b7 ${ministry['meeting_time'] ?? ''}'
                                  : 'No schedule',
                              icon: LucideIcons.clock,
                              color: theme.colorScheme.primary,
                              dense: true,
                            ),
                            PremiumPill(
                              label: '$count members',
                              icon: LucideIcons.users,
                              color: const Color(0xFF2563EB),
                              dense: true,
                            ),
                            if (isJoined)
                              PremiumPill(
                                label: 'Joined',
                                icon: LucideIcons.checkCircle,
                                color: const Color(0xFF059669),
                                dense: true,
                              ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      SizedBox(
                        height: 34,
                        child: FilledButton(
                          onPressed: () => _toggleJoin(ministry),
                          style: FilledButton.styleFrom(
                            backgroundColor: isJoined
                                ? theme.colorScheme.surfaceContainerHighest
                                : theme.colorScheme.primary,
                            foregroundColor:
                                isJoined ? theme.colorScheme.onSurface : Colors.black,
                            padding: const EdgeInsets.symmetric(horizontal: 14),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                            textStyle:
                                const TextStyle(fontSize: 12, fontWeight: FontWeight.w800),
                          ),
                          child: Text(isJoined ? 'Joined' : 'Join'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    final profile = ref.watch(profileProvider).value;
    final isAdmin = _canManageMinistries(profile?.role);
    return SingleChildScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      child: PremiumCard(
        margin: const EdgeInsets.fromLTRB(20, 16, 20, 0),
        padding: EdgeInsets.zero,
        child: PremiumEmpty(
          icon: LucideIcons.church,
          title: 'No ministries yet',
          subtitle:
              'Ministries organise service teams \u2014 choir, ushering, youth, media. Create one to start building a roster.',
          actionLabel: isAdmin ? 'CREATE MINISTRY' : null,
          onAction: isAdmin ? () => _navigateToManagement(context) : null,
        ),
      ),
    );
  }
}