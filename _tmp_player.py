from pathlib import Path

p = Path('lib/features/home/presentation/sermon_player_screen.dart')
s = p.read_text(encoding='utf-8')

# ── imports ────────────────────────────────────────────────────────────────
old_imp = "import 'package:church_on_app/core/widgets/shimmer_loader.dart';"
assert old_imp in s
s = s.replace(
    old_imp,
    old_imp
    + "\nimport 'package:church_on_app/core/widgets/premium_ui.dart';"
    + "\nimport 'package:church_on_app/core/config/app_constants.dart';",
    1,
)

CONTENT = '''          Expanded(child: _buildContentPanel()),
        ],
      ),
      ),
    );
  }

  Widget _buildContentPanel() {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final sermon = widget.sermon;
    final description = (sermon.description ?? '').trim();
    final initial = sermon.preacher.isNotEmpty
        ? sermon.preacher[0].toUpperCase()
        : '?';

    return SingleChildScrollView(
      padding: EdgeInsets.fromLTRB(
        20,
        18,
        20,
        28 + MediaQuery.of(context).padding.bottom,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  sermon.title,
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontSize: 21,
                    fontWeight: FontWeight.w800,
                    height: 1.28,
                    color: theme.colorScheme.onSurface,
                  ),
                ),
              ),
              if (sermon.isLive) ...[
                const SizedBox(width: 10),
                Container(
                  margin: const EdgeInsets.only(top: 4),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 9,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFDC2626),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: const Text(
                    'LIVE',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 9.5,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 0.6,
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 14),
          Row(
            children: [
              CircleAvatar(
                radius: 16,
                backgroundColor:
                    AppConstants.sunflowerYellow.withValues(alpha: 0.26),
                child: Text(
                  initial,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w900,
                    color: theme.colorScheme.primary,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      sermon.preacher,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        color: theme.colorScheme.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      _formatSermonDate(sermon.createdAt),
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontSize: 11.5,
                        color: muted,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (sermon.category.isNotEmpty && sermon.category != 'General')
                PremiumPill(
                  label: sermon.category,
                  color: theme.colorScheme.primary,
                  dense: true,
                ),
              if (sermon.durationMinutes != null &&
                  sermon.durationMinutes! > 0)
                PremiumPill(
                  label: '${sermon.durationMinutes} min',
                  icon: LucideIcons.clock,
                  color: muted,
                  dense: true,
                ),
              if (sermon.isLive && sermon.viewerCount > 0)
                PremiumPill(
                  label: '${sermon.viewerCount} watching',
                  icon: LucideIcons.eye,
                  color: const Color(0xFFDC2626),
                  dense: true,
                ),
              if (sermon.amenCount > 0)
                PremiumPill(
                  label: '${sermon.amenCount}',
                  icon: LucideIcons.heart,
                  color: const Color(0xFFE11D48),
                  dense: true,
                ),
            ],
          ),
          const SizedBox(height: 18),
          _buildActionRow(),
          const SizedBox(height: 16),
          _buildLikeCommentSection(),
          if (description.isNotEmpty) ...[
            const SizedBox(height: 22),
            const PremiumSectionHeader(
              title: 'About this message',
              icon: LucideIcons.fileText,
              padding: EdgeInsets.only(bottom: 10),
            ),
            PremiumCard(
              padding: const EdgeInsets.all(16),
              child: Text(
                description,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: muted,
                  height: 1.6,
                  fontSize: 13,
                ),
              ),
            ),
          ],
          const SizedBox(height: 22),
          _buildApostolicArchive(),
          const SizedBox(height: 22),
          _buildRecommendedSection(),
        ],
      ),
    );
  }

  String _formatSermonDate(DateTime date) {
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    final local = date.toLocal();
    return '${local.day} ${months[local.month - 1]} ${local.year}';
  }
'''

start = s.find('          Expanded(\n            child: SingleChildScrollView(\n              padding: const EdgeInsets.all(25),')
marker = '  Widget _buildPlayer() {'
end = s.find(marker)
assert start > 0 and end > start, (start, end)
s = s[:start] + CONTENT + '\n' + s[end:]

# ── action row + action item ───────────────────────────────────────────────
ACTIONS = '''  Widget _buildActionRow() {
    return PremiumCard(
      padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
      child: Row(
        children: [
          _buildActionItem(
            LucideIcons.heart,
            _isLiked ? 'Amen' : 'Amen',
            onTap: _toggleAmen,
          ),
          _buildActionItem(
            LucideIcons.messageSquare,
            'Discuss',
            onTap: _showComments,
          ),
          _buildActionItem(
            LucideIcons.share2,
            'Forward',
            onTap: () async {
              try {
                // Include a real deep link so the recipient opens this sermon
                // in-app (https://churchonapp.carpsosolutions.store/sermon/<id>
                // -> /sermon/:sermonId).
                final link =
                    'https://churchonapp.carpsosolutions.store/sermon/${widget.sermon.id}';
                await SharePlus.instance.share(
                  ShareParams(
                    text:
                        'Check out this sermon: ${widget.sermon.title} by ${widget.sermon.preacher}\\n$link',
                    title: widget.sermon.title,
                  ),
                );
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Sharing spiritual wisdom...'),
                    ),
                  );
                }
              } catch (e) {
                debugPrint('Share error: $e');
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text('Failed to share: $e'),
                      backgroundColor: Colors.red,
                    ),
                  );
                }
              }
            },
          ),
          _buildActionItem(
            LucideIcons.bookOpen,
            'Notes',
            onTap: () {
              Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (context) => SermonNotesScreen(sermon: widget.sermon),
                ),
              );
            },
          ),
          _buildActionItem(
            LucideIcons.sparkles,
            'Ask Kael',
            onTap: () {
              final description = (widget.sermon.description ?? '').trim();
              showKaelExplainSheet(
                context,
                action: 'summary',
                title: 'Kael summarizes',
                prompt:
                    'Summarize this sermon in 3 short, plain-language takeaways for a believer, then one question to reflect on. '
                    'Title: "${widget.sermon.title}" by ${widget.sermon.preacher}.'
                    '${description.isNotEmpty ? ' Description: $description' : ''}',
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildActionItem(IconData icon, String label, {VoidCallback? onTap}) {
    final theme = Theme.of(context);
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            children: [
              Container(
                width: 42,
                height: 42,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: AppConstants.sunflowerYellow.withValues(alpha: 0.16),
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: theme.colorScheme.outlineVariant.withValues(
                      alpha: 0.7,
                    ),
                  ),
                ),
                child: Icon(
                  icon,
                  color: theme.colorScheme.secondary,
                  size: 19,
                ),
              ),
              const SizedBox(height: 7),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  color: theme.colorScheme.onSurface,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

'''

start = s.find('  Widget _buildActionRow() {')
end = s.find('  Widget _buildLikeCommentSection() {')
assert start > 0 and end > start, (start, end)
s = s[:start] + ACTIONS + s[end:]

# ── like / comment section ─────────────────────────────────────────────────
LIKE = '''  Widget _buildLikeCommentSection() {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final insightsAsync = ref.watch(sermonInsightsProvider(widget.sermon.id));
    const likedColor = Color(0xFFE11D48);

    return PremiumCard(
      padding: const EdgeInsets.all(15),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              InkWell(
                onTap: _toggleAmen,
                borderRadius: BorderRadius.circular(20),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 2,
                    vertical: 4,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        LucideIcons.heart,
                        color: _isLiked ? likedColor : muted,
                        size: 17,
                        fill: _isLiked ? 1.0 : 0.0,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        _amenCount > 0
                            ? '${_isLiked ? 'Amen!' : 'Amen'} $_amenCount'
                            : (_isLiked ? 'Amen!' : 'Amen'),
                        style: theme.textTheme.labelLarge?.copyWith(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w800,
                          color: _isLiked ? likedColor : muted,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(width: 16),
              Icon(LucideIcons.messageSquare, size: 15, color: muted),
              const SizedBox(width: 6),
              insightsAsync.when(
                skipLoadingOnRefresh: true,
                data: (comments) => Text(
                  '${comments.length} insight${comments.length == 1 ? '' : 's'}',
                  style: theme.textTheme.labelLarge?.copyWith(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                    color: muted,
                  ),
                ),
                loading: () => Text('…', style: TextStyle(color: muted)),
                error: (_, __) =>
                    Text('0 insights', style: TextStyle(color: muted)),
              ),
            ],
          ),
          insightsAsync.when(
            skipLoadingOnRefresh: true,
            data: (comments) {
              if (comments.isEmpty) return const SizedBox.shrink();
              final preview = comments.take(2).toList();
              return FutureBuilder<Map<String, Map<String, dynamic>>>(
                future: ref
                    .read(sermonServiceProvider)
                    .fetchInsightAuthors(
                      preview.map((c) => c['user_id']?.toString() ?? '').toList(),
                    ),
                builder: (context, authorsSnap) {
                  final authors = authorsSnap.data ?? const {};
                  return Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Column(
                      children: preview.map((c) {
                        final author = authors[c['user_id']?.toString() ?? ''];
                        final name =
                            author?['full_name']?.toString() ?? 'Member';
                        final avatar = author?['avatar_url']?.toString();
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              CircleAvatar(
                                radius: 12,
                                backgroundColor: AppConstants.sunflowerYellow
                                    .withValues(alpha: 0.22),
                                child: avatar != null && avatar.isNotEmpty
                                    ? ClipOval(
                                        child: AppImage(
                                          avatar,
                                          width: 24,
                                          height: 24,
                                          fit: BoxFit.cover,
                                        ),
                                      )
                                    : Text(
                                        name.isNotEmpty ? name[0] : '?',
                                        style: TextStyle(
                                          fontSize: 10.5,
                                          fontWeight: FontWeight.w800,
                                          color: theme.colorScheme.primary,
                                        ),
                                      ),
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      name,
                                      style: theme.textTheme.labelSmall
                                          ?.copyWith(
                                            fontSize: 11,
                                            fontWeight: FontWeight.w800,
                                            color: theme.colorScheme.primary,
                                          ),
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      c['content'] ?? '',
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.bodySmall
                                          ?.copyWith(
                                            fontSize: 12.5,
                                            color: muted,
                                            height: 1.4,
                                          ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        );
                      }).toList(),
                    ),
                  );
                },
              );
            },
            loading: () => const SizedBox.shrink(),
            error: (_, __) => const SizedBox.shrink(),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _commentCtrl,
                  style: TextStyle(
                    fontSize: 13,
                    color: theme.colorScheme.onSurface,
                  ),
                  onSubmitted: (value) async {
                    if (value.trim().isEmpty) return;
                    final text = value.trim();
                    _commentCtrl.clear();
                    try {
                      await ref
                          .read(sermonServiceProvider)
                          .reactToSermon(
                            widget.sermon.id,
                            'discuss',
                            content: text,
                          );
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Insight shared successfully!'),
                            backgroundColor: Colors.green,
                          ),
                        );
                      }
                    } catch (e) {
                      debugPrint('Comment error: $e');
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text('Failed to send: $e'),
                            backgroundColor: Colors.red,
                          ),
                        );
                      }
                    }
                  },
                  decoration: InputDecoration(
                    hintText: 'Share your insight...',
                    hintStyle: TextStyle(fontSize: 13, color: muted),
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 11,
                    ),
                    filled: true,
                    fillColor: theme.colorScheme.surface,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(22),
                      borderSide: BorderSide(
                        color: theme.colorScheme.outlineVariant.withValues(
                          alpha: 0.7,
                        ),
                      ),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(22),
                      borderSide: BorderSide(
                        color: theme.colorScheme.outlineVariant.withValues(
                          alpha: 0.7,
                        ),
                      ),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(22),
                      borderSide: BorderSide(
                        color: theme.colorScheme.primary,
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              GestureDetector(
                onTap: () async {
                  if (_commentCtrl.text.trim().isEmpty) return;
                  final text = _commentCtrl.text.trim();
                  _commentCtrl.clear();
                  try {
                    await ref
                        .read(sermonServiceProvider)
                        .reactToSermon(
                          widget.sermon.id,
                          'discuss',
                          content: text,
                        );
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                          content: Text('Insight shared successfully!'),
                          backgroundColor: Colors.green,
                        ),
                      );
                    }
                  } catch (e) {
                    debugPrint('Comment error: $e');
                    if (mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text('Failed to send: $e'),
                          backgroundColor: Colors.red,
                        ),
                      );
                    }
                  }
                },
                child: Container(
                  width: 42,
                  height: 42,
                  alignment: Alignment.center,
                  decoration: const BoxDecoration(
                    color: AppConstants.sunflowerYellow,
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(
                    LucideIcons.send,
                    size: 17,
                    color: Colors.black,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

'''

start = s.find('  Widget _buildLikeCommentSection() {')
end = s.find('  Widget _buildRecommendedSection() {')
assert start > 0 and end > start, (start, end)
s = s[:start] + LIKE + s[end:]

# ── recommended ────────────────────────────────────────────────────────────
REC = '''  Widget _buildRecommendedSection() {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        PremiumSectionHeader(
          title: 'More from this series',
          subtitle: widget.sermon.category.isNotEmpty &&
                  widget.sermon.category != 'General'
              ? widget.sermon.category
              : null,
          icon: LucideIcons.layers,
          padding: EdgeInsets.zero,
        ),
        const SizedBox(height: 10),
        FutureBuilder<List<Sermon>>(
          future: ref
              .read(sermonServiceProvider)
              .fetchLatestSermons(limit: 6, category: widget.sermon.category),
          builder: (context, snapshot) {
            if (snapshot.connectionState == ConnectionState.waiting) {
              return const Padding(
                padding: EdgeInsets.symmetric(vertical: 8),
                child: ShimmerLoader.rectangular(height: 70),
              );
            }
            final sermons = (snapshot.data ?? const <Sermon>[])
                .where((s) => s.id != widget.sermon.id)
                .take(3)
                .toList();
            if (sermons.isEmpty) {
              return PremiumCard(
                padding: EdgeInsets.zero,
                child: PremiumEmpty(
                  dense: true,
                  icon: LucideIcons.mic2,
                  title: 'Nothing else here yet',
                  subtitle:
                      'More messages in this series will appear here.',
                  actionLabel: 'BROWSE SERMONS',
                  onAction: () => Navigator.of(context).maybePop(),
                ),
              );
            }
            return Column(
              children: sermons.map(_buildRecommendedItem).toList(),
            );
          },
        ),
      ],
    );
  }

  Widget _buildRecommendedItem(Sermon sermon) {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final hasDuration =
        sermon.durationMinutes != null && sermon.durationMinutes! > 0;
    return PremiumCard(
      padding: const EdgeInsets.all(7),
      radius: 16,
      margin: const EdgeInsets.only(bottom: 10),
      onTap: () => Navigator.push(
        context,
        MaterialPageRoute(builder: (_) => SermonPlayerScreen(sermon: sermon)),
      ),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(11),
            child: SizedBox(
              width: 84,
              height: 56,
              child: sermon.thumbnailUrl.isNotEmpty
                  ? ResolvedR2Image(
                      url: sermon.thumbnailUrl,
                      builder: (context, resolvedUrl) => CachedNetworkImage(
                        imageUrl: resolvedUrl,
                        fit: BoxFit.cover,
                        errorWidget: (_, __, ___) => _recommendedPosterFallback(
                          theme,
                        ),
                      ),
                    )
                  : _recommendedPosterFallback(theme),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  sermon.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                    height: 1.28,
                    color: theme.colorScheme.onSurface,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  sermon.preacher,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontSize: 11.5,
                    color: muted,
                  ),
                ),
              ],
            ),
          ),
          if (hasDuration) ...[
            const SizedBox(width: 8),
            PremiumPill(
              label: '${sermon.durationMinutes} min',
              icon: LucideIcons.clock,
              color: muted,
              dense: true,
            ),
          ],
          const SizedBox(width: 6),
          Icon(LucideIcons.chevronRight, size: 16, color: muted),
        ],
      ),
    );
  }

  Widget _recommendedPosterFallback(ThemeData theme) {
    return Container(
      color: AppConstants.sunflowerYellow.withValues(alpha: 0.16),
      alignment: Alignment.center,
      child: Icon(LucideIcons.play, size: 18, color: theme.colorScheme.primary),
    );
  }

'''

start = s.find('  Widget _buildRecommendedSection() {')
end = s.find('  Widget _buildApostolicArchive() {')
assert start > 0 and end > start, (start, end)
s = s[:start] + REC + s[end:]

# ── apostolic archive ──────────────────────────────────────────────────────
ARCHIVE = '''  Widget _buildApostolicArchive() {
    final theme = Theme.of(context);
    final muted = theme.colorScheme.onSurfaceVariant;
    final transcript =
        ref.watch(sermonTranscriptProvider(widget.sermon.id)).value?.transcript ??
        widget.sermon.transcript;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const PremiumSectionHeader(
          title: 'Apostolic archive',
          subtitle: 'AI summary and the full transcription',
          icon: LucideIcons.archive,
          padding: EdgeInsets.only(bottom: 10),
        ),
        PremiumCard(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(7),
                    decoration: BoxDecoration(
                      color: AppConstants.sunflowerYellow.withValues(
                        alpha: 0.18,
                      ),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(
                      LucideIcons.sparkles,
                      size: 15,
                      color: theme.colorScheme.primary,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'AI summary',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        color: theme.colorScheme.onSurface,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 9),
              Text(
                widget.sermon.aiSummary ??
                    'No AI summary available yet — tap Kael Notes to generate one.',
                style: theme.textTheme.bodySmall?.copyWith(
                  fontSize: 12.5,
                  color: muted,
                  height: 1.55,
                ),
              ),
              const Divider(height: 26),
              Row(
                children: [
                  Icon(
                    LucideIcons.fileText,
                    size: 15,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Full transcription',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w800,
                        color: theme.colorScheme.onSurface,
                      ),
                    ),
                  ),
                  TranscribeAction(sermonId: widget.sermon.id, onSeek: _seekTo),
                  TextButton(
                    onPressed: _showFullTranscript,
                    style: TextButton.styleFrom(
                      foregroundColor: theme.colorScheme.primary,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: const Size(0, 32),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      textStyle: const TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    child: const Text('VIEW FULL'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                _transcriptExcerpt(transcript),
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontSize: 12,
                  color: muted,
                  fontStyle: FontStyle.italic,
                  height: 1.5,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

'''

start = s.find('  Widget _buildApostolicArchive() {')
end = s.find('  String _transcriptExcerpt(String? transcript) {')
assert start > 0 and end > start, (start, end)
s = s[:start] + ARCHIVE + s[end:]

# ── transcript sheet text colour ───────────────────────────────────────────
old_ts = """                  style: const TextStyle(height: 1.8, color: Colors.black87),"""
new_ts = """                  style: TextStyle(
                    height: 1.8,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),"""
assert old_ts in s
s = s.replace(old_ts, new_ts, 1)

p.write_text(s, encoding='utf-8')
print('ok')
