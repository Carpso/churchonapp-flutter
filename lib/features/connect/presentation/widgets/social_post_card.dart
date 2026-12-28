import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:video_player/video_player.dart';
import '../../../../core/providers/audio_provider.dart';
import '../../../../core/services/r2_service.dart';
import '../../../../core/widgets/media_source_picker.dart';
import '../../../../core/widgets/premium_ui.dart';
import '../../../../core/widgets/app_image.dart';
import '../../../../core/widgets/post_image_carousel.dart';
import '../../../../core/providers/profile_provider.dart';
import '../../../../core/services/deep_links.dart';
import '../../data/social_service.dart';

class SocialPostCard extends ConsumerStatefulWidget {
  final SocialPost post;
  final String Function(DateTime) formatTimeAgo;
  final VoidCallback? onCommentTap;
  final VoidCallback? onShareTap;

  const SocialPostCard({
    super.key,
    required this.post,
    required this.formatTimeAgo,
    this.onCommentTap,
    this.onShareTap,
  });

  @override
  ConsumerState<SocialPostCard> createState() => _SocialPostCardState();
}

class _SocialPostCardState extends ConsumerState<SocialPostCard> with SingleTickerProviderStateMixin {
  bool _liked = false;
  bool _likeLoading = false;
  late int _likeCount;
  bool _showBurst = false;
  late AnimationController _burstController;
  late Animation<double> _burstAnimation;

  @override
  void initState() {
    super.initState();
    _likeCount = widget.post.likesCount;
    _burstController = AnimationController(vsync: this, duration: const Duration(milliseconds: 400));
    _burstAnimation = Tween<double>(begin: 0.5, end: 1.0).animate(CurvedAnimation(parent: _burstController, curve: Curves.elasticOut));
    _loadLikeState();
    _recordView();
  }

  /// Counts a view (server dedupes to one per user per post).
  Future<void> _recordView() async {
    // Views are recorded for signed-in members only (the RPC needs a session).
    if ((Supabase.instance.client.auth.currentUser ?? Supabase.instance.client.auth.currentSession?.user) == null) return;
    try {
      await Supabase.instance.client
          .rpc('record_post_view', params: {'p_post_id': widget.post.id});
    } catch (e) {
      debugPrint('record_post_view failed (non-fatal): $e');
    }
  }

  /// Reposts this post to the user's own feed.
  Future<void> _repostPost() async {
    try {
      await Supabase.instance.client
          .rpc('repost_post', params: {'p_post_id': widget.post.id});
      ref.invalidate(socialPostsProvider);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Reposted to your feed'),
          backgroundColor: Colors.green,
        ));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Could not repost: $e'.replaceFirst('Exception: ', '')),
          backgroundColor: Colors.red,
        ));
      }
    }
  }

  /// REAL report — stores the report so COA/admin can triage it.
  /// (Previously this only showed a SnackBar and stored nothing.)
  Future<void> _reportPost() async {
    const reasons = [
      'Spam or misleading',
      'Harassment or hate',
      'Nudity or sexual content',
      'Violence or dangerous acts',
      'False information',
      'Something else',
    ];
    String? reason;
    final detailsCtrl = TextEditingController();

    final submit = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: const Text('Report this post'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ...reasons.map((r) => InkWell(
                    onTap: () => setDlg(() => reason = r),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: Row(
                        children: [
                          Icon(
                            reason == r
                                ? LucideIcons.checkCircle
                                : LucideIcons.circle,
                            size: 18,
                            color: reason == r ? Colors.green : Colors.grey,
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(r, style: const TextStyle(fontSize: 13)),
                          ),
                        ],
                      ),
                    ),
                  )),
              TextField(
                controller: detailsCtrl,
                maxLines: 2,
                decoration: const InputDecoration(
                  hintText: 'Add details (optional)',
                  isDense: true,
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('CANCEL')),
            FilledButton(
              onPressed: reason == null ? null : () => Navigator.pop(ctx, true),
              child: const Text('REPORT'),
            ),
          ],
        ),
      ),
    );

    if (submit != true || reason == null) return;
    try {
      final user = Supabase.instance.client.auth.currentUser;
      if (user == null) return;
      await Supabase.instance.client.from('post_reports').insert({
        'post_id': widget.post.id,
        'reporter_id': user.id,
        'reason': reason,
        'details': detailsCtrl.text.trim().isEmpty ? null : detailsCtrl.text.trim(),
      });
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Report submitted. Our team will review it.'),
          backgroundColor: Colors.orange,
        ));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(e.toString().contains('duplicate')
              ? 'You already reported this post.'
              : 'Could not submit report: $e'),
          backgroundColor: Colors.red,
        ));
      }
    }
  }

  /// Copies the post's public link (works for WhatsApp/anywhere).
  Future<void> _copyLink() async {
    await Clipboard.setData(ClipboardData(text: DeepLinks.post(widget.post.id)));
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Link copied'),
        backgroundColor: Colors.green,
      ));
    }
  }

  Future<void> _loadLikeState() async {
    final liked = await ref.read(socialServiceProvider).hasLiked(widget.post.id);
    if (mounted) setState(() => _liked = liked);
  }

  Future<void> _handleLike() async {
    if (_likeLoading) return;
    setState(() => _likeLoading = true);
    try {
      final service = ref.read(socialServiceProvider);
      final nowLiked = await service.toggleLike(widget.post.id);
      if (mounted) {
        setState(() {
          _liked = nowLiked;
          _likeCount = (_likeCount + (nowLiked ? 1 : -1)).clamp(0, 999999);
        });
      }
    } finally {
      if (mounted) setState(() => _likeLoading = false);
    }
  }

  Future<void> _handleDoubleTapLike() async {
    if (_liked) {
      _triggerBurst();
      return;
    }
    HapticFeedback.mediumImpact();
    _triggerBurst();
    await _handleLike();
  }

  void _triggerBurst() {
    setState(() => _showBurst = true);
    _burstController.forward(from: 0);
    Future.delayed(const Duration(milliseconds: 800), () {
      if (mounted) setState(() => _showBurst = false);
    });
  }

  @override
  void dispose() {
    _burstController.dispose();
    super.dispose();
  }

  /// Single-media rendering by kind: video plays inline, audio plays via the
  /// shared background handler (MiniPlayerBar), images use the carousel.
  /// Legacy rows with a null/generic mediaType are classified by URL
  /// extension so older video/audio posts render too. (2026-12-09)
  Widget _buildSingleMedia(SocialPost post) {
    final url = R2Service.resolveReadUrl(post.mediaUrl!);
    final kind = switch (post.mediaType) {
      'video' => MediaKind.video,
      'audio' => MediaKind.audio,
      'image' => MediaKind.image,
      _ => mediaKindForUrl(url),
    };
    return switch (kind) {
      MediaKind.video => _PostVideoPlayer(url: url),
      MediaKind.audio => _PostAudioTile(url: url, title: post.content ?? 'Audio post'),
      MediaKind.image => PostImageCarousel(images: [url]),
      MediaKind.file => const SizedBox.shrink(),
    };
  }

  @override
  Widget build(BuildContext context) {
    final socialService = ref.read(socialServiceProvider);
    final isOwner = socialService.isPostOwner(widget.post);
    // COA team (superadmin / coa_employee) moderates EVERYONE's posts —
    // including other tenants'. RLS enforces it server-side
    // (`20261287_staff_moderate_social_posts`); the menu mirrors it here.
    final isStaff = ref.watch(profileProvider).value?.isEmployee ?? false;
    final canDelete = isOwner || isStaff;
    final theme = Theme.of(context);
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(
          color: theme.colorScheme.outlineVariant.withValues(alpha: 0.5),
        ),
        boxShadow: [
          BoxShadow(
            color: theme.shadowColor.withValues(alpha: 0.04),
            blurRadius: 14,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.all(15),
            child: Row(
              children: [
                Expanded(
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: () => context.push('/profile-by-id/${widget.post.userId}'),
                    child: Row(
                      children: [
                        widget.post.userAvatar != null && widget.post.userAvatar!.isNotEmpty
                            ? ClipOval(
                                child: AppImage(
                                  widget.post.userAvatar!,
                                  width: 40,
                                  height: 40,
                                  fit: BoxFit.cover,
                                  placeholder: CircleAvatar(radius: 20, backgroundColor: Colors.grey[200]),
                                  errorWidget: (_, __) => CircleAvatar(radius: 20, backgroundColor: Colors.grey[300], child: Text((widget.post.userName != null && widget.post.userName!.trim().isNotEmpty) ? widget.post.userName!.trim()[0].toUpperCase() : 'M', style: const TextStyle(fontWeight: FontWeight.bold))),
                                ),
                              )
                            : CircleAvatar(
                                radius: 20,
                                child: Text(
                                  (widget.post.userName != null && widget.post.userName!.trim().isNotEmpty) ? widget.post.userName!.trim()[0].toUpperCase() : 'M',
                                  style: const TextStyle(fontWeight: FontWeight.bold),
                                ),
                              ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                widget.post.userName ?? "User",
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  fontWeight: FontWeight.w800,
                                  color: theme.colorScheme.onSurface,
                                ),
                              ),
                              const SizedBox(height: 1),
                              Text(
                                widget.formatTimeAgo(widget.post.createdAt),
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: theme.colorScheme.onSurfaceVariant,
                                  fontSize: 11,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                PopupMenuButton<String>(
                  icon: Icon(LucideIcons.moreHorizontal, color: theme.colorScheme.onSurfaceVariant),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                  onSelected: (value) async {
                    if (value == 'edit') {
                      final controller = TextEditingController(text: widget.post.content ?? '');
                      final newContent = await showDialog<String>(
                        context: context,
                        builder: (ctx) => AlertDialog(
                          title: const Text('Edit Post'),
                          content: TextField(
                            controller: controller,
                            maxLines: 4,
                            decoration: const InputDecoration(
                              hintText: 'Edit your post...',
                              border: OutlineInputBorder(),
                            ),
                          ),
                          actions: [
                            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
                            FilledButton(
                              onPressed: () => Navigator.pop(ctx, controller.text.trim()),
                              child: const Text('Save'),
                            ),
                          ],
                        ),
                      );
                      if (newContent != null && newContent.isNotEmpty && context.mounted) {
                        try {
                          await socialService.updatePost(widget.post.id, content: newContent);
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('Post updated'), backgroundColor: Colors.green),
                            );
                          }
                        } catch (e) {
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text('Failed: $e'), backgroundColor: Colors.red),
                            );
                          }
                        }
                      }
                    } else if (value == 'delete') {
                      final confirm = await showDialog<bool>(
                        context: context,
                        builder: (ctx) => AlertDialog(
                          title: const Text('Delete Post?'),
                          content: const Text('This action cannot be undone.'),
                          actions: [
                            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
                            FilledButton(
                              onPressed: () => Navigator.pop(ctx, true),
                              style: FilledButton.styleFrom(backgroundColor: Colors.red),
                              child: const Text('Delete'),
                            ),
                          ],
                        ),
                      );
                      if (confirm == true && context.mounted) {
                        try {
                          await socialService.deletePost(widget.post.id);
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('Post deleted'), backgroundColor: Colors.red),
                            );
                          }
                        } catch (e) {
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(content: Text('Failed: $e'), backgroundColor: Colors.red),
                            );
                          }
                        }
                      }
                    } else if (value == 'report') {
                      _reportPost();
                    } else if (value == 'repost') {
                      _repostPost();
                    } else if (value == 'copy_link') {
                      _copyLink();
                    } else if (value == 'share') {
                      widget.onShareTap?.call();
                    }
                  },
                  itemBuilder: (ctx) => [
                    if (isOwner)
                      const PopupMenuItem(value: 'edit', child: ListTile(leading: Icon(LucideIcons.pencil), title: Text('Edit'), dense: true)),
                    if (canDelete)
                      PopupMenuItem(value: 'delete', child: ListTile(leading: const Icon(LucideIcons.trash2, color: Colors.red), title: Text(isStaff && !isOwner ? 'Delete (moderation)' : 'Delete', style: const TextStyle(color: Colors.red)), dense: true)),
                    const PopupMenuItem(value: 'repost', child: ListTile(leading: Icon(LucideIcons.repeat2), title: Text('Repost'), dense: true)),
                    const PopupMenuItem(value: 'share', child: ListTile(leading: Icon(LucideIcons.share2), title: Text('Share'), dense: true)),
                    const PopupMenuItem(value: 'copy_link', child: ListTile(leading: Icon(LucideIcons.link), title: Text('Copy link'), dense: true)),
                    if (!isOwner)
                      const PopupMenuItem(value: 'report', child: ListTile(leading: Icon(LucideIcons.flag), title: Text('Report'), dense: true)),
                  ],
                ),
              ],
            ),
          ),
          GestureDetector(
            onDoubleTap: _handleDoubleTapLike,
            child: Stack(
              alignment: Alignment.center,
              children: [
                if (widget.post.images.isNotEmpty)
                  PostImageCarousel(images: widget.post.images)
                else if (widget.post.mediaUrl != null &&
                    widget.post.mediaUrl!.isNotEmpty)
                  _buildSingleMedia(widget.post),
                if (_showBurst)
                  ScaleTransition(
                    scale: _burstAnimation,
                    child: const Icon(Icons.favorite, size: 80, color: Colors.white),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(15),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (widget.post.content != null && widget.post.content!.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: _PostTextBody(
                      content: widget.post.content!,
                      backgroundStyle: widget.post.backgroundStyle,
                      hasMedia: widget.post.images.isNotEmpty ||
                          (widget.post.mediaUrl != null && widget.post.mediaUrl!.isNotEmpty),
                    ),
                  ),
                SocialPostActions(
                  post: widget.post,
                  liked: _liked,
                  likeCount: _likeCount,
                  onLike: _handleLike,
                  onCommentTap: widget.onCommentTap,
                  onShareTap: widget.onShareTap,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Inline video player for a social post. Tap toggles play/pause; failures
/// degrade to a labelled tile instead of a broken black box.
class _PostVideoPlayer extends StatefulWidget {
  const _PostVideoPlayer({required this.url});
  final String url;

  @override
  State<_PostVideoPlayer> createState() => _PostVideoPlayerState();
}

class _PostVideoPlayerState extends State<_PostVideoPlayer> {
  VideoPlayerController? _controller;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    final uri = Uri.tryParse(widget.url);
    if (uri == null) {
      if (mounted) setState(() => _failed = true);
      return;
    }
    final c = VideoPlayerController.networkUrl(uri);
    _controller = c;
    try {
      await c.initialize();
      if (!mounted) return;
      setState(() {});
    } catch (e) {
      debugPrint('Post video init failed: $e');
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final c = _controller;
    if (_failed || c == null || !c.value.isInitialized) {
      return Container(
        height: 180,
        width: double.infinity,
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(LucideIcons.film, size: 34, color: theme.colorScheme.primary),
            const SizedBox(height: 8),
            Text(
              _failed ? 'Video unavailable' : 'Loading video…',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(16),
      child: GestureDetector(
        onTap: () => setState(() {
          c.value.isPlaying ? c.pause() : c.play();
        }),
        child: AspectRatio(
          aspectRatio: c.value.aspectRatio == 0 ? 16 / 9 : c.value.aspectRatio,
          child: Stack(
            alignment: Alignment.center,
            children: [
              VideoPlayer(c),
              if (!c.value.isPlaying)
                Container(
                  width: 56,
                  height: 56,
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.62),
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(LucideIcons.play, color: Colors.white, size: 24),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Audio post tile: plays through the shared background audio handler so
/// playback (and the MiniPlayerBar controls) survive navigating away.
class _PostAudioTile extends ConsumerWidget {
  const _PostAudioTile({required this.url, required this.title});
  final String url;
  final String title;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    return PremiumCard(
      radius: 16,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        children: [
          Container(
            width: 46,
            height: 46,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: theme.colorScheme.primary.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Icon(LucideIcons.music, size: 20, color: theme.colorScheme.primary),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Audio post',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: theme.colorScheme.onSurface,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: 'Play audio',
            icon: Icon(LucideIcons.play, color: theme.colorScheme.primary),
            onPressed: () async {
              final handler = ref.read(audioHandlerProvider);
              final messenger = ScaffoldMessenger.of(context);
              if (handler == null) {
                messenger.showSnackBar(
                  const SnackBar(content: Text('Audio player unavailable')),
                );
                return;
              }
              try {
                await handler.playFromUri(
                  Uri.parse(url),
                  {'title': 'Audio post', 'artist': 'Church Social'},
                );
              } catch (e) {
                messenger.showSnackBar(
                  SnackBar(content: Text('Could not play audio: $e')),
                );
              }
            },
          ),
        ],
      ),
    );
  }
}

class SocialPostActions extends ConsumerStatefulWidget {
  final SocialPost post;
  final bool liked;
  final int likeCount;
  final VoidCallback onLike;
  final VoidCallback? onCommentTap;
  final VoidCallback? onShareTap;
  const SocialPostActions({
    super.key,
    required this.post,
    required this.liked,
    required this.likeCount,
    required this.onLike,
    this.onCommentTap,
    this.onShareTap,
  });

  @override
  ConsumerState<SocialPostActions> createState() => _SocialPostActionsState();
}

class _SocialPostActionsState extends ConsumerState<SocialPostActions> {
  bool _saved = false;
  bool _saveLoading = false;
  late int _commentsCount;

  @override
  void initState() {
    super.initState();
    _commentsCount = widget.post.commentsCount;
    _loadSaveState();
  }

  Future<void> _loadSaveState() async {
    final service = ref.read(socialServiceProvider);
    final saved = await service.isSaved(widget.post.id);
    if (mounted) setState(() => _saved = saved);
  }

  Future<void> _handleSave() async {
    if (_saveLoading) return;
    setState(() => _saveLoading = true);
    try {
      final service = ref.read(socialServiceProvider);
      final nowSaved = await service.toggleSave(widget.post.id);
      if (mounted) {
        setState(() => _saved = nowSaved);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(nowSaved ? "Post saved!" : "Post unsaved!"),
            backgroundColor: nowSaved ? Theme.of(context).primaryColor : Colors.grey,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saveLoading = false);
    }
  }

  Future<void> _handleRepost() async {
    try {
      await Supabase.instance.client
          .rpc('repost_post', params: {'p_post_id': widget.post.id});
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Reposted to your feed'),
          backgroundColor: Colors.green,
        ));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Could not repost: $e'.replaceFirst('Exception: ', '')),
          backgroundColor: Colors.red,
        ));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    return Row(
      children: [
        Expanded(
          child: Row(
            children: [
              GestureDetector(
                onTap: widget.onLike,
                behavior: HitTestBehavior.opaque,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
                  child: TweenAnimationBuilder<double>(
                    tween: Tween(begin: 0, end: widget.liked ? 1 : 0),
                    duration: const Duration(milliseconds: 300),
                    curve: Curves.elasticOut,
                    builder: (context, value, child) {
                      return Transform.scale(scale: 0.7 + value * 0.3, child: child);
                    },
                    child: Icon(
                      LucideIcons.heart,
                      size: 21,
                      color: widget.liked ? const Color(0xFFE11D48) : muted,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  "${widget.likeCount}",
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: widget.liked ? const Color(0xFFE11D48) : muted,
                  ),
                ),
              ),
              const SizedBox(width: 14),
              GestureDetector(
                onTap: widget.onCommentTap,
                behavior: HitTestBehavior.opaque,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    children: [
                      Icon(LucideIcons.messageCircle, size: 21, color: muted),
                      const SizedBox(width: 5),
                      Text(
                        "$_commentsCount",
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          color: muted,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 14),
              GestureDetector(
                onTap: widget.onShareTap,
                behavior: HitTestBehavior.opaque,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
                  child: Icon(LucideIcons.send, size: 21, color: muted),
                ),
              ),
              const SizedBox(width: 14),
              GestureDetector(
                onTap: _handleRepost,
                behavior: HitTestBehavior.opaque,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
                  child: Row(
                    children: [
                      Icon(LucideIcons.repeat2, size: 20, color: muted),
                      if (widget.post.repostCount > 0) ...[
                        const SizedBox(width: 5),
                        Text(
                          '${widget.post.repostCount}',
                          style: theme.textTheme.bodySmall?.copyWith(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w700,
                            color: muted,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
        // Views
        Icon(LucideIcons.eye, size: 16, color: muted.withValues(alpha: 0.8)),
        const SizedBox(width: 4),
        Text(
          '${widget.post.viewsCount}',
          style: theme.textTheme.bodySmall?.copyWith(
            fontSize: 11,
            color: muted.withValues(alpha: 0.8),
          ),
        ),
        const SizedBox(width: 10),
        GestureDetector(
          onTap: _handleSave,
          behavior: HitTestBehavior.opaque,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
            child: Icon(
              _saved ? LucideIcons.bookmark : LucideIcons.bookmark,
              size: 21,
              color: _saved ? theme.colorScheme.primary : muted,
            ),
          ),
        ),
      ],
    );
  }
}

class _PostTextBody extends StatelessWidget {
  const _PostTextBody({
    required this.content,
    this.backgroundStyle,
    this.hasMedia = false,
  });
  final String content;
  final String? backgroundStyle;
  final bool hasMedia;

  static const Map<String, List<Color>> _bgPresets = {
    'sunrise': [Color(0xFFFFDA03), Color(0xFFFFA000)],
    'ocean': [Color(0xFF0F766E), Color(0xFF38BDF8)],
    'royal': [Color(0xFF312E81), Color(0xFF7C3AED)],
    'rose': [Color(0xFFBE123C), Color(0xFFF97316)],
    'forest': [Color(0xFF14532D), Color(0xFF22C55E)],
    'night': [Color(0xFF0F172A), Color(0xFF334155)],
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final styleKey = (backgroundStyle ?? '').trim();
    final useBg = !hasMedia && styleKey.isNotEmpty;
    if (!useBg) {
      return Text(
        content,
        style: theme.textTheme.bodyMedium?.copyWith(
          fontSize: 14,
          height: 1.45,
          color: theme.colorScheme.onSurface,
        ),
      );
    }

    List<Color> colors;
    if (styleKey == 'theme') {
      colors = [theme.colorScheme.primary, theme.colorScheme.secondary];
    } else {
      colors = _bgPresets[styleKey] ?? const [Color(0xFF0F172A), Color(0xFF334155)];
    }

    return Container(
      width: double.infinity,
      constraints: const BoxConstraints(minHeight: 180),
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 28),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: colors,
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(16),
      ),
      alignment: Alignment.center,
      child: Text(
        content,
        textAlign: TextAlign.center,
        style: theme.textTheme.titleMedium?.copyWith(
          fontSize: 22,
          height: 1.35,
          color: Colors.white,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}
