import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:church_on_app/core/config/app_constants.dart';
import 'package:church_on_app/core/providers/profile_provider.dart';
import 'package:church_on_app/core/services/tenant_service.dart';
import 'package:church_on_app/core/widgets/media_source_picker.dart';

/// Posting a sermon, for church leaders.
///
/// The Media Manager was the only way to publish a sermon and it asked the
/// leader to TYPE the speaker's name - so sermons were filed under "Church
/// Ministry" and nobody could tell who preached them. Here the preacher is
/// pre-filled from the signed-in leader's own profile (still editable, for a
/// guest speaker) and the sermon is stamped with their church.
///
/// Media comes from the shared file-OR-url picker (device file -> R2, or an
/// already-hosted link such as YouTube), so a large sermon can be linked
/// instead of uploaded.
class PostSermonScreen extends ConsumerStatefulWidget {
  const PostSermonScreen({super.key});

  @override
  ConsumerState<PostSermonScreen> createState() => _PostSermonScreenState();
}

class _PostSermonScreenState extends ConsumerState<PostSermonScreen> {
  final _titleCtrl = TextEditingController();
  final _preacherCtrl = TextEditingController();
  final _descCtrl = TextEditingController();
  final _thumbCtrl = TextEditingController();
  final _durationCtrl = TextEditingController();

  String _category = 'Teaching';
  String? _mediaUrl;
  bool _busy = false;
  bool _prefilled = false;

  static const _categories = [
    'Teaching',
    'Apostolic Teaching',
    'Worship',
    'Bible Study',
    'Revival',
    'Youth',
    'Prayer',
    'General',
  ];

  @override
  void dispose() {
    _titleCtrl.dispose();
    _preacherCtrl.dispose();
    _descCtrl.dispose();
    _thumbCtrl.dispose();
    _durationCtrl.dispose();
    super.dispose();
  }

  /// Fills the preacher once from the signed-in leader's profile.
  void _prefill() {
    if (_prefilled) return;
    _prefilled = true;
    final profile = ref.read(profileProvider).value;
    final meta = Supabase.instance.client.auth.currentUser?.userMetadata;
    final name = (profile?.name ??
            meta?['full_name']?.toString() ??
            meta?['name']?.toString() ??
            '')
        .trim();
    if (name.isNotEmpty) _preacherCtrl.text = name;
  }

  @override
  Widget build(BuildContext context) {
    _prefill();
    final theme = Theme.of(context);
    final profile = ref.watch(profileProvider).value;
    final tenant = ref.watch(currentTenantProvider);
    final isAudio =
        _mediaUrl != null && mediaKindForUrl(_mediaUrl!) == MediaKind.audio;

    return Scaffold(
      appBar: AppBar(title: const Text('Post a Sermon')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // Who is posting - the name that will be stored as the preacher.
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Row(
              children: [
                CircleAvatar(
                  radius: 18,
                  backgroundColor: theme.primaryColor.withValues(alpha: 0.2),
                  child: Text(
                    (_preacherCtrl.text.isNotEmpty
                            ? _preacherCtrl.text[0]
                            : 'L')
                        .toUpperCase(),
                    style: const TextStyle(fontWeight: FontWeight.w900),
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                          profile?.name ?? 'Church leader',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontWeight: FontWeight.w800, fontSize: 13)),
                      Text(tenant?.name ?? 'Your church',
                          style: TextStyle(
                              fontSize: 10,
                              color: theme.colorScheme.onSurface
                                  .withValues(alpha: 0.55))),
                    ],
                  ),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                  decoration: BoxDecoration(
                      color: AppConstants.sunflowerYellow.withValues(alpha: 0.25),
                      borderRadius: BorderRadius.circular(20)),
                  child: const Text('POSTING AS LEADER',
                      style: TextStyle(
                          fontSize: 8, fontWeight: FontWeight.w900)),
                ),
              ],
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _titleCtrl,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
              labelText: 'Sermon title',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _preacherCtrl,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(
              labelText: 'Preacher',
              helperText: 'Filled from your profile - change it for a guest speaker',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            initialValue: _category,
            decoration: const InputDecoration(
                labelText: 'Category', border: OutlineInputBorder()),
            items: _categories
                .map((c) => DropdownMenuItem(value: c, child: Text(c)))
                .toList(),
            onChanged: (v) => setState(() => _category = v ?? 'Teaching'),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _descCtrl,
            maxLines: 3,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(
              labelText: 'Description (optional)',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _durationCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                      labelText: 'Minutes',
                      border: OutlineInputBorder()),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: TextField(
                  controller: _thumbCtrl,
                  decoration: const InputDecoration(
                      labelText: 'Thumbnail URL (optional)',
                      border: OutlineInputBorder()),
                ),
              ),
            ],
          ),
          const SizedBox(height: 18),
          Text('SERMON MEDIA',
              style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 1.1,
                  color: theme.colorScheme.onSurface.withValues(alpha: 0.5))),
          const SizedBox(height: 8),
          if (_mediaUrl == null)
            InkWell(
              onTap: _busy ? null : _pickMedia,
              borderRadius: BorderRadius.circular(16),
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 30),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                      color: theme.colorScheme.outlineVariant,
                      style: BorderStyle.solid),
                ),
                child: const Column(
                  children: [
                    Icon(LucideIcons.uploadCloud, size: 32),
                    SizedBox(height: 8),
                    Text('ADD VIDEO OR AUDIO',
                        style: TextStyle(
                            fontSize: 12, fontWeight: FontWeight.w900)),
                    SizedBox(height: 4),
                    Text('Upload a file or paste a link (YouTube, MP4, MP3)',
                        style: TextStyle(fontSize: 10, color: Colors.grey)),
                  ],
                ),
              ),
            )
          else ...[
            MediaPreview(url: _mediaUrl!, height: 160),
            const SizedBox(height: 8),
            Row(
              children: [
                Chip(
                  avatar: Icon(
                      isAudio ? LucideIcons.music : LucideIcons.film,
                      size: 14),
                  label: Text(isAudio ? 'Audio sermon' : 'Video sermon',
                      style: const TextStyle(fontSize: 10)),
                ),
                const Spacer(),
                TextButton.icon(
                  onPressed: _busy ? null : _pickMedia,
                  icon: const Icon(LucideIcons.refreshCw, size: 14),
                  label: const Text('REPLACE'),
                ),
                TextButton.icon(
                  onPressed:
                      _busy ? null : () => setState(() => _mediaUrl = null),
                  icon: const Icon(LucideIcons.x, size: 14),
                  label: const Text('REMOVE'),
                ),
              ],
            ),
          ],
          const SizedBox(height: 20),
          FilledButton.icon(
            onPressed: _busy ? null : _publish,
            style: FilledButton.styleFrom(
                minimumSize: const Size(double.infinity, 54),
                backgroundColor: AppConstants.sunflowerYellow,
                foregroundColor: Colors.black),
            icon: _busy
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(LucideIcons.send, size: 18),
            label: Text(_busy ? 'PUBLISHING…' : 'PUBLISH SERMON',
                style: const TextStyle(fontWeight: FontWeight.w900)),
          ),
          const SizedBox(height: 30),
        ],
      ),
    );
  }

  Future<void> _pickMedia() async {
    final url = await showMediaSourceSheet(
      context,
      title: 'Sermon media',
      folder: 'sermons',
      allowImage: false,
      allowVideo: true,
      allowAudio: true,
    );
    if (url != null && mounted) setState(() => _mediaUrl = url);
  }

  Future<void> _publish() async {
    final title = _titleCtrl.text.trim();
    if (title.isEmpty) {
      _snack('Give the sermon a title.');
      return;
    }
    if (_mediaUrl == null || _mediaUrl!.isEmpty) {
      _snack('Add the sermon video or audio first.');
      return;
    }

    final client = Supabase.instance.client;
    final tenantId =
        ref.read(currentTenantProvider)?.id ??
        ref.read(profileProvider).value?.tenantId;
    final meta = client.auth.currentUser?.userMetadata;
    final preacher = _preacherCtrl.text.trim().isNotEmpty
        ? _preacherCtrl.text.trim()
        : (meta?['full_name']?.toString() ?? 'Church Ministry');
    final isAudio = mediaKindForUrl(_mediaUrl!) == MediaKind.audio;

    setState(() => _busy = true);
    try {
      final inserted = await client
          .from('sermons')
          .insert({
            'title': title,
            // The leader's own name, so the sermon is attributable.
            'preacher': preacher,
            'speaker': preacher,
            'description': _descCtrl.text.trim().isEmpty
                ? null
                : _descCtrl.text.trim(),
            'category': _category,
            // A video must never land in audio_url (the player would treat the
            // sermon as audio-only) and vice versa.
            'video_url': isAudio ? null : _mediaUrl,
            'audio_url': isAudio ? _mediaUrl : null,
            'thumbnail_url': _thumbCtrl.text.trim(),
            'duration_minutes': int.tryParse(_durationCtrl.text.trim()) ?? 0,
            'tenant_id': tenantId,
            'church_id': tenantId,
            'user_id': (client.auth.currentUser ?? client.auth.currentSession?.user)?.id,
            'is_live': false,
            'viewer_count': 0,
          })
          .select('id')
          .maybeSingle();

      final sermonId = inserted?['id']?.toString();
      // Notify the church (server-side broadcast, fire and forget).
      if (tenantId != null) {
        try {
          await client.functions.invoke('push-notifications', body: {
            'action': 'broadcast',
            'tenantId': tenantId,
            'title': 'New Sermon',
            'body': '"$title" has been published.',
            'data': {
              'type': 'sermon',
              if (sermonId != null) 'reference_id': sermonId,
              'channel_id': 'coa_announcements',
            },
          });
        } catch (e) {
          debugPrint('Sermon push failed (non-fatal): $e');
        }
      }

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Sermon published')));
      Navigator.of(context).pop(true);
    } catch (e) {
      _snack('Could not publish: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }
}
