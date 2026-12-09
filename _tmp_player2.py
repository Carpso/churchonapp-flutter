from pathlib import Path

p = Path('lib/features/home/presentation/sermon_player_screen.dart')
s = p.read_text(encoding='utf-8')

SHOW = '''  void _showComments() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => Consumer(
        builder: (context, ref, child) {
          final theme = Theme.of(context);
          final muted = theme.colorScheme.onSurfaceVariant;
          final insightsAsync = ref.watch(
            sermonInsightsProvider(widget.sermon.id),
          );
          final commentCtrl = TextEditingController();
          // Single-send guard: Enter key AND the send icon share this flag so a
          // keyboard action + tap can never insert the same insight twice.
          var isSending = false;
          Future<void> sendInsight() async {
            final value = commentCtrl.text.trim();
            if (value.isEmpty || isSending) return;
            isSending = true;
            try {
              await ref
                  .read(sermonServiceProvider)
                  .reactToSermon(widget.sermon.id, 'discuss', content: value);
              commentCtrl.clear();
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('Insight shared successfully!'),
                    backgroundColor: Colors.green,
                  ),
                );
              }
            } catch (e) {
              debugPrint('Comment error: $e');
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text('Failed to send: $e'),
                    backgroundColor: Colors.red,
                  ),
                );
              }
            } finally {
              isSending = false;
            }
          }

          return Container(
            height: MediaQuery.of(context).size.height * 0.7,
            decoration: BoxDecoration(
              color: theme.colorScheme.surface,
              borderRadius: const BorderRadius.vertical(
                top: Radius.circular(28),
              ),
            ),
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
            child: Column(
              children: [
                Container(
                  width: 40,
                  height: 5,
                  decoration: BoxDecoration(
                    color: theme.colorScheme.outlineVariant,
                    borderRadius: BorderRadius.circular(5),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    Icon(
                      LucideIcons.messagesSquare,
                      size: 18,
                      color: theme.colorScheme.primary,
                    ),
                    const SizedBox(width: 10),
                    Text(
                      'Communal insights',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: theme.colorScheme.onSurface,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: insightsAsync.when(
                    skipLoadingOnRefresh: true,
                    data: (comments) => comments.isEmpty
                        ? const Center(
                            child: PremiumEmpty(
                              dense: true,
                              icon: LucideIcons.messageSquare,
                              title: 'No insights yet',
                              subtitle:
                                  'Be the first to share your spiritual insight.',
                            ),
                          )
                        : FutureBuilder<Map<String, Map<String, dynamic>>>(
                            future: ref
                                .read(sermonServiceProvider)
                                .fetchInsightAuthors(
                                  comments
                                      .map(
                                        (c) => c['user_id']?.toString() ?? '',
                                      )
                                      .toList(),
                                ),
                            builder: (context, authorsSnap) {
                              final authors = authorsSnap.data ?? const {};
                              return ListView.builder(
                                padding: const EdgeInsets.only(bottom: 8),
                                itemCount: comments.length,
                                itemBuilder: (context, i) {
                                  final author =
                                      authors[comments[i]['user_id']
                                              ?.toString() ??
                                          ''];
                                  final name =
                                      author?['full_name']?.toString() ??
                                      'Member';
                                  final avatar =
                                      author?['avatar_url']?.toString();
                                  return PremiumCard(
                                    padding: const EdgeInsets.all(12),
                                    radius: 16,
                                    margin: const EdgeInsets.only(bottom: 10),
                                    child: Row(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        CircleAvatar(
                                          radius: 16,
                                          backgroundColor: AppConstants
                                              .sunflowerYellow
                                              .withValues(alpha: 0.22),
                                          child: avatar != null &&
                                                  avatar.isNotEmpty
                                              ? ClipOval(
                                                  child: AppImage(
                                                    avatar,
                                                    width: 32,
                                                    height: 32,
                                                    fit: BoxFit.cover,
                                                  ),
                                                )
                                              : Text(
                                                  name.isNotEmpty ? name[0] : '?',
                                                  style: TextStyle(
                                                    fontSize: 12,
                                                    fontWeight: FontWeight.w800,
                                                    color: theme
                                                        .colorScheme.primary,
                                                  ),
                                                ),
                                        ),
                                        const SizedBox(width: 10),
                                        Expanded(
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                name,
                                                style: theme.textTheme
                                                    .labelSmall
                                                    ?.copyWith(
                                                      fontSize: 11.5,
                                                      fontWeight:
                                                          FontWeight.w800,
                                                      color: theme
                                                          .colorScheme.primary,
                                                    ),
                                              ),
                                              const SizedBox(height: 3),
                                              Text(
                                                comments[i]['content'] ?? '',
                                                style: theme.textTheme.bodySmall
                                                    ?.copyWith(
                                                      fontSize: 13,
                                                      height: 1.45,
                                                      color: muted,
                                                    ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ),
                                  );
                                },
                              );
                            },
                          ),
                    loading: () => const ListSkeleton(count: 3),
                    error: (e, _) => Center(
                      child: Text(
                        'Sync error: $e',
                        style: TextStyle(color: muted, fontSize: 12),
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: EdgeInsets.only(
                    bottom: MediaQuery.of(context).viewInsets.bottom,
                  ),
                  child: TextField(
                    controller: commentCtrl,
                    onSubmitted: (_) => sendInsight(),
                    style: TextStyle(
                      fontSize: 13,
                      color: theme.colorScheme.onSurface,
                    ),
                    decoration: InputDecoration(
                      hintText: 'Add your spiritual insight...',
                      hintStyle: TextStyle(fontSize: 13, color: muted),
                      suffixIcon: IconButton(
                        icon: Icon(
                          LucideIcons.send,
                          size: 18,
                          color: theme.colorScheme.primary,
                        ),
                        onPressed: sendInsight,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(18),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

'''

anchor = '  Widget _buildActionItem(IconData icon, String label, {VoidCallback? onTap}) {'
assert anchor in s
s = s.replace(anchor, SHOW + anchor, 1)

old = """  Widget _buildRecommendedSection() {
    final theme = Theme.of(context);
    return Column("""
new = """  Widget _buildRecommendedSection() {
    return Column("""
assert old in s
s = s.replace(old, new, 1)

p.write_text(s, encoding='utf-8')
print('ok')
