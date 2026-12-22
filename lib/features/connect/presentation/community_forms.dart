import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';

import 'package:church_on_app/core/providers/profile_provider.dart';
import 'package:church_on_app/core/widgets/app_feedback.dart';
import 'package:church_on_app/core/widgets/kael_explain_sheet.dart';
import '../data/community_service.dart';

/// Max lengths accepted by the forms (mirrors the DB text columns' intent).
const int kCommunityNameMax = 80;
const int kCommunityDescriptionMax = 500;

/// Can the signed-in user manage (edit/delete) this community/group?
/// True for the creator, and for church leadership of the SAME tenant.
///
/// A row with no tenant is never manageable by leadership: the old
/// `rowTenant == null || ...` check let any leader edit every un-tenanted row.
bool canManageCommunity(WidgetRef ref, Map<String, dynamic> row) {
  final profile = ref.read(profileProvider).value;
  if (profile == null) return false;
  final uid = row['createdBy']?.toString();
  if (uid != null && uid.isNotEmpty && uid == profile.id) return true;
  if (!profile.isLeadershipTeam) return false;
  final rowTenant = row['tenantId']?.toString();
  final myTenant = profile.tenantId;
  if (rowTenant == null || rowTenant.isEmpty) return false;
  if (myTenant == null || myTenant.isEmpty) return false;
  return rowTenant == myTenant;
}

/// Create / edit a community.
Future<bool> showCommunityForm(
  BuildContext context,
  WidgetRef ref, {
  Map<String, dynamic>? existing,
}) async {
  final isEdit = existing != null;
  final nameCtrl =
      TextEditingController(text: existing?['name']?.toString() ?? '');
  final descCtrl =
      TextEditingController(text: existing?['description']?.toString() ?? '');
  var isPublic = existing?['isPublic'] as bool? ?? true;
  var busy = false;

  final saved = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) => Padding(
        padding: EdgeInsets.only(
          left: 20,
          right: 20,
          top: 20,
          bottom: MediaQuery.of(ctx).viewInsets.bottom + 24,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(isEdit ? 'Edit community' : 'New community',
                  style: const TextStyle(
                      fontSize: 18, fontWeight: FontWeight.bold)),
              const SizedBox(height: 16),
              TextField(
                controller: nameCtrl,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(
                    labelText: 'Name',
                    hintText: 'e.g. Youth Fellowship',
                    border: OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
              KaelDraftButton(
                title: 'Kael AI community description',
                prompt:
                    'Write a one-paragraph description for a church community/group'
                    '${nameCtrl.text.trim().isEmpty ? '' : ' named "${nameCtrl.text.trim()}"'}. '
                    'Under 220 characters, warm and inviting, saying who it is for and what '
                    'members do together. No markdown, no preamble.',
                onInsert: (text) => setLocal(() => descCtrl.text = text),
              ),
              TextField(
                controller: descCtrl,
                maxLines: 3,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(
                    labelText: 'Description (optional)',
                    border: OutlineInputBorder()),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: isPublic,
                onChanged: (v) => setLocal(() => isPublic = v),
                title: const Text('Visible to my church only',
                    style: TextStyle(fontSize: 13)),
                subtitle: Text(
                    isPublic
                        ? 'Discoverable by everyone in the church'
                        : 'Private community',
                    style: const TextStyle(fontSize: 11)),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: busy
                      ? null
                      : () async {
                          final name = nameCtrl.text.trim();
                          if (name.isEmpty) {
                            showAppSnackBar(context,
                                'Please enter a community name.',
                                status: AppStatus.warning);
                            return;
                          }
                          if (name.length > kCommunityNameMax) {
                            showAppSnackBar(context,
                                'Name is too long (max $kCommunityNameMax characters).',
                                status: AppStatus.warning);
                            return;
                          }
                          final description = descCtrl.text.trim();
                          if (description.length > kCommunityDescriptionMax) {
                            showAppSnackBar(context,
                                'Description is too long (max $kCommunityDescriptionMax characters).',
                                status: AppStatus.warning);
                            return;
                          }
                          setLocal(() => busy = true);
                          try {
                            final service =
                                ref.read(communityServiceProvider);
                            if (isEdit) {
                              final ok = await service.updateCommunity(
                                existing['id'].toString(),
                                name: name,
                                description: description,
                                isPublic: isPublic,
                              );
                              if (!ok) {
                                throw Exception(
                                    'This community could not be updated. '
                                    'It may have been removed, or you may not have permission.');
                              }
                            } else {
                              final id = await service.createCommunity(
                                name: name,
                                description:
                                    description.isEmpty ? null : description,
                                isPublic: isPublic,
                              );
                              if (id == null) {
                                throw Exception(
                                    'Could not create the community. '
                                    'Select a church and try again.');
                              }
                            }
                            if (ctx.mounted) Navigator.pop(ctx, true);
                          } catch (e) {
                            debugPrint('[CommunityForm] save failed: $e');
                            setLocal(() => busy = false);
                            if (ctx.mounted) {
                              showAppSnackBar(
                                ctx,
                                'Could not save the community. Please try again.',
                                status: AppStatus.error,
                              );
                            }
                          }
                        },
                  style: FilledButton.styleFrom(
                      minimumSize: const Size(double.infinity, 52)),
                  child: Text(isEdit ? 'SAVE CHANGES' : 'CREATE COMMUNITY'),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  nameCtrl.dispose();
  descCtrl.dispose();
  if (saved == true) {
    ref.invalidate(communitiesStreamProvider);
    ref.invalidate(communityGroupsProvider);
  }
  return saved == true;
}

/// Create / edit a group. `communities` is used for the create case picker.
Future<bool> showGroupForm(
  BuildContext context,
  WidgetRef ref, {
  Map<String, dynamic>? existing,
  List<Map<String, dynamic>> communities = const [],
}) async {
  final isEdit = existing != null;
  final titleCtrl =
      TextEditingController(text: existing?['title']?.toString() ?? '');
  final subCtrl =
      TextEditingController(text: existing?['subtitle']?.toString() ?? '');
  var isAnnouncement = existing?['isAnnouncement'] as bool? ?? false;
  var isPublic = existing?['isPublic'] as bool? ?? true;
  String? communityId = existing?['communityId']?.toString() ??
      (communities.isNotEmpty ? communities.first['id']?.toString() : null);
  var busy = false;

  final saved = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) => Padding(
        padding: EdgeInsets.only(
          left: 20,
          right: 20,
          top: 20,
          bottom: MediaQuery.of(ctx).viewInsets.bottom + 24,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(isEdit ? 'Edit group' : 'New group',
                  style: const TextStyle(
                      fontSize: 18, fontWeight: FontWeight.bold)),
              const SizedBox(height: 16),
              if (!isEdit && communities.isNotEmpty)
                DropdownButtonFormField<String>(
                  initialValue: communityId,
                  decoration: const InputDecoration(
                      labelText: 'Community', border: OutlineInputBorder()),
                  items: communities
                      .map((c) => DropdownMenuItem(
                            value: c['id']?.toString(),
                            child: Text(c['name']?.toString() ?? 'Community'),
                          ))
                      .toList(),
                  onChanged: (v) => setLocal(() => communityId = v),
                ),
              if (!isEdit && communities.isEmpty)
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.amber.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Text(
                      'Create a community first, then add groups inside it.',
                      style: TextStyle(fontSize: 12)),
                ),
              const SizedBox(height: 12),
              TextField(
                controller: titleCtrl,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(
                    labelText: 'Group name',
                    hintText: 'e.g. Prayer Warriors',
                    border: OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
              KaelDraftButton(
                title: 'Kael AI group description',
                prompt:
                    'Write a short description for a church group'
                    '${titleCtrl.text.trim().isEmpty ? '' : ' named "${titleCtrl.text.trim()}"'}. '
                    'Under 200 characters: what the group does and when members connect. '
                    'No markdown, no preamble.',
                onInsert: (text) => setLocal(() => subCtrl.text = text),
              ),
              TextField(
                controller: subCtrl,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(
                    labelText: 'Description (optional)',
                    border: OutlineInputBorder()),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: isAnnouncement,
                onChanged: (v) => setLocal(() => isAnnouncement = v),
                title: const Text('Announcement group',
                    style: TextStyle(fontSize: 13)),
                subtitle: const Text('Only admins post; everyone reads',
                    style: TextStyle(fontSize: 11)),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: isPublic,
                onChanged: (v) => setLocal(() => isPublic = v),
                title: const Text('Open to my church',
                    style: TextStyle(fontSize: 13)),
                subtitle: Text(
                    isPublic
                        ? 'Anyone in the church can find and join'
                        : 'Invite only group',
                    style: const TextStyle(fontSize: 11)),
              ),
              const SizedBox(height: 12),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: busy
                      ? null
                      : () async {
                          final title = titleCtrl.text.trim();
                          if (title.isEmpty) {
                            showAppSnackBar(context,
                                'Please enter a group name.',
                                status: AppStatus.warning);
                            return;
                          }
                          if (title.length > kCommunityNameMax) {
                            showAppSnackBar(context,
                                'Name is too long (max $kCommunityNameMax characters).',
                                status: AppStatus.warning);
                            return;
                          }
                          final subtitle = subCtrl.text.trim();
                          if (subtitle.length > kCommunityDescriptionMax) {
                            showAppSnackBar(context,
                                'Description is too long (max $kCommunityDescriptionMax characters).',
                                status: AppStatus.warning);
                            return;
                          }
                          if (!isEdit && communityId == null) {
                            showAppSnackBar(context,
                                'Create a community first, then add groups inside it.',
                                status: AppStatus.warning);
                            return;
                          }
                          setLocal(() => busy = true);
                          try {
                            final service =
                                ref.read(communityServiceProvider);
                            if (isEdit) {
                              final ok = await service.updateGroup(
                                existing['id'].toString(),
                                title: title,
                                subtitle: subtitle,
                                isAnnouncement: isAnnouncement,
                                isPublic: isPublic,
                              );
                              if (!ok) {
                                throw Exception(
                                    'This group could not be updated. '
                                    'It may have been removed, or you may not have permission.');
                              }
                            } else {
                              final id = await service.createGroup(
                                communityId: communityId!,
                                title: title,
                                subtitle:
                                    subtitle.isEmpty ? null : subtitle,
                                isAnnouncement: isAnnouncement,
                                isPublic: isPublic,
                              );
                              if (id == null) {
                                throw Exception(
                                    'Could not create the group. '
                                    'Select a church and try again.');
                              }
                            }
                            if (ctx.mounted) Navigator.pop(ctx, true);
                          } catch (e) {
                            debugPrint('[GroupForm] save failed: $e');
                            setLocal(() => busy = false);
                            if (ctx.mounted) {
                              showAppSnackBar(
                                ctx,
                                'Could not save the group. Please try again.',
                                status: AppStatus.error,
                              );
                            }
                          }
                        },
                  style: FilledButton.styleFrom(
                      minimumSize: const Size(double.infinity, 52)),
                  child: Text(isEdit ? 'SAVE CHANGES' : 'CREATE GROUP'),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  titleCtrl.dispose();
  subCtrl.dispose();
  if (saved == true) {
    ref.invalidate(communitiesStreamProvider);
    ref.invalidate(communityGroupsProvider);
  }
  return saved == true;
}

/// Small menu used by the create buttons to choose what to add.
Future<String?> showCreateCommunityMenu(BuildContext context) async {
  return showModalBottomSheet<String>(
    context: context,
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Padding(
            padding: EdgeInsets.all(16),
            child: Text('Add to Communities',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          ),
          ListTile(
            leading: const Icon(LucideIcons.users),
            title: const Text('New community'),
            subtitle: const Text('A container group for your church',
                style: TextStyle(fontSize: 11)),
            onTap: () => Navigator.pop(ctx, 'community'),
          ),
          ListTile(
            leading: const Icon(LucideIcons.messageSquare),
            title: const Text('New group'),
            subtitle: const Text('A chat group inside a community',
                style: TextStyle(fontSize: 11)),
            onTap: () => Navigator.pop(ctx, 'group'),
          ),
          const SizedBox(height: 8),
        ],
      ),
    ),
  );
}
