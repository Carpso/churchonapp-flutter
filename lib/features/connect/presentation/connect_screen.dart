import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/providers/profile_provider.dart';
import '../../../core/widgets/shimmer_loader.dart';
import '../../../core/widgets/premium_ui.dart';
import '../../../core/config/app_constants.dart';
import '../../../core/widgets/app_image.dart';
import '../../../core/widgets/kael_explain_sheet.dart';
import '../data/social_service.dart';
import 'widgets/social_post_card.dart';
import 'widgets/stories_bar.dart';
import 'create_story_screen.dart';
import 'kingdom_klips_screen.dart';
import 'community_hub_screen.dart';
import 'community_forms.dart';
import '../data/community_service.dart';
import 'create_social_post_screen.dart';
import 'interchurch_network_screen.dart';
import 'network_activity_screen.dart';
import 'pastors_corner_screen.dart';
import 'package:share_plus/share_plus.dart';
import 'package:church_on_app/features/modules/bible_quiz/presentation/bible_quiz_hub_screen.dart';
import 'create_klip_screen.dart';
import '../../../core/utils/connectivity_util.dart';
import '../../../core/services/deep_links.dart';
import 'package:church_on_app/features/navigation/presentation/main_navigation_shell.dart';

class ConnectScreen extends ConsumerStatefulWidget {
  const ConnectScreen({super.key});

  @override
  ConsumerState<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends ConsumerState<ConnectScreen>
    with AutomaticKeepAliveClientMixin, SingleTickerProviderStateMixin {
  @override
  bool get wantKeepAlive => true;

  late TabController _tabController;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 4, vsync: this, initialIndex: 0);
    _tabController.addListener(() {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    Widget? fab;
    switch (_tabController.index) {
      case 0:
        fab = FloatingActionButton(
          heroTag: 'connectFab',
          tooltip: 'Create post',
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute(
              builder: (context) => const CreateSocialPostScreen(),
            ),
          ),
          backgroundColor: Theme.of(context).primaryColor,
          child: Icon(
            LucideIcons.plus,
            color: Theme.of(context).colorScheme.onPrimary,
          ),
        );
        break;
      case 1:
        fab = FloatingActionButton.extended(
          heroTag: 'communitiesFab',
          icon: Icon(
            LucideIcons.users,
            color: Theme.of(context).colorScheme.onPrimary,
          ),
          label: Text(
            'Community',
            style: TextStyle(color: Theme.of(context).colorScheme.onPrimary),
          ),
          backgroundColor: Theme.of(context).primaryColor,
          onPressed: _createCommunityContent,
        );
        break;
      case 2:
        fab = FloatingActionButton.extended(
          heroTag: 'klipsFab',
          icon: Icon(
            LucideIcons.video,
            color: Theme.of(context).colorScheme.onPrimary,
          ),
          label: Text(
            'Create Klip',
            style: TextStyle(color: Theme.of(context).colorScheme.onPrimary),
          ),
          backgroundColor: Theme.of(context).primaryColor,
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const CreateKlipScreen()),
          ),
        );
        break;
      default:
        fab = null;
    }
    return Scaffold(
      floatingActionButton: fab,
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: PreferredSize(
        preferredSize: const Size.fromHeight(88),
        child: Container(
          padding: EdgeInsets.only(
            top: MediaQuery.of(context).padding.top + 8,
            bottom: 6,
          ),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surface,
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.05),
                blurRadius: 10,
              ),
            ],
          ),
          child: Row(
            children: [
              Expanded(
                child: TabBar(
                  controller: _tabController,
                  isScrollable: false,
                  indicatorSize: TabBarIndicatorSize.label,
                  indicatorColor: Theme.of(context).primaryColor,
                  dividerColor: Colors.transparent,
                  labelColor: Theme.of(context).primaryColor,
                  unselectedLabelColor: Theme.of(
                    context,
                  ).colorScheme.onSurface.withValues(alpha: 0.5),
                  labelStyle: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 11,
                  ),
                  tabs: [
                    Tab(icon: Icon(LucideIcons.rss, size: 20), text: "Feed"),
                    Tab(
                      icon: Icon(LucideIcons.users, size: 20),
                      text: "Communities",
                    ),
                    Tab(icon: Icon(LucideIcons.video, size: 20), text: "Klips"),
                    Tab(icon: Icon(LucideIcons.trophy, size: 20), text: "Quiz"),
                  ],
                ),
              ),
              const KaelTabHelpButton(tabIndex: 3, color: Colors.amber),
            ],
          ),
        ),
      ),
      body: RefreshIndicator(
        onRefresh: () async {
          ref.invalidate(socialPostsProvider);
        },
        child: Column(
          children: [
            Expanded(
              child: Stack(
                children: [
                  TabBarView(
                    controller: _tabController,
                    children: [
                      _buildChurchSocial(),
                      const CommunityHubScreen(),
                      const KingdomKlipsScreen(),
                      const BibleQuizHubScreen(),
                    ],
                  ),
                  const Positioned(
                    bottom: 0,
                    left: 0,
                    right: 0,
                    child: OfflineBanner(),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildChurchSocial() {
    return Container(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: Column(
        children: [
          Expanded(
            child: Consumer(
              builder: (context, ref, child) {
                final postsAsync = ref.watch(socialPostsProvider);
                final socialItems = <Widget>[
                  _buildChurchSocialHeader(ref),
                  const SizedBox(height: 20),
                  postsAsync.when(
                    data: (posts) => posts.isEmpty
                        ? _buildEmptySocialState(
                            ref.watch(socialFilterProvider),
                          )
                        : Column(
                            children: posts
                                .map(
                                  (p) => SocialPostCard(
                                    post: p,
                                    formatTimeAgo: _formatTimeAgo,
                                    onCommentTap: () =>
                                        _showCommentsSheet(context, p.id, ref),
                                    onShareTap: () => _sharePost(p.id),
                                  ),
                                )
                                .toList(),
                          ),
                    loading: () => Column(
                      children: List.generate(
                        3,
                        (_) => Padding(
                          padding: const EdgeInsets.only(bottom: 20),
                          child: _buildPostShimmer(),
                        ),
                      ),
                    ),
                    error: (e, s) => _buildSocialErrorState(e.toString()),
                  ),
                ];

                return RefreshIndicator(
                  onRefresh: () async {
                    ref.invalidate(socialPostsProvider);
                  },
                  child: NotificationListener<ScrollNotification>(
                    onNotification: (notification) {
                      if (notification is ScrollUpdateNotification &&
                          notification.dragDetails != null) {
                        final delta = notification.scrollDelta ?? 0;
                        if (delta > 0) {
                          ref.read(navBarVisibleProvider.notifier).hide();
                        } else if (delta < 0) {
                          ref.read(navBarVisibleProvider.notifier).show();
                        }
                      }
                      return false;
                    },
                    child: ListView.builder(
                      padding: EdgeInsets.fromLTRB(
                        20,
                        20,
                        20,
                        20 + MediaQuery.of(context).padding.bottom + 90,
                      ),
                      itemCount: socialItems.length,
                      itemBuilder: (context, index) => socialItems[index],
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPostShimmer() {
    return Container(
      padding: const EdgeInsets.all(15),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(25),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const ShimmerLoader.rectangular(width: 40, height: 40),
              const SizedBox(width: 12),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ShimmerLoader.rectangular(width: 100, height: 14),
                  const SizedBox(height: 4),
                  ShimmerLoader.rectangular(width: 60, height: 10),
                ],
              ),
            ],
          ),
          const SizedBox(height: 12),
          const ShimmerLoader.rectangular(height: 200),
          const SizedBox(height: 12),
          Row(
            children: [
              ShimmerLoader.rectangular(width: 24, height: 24),
              const SizedBox(width: 20),
              ShimmerLoader.rectangular(width: 24, height: 24),
              const SizedBox(width: 20),
              ShimmerLoader.rectangular(width: 24, height: 24),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSocialErrorState(String error) {
    return PremiumCard(
      padding: EdgeInsets.zero,
      child: PremiumEmpty(
        icon: LucideIcons.wifiOff,
        title: 'Could not load posts',
        subtitle: error,
        actionLabel: 'RETRY',
        onAction: () => ref.invalidate(socialPostsProvider),
      ),
    );
  }

  Widget _buildEmptySocialState(SocialFeedFilter filter) {
    final title = switch (filter) {
      SocialFeedFilter.friends => 'No posts from people you follow yet',
      SocialFeedFilter.church => 'No posts in your church yet',
      SocialFeedFilter.all => 'No posts in the community yet',
    };
    final subtitle = switch (filter) {
      SocialFeedFilter.friends =>
        'Follow members to see their testimonies, prayers and updates here.',
      SocialFeedFilter.church =>
        'Be the first in your church to share a testimony or prayer request.',
      SocialFeedFilter.all =>
        'Start the conversation — share what God is doing in your life.',
    };
    return PremiumCard(
      padding: EdgeInsets.zero,
      child: PremiumEmpty(
        icon: LucideIcons.messageSquare,
        title: title,
        subtitle: subtitle,
        actionLabel: 'SHARE SOMETHING',
        onAction: _openComposer,
      ),
    );
  }

  String _formatTimeAgo(DateTime dateTime) {
    final diff = DateTime.now().difference(dateTime);
    if (diff.inMinutes < 1) return 'Just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    if (diff.inDays < 7) return '${diff.inDays}d ago';
    return '${dateTime.day}/${dateTime.month}/${dateTime.year}';
  }

  Widget _buildChurchSocialHeader(WidgetRef ref) {
    final currentFilter = ref.watch(socialFilterProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        PremiumHero(
          margin: EdgeInsets.zero,
          badge: 'Church Social',
          title: 'Your church family',
          subtitle:
              'Testimonies, prayers and updates from your church and the wider network.',
          leading: Container(
            width: 52,
            height: 52,
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.4),
              shape: BoxShape.circle,
              border: Border.all(color: Colors.white, width: 2),
            ),
            child: const Icon(
              LucideIcons.messagesSquare,
              size: 23,
              color: Color(0xFF1F1B00),
            ),
          ),
          actions: [
            PremiumHeroAction(
              icon: LucideIcons.plusCircle,
              tooltip: 'New story',
              onPressed: () async {
                final posted = await Navigator.push<bool>(
                  context,
                  MaterialPageRoute(builder: (_) => const CreateStoryScreen()),
                );
                if (posted == true) ref.invalidate(storiesProvider);
              },
            ),
            const SizedBox(width: 8),
            PremiumHeroAction(
              icon: LucideIcons.plusSquare,
              tooltip: 'New post',
              onPressed: () => _openComposer(),
            ),
          ],
        ),
        const SizedBox(height: 14),
        // Instagram-style stories (24h, unseen ring in brand yellow).
        const StoriesBar(),
        const SizedBox(height: 16),
        _buildComposerBar(),
        const SizedBox(height: 14),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              _buildFilterChip(ref, "All", SocialFeedFilter.all, currentFilter),
              const SizedBox(width: 8),
              _buildFilterChip(
                ref,
                "My Church",
                SocialFeedFilter.church,
                currentFilter,
              ),
              const SizedBox(width: 8),
              _buildFilterChip(
                ref,
                "Friends",
                SocialFeedFilter.friends,
                currentFilter,
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        _buildNetworkStrip(),
      ],
    );
  }

  void _openComposer() {
    Navigator.push(
      context,
      MaterialPageRoute(builder: (context) => const CreateSocialPostScreen()),
    );
  }

  /// Interchurch shortcuts — the network tools people reach for while reading
  /// the feed. Kept as a swipeable strip so it never squeezes the filters.
  Widget _buildNetworkStrip() {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          _buildNetworkChip(
            icon: LucideIcons.network,
            label: 'Interchurch',
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const InterchurchNetworkScreen()),
            ),
          ),
          const SizedBox(width: 8),
          _buildNetworkChip(
            icon: LucideIcons.activity,
            label: 'Network activity',
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const NetworkActivityScreen()),
            ),
          ),
          const SizedBox(width: 8),
          _buildNetworkChip(
            icon: LucideIcons.mic2,
            label: "Pastors' corner",
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const PastorsCornerScreen()),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNetworkChip({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surface,
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: theme.colorScheme.outlineVariant.withValues(alpha: 0.6),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 14, color: theme.colorScheme.onSurfaceVariant),
              const SizedBox(width: 6),
              Text(
                label,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildComposerBar() {
    final theme = Theme.of(context);
    return PremiumCard(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      radius: 18,
      onTap: _openComposer,
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.all(9),
            decoration: BoxDecoration(
              color: AppConstants.sunflowerYellow.withValues(alpha: 0.2),
              shape: BoxShape.circle,
            ),
            child: const Icon(
              LucideIcons.user,
              size: 17,
              color: Color(0xFF1F1B00),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              "Share a testimony, prayer or update...",
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontSize: 12.5,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: theme.colorScheme.primary,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(
              LucideIcons.camera,
              size: 17,
              color: theme.colorScheme.onPrimary,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFilterChip(
    WidgetRef ref,
    String label,
    SocialFeedFilter filterValue,
    SocialFeedFilter currentFilter,
  ) {
    final theme = Theme.of(context);
    final isSelected = currentFilter == filterValue;
    return Material(
      color: isSelected ? theme.colorScheme.primary : theme.colorScheme.surface,
      borderRadius: BorderRadius.circular(20),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: () =>
            ref.read(socialFilterProvider.notifier).setFilter(filterValue),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: isSelected
                  ? theme.colorScheme.primary
                  : theme.colorScheme.outlineVariant.withValues(alpha: 0.6),
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: isSelected ? FontWeight.w800 : FontWeight.w600,
              color: isSelected
                  ? theme.colorScheme.onPrimary
                  : theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
  }

  void _showCommentsSheet(BuildContext context, String postId, WidgetRef ref) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => CommentsSheet(postId: postId),
    );
  }

  Future<void> _sharePost(String postId) async {
    // REAL share (WhatsApp/anywhere) with the post's public link — the old
    // behaviour only copied the URL to the clipboard.
    final link = DeepLinks.post(postId);
    try {
      await SharePlus.instance.share(
        ShareParams(text: 'Check this out on Church On App:\n$link'),
      );
    } catch (e) {
      debugPrint('share failed, copying instead: $e');
      await Clipboard.setData(ClipboardData(text: link));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Post link copied'),
            backgroundColor: Colors.green,
          ),
        );
      }
    }
  }

  Future<void> _createCommunityContent() async {
    final choice = await showCreateCommunityMenu(context);
    if (choice == null || !mounted) return;
    if (choice == 'community') {
      await showCommunityForm(context, ref);
    } else {
      final communities = ref.read(communitiesStreamProvider).value ?? const [];
      if (communities.isEmpty) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Create a community first.')),
          );
        }
        return;
      }
      await showGroupForm(context, ref, communities: communities);
    }
    ref.invalidate(communitiesStreamProvider);
    ref.invalidate(communityGroupsProvider);
  }
}

class CommentsSheet extends ConsumerStatefulWidget {
  final String postId;
  const CommentsSheet({super.key, required this.postId});

  @override
  ConsumerState<CommentsSheet> createState() => CommentsSheetState();
}

class CommentsSheetState extends ConsumerState<CommentsSheet> {
  final _commentCtrl = TextEditingController();
  List<SocialComment> _comments = [];
  bool _loading = true;
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    _loadComments();
  }

  @override
  void dispose() {
    _commentCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadComments() async {
    final service = ref.read(socialServiceProvider);
    final comments = await service.fetchComments(widget.postId);
    if (mounted) {
      setState(() {
        _comments = comments;
        _loading = false;
      });
    }
  }

  Future<void> _sendComment() async {
    final text = _commentCtrl.text.trim();
    if (text.isEmpty || _sending) return;
    final client = Supabase.instance.client;
    final currentUserId = (client.auth.currentUser ?? client.auth.currentSession?.user)?.id ?? 'temp';
    final meta = client.auth.currentUser?.userMetadata;
    // Instant optimistic — no await before showing in UI (audit: previous delay was profile fetch).
    // Use the SAME synced profile the rest of the app shows (edited name/avatar),
    // not the auth-provider metadata, so the comment never shows a stale name.
    final synced = ref.read(profileProvider).value;
    final syncedName = synced?.name.trim() ?? '';
    final fallbackName = syncedName.isNotEmpty
        ? syncedName
        : (meta?['full_name'] ?? meta?['name'] ?? 'Member').toString();
    final fallbackAvatar =
        (synced?.avatarUrl ?? meta?['avatar_url'] ?? meta?['picture'] ?? '')
            .toString();
    final optimistic = SocialComment(
      id: 'temp_${DateTime.now().millisecondsSinceEpoch}',
      postId: widget.postId,
      userId: currentUserId,
      content: text,
      createdAt: DateTime.now(),
      userName: fallbackName,
      userAvatar: fallbackAvatar.isEmpty ? null : fallbackAvatar,
    );
    setState(() {
      _comments = [..._comments, optimistic];
      _sending = true;
    });
    _commentCtrl.clear();
    // Enrich optimistic with live profile in background without blocking.
    client
        .from('profiles')
        .select('full_name, avatar_url')
        .eq('id', currentUserId)
        .maybeSingle()
        .then((prof) {
          if (!mounted) return;
          final liveName = prof?['full_name']?.toString().trim();
          final liveAvatar = prof?['avatar_url']?.toString();
          if ((liveName != null &&
                  liveName.isNotEmpty &&
                  liveName != fallbackName) ||
              (liveAvatar != null &&
                  liveAvatar.isNotEmpty &&
                  liveAvatar != fallbackAvatar)) {
            setState(() {
              _comments = _comments
                  .map(
                    (c) => c.id == optimistic.id
                        ? SocialComment(
                            id: c.id,
                            postId: c.postId,
                            userId: c.userId,
                            content: c.content,
                            createdAt: c.createdAt,
                            userName: (liveName != null && liveName.isNotEmpty)
                                ? liveName
                                : c.userName,
                            userAvatar:
                                (liveAvatar != null && liveAvatar.isNotEmpty)
                                ? liveAvatar
                                : c.userAvatar,
                          )
                        : c,
                  )
                  .toList();
            });
          }
        })
        .catchError((_) {});
    try {
      final service = ref.read(socialServiceProvider);
      await service.addComment(widget.postId, text);
      // Replace optimistic with server truth (keep it instant, don't block on refetch)
      if (mounted) {
        // Keep optimistic visible, background-refresh without clearing
        service.fetchComments(widget.postId).then((fresh) {
          if (mounted && fresh.isNotEmpty) setState(() => _comments = fresh);
        });
      }
      // Nudge feed counts to sync (comments_count trigger) without full spinner
      ref.invalidate(socialPostsProvider);
    } catch (e) {
      if (mounted) {
        setState(
          () => _comments = _comments
              .where((c) => c.id != optimistic.id)
              .toList(),
        );
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to send: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      height: MediaQuery.of(context).size.height * 0.75,
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(30)),
      ),
      padding: EdgeInsets.only(
        bottom: MediaQuery.of(context).viewInsets.bottom,
      ),
      child: Column(
        children: [
          const SizedBox(height: 12),
          Container(
            width: 40,
            height: 4,
            decoration: BoxDecoration(
              color: Theme.of(context).dividerColor,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(height: 20),
          const Text(
            "Comments",
            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18),
          ),
          const Divider(height: 20),
          Expanded(
            child: _loading
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 20),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: List.generate(
                          3,
                          (i) => Padding(
                            padding: const EdgeInsets.only(bottom: 16),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const ShimmerLoader.circular(
                                  width: 36,
                                  height: 36,
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      ShimmerLoader.rectangular(
                                        width: 60.0 + i * 20,
                                        height: 12,
                                      ),
                                      const SizedBox(height: 8),
                                      const ShimmerLoader.rectangular(
                                        height: 12,
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  )
                : _comments.isEmpty
                ? Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          LucideIcons.messageCircle,
                          size: 40,
                          color: Colors.grey[300],
                        ),
                        const SizedBox(height: 10),
                        const Text(
                          "No comments yet. Be the first!",
                          style: TextStyle(color: Colors.grey),
                        ),
                      ],
                    ),
                  )
                : ListView.builder(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    itemCount: _comments.length,
                    itemBuilder: (context, index) {
                      final c = _comments[index];
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 16),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            c.userAvatar != null && c.userAvatar!.isNotEmpty
                                ? ClipOval(
                                    child: AppImage(
                                      c.userAvatar!,
                                      width: 36,
                                      height: 36,
                                      fit: BoxFit.cover,
                                      placeholder: CircleAvatar(
                                        radius: 18,
                                        backgroundColor: Theme.of(
                                          context,
                                        ).colorScheme.surfaceContainerHighest,
                                      ),
                                      errorWidget: (_, __) => CircleAvatar(
                                        radius: 18,
                                        backgroundColor: Theme.of(
                                          context,
                                        ).colorScheme.surfaceContainerHighest,
                                        child: Text(
                                          (c.userName ?? '').isNotEmpty
                                              ? c.userName![0]
                                              : 'M',
                                        ),
                                      ),
                                    ),
                                  )
                                : CircleAvatar(
                                    radius: 18,
                                    backgroundColor: Theme.of(
                                      context,
                                    ).colorScheme.surfaceContainerHighest,
                                    child: Text(
                                      (c.userName ?? '').isNotEmpty
                                          ? c.userName![0]
                                          : 'M',
                                    ),
                                  ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Container(
                                padding: const EdgeInsets.all(12),
                                decoration: BoxDecoration(
                                  color: Theme.of(context)
                                      .colorScheme
                                      .surfaceContainerHighest
                                      .withValues(alpha: 0.5),
                                  borderRadius: BorderRadius.circular(16),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      c.userName ?? 'User',
                                      style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                        fontSize: 12,
                                        color: Theme.of(
                                          context,
                                        ).colorScheme.onSurface,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      c.content,
                                      style: TextStyle(
                                        fontSize: 14,
                                        color: Theme.of(
                                          context,
                                        ).colorScheme.onSurface,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _commentCtrl,
                    decoration: InputDecoration(
                      hintText: "Write a comment...",
                      filled: true,
                      fillColor: Theme.of(context)
                          .colorScheme
                          .surfaceContainerHighest
                          .withValues(alpha: 0.5),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(25),
                        borderSide: BorderSide.none,
                      ),
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 12,
                      ),
                    ),
                    textInputAction: TextInputAction.send,
                    onSubmitted: (_) => _sendComment(),
                  ),
                ),
                const SizedBox(width: 10),
                GestureDetector(
                  onTap: _sendComment,
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Theme.of(context).primaryColor,
                      shape: BoxShape.circle,
                    ),
                    child: _sending
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(
                              color: Colors.black,
                              strokeWidth: 2,
                            ),
                          )
                        : Icon(
                            LucideIcons.send,
                            color: Theme.of(context).colorScheme.onPrimary,
                            size: 20,
                          ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
