import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:lucide_icons/lucide_icons.dart';
import '../../../core/providers/profile_provider.dart';
import '../../../core/widgets/kael_explain_sheet.dart';
import '../data/network_service.dart';

class NetworkActivityScreen extends ConsumerWidget {
  const NetworkActivityScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final activitiesAsync = ref.watch(networkActivityStreamProvider);
    final profile = ref.watch(profileProvider).value;
    final canPost = profile != null &&
        (profile.isLeadershipTeam ||
            profile.isPastor ||
            profile.isBishop ||
            profile.isSuperadmin);

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        title: const Text("Network Activity"),
      ),
      floatingActionButton: canPost
          ? FloatingActionButton.extended(
              onPressed: () => _compose(context, ref),
              backgroundColor: Theme.of(context).primaryColor,
              foregroundColor: Colors.black,
              icon: const Icon(LucideIcons.megaphone),
              label: const Text('UPDATE',
                  style: TextStyle(fontWeight: FontWeight.w900, fontSize: 12)),
            )
          : null,
      body: activitiesAsync.when(
        data: (activities) => RefreshIndicator(
          onRefresh: () async {
            ref.invalidate(networkActivityStreamProvider);
          },
          child: activities.isEmpty
              ? ListView(
                  children: [
                    SizedBox(height: MediaQuery.of(context).size.height * 0.25),
                    Center(
                      child: Column(
                        children: [
                          Icon(LucideIcons.rss, size: 60, color: Colors.grey.shade300),
                          const SizedBox(height: 16),
                          const Text("No network activity yet", style: TextStyle(color: Colors.grey, fontSize: 16, fontWeight: FontWeight.w600)),
                          const SizedBox(height: 8),
                          const Text("Connect with other churches to see their updates", style: TextStyle(color: Colors.grey, fontSize: 13)),
                        ],
                      ),
                    ),
                  ],
                )
              : ListView.builder(
                  padding: const EdgeInsets.all(20),
                  itemCount: activities.length,
                  itemBuilder: (context, index) => _buildActivityCard(context, activities[index]),
                ),
        ),
        loading: () => const Center(child: CircularProgressIndicator(color: Colors.amber)),
        error: (err, _) => Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(LucideIcons.wifiOff, size: 50, color: Colors.grey.shade300),
              const SizedBox(height: 16),
              Text("Error loading activity: $err", style: const TextStyle(color: Colors.grey), textAlign: TextAlign.center),
              const SizedBox(height: 12),
              TextButton.icon(
                icon: const Icon(LucideIcons.refreshCw, size: 16),
                label: const Text("Retry"),
                onPressed: () => ref.invalidate(networkActivityStreamProvider),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildActivityCard(BuildContext context, NetworkActivity activity) {
    IconData icon;
    Color color;
    String typeLabel;

    switch (activity.type) {
      case 'sermon':
        icon = LucideIcons.bookOpen;
        color = Theme.of(context).primaryColor;
        typeLabel = 'Sermon';
        break;
      case 'event':
        icon = LucideIcons.calendarDays;
        color = Colors.green;
        typeLabel = 'Event';
        break;
      case 'prayer':
        icon = LucideIcons.flame;
        color = Colors.orange;
        typeLabel = 'Prayer';
        break;
      default:
        icon = LucideIcons.radio;
        color = Theme.of(context).primaryColor.withValues(alpha: 0.7);
        typeLabel = 'Update';
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 10)],
      ),
      child: InkWell(
        onTap: () {
          final referenceId = activity.referenceId;
          if (referenceId == null) return;
          // Map activity types to real routes — blind pluralization crashed on
          // sermon/prayer/update types.
          final route = switch (activity.type) {
            'sermon' => '/sermons',
            'event' => '/events/$referenceId',
            'prayer' => '/prayer-wall',
            'klip' => '/klips/$referenceId',
            _ => '/network-activity',
          };
          context.push(route);
        },
        borderRadius: BorderRadius.circular(20),
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(14)),
                child: Icon(icon, color: color, size: 22),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(color: color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(8)),
                          child: Text(typeLabel, style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.bold)),
                        ),
                        const Spacer(),
                        Text(_formatTime(activity.createdAt), style: TextStyle(color: Colors.grey.shade400, fontSize: 11)),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(activity.title, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14)),
                    if (activity.description != null && activity.description!.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(activity.description!, style: TextStyle(color: Colors.grey.shade600, fontSize: 12), maxLines: 2, overflow: TextOverflow.ellipsis),
                    ],
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Icon(LucideIcons.church, size: 12, color: Colors.grey.shade400),
                        const SizedBox(width: 4),
                        Text(activity.churchName, style: TextStyle(color: Colors.grey.shade500, fontSize: 11)),
                      ],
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

  String _formatTime(DateTime dt) {
    final diff = DateTime.now().difference(dt);
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    if (diff.inDays < 7) return '${diff.inDays}d ago';
    return DateFormat.MMMd().format(dt);
  }
}

Future<void> _compose(BuildContext context, WidgetRef ref) async {
  final titleCtrl = TextEditingController();
  final descCtrl = TextEditingController();
  var type = 'update';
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
              const Text('Share an update',
                  style:
                      TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              const SizedBox(height: 4),
              const Text('Post to the church network activity feed.',
                  style: TextStyle(fontSize: 12, color: Colors.grey)),
              const SizedBox(height: 16),
              DropdownButtonFormField<String>(
                initialValue: type,
                decoration: const InputDecoration(
                    labelText: 'Type', border: OutlineInputBorder()),
                items: const [
                  DropdownMenuItem(value: 'update', child: Text('Update')),
                  DropdownMenuItem(value: 'sermon', child: Text('Sermon')),
                  DropdownMenuItem(value: 'event', child: Text('Event')),
                  DropdownMenuItem(value: 'prayer', child: Text('Prayer')),
                ],
                onChanged: (v) => setLocal(() => type = v ?? 'update'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: titleCtrl,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(
                    labelText: 'Title', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
              KaelDraftButton(
                label: 'Draft the details',
                title: 'Kael AI network update',
                prompt:
                    'Write a brief interchurch network activity update of type "$type"'
                    '${titleCtrl.text.trim().isEmpty ? '' : ' titled "${titleCtrl.text.trim()}"'}. '
                    'Under 400 characters: what happened or is happening, and why other churches '
                    'should care. Plain text, no markdown, no preamble, no invented facts.',
                onInsert: (text) => setLocal(() => descCtrl.text = text),
              ),
              TextField(
                controller: descCtrl,
                maxLines: 3,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(
                    labelText: 'Details (optional)',
                    border: OutlineInputBorder()),
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  onPressed: busy
                      ? null
                      : () async {
                          final title = titleCtrl.text.trim();
                          if (title.isEmpty) return;
                          setLocal(() => busy = true);
                          try {
                            await ref
                                .read(networkServiceProvider)
                                .postNetworkActivity(
                                  type: type,
                                  title: title,
                                  description: descCtrl.text.trim().isEmpty
                                      ? null
                                      : descCtrl.text.trim(),
                                );
                            if (ctx.mounted) Navigator.pop(ctx, true);
                          } catch (e) {
                            setLocal(() => busy = false);
                            if (ctx.mounted) {
                              ScaffoldMessenger.of(ctx).showSnackBar(
                                  SnackBar(
                                      content: Text('Could not post: $e')));
                            }
                          }
                        },
                  style: FilledButton.styleFrom(
                      minimumSize: const Size(double.infinity, 52)),
                  child: const Text('POST UPDATE'),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  titleCtrl.dispose();
  descCtrl.dispose();
  if (saved == true && context.mounted) {
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Update posted')));
  }
}
