import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/widgets/app_image.dart';
import '../data/community_service.dart';
import 'chat_messenger_screen.dart';

class GroupDetailsScreen extends ConsumerStatefulWidget {
  final Map<String, dynamic> group;

  const GroupDetailsScreen({super.key, required this.group});

  @override
  ConsumerState<GroupDetailsScreen> createState() => _GroupDetailsScreenState();
}

class _GroupDetailsScreenState extends ConsumerState<GroupDetailsScreen> {
  bool _isMember = false;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _checkMembership();
  }

  Future<void> _checkMembership() async {
    final groupId = widget.group['id'] as String? ?? widget.group['groupId'] as String? ?? '';
    if (groupId.isEmpty) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) {
      if (mounted) setState(() => _loading = false);
      return;
    }
    try {
      final service = ref.read(communityServiceProvider);
      final member = await service.isMember(groupId);
      if (mounted) setState(() { _isMember = member; _loading = false; });
    } catch (e) {
      debugPrint('[GroupDetails] membership check failed: $e');
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _toggleMembership() async {
    final groupId = widget.group['id'] as String? ?? widget.group['groupId'] as String? ?? '';
    if (groupId.isEmpty) return;
    final service = ref.read(communityServiceProvider);
    if (_isMember) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Leave "${widget.group['title'] ?? 'Group'}"?'),
          content: const Text('Are you sure you want to leave this group? You will stop receiving messages from it.'),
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
      if (!mounted) return;
      final ok = await service.leaveGroup(groupId);
      if (!mounted) return;
      if (ok) {
        setState(() => _isMember = false);
        // Refresh the member list/count — it was cached and stayed stale
        // after joining or leaving until the screen was reopened.
        ref.invalidate(_groupMembersProvider(groupId));
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('You left the group')),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not leave the group. Please try again.')),
        );
      }
    } else {
      if (!mounted) return;
      final ok = await service.joinGroup(groupId);
      if (!mounted) return;
      if (ok) {
        setState(() => _isMember = true);
        ref.invalidate(_groupMembersProvider(groupId));
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not join the group. Please try again.')),
        );
      }
    }
  }

  void _openChat() {
    final groupId = widget.group['id'] as String? ?? widget.group['groupId'] as String? ?? '';
    Navigator.push(context, MaterialPageRoute(
      builder: (_) => ChatMessengerScreen(
        userName: widget.group['title'] as String? ?? 'Community',
        userAvatar: widget.group['image'] as String? ?? '',
        groupId: groupId,
        isGroup: true,
      ),
    ));
  }

  void _promptJoin() {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Join the group first to open its chat')),
    );
  }

  @override
  Widget build(BuildContext context) {
    final groupId = widget.group['id'] as String? ?? widget.group['groupId'] as String? ?? '';
    final groupTitle = widget.group['title'] as String? ?? 'Community';
    final groupSubtitle = widget.group['subtitle'] as String? ?? '';
    final groupImage = widget.group['image'] as String? ?? '';
    final membersAsync = ref.watch(_groupMembersProvider(groupId));
    // While loading, fall back to the cached count carried on the group row;
    // once resolved, the list is the single source of truth for both places
    // so the header and the list can never disagree.
    final memberCount =
        membersAsync.value?.length ?? (widget.group['count'] as int? ?? 0);

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: CustomScrollView(
        slivers: [
          SliverAppBar(
            expandedHeight: 260,
            pinned: true,
            flexibleSpace: FlexibleSpaceBar(
              background: Stack(
                fit: StackFit.expand,
                children: [
                  AppImage(groupImage, fit: BoxFit.cover),
                  Container(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Colors.transparent, Colors.black.withValues(alpha: 0.7)],
                      ),
                    ),
                  ),
                  Positioned(
                    left: 20,
                    right: 20,
                    bottom: 20,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(groupTitle, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 28)),
                        const SizedBox(height: 6),
                        Row(
                          children: [
                            const Icon(LucideIcons.users, color: Colors.white70, size: 16),
                            const SizedBox(width: 6),
                            Text("$memberCount members", style: const TextStyle(color: Colors.white70, fontSize: 14)),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            leading: IconButton(
              icon: const Icon(Icons.arrow_back, color: Colors.white),
              onPressed: () => Navigator.pop(context),
            ),
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.all(25),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text("About", style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 12),
                  Text(groupSubtitle, style: TextStyle(fontSize: 15, height: 1.5, color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.75))),
                  const SizedBox(height: 30),
                  Row(
                    children: [
                      const Text("Group Members", style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                      const Spacer(),
                      Text("$memberCount total", style: const TextStyle(color: Colors.grey, fontSize: 13)),
                    ],
                  ),
                  const SizedBox(height: 15),
                ],
              ),
            ),
          ),
          _MembersList(groupId: groupId),
          const SliverToBoxAdapter(child: SizedBox(height: 100)),
        ],
      ),
      bottomSheet: Container(
        padding: const EdgeInsets.all(25),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface,
          boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 20, offset: const Offset(0, -5))],
        ),
        child: Row(
          children: [
            if (!_loading)
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _toggleMembership,
                  icon: Icon(_isMember ? LucideIcons.userMinus : LucideIcons.userPlus, size: 18),
                  label: Text(_isMember ? "LEAVE GROUP" : "JOIN GROUP"),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size(double.infinity, 55),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(15)),
                  ),
                ),
              ),
            if (!_loading) const SizedBox(width: 15),
            Expanded(
              child: ElevatedButton.icon(
                onPressed: _isMember ? _openChat : _promptJoin,
                icon: const Icon(LucideIcons.send, size: 18, color: Colors.white),
                label: Text(_isMember ? "OPEN CHAT" : "JOIN TO OPEN CHAT"),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF1A1A1A),
                  foregroundColor: Colors.white,
                  minimumSize: const Size(double.infinity, 55),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(15)),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _MembersList extends ConsumerWidget {
  final String groupId;

  const _MembersList({required this.groupId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final membersAsync = ref.watch(_groupMembersProvider(groupId));

    return membersAsync.when(
      data: (members) {
        if (members.isEmpty) {
          return const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.symmetric(vertical: 30),
              child: Center(child: Text("No members yet", style: TextStyle(color: Colors.grey))),
            ),
          );
        }
        return SliverList(
          delegate: SliverChildBuilderDelegate(
            (context, index) {
              final m = members[index];
              final profile = m['profiles'] as Map<String, dynamic>?;
              final avatarUrl = profile?['avatar_url'] as String? ?? '';
              final name = profile?['full_name'] as String? ?? 'User';
              final role = _formatMemberRole(profile?['role']?.toString());
              return ListTile(
                leading: CircleAvatar(
                  backgroundColor: const Color(0xFF1A1A1A),
                  child: avatarUrl.isNotEmpty
                      ? ClipOval(child: AppImage(avatarUrl, width: 36, height: 36, fit: BoxFit.cover))
                      : Text(
                          name.isNotEmpty ? name[0].toUpperCase() : 'U',
                          style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold),
                        ),
                ),
                title: Text(name, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                subtitle: Text(role, style: TextStyle(color: Colors.grey, fontSize: 12)),
                trailing: IconButton(
                  icon: const Icon(LucideIcons.messageCircle, color: Color(0xFF1A1A1A), size: 18),
                  onPressed: () {
                    Navigator.push(context, MaterialPageRoute(
                      builder: (_) => ChatMessengerScreen(
                        userName: name,
                        userAvatar: avatarUrl,
                        receiverId: m['user_id'] ?? '',
                      ),
                    ));
                  },
                ),
                onTap: () {
                  context.push('/profile-by-id/${m['user_id']}');
                },
              );
            },
            childCount: members.length,
          ),
        );
      },
      loading: () => SliverList(
        delegate: SliverChildBuilderDelegate(
          (_, __) => ListTile(
            leading: CircleAvatar(backgroundColor: Colors.grey[200]),
            title: Container(height: 14, width: 100, decoration: BoxDecoration(color: Colors.grey[200], borderRadius: BorderRadius.circular(4))),
            subtitle: Container(height: 10, width: 80, decoration: BoxDecoration(color: Colors.grey[100], borderRadius: BorderRadius.circular(4))),
          ),
          childCount: 4,
        ),
      ),
      error: (e, _) => SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text("Failed to load members", style: TextStyle(color: Colors.grey)),
                const SizedBox(height: 8),
                TextButton(
                  onPressed: () => ref.invalidate(_groupMembersProvider(groupId)),
                  child: const Text('RETRY'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Humanises a profile role for the member list (`department_leader` →
/// "Department Leader"); unknown/empty roles read "Church Member".
String _formatMemberRole(String? role) {
  final raw = (role ?? '').trim();
  if (raw.isEmpty) return 'Church Member';
  return raw
      .split(RegExp(r'[_\s-]+'))
      .where((w) => w.isNotEmpty)
      .map((w) => w[0].toUpperCase() + w.substring(1).toLowerCase())
      .join(' ');
}

final _groupMembersProvider = FutureProvider.family<List<Map<String, dynamic>>, String>((ref, groupId) async {
  final client = Supabase.instance.client;
  // community_group_members.user_id FKs to auth.users (not profiles.id), so
  // PostgREST cannot embed profiles directly. Fetch memberships, then a
  // separate profiles query, and shape as {user_id, profiles: {...}} to keep
  // the UI unchanged.
  final memberships = List<Map<String, dynamic>>.from(await client
      .from('community_group_members')
      .select('user_id')
      .eq('group_id', groupId)
      // A church group can be larger than 50; the list scrolls.
      .limit(500));
  final userIds = memberships.map((m) => m['user_id']?.toString()).whereType<String>().toSet().toList();
  final profileMap = <String, Map<String, dynamic>>{};
  if (userIds.isNotEmpty) {
    // A failed profile lookup must NOT be swallowed: it would render every
    // member as "User" with no error. Let it surface as the error state.
    final res = await client
        .from('profiles')
        .select('id, full_name, avatar_url, role')
        .inFilter('id', userIds);
    for (final row in (res as List)) {
      profileMap[row['id']?.toString() ?? ''] = Map<String, dynamic>.from(row);
    }
  }
  return memberships.map((m) {
    final uid = m['user_id']?.toString() ?? '';
    return {
      'user_id': uid,
      'profiles': profileMap[uid],
    };
  }).toList();
});
