import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:church_on_app/core/widgets/branded_stream_poster.dart';
import 'package:church_on_app/core/widgets/shimmer_loader.dart';
import 'package:church_on_app/core/widgets/premium_ui.dart';
import 'package:church_on_app/core/config/app_constants.dart';
import 'package:church_on_app/core/services/tenant_service.dart';
import 'package:church_on_app/features/home/data/sermon_service.dart';
import 'package:church_on_app/features/home/presentation/sermon_player_screen.dart';
import 'package:church_on_app/features/home/presentation/sermon_search_screen.dart';
import 'package:church_on_app/features/home/presentation/live_stream_screen.dart';
import 'package:church_on_app/features/home/data/live_streaming_service.dart';
import 'package:church_on_app/features/bible/presentation/deep_study_suite_screen.dart';
import 'package:church_on_app/core/widgets/kael_explain_sheet.dart';
import 'package:church_on_app/core/providers/tab_selection_provider.dart';
import 'package:church_on_app/core/providers/profile_provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:church_on_app/features/media/presentation/transcript_status_chip.dart';
import 'package:church_on_app/features/modules/live_streaming/data/service_recording_upload.dart';

class SermonLibraryScreen extends ConsumerStatefulWidget {
  const SermonLibraryScreen({super.key});

  @override
  ConsumerState<SermonLibraryScreen> createState() => _SermonLibraryScreenState();
}

class _SermonLibraryScreenState extends ConsumerState<SermonLibraryScreen>
    with AutomaticKeepAliveClientMixin, WidgetsBindingObserver {
  @override
  bool get wantKeepAlive => true;

  String _selectedCategory = "All";
  List<String> _categories = const ["All"];
  static const List<String> _fallbackCategories = [
    "All", "Worship", "Faith", "Prayer", "Grace", "Bible Study", "Hope",
  ];
  List<Sermon> _sermons = [];
  bool _isLoading = true;
  bool _isLoadingMore = false;
  bool _hasMore = true;
  // Distinguishes "the church has no sermons" from "the load failed" — an
  // offline user must see a RETRY, never a misleading "No sermons yet".
  bool _loadError = false;
  int _offset = 0;
  // Guards against a stale response overwriting a newer category filter.
  int _requestId = 0;
  static const int _limit = 10;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ServiceRecordingUpload.archiveRevision.addListener(_onArchiveRevision);
    _loadCategories();
    _loadSermons();
  }

  @override
  void dispose() {
    ServiceRecordingUpload.archiveRevision.removeListener(_onArchiveRevision);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // A recording archived in the background (or on another screen) while the
    // app was away must appear when the user comes back.
    if (state == AppLifecycleState.resumed) _reloadSilently();
  }

  void _onArchiveRevision() => _reloadSilently();

  bool _reloading = false;

  /// Re-fetches in place: no shimmer, no cleared list, so a kept-alive tab
  /// updates itself without flashing.
  Future<void> _reloadSilently() async {
    if (!mounted || _reloading) return;
    _reloading = true;
    try {
      await Future.wait([_loadSermons(), _loadCategories()]);
    } finally {
      _reloading = false;
    }
  }

  Future<void> _loadCategories() async {
    final service = ref.read(sermonServiceProvider);
    final tenantId = ref.read(currentTenantProvider)?.id;
    final dbCategories = await service.fetchCategories(tenantId: tenantId);
    if (mounted) {
      setState(() {
        _categories = dbCategories.isEmpty
            ? _fallbackCategories
            : ["All", ...dbCategories];
      });
    }
  }

  Future<void> _loadSermons() async {
    final service = ref.read(sermonServiceProvider);
    final tenantId = ref.read(currentTenantProvider)?.id;
    final requestId = ++_requestId;
    try {
      final batch = await service.fetchLatestSermons(
        category: _selectedCategory == "All" ? null : _selectedCategory,
        tenantId: tenantId,
      );
      if (mounted && requestId == _requestId) {
        setState(() {
          _sermons = batch;
          // A fresh filter starts pagination from the top again.
          _offset = 0;
          _hasMore = batch.length >= _limit;
          _isLoading = false;
          _loadError = false;
        });
      }
    } catch (e) {
      debugPrint('Sermon library load failed: $e');
      if (mounted && requestId == _requestId) {
        setState(() {
          _isLoading = false;
          _loadError = true;
        });
      }
    }
  }

  void _loadMore() async {
    if (_isLoadingMore || !_hasMore) return;
    setState(() => _isLoadingMore = true);
    try {
      final service = ref.read(sermonServiceProvider);
      final tenantId = ref.read(currentTenantProvider)?.id;
      final more = await service.fetchLatestSermons(
        offset: _offset + _limit,
        limit: _limit,
        category: _selectedCategory == "All" ? null : _selectedCategory,
        tenantId: tenantId,
      );
      if (mounted) {
        setState(() {
          _offset += _limit;
          _sermons = [..._sermons, ...more];
          _hasMore = more.length >= _limit;
          _isLoadingMore = false;
        });
      }
    } catch (e) {
      if (mounted) setState(() => _isLoadingMore = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    // Tapping the Sermons tab (even the already-open one) reloads in place, so
    // a service recorded minutes ago shows up without a manual refresh.
    ref.listen<TabTap>(tabSelectionProvider, (previous, next) {
      if (next.index == 1 && next.tick != (previous?.tick ?? -1)) {
        _reloadSilently();
      }
    });
    // Switching church/bookshop must reload sermons for the new tenant.
    ref.listen<String?>(
      currentTenantProvider.select((t) => t?.id),
      (prev, next) {
        if (prev != next) {
          _loadCategories();
          _refresh();
        }
      },
    );
    final tenant = ref.watch(currentTenantProvider);
    final liveStatus = tenant != null
        ? ref.watch(liveStatusProvider(tenant.id)).value
        : null;
    final isLive = liveStatus?.isLive ?? false;

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        title: const Text(
          "Sermons",
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        actions: [
          // Leaders publish here instead of the Media Manager: the preacher is
          // taken from their own profile.
          if (ref.watch(profileProvider).value?.isLeadershipTeam == true)
            IconButton(
              tooltip: 'Post a sermon',
              icon: const Icon(LucideIcons.upload),
              onPressed: () async {
                final posted = await context.push('/post-sermon');
                if (posted == true && mounted) {
                  _loadSermons();
                  _loadCategories();
                }
              },
            ),
          const KaelTabHelpButton(tabIndex: 1),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _refresh,
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            if (isLive && liveStatus?.streamUrl != null)
              SliverToBoxAdapter(child: _buildLiveBanner(liveStatus!)),
            SliverToBoxAdapter(child: _buildLibraryHero()),
            SliverToBoxAdapter(child: _buildCategoryFilter()),
            ..._buildContentSlivers(),
          ],
        ),
      ),
    );
  }

  Future<void> _refresh() async {
    setState(() {
      _sermons = [];
      _offset = 0;
      _hasMore = true;
      _loadError = false;
      _isLoading = true;
    });
    await Future.wait([_loadSermons(), _loadCategories()]);
  }

  Widget _buildLibraryHero() {
    final count = _sermons.length;
    final countLabel = _hasMore ? '$count+' : '$count';
    final topics = (_categories.length - 1).clamp(0, 99);
    return PremiumHero(
      badge: 'Sermon library',
      title: 'Messages that build you',
      subtitle:
          'Watch, listen and revisit services from your church and the wider network.',
      leading: Container(
        width: 52,
        height: 52,
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.4),
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white, width: 2),
        ),
        child: const Icon(
          LucideIcons.mic2,
          size: 23,
          color: Color(0xFF1F1B00),
        ),
      ),
      actions: [
        PremiumHeroAction(
          icon: LucideIcons.search,
          tooltip: 'Search sermons',
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (context) => const SermonSearchScreen()),
          ),
        ),
        const SizedBox(width: 8),
        PremiumHeroAction(
          icon: LucideIcons.bookOpen,
          tooltip: 'Deep study',
          onPressed: () => Navigator.push(
            context,
            MaterialPageRoute(
              builder: (context) => const DeepStudySuiteScreen(),
            ),
          ),
        ),
      ],
      footer: _isLoading
          ? null
          : Row(
              children: [
                Expanded(
                  child: PremiumHeroStat(
                    value: countLabel,
                    label: 'messages',
                    icon: LucideIcons.mic2,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: PremiumHeroStat(
                    value: '$topics',
                    label: 'topics',
                    icon: LucideIcons.tag,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: PremiumHeroStat(
                    value: _selectedCategory == "All"
                        ? 'All'
                        : _selectedCategory,
                    label: 'showing',
                    icon: LucideIcons.slidersHorizontal,
                  ),
                ),
              ],
            ),
    );
  }

  Widget _buildLiveBanner(LiveStreamStatus liveStatus) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(18),
        child: InkWell(
          borderRadius: BorderRadius.circular(18),
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(
              builder: (context) => LiveStreamScreen(
                streamUrl: liveStatus.streamUrl!,
                title: liveStatus.title ?? "Live Service",
                churchId: ref.read(currentTenantProvider)?.id,
              ),
            ),
          ),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [Color(0xFFDC2626), Color(0xFF991B1B)],
              ),
              borderRadius: BorderRadius.circular(18),
              boxShadow: [
                BoxShadow(
                  color: Colors.red.withValues(alpha: 0.28),
                  blurRadius: 16,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: Row(
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.22),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: const Text(
                    "LIVE",
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w900,
                      fontSize: 10.5,
                      letterSpacing: 0.8,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        liveStatus.title ?? "Live Stream",
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w800,
                          fontSize: 14,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Tap to join the service',
                        style: TextStyle(
                          color: Colors.white.withValues(alpha: 0.75),
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ),
                ),
                const Icon(
                  LucideIcons.chevronRight,
                  color: Colors.white70,
                  size: 18,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _formatDuration(Duration d) {
    if (d.inDays > 0) return '${d.inDays}d ago';
    if (d.inHours > 0) return '${d.inHours}h ago';
    if (d.inMinutes > 0) return '${d.inMinutes}m ago';
    return 'just now';
  }

  Widget _buildCategoryFilter() {
    final theme = Theme.of(context);
    return SizedBox(
      height: 58,
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 8),
        itemCount: _categories.length,
        itemBuilder: (context, index) {
          final label = _categories[index];
          final isSelected = _selectedCategory == label;
          return Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Material(
              color: isSelected
                  ? theme.colorScheme.primary
                  : theme.colorScheme.surface,
              borderRadius: BorderRadius.circular(20),
              child: InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: () {
                  if (isSelected) return;
                  setState(() {
                    _selectedCategory = label;
                    _isLoading = true;
                    _loadError = false;
                  });
                  _loadSermons();
                },
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(20),
                    border: Border.all(
                      color: isSelected
                          ? theme.colorScheme.primary
                          : theme.colorScheme
                                .outlineVariant
                                .withValues(alpha: 0.6),
                    ),
                  ),
                  child: Text(
                    label,
                    style: TextStyle(
                      color: isSelected
                          ? theme.colorScheme.onPrimary
                          : theme.colorScheme.onSurfaceVariant,
                      fontWeight: isSelected
                          ? FontWeight.w800
                          : FontWeight.w600,
                      fontSize: 12,
                    ),
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  List<Widget> _buildContentSlivers() {
    if (_isLoading) {
      return [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
          sliver: SliverList(
            delegate: SliverChildBuilderDelegate(
              _buildSkeleton,
              childCount: 4,
            ),
          ),
        ),
      ];
    }

    if (_loadError && _sermons.isEmpty) {
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: PremiumEmpty(
              icon: LucideIcons.wifiOff,
              title: "Couldn't load sermons",
              subtitle: 'Check your connection and try again.',
              actionLabel: 'RETRY',
              onAction: () {
                setState(() {
                  _isLoading = true;
                  _loadError = false;
                });
                _loadSermons();
              },
            ),
          ),
        ),
      ];
    }

    if (_sermons.isEmpty) {
      final isFiltered = _selectedCategory != "All";
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Center(
            child: PremiumEmpty(
              icon: LucideIcons.mic2,
              title: 'No sermons yet',
              subtitle: isFiltered
                  ? 'Nothing in "$_selectedCategory" yet — try another topic.'
                  : 'New messages from your church will appear here.',
              actionLabel: isFiltered ? 'SHOW ALL' : null,
              onAction: isFiltered
                  ? () {
                      setState(() {
                        _selectedCategory = "All";
                        _isLoading = true;
                        _loadError = false;
                      });
                      _loadSermons();
                    }
                  : null,
            ),
          ),
        ),
      ];
    }

    final hasHeroCard = _selectedCategory == "All";
    return [
      SliverPadding(
        padding: EdgeInsets.fromLTRB(
          20,
          4,
          20,
          20 + MediaQuery.of(context).padding.bottom + 90,
        ),
        sliver: SliverList(
          delegate: SliverChildBuilderDelegate(
            (context, index) {
              if (hasHeroCard && index == 0) {
                return _buildHeroCard(_sermons.first);
              }
              if (index >= _sermons.length) return _buildLoadMore();
              return _buildSermonCard(_sermons[index]);
            },
            childCount: _sermons.length + (_hasMore ? 1 : 0),
          ),
        ),
      ),
    ];
  }

  Widget _buildSkeleton(BuildContext context, int index) {
    return const Padding(
      padding: EdgeInsets.only(bottom: 14),
      child: _SermonCardSkeleton(),
    );
  }

  Widget _buildLoadMore() {
    final theme = Theme.of(context);
    if (_isLoadingMore) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 16),
        child: ShimmerLoader.rectangular(height: 46),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: OutlinedButton.icon(
        onPressed: _loadMore,
        icon: const Icon(LucideIcons.arrowDown, size: 15),
        label: const Text('LOAD MORE'),
        style: OutlinedButton.styleFrom(
          foregroundColor: theme.colorScheme.primary,
          side: BorderSide(
            color: theme.colorScheme.outlineVariant.withValues(alpha: 0.8),
          ),
          padding: const EdgeInsets.symmetric(vertical: 13),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          textStyle: const TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.6,
          ),
        ),
      ),
    );
  }

  void _openSermon(Sermon sermon) {
    if (sermon.isLive && sermon.videoUrl.isNotEmpty) {
      Navigator.push(context, MaterialPageRoute(builder: (context) => LiveStreamScreen(
        streamUrl: sermon.videoUrl,
        title: sermon.title,
        churchId: ref.read(currentTenantProvider)?.id,
      )));
    } else {
      Navigator.push(context, MaterialPageRoute(builder: (context) => SermonPlayerScreen(sermon: sermon)));
    }
  }

  Widget _buildHeroCard(Sermon sermon) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: GestureDetector(
        onTap: () => _openSermon(sermon),
        child: Container(
          height: 236,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(24),
            boxShadow: [
              BoxShadow(
                color: theme.shadowColor.withValues(alpha: 0.18),
                blurRadius: 20,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          child: Stack(
            fit: StackFit.expand,
            children: [
              SmartStreamPoster(
                url: sermon.thumbnailUrl,
                seed: sermon.id,
                fit: BoxFit.cover,
              ),
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Colors.transparent, Colors.black87],
                    stops: [0.25, 1.0],
                  ),
                ),
              ),
              Positioned(
                top: 14,
                left: 14,
                child: sermon.isLive
                    ? const _LiveBadge()
                    : const PremiumPill(
                        label: 'LATEST SERMON',
                        color: AppConstants.sunflowerYellow,
                        filled: true,
                        dense: true,
                      ),
              ),
              Positioned(
                top: 12,
                right: 14,
                child: TranscriptStatusChip(sermonId: sermon.id),
              ),
              Align(
                alignment: Alignment.centerRight,
                child: Padding(
                  padding: const EdgeInsets.only(right: 16),
                  child: Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: AppConstants.sunflowerYellow,
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.35),
                          blurRadius: 14,
                        ),
                      ],
                    ),
                    child: const Icon(
                      LucideIcons.play,
                      color: Colors.black,
                      size: 24,
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 18,
                right: 84,
                bottom: 16,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      sermon.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w800,
                        fontSize: 19,
                        height: 1.25,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      "${sermon.preacher}  ·  ${_formatDuration(DateTime.now().difference(sermon.createdAt))}",
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 12,
                      ),
                    ),
                    if (sermon.amenCount > 0 || sermon.insightCount > 0) ...[
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          if (sermon.amenCount > 0) ...[
                            const Icon(
                              LucideIcons.heart,
                              color: Colors.redAccent,
                              size: 12,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              '${sermon.amenCount}',
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(width: 10),
                          ],
                          if (sermon.insightCount > 0) ...[
                            const Icon(
                              LucideIcons.messageSquare,
                              color: AppConstants.sunflowerYellow,
                              size: 12,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              '${sermon.insightCount}',
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// COA removal of a sermon. The row is moved to the server recycle bin
  /// (`coa_bin_row`) instead of being destroyed, so it can be restored.
  Future<void> _binSermon(Sermon sermon) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove this sermon?'),
        content: Text('"${sermon.title}" will be moved to the Recycle Bin, where the COA team can restore it.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('CANCEL')),
          TextButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('REMOVE', style: TextStyle(color: Colors.red)),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      final res = await Supabase.instance.client.rpc('coa_bin_row', params: {
        'p_table': 'sermons',
        'p_id': sermon.id,
        'p_reason': 'Removed by COA from the Sermons tab',
      });
      final map = res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
      if (map['ok'] != true) {
        throw Exception((map['reason'] ?? 'failed').toString().replaceAll('_', ' '));
      }
      await _loadSermons();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Moved to the Recycle Bin'), backgroundColor: Colors.green),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not remove: $e'), backgroundColor: Colors.red),
      );
    }
  }

  Widget _buildSermonCard(Sermon sermon) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final isLiveSermon = sermon.isLive;
    final isNew =
        !isLiveSermon &&
        sermon.createdAt.isAfter(
          DateTime.now().subtract(const Duration(days: 7)),
        );
    final initial = sermon.preacher.isNotEmpty
        ? sermon.preacher[0].toUpperCase()
        : '?';

    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Material(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(20),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _openSermon(sermon),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(20),
              border: Border.all(
                color: theme.colorScheme.outlineVariant.withValues(alpha: 0.55),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  height: 164,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      SmartStreamPoster(
                        url: sermon.thumbnailUrl,
                        seed: sermon.id,
                        fit: BoxFit.cover,
                      ),
                      const DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.bottomCenter,
                            end: Alignment.topCenter,
                            colors: [Color(0x33000000), Colors.transparent],
                            stops: [0.0, 0.55],
                          ),
                        ),
                      ),
                      if (isLiveSermon)
                        const Positioned(
                          top: 12,
                          left: 12,
                          child: _LiveBadge(),
                        )
                      else if (isNew)
                        const Positioned(
                          top: 12,
                          left: 12,
                          child: PremiumPill(
                            label: 'NEW',
                            color: AppConstants.sunflowerYellow,
                            filled: true,
                            dense: true,
                          ),
                        ),
                      // COA moderation: never a hard delete - the row goes to
                      // the server recycle bin where it can be restored.
                      if (ref.watch(profileProvider).value?.isEmployee == true)
                        Positioned(
                          top: 10,
                          right: 10,
                          child: Material(
                            color: Colors.black45,
                            shape: const CircleBorder(),
                            child: InkWell(
                              customBorder: const CircleBorder(),
                              onTap: () => _binSermon(sermon),
                              child: const Padding(
                                padding: EdgeInsets.all(8),
                                child: Icon(LucideIcons.trash2, color: Colors.white, size: 16),
                              ),
                            ),
                          ),
                        ),
                      Positioned(
                        right: 12,
                        bottom: 12,
                        child: Container(
                          padding: const EdgeInsets.all(9),
                          decoration: BoxDecoration(
                            color: AppConstants.sunflowerYellow,
                            shape: BoxShape.circle,
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.25),
                                blurRadius: 10,
                              ),
                            ],
                          ),
                          child: const Icon(
                            LucideIcons.play,
                            color: Colors.black,
                            size: 17,
                          ),
                        ),
                      ),
                      if (isLiveSermon && sermon.viewerCount > 0)
                        Positioned(
                          left: 12,
                          bottom: 12,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.black.withValues(alpha: 0.6),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const Icon(
                                  LucideIcons.eye,
                                  color: Colors.white,
                                  size: 11,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  '${sermon.viewerCount} watching',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 10,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        sermon.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                          height: 1.3,
                          color: theme.colorScheme.onSurface,
                        ),
                      ),
                      const SizedBox(height: 9),
                      Row(
                        children: [
                          CircleAvatar(
                            radius: 11,
                            backgroundColor: AppConstants.sunflowerYellow
                                .withValues(alpha: 0.25),
                            child: Text(
                              initial,
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w900,
                                color: theme.colorScheme.primary,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              sermon.preacher,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: muted,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            isLiveSermon
                                ? 'LIVE NOW'
                                : _formatDuration(
                                    DateTime.now().difference(
                                      sermon.createdAt,
                                    ),
                                  ),
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontSize: 11.5,
                              fontWeight: isLiveSermon
                                  ? FontWeight.w900
                                  : FontWeight.w600,
                              color: isLiveSermon
                                  ? const Color(0xFFDC2626)
                                  : muted,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (sermon.category.isNotEmpty &&
                              sermon.category != 'General')
                            PremiumPill(
                              label: sermon.category,
                              color: theme.colorScheme.primary,
                              dense: true,
                            ),
                          if (sermon.durationMinutes != null)
                            PremiumPill(
                              label: '${sermon.durationMinutes} min',
                              icon: LucideIcons.clock,
                              color: muted,
                              dense: true,
                            ),
                          TranscriptStatusChip(sermonId: sermon.id),
                          if (sermon.amenCount > 0)
                            PremiumPill(
                              label: '${sermon.amenCount}',
                              icon: LucideIcons.heart,
                              color: const Color(0xFFE11D48),
                              dense: true,
                            ),
                          if (sermon.insightCount > 0)
                            PremiumPill(
                              label: '${sermon.insightCount}',
                              icon: LucideIcons.messageSquare,
                              color: theme.colorScheme.primary,
                              dense: true,
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SermonCardSkeleton extends StatelessWidget {
  const _SermonCardSkeleton();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
          color: theme.colorScheme.outlineVariant.withValues(alpha: 0.5),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const ShimmerLoader.rectangular(height: 150),
          Padding(
            padding: const EdgeInsets.all(14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const ShimmerLoader.rectangular(height: 14),
                const SizedBox(height: 10),
                const ShimmerLoader.rectangular(width: 150, height: 11),
                const SizedBox(height: 10),
                Row(
                  children: const [
                    ShimmerLoader.rectangular(width: 64, height: 20),
                    SizedBox(width: 6),
                    ShimmerLoader.rectangular(width: 54, height: 20),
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

class _LiveBadge extends StatefulWidget {
  const _LiveBadge();

  @override
  State<_LiveBadge> createState() => _LiveBadgeState();
}

class _LiveBadgeState extends State<_LiveBadge>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  )..repeat(reverse: true);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: Tween<double>(begin: 0.55, end: 1.0).animate(_controller),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        decoration: BoxDecoration(
          color: const Color(0xFFDC2626),
          borderRadius: BorderRadius.circular(8),
          boxShadow: [BoxShadow(color: Colors.red.withValues(alpha: 0.4), blurRadius: 8)],
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 6,
              height: 6,
              decoration: const BoxDecoration(color: Colors.white, shape: BoxShape.circle),
            ),
            const SizedBox(width: 6),
            const Text(
              "LIVE",
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w900,
                fontSize: 10,
                letterSpacing: 1,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

