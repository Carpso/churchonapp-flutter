import 'package:flutter/material.dart';
import '../../../core/widgets/premium_ui.dart';
import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:church_on_app/core/widgets/app_feedback.dart';
import 'package:church_on_app/core/widgets/app_image.dart';
import 'package:church_on_app/core/providers/profile_provider.dart';
import '../data/chat_service.dart';
import '../data/community_service.dart';
import '../data/presence_service.dart';
import 'chat_messenger_screen.dart';
import 'group_details_screen.dart';
import 'community_forms.dart';
import '../../../core/widgets/shimmer_loader.dart';

class CommunitiesScreen extends ConsumerStatefulWidget {
  const CommunitiesScreen({super.key});

  @override
  ConsumerState<CommunitiesScreen> createState() => _CommunitiesScreenState();
}

class _CommunitiesScreenState extends ConsumerState<CommunitiesScreen> {
  List<Map<String, dynamic>> _churchMembers = [];
  bool _loadingMembers = true;
  /// Total members of the church (the list above is capped for the DM rail).
  int _churchMemberTotal = 0;
  Set<String> _onlineIds = {};
  StreamSubscription<Set<String>>? _presenceSub;

  @override
  void initState() {
    super.initState();
    ref.read(presenceServiceProvider).startHeartbeat();
    _loadMembers();
  }

  @override
  void dispose() {
    _presenceSub?.cancel();
    super.dispose();
  }

  Future<void> _loadMembers() async {
    setState(() => _loadingMembers = true);
    final profile = ref.read(profileProvider).value;
    final tenantId = profile?.tenantId;
    final members = await ref
        .read(chatServiceProvider)
        .fetchChurchMembers(limit: 30, tenantId: tenantId);
    // The DM rail is capped at 30, so the header stat must come from a real
    // count query instead of `members.length`.
    var total = members.length;
    if (tenantId != null && tenantId.isNotEmpty) {
      try {
        final res = await Supabase.instance.client
            .from('profiles')
            .select('id')
            .eq('tenant_id', tenantId)
            .count(CountOption.exact);
        total = res.count;
      } catch (e) {
        debugPrint('[Communities] member count failed: $e');
      }
    }
    if (mounted) {
      setState(() {
        _churchMembers = members;
        _churchMemberTotal = total;
        _loadingMembers = false;
      });
    }
    _watchPresence(members);
  }

  void _watchPresence(List<Map<String, dynamic>> members) {
    // `ref` is unsafe once the widget is deactivated (Crashlytics:
    // "Using ref when a widget is about to or has been unmounted").
    if (!mounted) return;
    _presenceSub?.cancel();
    final ids = members
        .map((m) => m['id']?.toString())
        .whereType<String>()
        .where((id) => id.isNotEmpty)
        .toList();
    if (ids.isEmpty) return;
    _presenceSub = ref.read(presenceServiceProvider).watchOnlineIds(ids).listen(
      (online) {
        if (mounted) setState(() => _onlineIds = online);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final communitiesAsync = ref.watch(communitiesStreamProvider);

    return Container(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(communitiesStreamProvider);
          ref.invalidate(communityGroupsProvider);
          await _loadMembers();
        },
        child: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  20,
                  20,
                  20,
                  MediaQuery.of(context).padding.bottom + 90,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildHeader(
                      context,
                      communitiesAsync.value ?? const [],
                    ),
                    const SizedBox(height: 25),
                    _buildEventGateway(context),
                    const SizedBox(height: 30),
                    _buildGroupsHeader(context, ref),
                  ],
                ),
              ),
            ),

            // Church Groups — communities with their nested groups.
            communitiesAsync.when(
              data: (communities) {
                if (communities.isEmpty) {
                  return SliverToBoxAdapter(
                    child: _buildEmptyGroups(context, ref),
                  );
                }
                final widgets = <Widget>[];
                for (final c in communities) {
                  widgets.add(_buildCommunityHeader(context, ref, c));
                  final groups = ((c['groups'] as List?) ?? const [])
                      .cast<Map<String, dynamic>>();
                  if (groups.isEmpty) {
                    widgets.add(_buildEmptyGroupRow(context, ref, c));
                  } else {
                    for (final g in groups) {
                      widgets.add(
                        Padding(
                          padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                          child: _buildGroupTile(context, g),
                        ),
                      );
                    }
                  }
                }
                return SliverList(
                  delegate: SliverChildBuilderDelegate(
                    (_, i) => widgets[i],
                    childCount: widgets.length,
                  ),
                );
              },
              loading: () => SliverList(
                delegate: SliverChildBuilderDelegate(
                  (_, __) => Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                    child: _buildGroupShimmer(),
                  ),
                  childCount: 4,
                ),
              ),
              error: (e, s) => SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text('Could not load church groups.'),
                        const SizedBox(height: 8),
                        TextButton(
                          onPressed: () =>
                              ref.invalidate(communitiesStreamProvider),
                          child: const Text('RETRY'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),

            // Direct Messages section
            const SliverToBoxAdapter(
              child: PremiumSectionHeader(
                title: 'Direct messages',
                subtitle: 'Chat privately with members of your church',
                icon: LucideIcons.messageCircle,
                padding: EdgeInsets.fromLTRB(20, 26, 20, 12),
              ),
            ),

            if (_loadingMembers)
              const SliverToBoxAdapter(
                child: Center(
                  child: Padding(
                    padding: EdgeInsets.all(30),
                    child: CircularProgressIndicator(color: Color(0xFF1A1A1A)),
                  ),
                ),
              )
            else if (_churchMembers.isEmpty)
              SliverToBoxAdapter(child: _buildEmptyMembers())
            else
              SliverList(
                delegate: SliverChildBuilderDelegate((context, index) {
                  final member = _churchMembers[index];
                  return Padding(
                    padding: const EdgeInsets.fromLTRB(20, 0, 20, 10),
                    child: _buildMemberTile(context, member),
                  );
                }, childCount: _churchMembers.length),
              ),

            const SliverToBoxAdapter(child: SizedBox(height: 80)),
          ],
        ),
      ),
    );
  }

  Widget _buildGroupsHeader(BuildContext context, WidgetRef ref) {
    return PremiumSectionHeader(
      title: 'Church groups',
      subtitle: 'Communities and the groups inside them',
      icon: LucideIcons.layoutGrid,
      actionLabel: 'NEW',
      onAction: () => _promptCreate(context, ref),
      padding: const EdgeInsets.only(bottom: 10),
    );
  }

  Future<void> _promptCreate(BuildContext context, WidgetRef ref) async {
    final choice = await showCreateCommunityMenu(context);
    if (choice == null || !context.mounted) return;
    if (choice == 'community') {
      await showCommunityForm(context, ref);
    } else {
      final communities = ref.read(communitiesStreamProvider).value ?? const [];
      if (communities.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Create a community first.')),
        );
        return;
      }
      await showGroupForm(context, ref, communities: communities);
    }
    ref.invalidate(communitiesStreamProvider);
    ref.invalidate(communityGroupsProvider);
  }

  Widget _buildEmptyGroups(BuildContext context, WidgetRef ref) {
    return PremiumCard(
      margin: const EdgeInsets.symmetric(horizontal: 20),
      padding: EdgeInsets.zero,
      child: PremiumEmpty(
        icon: LucideIcons.users,
        title: 'No communities yet',
        subtitle:
            'Start your church fellowship space. Everything you create is scoped to your church.',
        actionLabel: 'CREATE COMMUNITY',
        onAction: () => _promptCreate(context, ref),
      ),
    );
  }

  Widget _buildEmptyGroupRow(
    BuildContext context,
    WidgetRef ref,
    Map<String, dynamic> community,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
      child: OutlinedButton.icon(
        onPressed: () async {
          await showGroupForm(context, ref, communities: [community]);
          ref.invalidate(communitiesStreamProvider);
          ref.invalidate(communityGroupsProvider);
        },
        icon: const Icon(LucideIcons.plus, size: 16),
        label: const Text('ADD A GROUP', style: TextStyle(fontSize: 12)),
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(double.infinity, 46),
        ),
      ),
    );
  }

  Widget _buildCommunityHeader(
    BuildContext context,
    WidgetRef ref,
    Map<String, dynamic> c,
  ) {
    final theme = Theme.of(context);
    final manageable = canManageCommunity(ref, c);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 6, 12, 10),
      child: Row(
        children: [
          Icon(LucideIcons.layoutGrid, size: 16, color: theme.primaryColor),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  (c['name'] ?? 'Community').toString(),
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                if ((c['description'] ?? '').toString().isNotEmpty)
                  Text(
                    c['description'].toString(),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontSize: 11,
                    ),
                  ),
              ],
            ),
          ),
          if (manageable)
            PopupMenuButton<String>(
              icon: Icon(
                LucideIcons.moreVertical,
                size: 18,
                color: Colors.grey.shade500,
              ),
              onSelected: (v) => _handleCommunityAction(context, ref, c, v),
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'edit', child: Text('Edit')),
                PopupMenuItem(value: 'add_group', child: Text('Add group')),
                PopupMenuItem(value: 'delete', child: Text('Delete')),
              ],
            ),
        ],
      ),
    );
  }

  Future<void> _handleCommunityAction(
    BuildContext context,
    WidgetRef ref,
    Map<String, dynamic> c,
    String action,
  ) async {
    if (action == 'edit') {
      await showCommunityForm(context, ref, existing: c);
    } else if (action == 'add_group') {
      await showGroupForm(context, ref, communities: [c]);
    } else if (action == 'delete') {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Delete "${c['name'] ?? 'community'}"?'),
          content: const Text(
            'This also removes its groups. This cannot be undone.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('CANCEL'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('DELETE', style: TextStyle(color: Colors.red)),
            ),
          ],
        ),
      );
      if (ok == true) {
        try {
          final done = await ref
              .read(communityServiceProvider)
              .deleteCommunity(c['id'].toString());
          if (!done && context.mounted) {
            showAppSnackBar(
              context,
              'Could not delete this community. It may already be gone, or you may not have permission.',
              status: AppStatus.warning,
            );
          }
        } catch (e) {
          debugPrint('[Communities] delete community failed: $e');
          if (context.mounted) {
            showAppSnackBar(
              context,
              'Could not delete this community. Please try again.',
              status: AppStatus.error,
            );
          }
        }
      }
    }
    ref.invalidate(communitiesStreamProvider);
    ref.invalidate(communityGroupsProvider);
  }

  Future<void> _handleGroupAction(
    BuildContext context,
    WidgetRef ref,
    Map<String, dynamic> g,
    String action,
  ) async {
    if (action == 'edit') {
      await showGroupForm(context, ref, existing: g);
    } else if (action == 'delete') {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text('Delete "${g['title'] ?? 'group'}"?'),
          content: const Text('This cannot be undone.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('CANCEL'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('DELETE', style: TextStyle(color: Colors.red)),
            ),
          ],
        ),
      );
      if (ok == true) {
        try {
          final done = await ref
              .read(communityServiceProvider)
              .deleteGroup(g['id'].toString());
          if (!done && context.mounted) {
            showAppSnackBar(
              context,
              'Could not delete this group. It may already be gone, or you may not have permission.',
              status: AppStatus.warning,
            );
          }
        } catch (e) {
          debugPrint('[Communities] delete group failed: $e');
          if (context.mounted) {
            showAppSnackBar(
              context,
              'Could not delete this group. Please try again.',
              status: AppStatus.error,
            );
          }
        }
      }
    }
    ref.invalidate(communitiesStreamProvider);
    ref.invalidate(communityGroupsProvider);
  }

  Widget _buildHeader(
    BuildContext context,
    List<Map<String, dynamic>> communities,
  ) {
    final groupCount = communities.fold<int>(
      0,
      (sum, c) => sum + (((c['groups'] as List?) ?? const []).length),
    );
    return PremiumHero(
      badge: 'Fellowship',
      title: 'Communities',
      subtitle:
          'Church groups, ministries and member conversations. Create a community, then add groups people can join.',
      leading: Container(
        width: 52,
        height: 52,
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.4),
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white, width: 2),
        ),
        child: const Icon(LucideIcons.users, size: 24, color: Color(0xFF1F1B00)),
      ),
      actions: [
        PremiumHeroAction(
          icon: LucideIcons.plus,
          tooltip: 'New community or group',
          onPressed: () => _promptCreate(context, ref),
        ),
      ],
      footer: Row(
        children: [
          Expanded(
            child: PremiumHeroStat(
              value: communities.length.toString(),
              label: 'Communities',
              icon: LucideIcons.layoutGrid,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: PremiumHeroStat(
              value: groupCount.toString(),
              label: 'Groups',
              icon: LucideIcons.messagesSquare,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: PremiumHeroStat(
              value: _churchMemberTotal.toString(),
              label: 'Members',
              icon: LucideIcons.user,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEventGateway(BuildContext context) {
    return GestureDetector(
      // Route to the canonical Events screen. `EventsListScreen` was a
      // duplicate list whose event cards had no tap handler at all, so the
      // whole community-events card was a dead end.
      onTap: () => context.push('/events'),
      child: Container(
        padding: const EdgeInsets.all(18),
        decoration: BoxDecoration(
          color: Colors.amber.withValues(alpha: 0.1),
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: Colors.amber.withValues(alpha: 0.3)),
        ),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: const BoxDecoration(
                color: Colors.amber,
                shape: BoxShape.circle,
              ),
              child: const Icon(
                LucideIcons.ticket,
                color: Colors.black,
                size: 22,
              ),
            ),
            const SizedBox(width: 16),
            const Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Multi-Church Ticketing',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                  ),
                  Text(
                    'Secure your spot for conferences & worship nights.',
                    style: TextStyle(color: Colors.grey, fontSize: 12),
                  ),
                ],
              ),
            ),
            const Icon(LucideIcons.arrowRight, color: Colors.amber),
          ],
        ),
      ),
    );
  }

  Widget _buildGroupShimmer() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(
          color: Theme.of(context).colorScheme.outlineVariant.withValues(alpha: 0.5),
        ),
      ),
      child: Row(
        children: [
          const ShimmerLoader.rectangular(width: 56, height: 56),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ShimmerLoader.rectangular(width: 120, height: 14),
                const SizedBox(height: 8),
                ShimmerLoader.rectangular(width: 180, height: 10),
                const SizedBox(height: 8),
                ShimmerLoader.rectangular(width: 80, height: 10),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGroupTile(BuildContext context, Map<String, dynamic> group) {
    final title = group['title'] as String? ?? '';
    final subtitle = group['subtitle'] as String? ?? '';
    final imageUrl = group['image'] as String? ?? '';
    final memberCount = group['count'] as int? ?? 0;
    final theme = Theme.of(context);
    final hasImage = imageUrl.isNotEmpty;

    return GestureDetector(
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => GroupDetailsScreen(group: group)),
      ),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: theme.colorScheme.surface,
          borderRadius: BorderRadius.circular(22),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.04),
              blurRadius: 12,
              offset: const Offset(0, 4),
            ),
          ],
        ),
        child: Row(
          children: [
            // Group image with fallback icon for empty URLs
            ClipRRect(
              borderRadius: BorderRadius.circular(18),
              child: hasImage
                  ? AppImage(
                      imageUrl,
                      width: 56,
                      height: 56,
                      fit: BoxFit.cover,
                      placeholder: Container(
                        width: 56,
                        height: 56,
                        color: theme.colorScheme.surfaceContainerHighest,
                        child: Icon(
                          LucideIcons.users,
                          color: theme.primaryColor,
                          size: 24,
                        ),
                      ),
                      errorWidget: (context, url) => Container(
                        width: 56,
                        height: 56,
                        color: theme.colorScheme.surfaceContainerHighest,
                        child: Icon(
                          LucideIcons.users,
                          color: theme.primaryColor,
                          size: 24,
                        ),
                      ),
                    )
                  : Container(
                      width: 56,
                      height: 56,
                      color: theme.primaryColor.withValues(alpha: 0.12),
                      child: Icon(
                        LucideIcons.users,
                        color: theme.primaryColor,
                        size: 24,
                      ),
                    ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                      decoration: TextDecoration.none,
                      color: theme.colorScheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 3),
                  if (subtitle.isNotEmpty)
                    Text(
                      subtitle,
                      style: TextStyle(
                        color: theme.colorScheme.onSurface.withValues(
                          alpha: 0.5,
                        ),
                        fontSize: 11,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      PremiumPill(
                        label: '$memberCount members',
                        icon: LucideIcons.users,
                        color: theme.primaryColor,
                        dense: true,
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (canManageCommunity(ref, group))
              PopupMenuButton<String>(
                icon: Icon(
                  LucideIcons.moreVertical,
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.4),
                  size: 18,
                ),
                onSelected: (v) => _handleGroupAction(context, ref, group, v),
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'edit', child: Text('Edit')),
                  PopupMenuItem(value: 'delete', child: Text('Delete')),
                ],
              )
            else
              Icon(
                LucideIcons.chevronRight,
                color: theme.colorScheme.onSurface.withValues(alpha: 0.3),
                size: 18,
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildMemberTile(BuildContext context, Map<String, dynamic> member) {
    final theme = Theme.of(context);
    final email = member['email'] as String? ?? '';
    final name =
        member['full_name'] as String? ??
        member['username'] as String? ??
        (email.isNotEmpty ? email.split('@').first : 'Member');
    final id = member['id'] as String? ?? '';
    final avatar = member['avatar_url'] as String?;
    final role = member['role'] as String? ?? 'member';

    return GestureDetector(
      onTap: () => context.push('/profile-by-id/$id'),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: theme.colorScheme.surface,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: theme.colorScheme.outlineVariant.withValues(alpha: 0.5),
          ),
          boxShadow: [
            BoxShadow(
              color: theme.shadowColor.withValues(alpha: 0.04),
              blurRadius: 8,
            ),
          ],
        ),
        child: Row(
          children: [
            Stack(
              children: [
                CircleAvatar(
                  radius: 24,
                  backgroundColor: const Color(0xFF1A1A1A),
                  child: avatar != null && avatar.isNotEmpty
                      ? ClipOval(
                          child: AppImage(
                            avatar,
                            width: 48,
                            height: 48,
                            fit: BoxFit.cover,
                          ),
                        )
                      : Text(
                          (name.isNotEmpty ? name[0] : 'M').toUpperCase(),
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                ),
                Positioned(
                  bottom: 0,
                  right: 0,
                  child: Container(
                    width: 12,
                    height: 12,
                    decoration: BoxDecoration(
                      color: _onlineIds.contains(id)
                          ? Colors.green
                          : Colors.grey,
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.white, width: 2),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    name,
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 14,
                      decoration: TextDecoration.none,
                    ),
                  ),
                  Text(
                    _formatRole(role),
                    style: const TextStyle(color: Colors.grey, fontSize: 11),
                  ),
                ],
              ),
            ),
            Row(
              children: [
                _buildQuickAction(
                  LucideIcons.phone,
                  const Color(0xFF1A1A1A),
                  () {
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => ChatMessengerScreen(
                          userName: name,
                          userAvatar: avatar ?? '',
                          receiverId: id,
                        ),
                      ),
                    );
                  },
                ),
                const SizedBox(width: 8),
                _buildQuickAction(LucideIcons.messageSquare, Colors.amber, () {
                  Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => ChatMessengerScreen(
                        userName: name,
                        userAvatar: avatar ?? '',
                        receiverId: id,
                      ),
                    ),
                  );
                }),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildQuickAction(IconData icon, Color color, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.1),
          shape: BoxShape.circle,
        ),
        child: Icon(icon, color: color, size: 18),
      ),
    );
  }

  Widget _buildEmptyMembers() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(40),
        child: Column(
          children: [
            Icon(LucideIcons.users, size: 48, color: Colors.grey[300]),
            const SizedBox(height: 12),
            const Text(
              'No church members found yet',
              style: TextStyle(color: Colors.grey),
            ),
            const SizedBox(height: 8),
            TextButton.icon(
              icon: const Icon(LucideIcons.refreshCw, size: 16),
              label: const Text('Refresh'),
              onPressed: _loadMembers,
            ),
          ],
        ),
      ),
    );
  }

  /// Humanises ANY role (`department_leader` → "Department Leader") instead of
  /// dumping every unknown role as "Church Member".
  String _formatRole(String role) {
    final raw = role.trim();
    if (raw.isEmpty) return 'Church Member';
    const special = {
      'worship': 'Worship Team',
      'praise_team_member': 'Praise Team',
      'praise_team_leader': 'Praise Team Leader',
      'coa_employee': 'COA Staff',
      'super_admin': 'Super Admin',
    };
    final known = special[raw.toLowerCase()];
    if (known != null) return known;
    return raw
        .split(RegExp(r'[_\s-]+'))
        .where((w) => w.isNotEmpty)
        .map((w) => w[0].toUpperCase() + w.substring(1).toLowerCase())
        .join(' ');
  }
}
