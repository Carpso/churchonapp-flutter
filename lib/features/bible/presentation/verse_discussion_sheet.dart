import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:church_on_app/core/providers/profile_provider.dart';
import 'package:church_on_app/core/services/tenant_service.dart';

/// Opens the church discussion for one verse.
Future<void> showVerseDiscussion(
  BuildContext context, {
  required String bookName,
  required int chapter,
  required int verse,
}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => VerseDiscussionSheet(
      bookName: bookName,
      chapter: chapter,
      verse: verse,
    ),
  );
}

/// Tenant-scoped discussion of a single verse (table `verse_discussions`).
///
/// Everyone in the same church sees the same thread; a user can only post as
/// themselves (enforced by RLS, not by this widget). Backed by the database so
/// it survives reinstall and is shared across devices.
class VerseDiscussionSheet extends ConsumerStatefulWidget {
  final String bookName;
  final int chapter;
  final int verse;

  const VerseDiscussionSheet({
    super.key,
    required this.bookName,
    required this.chapter,
    required this.verse,
  });

  @override
  ConsumerState<VerseDiscussionSheet> createState() =>
      _VerseDiscussionSheetState();
}

class _VerseDiscussionSheetState extends ConsumerState<VerseDiscussionSheet> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  bool _loading = true;
  bool _sending = false;
  String? _error;
  List<Map<String, dynamic>> _messages = const [];

  String get _reference => '${widget.bookName} ${widget.chapter}:${widget.verse}';

  String? get _tenantId =>
      ref.read(currentTenantProvider)?.id ??
      ref.read(profileProvider).value?.tenantId;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final tenantId = _tenantId;
    if (tenantId == null || tenantId.isEmpty) {
      setState(() {
        _loading = false;
        _error = 'Select a church to join its discussion.';
      });
      return;
    }
    try {
      final rows = await Supabase.instance.client
          .from('verse_discussions')
          .select('id, user_id, message, created_at, profiles(full_name, avatar_url)')
          .eq('tenant_id', tenantId)
          .eq('book_name', widget.bookName)
          .eq('chapter', widget.chapter)
          .eq('verse', widget.verse)
          .order('created_at', ascending: true)
          .limit(200);
      if (!mounted) return;
      setState(() {
        _messages = (rows as List)
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();
        _loading = false;
        _error = null;
      });
    } catch (e) {
      debugPrint('Verse discussion load failed: $e');
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load the discussion. Pull to retry.';
      });
    }
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty || _sending) return;
    final tenantId = _tenantId;
    final user = Supabase.instance.client.auth.currentUser;
    if (tenantId == null || user == null) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Sign in and select a church to post.'),
          backgroundColor: Colors.orange,
        ));
      }
      return;
    }
    setState(() => _sending = true);
    try {
      await Supabase.instance.client.from('verse_discussions').insert({
        'tenant_id': tenantId,
        'user_id': user.id,
        'book_name': widget.bookName,
        'chapter': widget.chapter,
        'verse': widget.verse,
        'message': text,
      });
      _input.clear();
      await _load();
      if (_scroll.hasClients) {
        await Future<void>.delayed(const Duration(milliseconds: 60));
        if (_scroll.hasClients) {
          _scroll.jumpTo(_scroll.position.maxScrollExtent);
        }
      }
    } catch (e) {
      debugPrint('Verse discussion post failed: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text('Could not post: ${e.toString().replaceFirst('Exception: ', '')}'),
          backgroundColor: Colors.red,
        ));
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final maxHeight = MediaQuery.sizeOf(context).height * 0.72;
    return Container(
      constraints: BoxConstraints(maxHeight: maxHeight),
      decoration: BoxDecoration(
        color: theme.colorScheme.surface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 12, bottom: 4),
            child: Container(
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: theme.dividerColor,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 12, 8),
            child: Row(
              children: [
                Icon(LucideIcons.messagesSquare,
                    size: 18, color: theme.colorScheme.primary),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Church discussion',
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      Text(
                        _reference,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(LucideIcons.x, size: 18),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Flexible(
            child: _loading
                ? const Padding(
                    padding: EdgeInsets.all(32),
                    child: Center(child: CircularProgressIndicator()),
                  )
                : _error != null
                    ? Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(_error!, textAlign: TextAlign.center),
                            const SizedBox(height: 12),
                            OutlinedButton(
                              onPressed: _load,
                              child: const Text('RETRY'),
                            ),
                          ],
                        ),
                      )
                    : _messages.isEmpty
                        ? Padding(
                            padding: const EdgeInsets.all(28),
                            child: Text(
                              'Be the first to share what $_reference means to your church.',
                              textAlign: TextAlign.center,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          )
                        : ListView.builder(
                            controller: _scroll,
                            shrinkWrap: true,
                            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                            itemCount: _messages.length,
                            itemBuilder: (_, i) {
                              final m = _messages[i];
                              final profile = m['profiles'] is Map
                                  ? Map<String, dynamic>.from(m['profiles'] as Map)
                                  : const <String, dynamic>{};
                              final name = (profile['full_name'] ?? 'Member')
                                  .toString();
                              return Padding(
                                padding: const EdgeInsets.only(bottom: 12),
                                child: Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    CircleAvatar(
                                      radius: 14,
                                      child: Text(
                                        name.isEmpty
                                            ? 'M'
                                            : name[0].toUpperCase(),
                                        style: const TextStyle(fontSize: 11),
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
                                            style: theme.textTheme.labelMedium
                                                ?.copyWith(
                                              fontWeight: FontWeight.w800,
                                            ),
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            m['message']?.toString() ?? '',
                                            style: theme.textTheme.bodyMedium
                                                ?.copyWith(height: 1.4),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                12,
                8,
                12,
                8 + MediaQuery.viewInsetsOf(context).bottom,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _input,
                      minLines: 1,
                      maxLines: 4,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _send(),
                      decoration: const InputDecoration(
                        hintText: 'Share an insight on this verse…',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton.filled(
                    onPressed: _sending ? null : _send,
                    icon: _sending
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(LucideIcons.send, size: 18),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
