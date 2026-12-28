import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:church_on_app/core/services/deep_links.dart';
import 'package:church_on_app/core/widgets/app_image.dart';
import 'package:church_on_app/core/widgets/branded_stream_poster.dart';
import 'package:share_plus/share_plus.dart';
import 'package:church_on_app/features/connect/data/klips_feed_signal.dart';
import 'package:church_on_app/features/connect/data/social_service.dart';
import 'package:church_on_app/features/finance/presentation/lipila_payment_gateway.dart';
import 'package:church_on_app/features/finance/data/finance_service.dart';

class KingdomKlipsScreen extends ConsumerStatefulWidget {
  const KingdomKlipsScreen({super.key});

  @override
  ConsumerState<KingdomKlipsScreen> createState() => KingdomKlipsScreenState();
}

class KingdomKlipsScreenState extends ConsumerState<KingdomKlipsScreen>
    with WidgetsBindingObserver {
  late PageController _pageController;
  late Future<List<Map<String, dynamic>>> _klipsFuture;
  int _currentPage = 0;
  bool _forYouMode = true;
  String? _fetchError;
  static const int _pageSize = 20;
  bool _loadingMore = false;
  bool _hasMore = true;
  List<Map<String, dynamic>> _klips = [];

  void refresh() {
    _hasMore = true;
    _klips = [];
    setState(() {
      _klipsFuture = _fetchKlips(reset: true);
    });
  }

  Future<List<Map<String, dynamic>>> _fetchKlips({bool reset = false}) async {
    _fetchError = null;
    if (reset) {
      _loadingMore = false;
      _hasMore = true;
      _klips = [];
    }
    try {
      final userId = (Supabase.instance.client.auth.currentUser ?? Supabase.instance.client.auth.currentSession?.user)?.id;
      final from = reset ? 0 : _klips.length;
      final to = from + _pageSize - 1;
      final page = List<Map<String, dynamic>>.from(
        await Supabase.instance.client
            .from('klips')
            .select(
              'id, video_url, user_name, description, user_avatar, amen_count, comments_count, is_audio, created_at, user_id',
            )
            // `created_at` is nullable; a DESC NULLS FIRST default ordering used to
            // push freshly-posted rows with a NULL timestamp off the first page.
            .order('created_at', ascending: false, nullsFirst: false)
            .range(from, to),
      );

      _hasMore = page.length == _pageSize;

      // Klip rows store a name/avatar snapshot from upload time. Overlay the
      // author's live profile so a renamed member is shown correctly.
      final authorIds = page
          .map((k) => k['user_id']?.toString() ?? '')
          .where((id) => id.isNotEmpty)
          .toSet();
      if (authorIds.isNotEmpty) {
        final cards = await ref
            .read(socialServiceProvider)
            .fetchProfileCards(authorIds);
        for (final k in page) {
          final card = cards[k['user_id']?.toString() ?? ''];
          if (card == null) continue;
          final name = card['full_name']?.toString().trim() ?? '';
          if (name.isNotEmpty) k['user_name'] = name;
          final avatar = card['avatar_url']?.toString() ?? '';
          if (avatar.isNotEmpty) k['user_avatar'] = avatar;
        }
      }

      // Merge (dedupe by id) so a refresh/loadMore never shows the same Klip twice.
      final seen = _klips.map((k) => k['id']).toSet();
      for (final k in page) {
        if (seen.add(k['id'])) _klips.add(k);
      }

      // "For You" ranks by engagement; "Latest" keeps chronological order.
      if (_forYouMode && userId != null) {
        try {
          final likedKlips = await Supabase.instance.client
              .from('klip_likes')
              .select('klip_id')
              .eq('user_id', userId);
          final likedIds = (likedKlips as List)
              .map((e) => (e['klip_id'] ?? '').toString())
              .where((s) => s.isNotEmpty)
              .toSet();
          for (final k in _klips) {
            final engagement =
                ((k['amen_count'] ?? 0) as num).toInt() +
                ((k['comments_count'] ?? 0) as num).toInt() * 2;
            final isMine = k['user_id'] != null && k['user_id'] == userId;
            final isLiked = likedIds.contains(k['id']?.toString());
            k['_score'] =
                engagement + (isMine ? 100000 : 0) - (isLiked ? 1000 : 0);
          }
          _klips.sort((a, b) {
            final cmp = ((b['_score'] ?? 0) as int).compareTo(
              (a['_score'] ?? 0) as int,
            );
            // `List.sort` is NOT stable in Dart: without a tie-breaker equal
            // scores reshuffle on every page load, so the feed jumped around.
            if (cmp != 0) return cmp;
            return (b['created_at']?.toString() ?? '').compareTo(
              a['created_at']?.toString() ?? '',
            );
          });
        } catch (e) {
          debugPrint('Recommendation scoring failed, using chronological: $e');
        }
      } else if (userId != null) {
        _klips.sort((a, b) {
          final aMine = a['user_id'] == userId;
          final bMine = b['user_id'] == userId;
          if (aMine != bMine) return aMine ? -1 : 1;
          return (b['created_at']?.toString() ?? '').compareTo(
            a['created_at']?.toString() ?? '',
          );
        });
      }

      return List<Map<String, dynamic>>.from(_klips);
    } catch (e) {
      debugPrint('Failed to fetch klips: $e');
      _fetchError = e.toString().replaceFirst('Exception: ', '');
      return List<Map<String, dynamic>>.from(_klips);
    }
  }

  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore) return;
    _loadingMore = true;
    try {
      final more = await _fetchKlips(reset: false);
      if (mounted) setState(() => _klipsFuture = Future.value(more));
    } finally {
      _loadingMore = false;
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _pageController = PageController();
    _klipsFuture = _fetchKlips();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } else if (state == AppLifecycleState.resumed) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _pageController.dispose();
    // The feed hides the system UI while it is open. Restoring edge-to-edge
    // (the app-wide default) matters: the old code re-applied immersive mode
    // here, so after leaving Klips the status bar and bottom navigation stayed
    // hidden on every other screen.
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // A Klip posted from the Create Klip screen bumps this counter; refetch so
    // the fresh row appears without an app restart.
    ref.listen<int>(klipsFeedRefreshProvider, (previous, next) {
      if (previous != next) refresh();
    });
    return Scaffold(
      backgroundColor: Colors.black,
      body: FutureBuilder<List<Map<String, dynamic>>>(
        future: _klipsFuture,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const Center(
              child: CircularProgressIndicator(color: Color(0xFFFFD700)),
            );
          }
          final klips = snapshot.data ?? [];
          if (klips.isEmpty) {
            final err = _fetchError;
            return Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(
                    err != null ? LucideIcons.alertTriangle : LucideIcons.video,
                    size: 64,
                    color: err != null ? Colors.orangeAccent : Colors.grey[700],
                  ),
                  const SizedBox(height: 16),
                  Text(
                    err != null ? 'Could not load Klips' : 'No Klips yet',
                    style: const TextStyle(color: Colors.white70, fontSize: 16),
                  ),
                  const SizedBox(height: 8),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 32),
                    child: Text(
                      err ?? 'Church leaders can upload short-form videos',
                      textAlign: TextAlign.center,
                      style: const TextStyle(color: Colors.grey, fontSize: 12),
                    ),
                  ),
                  if (err != null) ...[
                    const SizedBox(height: 16),
                    OutlinedButton.icon(
                      onPressed: refresh,
                      icon: const Icon(LucideIcons.refreshCw, size: 16),
                      label: const Text('RETRY'),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFFFFD700),
                        side: const BorderSide(color: Color(0xFFFFD700)),
                      ),
                    ),
                  ],
                ],
              ),
            );
          }

          return Stack(
            children: [
              RefreshIndicator(
                color: const Color(0xFFFFD700),
                backgroundColor: Colors.black,
                onRefresh: () async {
                  final fresh = await _fetchKlips(reset: true);
                  if (mounted) {
                    setState(() => _klipsFuture = Future.value(fresh));
                  }
                },
                child: PageView.builder(
                  physics: const AlwaysScrollableScrollPhysics(),
                  controller: _pageController,
                  scrollDirection: Axis.vertical,
                  itemCount: klips.length,
                  onPageChanged: (index) {
                    setState(() => _currentPage = index);
                    if (index >= klips.length - 2) _loadMore();
                  },
                  itemBuilder: (context, index) {
                    final k = klips[index];
                    final myId = (Supabase.instance.client.auth.currentUser ?? Supabase.instance.client.auth.currentSession?.user)?.id;
                    final owner = myId != null && k['user_id'] == myId;
                    return VideoClipPlayer(
                      key: ValueKey(k['id'] ?? index),
                      videoUrl: k['video_url'] ?? '',
                      author: k['user_name'] ?? '@user',
                      handle:
                          '@${(k['user_name'] ?? 'user').toString().toLowerCase().replaceAll(' ', '_')}',
                      caption: k['description'] ?? '',
                      avatarUrl: k['user_avatar'] ?? '',
                      initialAmenCount: k['amen_count'] ?? 0,
                      initialCommentsCount: k['comments_count'] ?? 0,
                      klipId: k['id']?.toString(),
                      isAudio: k['is_audio'] == true,
                      isActive: index == _currentPage,
                      isOwner: owner,
                      onDeleted: () {
                        setState(() {
                          _klips.removeWhere((x) => x['id'] == k['id']);
                          _klipsFuture = Future.value(
                            List<Map<String, dynamic>>.from(_klips),
                          );
                          if (_currentPage >= _klips.length &&
                              _currentPage > 0) {
                            _currentPage = _klips.length - 1;
                          }
                        });
                      },
                      onEdited: (newCaption) {
                        setState(() {
                          k['description'] = newCaption;
                          _klipsFuture = Future.value(
                            List<Map<String, dynamic>>.from(_klips),
                          );
                        });
                      },
                    );
                  },
                ),
              ),
              SafeArea(
                child: Padding(
                  padding: const EdgeInsets.only(left: 10, top: 8, right: 10),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      IconButton(
                        icon: const Icon(
                          LucideIcons.arrowLeft,
                          color: Colors.white,
                          size: 28,
                        ),
                        onPressed: () => Navigator.pop(context),
                      ),
                      IconButton(
                        icon: const Icon(
                          LucideIcons.plusCircle,
                          color: Colors.white,
                          size: 28,
                        ),
                        tooltip: 'Create Klip',
                        onPressed: () => context.push('/create-klip'),
                      ),
                    ],
                  ),
                ),
              ),
              SafeArea(
                child: Align(
                  alignment: Alignment.topCenter,
                  child: Padding(
                    padding: const EdgeInsets.only(top: 24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const Icon(
                              LucideIcons.flame,
                              color: Color(0xFFFFD700),
                              size: 18,
                            ),
                            const SizedBox(width: 8),
                            const Text(
                              'Klips',
                              style: TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.w900,
                                fontSize: 17,
                                letterSpacing: 0.5,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 10),
                        Container(
                          decoration: BoxDecoration(
                            color: Colors.black45,
                            borderRadius: BorderRadius.circular(20),
                          ),
                          padding: const EdgeInsets.all(3),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              GestureDetector(
                                onTap: () {
                                  setState(() => _forYouMode = true);
                                  refresh();
                                },
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                    vertical: 6,
                                  ),
                                  decoration: BoxDecoration(
                                    color: _forYouMode
                                        ? const Color(0xFFFFD700)
                                        : Colors.transparent,
                                    borderRadius: BorderRadius.circular(16),
                                  ),
                                  child: Text(
                                    'For You',
                                    style: TextStyle(
                                      color: _forYouMode
                                          ? Colors.black
                                          : Colors.white70,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ),
                              GestureDetector(
                                onTap: () {
                                  setState(() => _forYouMode = false);
                                  refresh();
                                },
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 16,
                                    vertical: 6,
                                  ),
                                  decoration: BoxDecoration(
                                    color: !_forYouMode
                                        ? const Color(0xFFFFD700)
                                        : Colors.transparent,
                                    borderRadius: BorderRadius.circular(16),
                                  ),
                                  child: Text(
                                    'Latest',
                                    style: TextStyle(
                                      color: !_forYouMode
                                          ? Colors.black
                                          : Colors.white70,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class VideoClipPlayer extends StatefulWidget {
  final String videoUrl;
  final String author;
  final String handle;
  final String caption;
  final String avatarUrl;
  final int initialAmenCount;
  final int initialCommentsCount;
  final String? klipId;
  final bool isAudio;
  final bool isActive;
  final bool isOwner;
  final VoidCallback? onDeleted;
  final ValueChanged<String>? onEdited;

  const VideoClipPlayer({
    super.key,
    required this.videoUrl,
    required this.author,
    required this.handle,
    required this.caption,
    required this.avatarUrl,
    required this.initialAmenCount,
    required this.initialCommentsCount,
    this.klipId,
    this.isAudio = false,
    this.isActive = true,
    this.isOwner = false,
    this.onDeleted,
    this.onEdited,
  });

  @override
  State<VideoClipPlayer> createState() => _VideoClipPlayerState();
}

class _VideoClipPlayerState extends State<VideoClipPlayer>
    with TickerProviderStateMixin {
  VideoPlayerController? _vc;
  late AnimationController _amenBurstAnim;
  late AnimationController _spinAnim;

  bool _isInitialized = false;
  bool _videoError = false;
  bool _showAmenBurst = false;
  bool _isLiked = false;
  bool _isMuted = false;
  late int _amenCount;
  late int _commentsCount;
  bool _tabVisible = true;
  List<Map<String, dynamic>> _klipComments = const [];
  late Future<List<Map<String, dynamic>>> _commentsFuture;
  bool _isSaved = false;
  final TextEditingController _commentCtrl = TextEditingController();
  TabController? _tabController;

  @override
  void initState() {
    super.initState();
    _amenCount = widget.initialAmenCount;
    _commentsCount = widget.initialCommentsCount;
    _commentsFuture = _loadComments();
    _loadSavedState();
    _loadLikedState();

    _amenBurstAnim = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 500),
    );
    _spinAnim = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 12),
    )..repeat();

    if (widget.isActive && widget.videoUrl.isNotEmpty) {
      _initPlayer();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final newController = DefaultTabController.maybeOf(context);
    if (newController != _tabController) {
      _tabController?.removeListener(_onTabChanged);
      _tabController = newController;
      _tabController?.addListener(_onTabChanged);
    }
  }

  void _onTabChanged() {
    if (_tabController != null && mounted) {
      final visible = _tabController!.index == 0;
      if (visible != _tabVisible) {
        setState(() => _tabVisible = visible);
        if (visible &&
            widget.isActive &&
            _vc != null &&
            !_vc!.value.isPlaying) {
          _vc!.play();
        } else if (!visible && _vc != null && _vc!.value.isPlaying) {
          _vc!.pause();
        }
      }
    }
  }

  @override
  void didUpdateWidget(VideoClipPlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isActive && !oldWidget.isActive) {
      // Became active — initialize and play
      if (_vc == null && widget.videoUrl.isNotEmpty) {
        _initPlayer();
      } else if (_vc != null && !_vc!.value.isPlaying) {
        _vc!.play();
      }
    } else if (!widget.isActive && oldWidget.isActive) {
      // Became inactive — pause
      if (_vc != null && _vc!.value.isPlaying) {
        _vc!.pause();
      }
    }
  }

  void _initPlayer() {
    _vc = VideoPlayerController.networkUrl(Uri.parse(widget.videoUrl))
      ..initialize()
          .then((_) {
            if (mounted) {
              setState(() => _isInitialized = true);
              _vc!.setVolume(_isMuted ? 0 : 1);
              _vc!.play();
              _vc!.setLooping(true);
            }
          })
          .catchError((Object e) {
            debugPrint('Klip video init failed: $e');
            if (mounted) setState(() => _videoError = true);
          });
  }

  @override
  void dispose() {
    _tabController?.removeListener(_onTabChanged);
    _vc?.dispose();
    _amenBurstAnim.dispose();
    _spinAnim.dispose();
    _commentCtrl.dispose();
    super.dispose();
  }

  void _handleDoubleTap() {
    _triggerAmen();
  }

  void _triggerAmen() async {
    HapticFeedback.mediumImpact();
    setState(() {
      _isLiked = !_isLiked;
      _amenCount += _isLiked ? 1 : -1;
      _showAmenBurst = _isLiked;
    });
    if (_isLiked) {
      _amenBurstAnim.forward(from: 0);
    }
    await Future.delayed(const Duration(milliseconds: 700));
    if (mounted) setState(() => _showAmenBurst = false);

    if (widget.klipId != null) {
      try {
        // Atomic server-side increment: writing the local absolute count
        // lost concurrent Amens and let a stale value overwrite the server.
        await Supabase.instance.client.rpc(
          'increment_klip_amen',
          params: {'p_klip_id': widget.klipId, 'p_delta': _isLiked ? 1 : -1},
        );
      } catch (e) {
        debugPrint('Failed to sync amen count: $e');
      }

      try {
        final userId = (Supabase.instance.client.auth.currentUser ?? Supabase.instance.client.auth.currentSession?.user)?.id;
        if (userId != null && _isLiked) {
          await Supabase.instance.client.from('klip_likes').upsert({
            'user_id': userId,
            'klip_id': widget.klipId,
          });
        } else if (userId != null && !_isLiked) {
          await Supabase.instance.client
              .from('klip_likes')
              .delete()
              .eq('user_id', userId)
              .eq('klip_id', widget.klipId!);
        }
      } catch (e) {
        debugPrint('Error toggling klip like: $e');
      }
    }
  }

  void _showOwnerMenu() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF111827),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 8, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 36,
                height: 4,
                margin: const EdgeInsets.only(bottom: 8),
                decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const ListTile(
                dense: true,
                title: Text(
                  'Manage this Klip',
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              ListTile(
                leading: const Icon(
                  LucideIcons.pencil,
                  color: Color(0xFFFFD700),
                ),
                title: const Text(
                  'Edit caption',
                  style: TextStyle(color: Colors.white),
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  _editCaption();
                },
              ),
              ListTile(
                leading: const Icon(
                  LucideIcons.trash2,
                  color: Colors.redAccent,
                ),
                title: const Text(
                  'Delete Klip',
                  style: TextStyle(color: Colors.redAccent),
                ),
                onTap: () {
                  Navigator.pop(ctx);
                  _confirmDelete();
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _editCaption() async {
    final ctrl = TextEditingController(text: widget.caption);
    final next = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF111827),
        title: const Text(
          'Edit caption',
          style: TextStyle(color: Colors.white),
        ),
        content: TextField(
          controller: ctrl,
          maxLines: 4,
          maxLength: 2200,
          style: const TextStyle(color: Colors.white),
          decoration: const InputDecoration(
            hintText: 'Caption',
            hintStyle: TextStyle(color: Colors.white38),
            enabledBorder: UnderlineInputBorder(
              borderSide: BorderSide(color: Colors.white24),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (next == null || next == widget.caption || widget.klipId == null) return;
    try {
      await Supabase.instance.client
          .from('klips')
          .update({'description': next})
          .eq('id', widget.klipId!)
          .eq('user_id', (Supabase.instance.client.auth.currentUser ?? Supabase.instance.client.auth.currentSession?.user)?.id ?? '');
      if (!mounted) return;
      widget.onEdited?.call(next);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Klip updated.')));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Could not update Klip: $e')));
    }
  }

  Future<void> _confirmDelete() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF111827),
        title: const Text(
          'Delete this Klip?',
          style: TextStyle(color: Colors.white),
        ),
        content: const Text(
          'This removes the Klip for everyone. This cannot be undone.',
          style: TextStyle(color: Colors.white70),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true || widget.klipId == null) return;
    try {
      await Supabase.instance.client
          .from('klips')
          .delete()
          .eq('id', widget.klipId!)
          .eq('user_id', (Supabase.instance.client.auth.currentUser ?? Supabase.instance.client.auth.currentSession?.user)?.id ?? '');
      if (!mounted) return;
      widget.onDeleted?.call();
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Klip deleted.')));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Could not delete Klip: $e')));
    }
  }

  void _togglePlayPause() {
    if (_vc == null) return;
    setState(() {
      _vc!.value.isPlaying ? _vc!.pause() : _vc!.play();
    });
  }

  Future<void> _loadSavedState() async {
    final userId = (Supabase.instance.client.auth.currentUser ?? Supabase.instance.client.auth.currentSession?.user)?.id;
    if (widget.klipId == null || userId == null) return;
    try {
      final row = await Supabase.instance.client
          .from('saved_klips')
          .select('id')
          .eq('user_id', userId)
          .eq('klip_id', widget.klipId!)
          .maybeSingle();
      if (mounted) setState(() => _isSaved = row != null);
    } catch (e) {
      debugPrint('Failed to load klip save state: $e');
    }
  }

  Future<void> _loadLikedState() async {
    final userId = (Supabase.instance.client.auth.currentUser ?? Supabase.instance.client.auth.currentSession?.user)?.id;
    if (widget.klipId == null || userId == null) return;
    try {
      final row = await Supabase.instance.client
          .from('klip_likes')
          .select('id')
          .eq('user_id', userId)
          .eq('klip_id', widget.klipId!)
          .maybeSingle();
      // Without this the first Amen tap on an already-liked Klip incremented
      // the counter again instead of removing the like.
      if (mounted && row != null) setState(() => _isLiked = true);
    } catch (e) {
      debugPrint('Failed to load klip like state: $e');
    }
  }

  Future<void> _toggleSave() async {
    final userId = (Supabase.instance.client.auth.currentUser ?? Supabase.instance.client.auth.currentSession?.user)?.id;
    if (widget.klipId == null || userId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Sign in to save Klips.'),
          backgroundColor: Colors.orange,
        ),
      );
      return;
    }
    final next = !_isSaved;
    setState(() => _isSaved = next);
    try {
      if (next) {
        await Supabase.instance.client.from('saved_klips').upsert({
          'user_id': userId,
          'klip_id': widget.klipId,
        }, onConflict: 'user_id,klip_id');
      } else {
        await Supabase.instance.client
            .from('saved_klips')
            .delete()
            .eq('user_id', userId)
            .eq('klip_id', widget.klipId!);
      }
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            next
                ? 'Klip saved to your library!'
                : 'Klip removed from your library.',
          ),
          backgroundColor: Colors.green,
          duration: const Duration(seconds: 2),
        ),
      );
    } catch (e) {
      if (mounted) setState(() => _isSaved = !next);
      debugPrint('Failed to save klip: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not update your saved Klips. Please try again.')),
        );
      }
    }
  }

  Future<List<Map<String, dynamic>>> _loadComments() async {
    if (widget.klipId == null) return const [];
    try {
      final rows = await Supabase.instance.client
          .from('klip_comments')
          .select('id, content, user_name, user_id, created_at')
          .eq('klip_id', widget.klipId!)
          .order('created_at', ascending: true)
          .limit(100);
      return List<Map<String, dynamic>>.from(rows as List);
    } catch (e) {
      debugPrint('Failed to load klip comments: $e');
      return const [];
    }
  }

  void _openComments() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.grey.shade900,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (_) => StatefulBuilder(
        builder: (ctx, setModal) => Padding(
          padding: EdgeInsets.only(
            bottom: MediaQuery.of(ctx).viewInsets.bottom + 16,
            left: 20,
            right: 20,
            top: 16,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 48,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.white24,
                  borderRadius: BorderRadius.circular(4),
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  const Icon(
                    LucideIcons.messageSquare,
                    color: Colors.white,
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '$_commentsCount Comments',
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              SizedBox(
                height: 240,
                child: FutureBuilder<List<Map<String, dynamic>>>(
                  future: _commentsFuture,
                  builder: (context, snap) {
                    if (snap.connectionState == ConnectionState.waiting &&
                        !snap.hasData) {
                      return const Center(
                        child: CircularProgressIndicator(strokeWidth: 2),
                      );
                    }
                    final comments = snap.data ?? _klipComments;
                    if (comments.isEmpty) {
                      return Center(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              LucideIcons.messageSquare,
                              size: 40,
                              color: Colors.grey[600],
                            ),
                            const SizedBox(height: 12),
                            const Text(
                              'No comments yet',
                              style: TextStyle(
                                color: Colors.white54,
                                fontSize: 13,
                              ),
                            ),
                            const SizedBox(height: 4),
                            const Text(
                              'Be the first to say Amen!',
                              style: TextStyle(
                                color: Colors.white38,
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ),
                      );
                    }
                    return ListView.separated(
                      itemCount: comments.length,
                      separatorBuilder: (_, __) => const SizedBox(height: 12),
                      itemBuilder: (context, i) {
                        final c = comments[i];
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            CircleAvatar(
                              radius: 14,
                              backgroundColor: Colors.amber.withAlpha(40),
                              child: Text(
                                (c['user_name']?.toString().isNotEmpty == true
                                    ? c['user_name'].toString()[0].toUpperCase()
                                    : 'U'),
                                style: const TextStyle(
                                  color: Color(0xFFFFD700),
                                  fontSize: 12,
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: RichText(
                                text: TextSpan(
                                  children: [
                                    TextSpan(
                                      text: '${c['user_name'] ?? 'User'} ',
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontWeight: FontWeight.w700,
                                        fontSize: 13,
                                      ),
                                    ),
                                    TextSpan(
                                      text: c['content']?.toString() ?? '',
                                      style: const TextStyle(
                                        color: Colors.white70,
                                        fontSize: 13,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        );
                      },
                    );
                  },
                ),
              ),
              const SizedBox(height: 8),
              Container(
                decoration: BoxDecoration(
                  color: Colors.white10,
                  borderRadius: BorderRadius.circular(30),
                ),
                child: Row(
                  children: [
                    const SizedBox(width: 16),
                    Expanded(
                      child: TextField(
                        controller: _commentCtrl,
                        style: const TextStyle(color: Colors.white),
                        decoration: const InputDecoration(
                          hintText: 'Add your amen...',
                          hintStyle: TextStyle(color: Colors.white38),
                          border: InputBorder.none,
                        ),
                      ),
                    ),
                    IconButton(
                      icon: const Icon(
                        LucideIcons.send,
                        color: Color(0xFFFFD700),
                      ),
                      onPressed: () async {
                        final text = _commentCtrl.text.trim();
                        if (text.isNotEmpty && widget.klipId != null) {
                          try {
                            final userId =
                                (Supabase.instance.client.auth.currentUser ?? Supabase.instance.client.auth.currentSession?.user)?.id;
                            String? userName;
                            if (userId != null) {
                              final profile = await Supabase.instance.client
                                  .from('profiles')
                                  .select('full_name, username')
                                  .eq('id', userId)
                                  .maybeSingle();
                              userName = profile != null
                                  ? (profile['full_name'] ??
                                        profile['username'] ??
                                        'User')
                                  : 'User';
                            }
                            await Supabase.instance.client
                                .from('klip_comments')
                                .insert({
                                  'klip_id': widget.klipId,
                                  'content': text,
                                  'user_id': userId,
                                  'user_name': userName ?? 'User',
                                });
                            setModal(() => _commentsCount++);
                            _commentCtrl.clear();
                            try {
                              await Supabase.instance.client.rpc(
                                'increment_klip_comments',
                                params: {
                                  'p_klip_id': widget.klipId,
                                  'p_delta': 1,
                                },
                              );
                            } catch (e) {
                              debugPrint(
                                'Failed to sync klip comment count: $e',
                              );
                            }
                            final fresh = await _loadComments();
                            if (!mounted) return;
                            setState(() {
                              _klipComments = fresh;
                              // The FutureBuilder already resolved the OLD
                              // future, so updating the list alone would keep
                              // showing the pre-comment list.
                              _commentsFuture = Future.value(fresh);
                            });
                            setModal(() {});
                          } catch (e) {
                            debugPrint('Failed to post comment: $e');
                            if (mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                const SnackBar(
                                  content: Text('Could not post your comment. Please try again.'),
                                ),
                              );
                            }
                          }
                        }
                      },
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onDoubleTap: _handleDoubleTap,
      onTap: _togglePlayPause,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (widget.isAudio)
            Container(
              color: const Color(0xFF0F172A),
              child: Center(
                child: RotationTransition(
                  turns: _spinAnim,
                  child: Container(
                    width: 200,
                    height: 200,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: const Color(0xFFFFD700),
                        width: 4,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.amber.withValues(alpha: 0.4),
                          blurRadius: 40,
                          spreadRadius: 10,
                        ),
                      ],
                    ),
                    clipBehavior: Clip.antiAlias,
                    child: const Icon(
                      LucideIcons.music,
                      color: Colors.white38,
                      size: 60,
                    ),
                  ),
                ),
              ),
            )
          else if (_isInitialized &&
              _vc != null &&
              _vc!.value.size.width > 0 &&
              _vc!.value.size.height > 0)
            SizedBox.expand(
              child: FittedBox(
                fit: BoxFit.cover,
                child: SizedBox(
                  width: _vc!.value.size.width,
                  height: _vc!.value.size.height,
                  child: VideoPlayer(_vc!),
                ),
              ),
            )
          else if (_isInitialized && _vc != null)
            // Audio-only source (or a video whose dimensions are not ready):
            // a zero-size child inside FittedBox is what produced layout
            // assertions. Show the audio stage instead.
            Container(
              color: const Color(0xFF0F172A),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    RotationTransition(
                      turns: _spinAnim,
                      child: Container(
                        width: 180,
                        height: 180,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: const Color(0xFFFFD700),
                            width: 4,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.amber.withValues(alpha: 0.35),
                              blurRadius: 36,
                              spreadRadius: 8,
                            ),
                          ],
                        ),
                        clipBehavior: Clip.antiAlias,
                        child: const Icon(
                          LucideIcons.music,
                          color: Colors.white38,
                          size: 56,
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    const Text(
                      'Audio Klip',
                      style: TextStyle(
                        color: Colors.white54,
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        letterSpacing: 1.2,
                      ),
                    ),
                  ],
                ),
              ),
            )
          else
            Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const BrandLogoMark(size: 92, padding: 14),
                  if (_videoError) ...[
                    const SizedBox(height: 12),
                    const Text(
                      'Video unavailable',
                      style: TextStyle(color: Colors.white54, fontSize: 13),
                    ),
                    TextButton(
                      onPressed: () {
                        _vc?.dispose();
                        _vc = null;
                        setState(() => _videoError = false);
                        _initPlayer();
                      },
                      child: const Text(
                        'RETRY',
                        style: TextStyle(color: Color(0xFFFFD700)),
                      ),
                    ),
                  ],
                ],
              ),
            ),

          Container(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Colors.black.withValues(alpha: 0.25),
                  Colors.transparent,
                  Colors.transparent,
                  Colors.black.withValues(alpha: 0.8),
                ],
              ),
            ),
          ),

          if (_showAmenBurst)
            Center(
              child: ScaleTransition(
                scale: CurvedAnimation(
                  parent: _amenBurstAnim,
                  curve: Curves.elasticOut,
                ),
                child: const Icon(
                  LucideIcons.flame,
                  color: Color(0xFFFFD700),
                  size: 110,
                ),
              ),
            ),

          if (_isInitialized &&
              _vc != null &&
              !_vc!.value.isPlaying &&
              !_showAmenBurst)
            Center(
              child: Container(
                padding: const EdgeInsets.all(20),
                decoration: const BoxDecoration(
                  color: Colors.black38,
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.play_arrow_rounded,
                  color: Colors.white,
                  size: 56,
                ),
              ),
            ),

          // Klip brand stamp (TikTok-style watermark).
          Positioned(
            right: 18,
            bottom: 300,
            child: IgnorePointer(
              child: Opacity(
                opacity: 0.22,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: const [
                    Icon(LucideIcons.flame, color: Colors.white, size: 30),
                    SizedBox(height: 2),
                    Text(
                      'KLIP',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 10,
                        fontWeight: FontWeight.w900,
                        letterSpacing: 2.2,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),

          if (widget.isOwner)
            Positioned(
              top: MediaQuery.of(context).padding.top + 52,
              right: 12,
              child: Material(
                color: Colors.black38,
                shape: const CircleBorder(),
                child: IconButton(
                  tooltip: 'Manage Klip',
                  icon: const Icon(
                    LucideIcons.moreVertical,
                    color: Colors.white,
                    size: 22,
                  ),
                  onPressed: _showOwnerMenu,
                ),
              ),
            ),

          Positioned(
            bottom: 110,
            left: 16,
            right: 90,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    CircleAvatar(
                      radius: 18,
                      backgroundColor: const Color(0xFF0F172A),
                      child: widget.avatarUrl.isNotEmpty
                          ? ClipOval(
                              child: AppImage(
                                widget.avatarUrl,
                                width: 36,
                                height: 36,
                                fit: BoxFit.cover,
                              ),
                            )
                          : Text(
                              (widget.author.isNotEmpty
                                      ? widget.author[0]
                                      : 'K')
                                  .toUpperCase(),
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                    ),
                    const SizedBox(width: 10),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          widget.author,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w900,
                            fontSize: 14,
                          ),
                        ),
                        Text(
                          widget.handle,
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.65),
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(width: 10),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFFFFD700),
                        borderRadius: BorderRadius.circular(4),
                      ),
                      child: const Text(
                        'KLIP',
                        style: TextStyle(
                          color: Colors.black,
                          fontSize: 11,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 0.5,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  widget.caption,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 14,
                    height: 1.45,
                  ),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),

          Positioned(
            bottom: 110,
            right: 14,
            child: Column(
              // min: a max-size column of 6 actions + gaps overflows on short
              // screens (RenderFlex overflow), and tighter gaps keep it above
              // the caption on small phones.
              mainAxisSize: MainAxisSize.min,
              children: [
                _ActionBtn(
                  icon: LucideIcons.flame,
                  label: _amenCount > 0 ? _formatCount(_amenCount) : 'Amen',
                  color: _isLiked ? const Color(0xFFFFD700) : Colors.white,
                  onTap: _triggerAmen,
                ),
                const SizedBox(height: 12),
                _ActionBtn(
                  icon: LucideIcons.messageSquare,
                  label: _formatCount(_commentsCount),
                  onTap: _openComments,
                ),
                const SizedBox(height: 12),
                _ActionBtn(
                  icon: LucideIcons.share2,
                  label: 'Share',
                  onTap: () async {
                    final shareText =
                        'Watch this Klip on Church On App!\n${widget.caption}\n\n'
                        '${widget.klipId != null ? DeepLinks.klip(widget.klipId!) : DeepLinks.klips()}';
                    try {
                      await SharePlus.instance.share(ShareParams(text: shareText));
                    } catch (e) {
                      debugPrint('Klip share failed: $e');
                    }
                  },
                ),
                const SizedBox(height: 12),
                _ActionBtn(
                  icon: LucideIcons.bookmark,
                  label: _isSaved ? 'Saved' : 'Save',
                  color: _isSaved ? const Color(0xFFFFD700) : Colors.white,
                  onTap: _toggleSave,
                ),
                const SizedBox(height: 12),
                _ActionBtn(
                  icon: _isMuted ? LucideIcons.volumeX : LucideIcons.volume2,
                  label: _isMuted ? 'Unmute' : 'Mute',
                  onTap: () {
                    final next = !_isMuted;
                    setState(() => _isMuted = next);
                    _vc?.setVolume(next ? 0 : 1);
                  },
                ),
                const SizedBox(height: 12),
                _ActionBtn(
                  icon: LucideIcons.heart,
                  label: 'Give',
                  color: const Color(0xFFE91E63),
                  onTap: () {
                    showModalBottomSheet(
                      context: context,
                      isScrollControlled: true,
                      backgroundColor: Colors.transparent,
                      builder: (ctx) => Container(
                        height: MediaQuery.of(ctx).size.height * 0.85,
                        decoration: BoxDecoration(
                          color: Theme.of(context).scaffoldBackgroundColor,
                          borderRadius: BorderRadius.vertical(
                            top: Radius.circular(24),
                          ),
                        ),
                        child: LipilaPaymentGateway(
                          amount: 50.0,
                          description: "Klip Offering",
                          category: "offering",
                          onComplete: (success, txId) async {
                            if (success) {
                              Navigator.pop(ctx);
                              // Capture before the await — avoids the
                              // BuildContext-across-async-gap lint.
                              final messenger = ScaffoldMessenger.of(context);
                              // Giving history + coin reward. The old flow
                              // collected the money via Lipila but never
                              // logged the offering anywhere.
                              try {
                                if (txId != null) {
                                  await FinanceService(
                                    Supabase.instance.client,
                                  ).logTransaction(
                                    50.0,
                                    'offering',
                                    txId,
                                    recipientName: 'Klip Offering',
                                  );
                                }
                              } catch (e) {
                                debugPrint(
                                  'klip offering logTransaction failed: $e',
                                );
                              }
                              messenger.showSnackBar(
                                const SnackBar(
                                  content: Text(
                                    "Offering received! God bless your generous giving.",
                                  ),
                                  backgroundColor: Colors.green,
                                ),
                              );
                            }
                          },
                        ),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),

          if (_isInitialized && _vc != null)
            Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              child: VideoProgressIndicator(
                _vc!,
                allowScrubbing: true,
                colors: const VideoProgressColors(
                  playedColor: Color(0xFFFFD700),
                  bufferedColor: Colors.white24,
                  backgroundColor: Colors.white12,
                ),
              ),
            ),
        ],
      ),
    );
  }

  String _formatCount(int count) {
    if (count >= 1000) return '${(count / 1000).toStringAsFixed(1)}K';
    return count.toString();
  }
}

class _ActionBtn extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback? onTap;

  const _ActionBtn({
    required this.icon,
    required this.label,
    this.color = Colors.white,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: const BoxDecoration(
              color: Colors.black45,
              shape: BoxShape.circle,
            ),
            child: Icon(icon, color: color, size: 27),
          ),
          const SizedBox(height: 5),
          Text(
            label,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 11,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }
}
