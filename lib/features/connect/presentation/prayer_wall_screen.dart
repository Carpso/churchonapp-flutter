import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:church_on_app/core/widgets/error_retry_widget.dart';
import 'package:church_on_app/core/widgets/shimmer_loader.dart';
import 'package:church_on_app/core/widgets/app_image.dart';
import 'package:church_on_app/core/widgets/kael_explain_sheet.dart';
import 'package:church_on_app/core/providers/profile_provider.dart';
import '../data/prayer_service.dart';
import 'package:intl/intl.dart';

class PrayerWallScreen extends ConsumerStatefulWidget {
  const PrayerWallScreen({super.key});

  @override
  ConsumerState<PrayerWallScreen> createState() => _PrayerWallScreenState();
}

class _PrayerWallScreenState extends ConsumerState<PrayerWallScreen> {
  void _addPrayer() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => const _AddRequestSheet(),
    );
  }


  @override
  Widget build(BuildContext context) {
    final prayersAsync = ref.watch(prayerStreamProvider);

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        title: const Text("Prayer Wall", style: TextStyle(fontWeight: FontWeight.bold)),
        actions: [
           IconButton(tooltip: 'Add prayer request', icon: const Icon(LucideIcons.plusCircle), onPressed: _addPrayer),
        ],
      ),
      body: prayersAsync.when(
        data: (prayers) {
          if (prayers.isEmpty) {
            return Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                   const Icon(LucideIcons.flame, size: 64),
                  const SizedBox(height: 16),
                  const Text("No prayer requests yet", style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                  const SizedBox(height: 8),
                   Text("Be the first to share a prayer request\nwith your church community.", textAlign: TextAlign.center, style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.5))),
                ],
              ),
            );
          }
          return RefreshIndicator(
            onRefresh: () async {
              ref.invalidate(prayerStreamProvider);
            },
            child: ListView.builder(
              padding: const EdgeInsets.all(20),
              itemCount: prayers.length,
              itemBuilder: (context, index) {
              final prayer = prayers[index];
              return _buildPrayerCard(prayer);
            },
          ),
          );
        },
        loading: () => const ListSkeleton(count: 3),
        error: (err, stack) => ErrorRetryWidget(
          message: "Failed to load prayer wall",
          onRetry: () => ref.invalidate(prayerStreamProvider),
        ),
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: _addPrayer,
        child: const Icon(LucideIcons.flame),
      ),
    );
  }

  Widget _buildPrayerCard(PrayerRequest prayer) {
    return Container(
      margin: const EdgeInsets.only(bottom: 20),
      padding: const EdgeInsets.all(25),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(25),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 10)],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
               CircleAvatar(
                 backgroundColor: Theme.of(context).colorScheme.primary,
                child: (prayer.userPhoto != null && prayer.userPhoto!.isNotEmpty)
                    ? ClipOval(
                        child: AppImage(
                          prayer.userPhoto!,
                          width: 34,
                          height: 34,
                          fit: BoxFit.cover,
                        ),
                      )
                    : Text(
                        prayer.userName.isNotEmpty ? prayer.userName[0].toUpperCase() : 'P',
                         style: TextStyle(color: Theme.of(context).colorScheme.onPrimary, fontWeight: FontWeight.bold),
                      ),
              ),
              const SizedBox(width: 15),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(prayer.userName, style: const TextStyle(fontWeight: FontWeight.bold)),
                  Text(DateFormat.jm().format(prayer.createdAt), style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.5), fontSize: 11)),
                ],
              ),
              const Spacer(),
              if (prayer.isAnonymous)
                 Icon(LucideIcons.userX, size: 14, color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.5)),
              // COA team can remove inappropriate requests (the DELETE policy
              // allows platform staff; the owner can still delete their own).
              if (ref.watch(profileProvider).value?.isEmployee == true)
                PopupMenuButton<String>(
                  icon: Icon(LucideIcons.moreVertical,
                      size: 18,
                      color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6)),
                  tooltip: 'Moderate',
                  onSelected: (value) async {
                    if (value != 'delete') return;
                    final confirmed = await showDialog<bool>(
                      context: context,
                      builder: (ctx) => AlertDialog(
                        title: const Text('Delete this prayer request?'),
                        content: const Text('It will be removed for everyone. This cannot be undone.'),
                        actions: [
                          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('CANCEL')),
                          TextButton(
                            onPressed: () => Navigator.pop(ctx, true),
                            child: const Text('DELETE', style: TextStyle(color: Colors.red)),
                          ),
                        ],
                      ),
                    );
                    if (confirmed != true) return;
                    final ok = await ref.read(prayerServiceProvider).deletePrayer(prayer.id);
                    ref.invalidate(prayerStreamProvider);
                    if (!mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(ok ? 'Prayer request deleted' : 'Could not delete (not permitted).'),
                        backgroundColor: ok ? Colors.green : Colors.red,
                      ),
                    );
                  },
                  itemBuilder: (_) => const [
                    PopupMenuItem(
                      value: 'delete',
                      child: ListTile(
                        leading: Icon(LucideIcons.trash2, color: Colors.red),
                        title: Text('Delete request'),
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                      ),
                    ),
                  ],
                ),
            ],
          ),
          const SizedBox(height: 15),
          Text(prayer.content, style: const TextStyle(fontSize: 15, height: 1.5)),
          if (prayer.aiEncouragement != null) ...[
            const SizedBox(height: 15),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                 color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.05),
                borderRadius: BorderRadius.circular(15),
                border: Border.all(color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.1)),
              ),
              child: Row(
                children: [
                   Icon(LucideIcons.sparkles, color: Theme.of(context).colorScheme.primary, size: 14),
                   const SizedBox(width: 10),
                   Expanded(
                     child: Text(
                       prayer.aiEncouragement!,
                       style: TextStyle(fontSize: 11, fontStyle: FontStyle.italic, color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6)),
                     ),
                   ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 20),
          Row(
            children: [
              _buildActionButton(LucideIcons.helpingHand, "I'M PRAYING", Theme.of(context).colorScheme.primary, () {
                 ref.read(prayerServiceProvider).prayForRequest(prayer.id, prayer.prayedBy);
               }),
               const SizedBox(width: 15),
               Text("${prayer.prayerCount} INTERCEDING", style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.5))),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildActionButton(IconData icon, String label, Color color, VoidCallback onTap) {
    return Semantics(
      label: "$label button",
      button: true,
      child: InkWell(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 8),
          decoration: BoxDecoration(color: color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(15)),
          child: Row(
            children: [
              Icon(icon, color: color, size: 14),
              const SizedBox(width: 8),
              Text(label, style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.bold)),
            ],
          ),
        ),
      ),
    );
  }
}

class _AddRequestSheet extends ConsumerStatefulWidget {
  const _AddRequestSheet();

  @override
  ConsumerState<_AddRequestSheet> createState() => _AddRequestSheetState();
}

class _AddRequestSheetState extends ConsumerState<_AddRequestSheet> {
  final _controller = TextEditingController();
  final String _category = "general";
  bool _isAnonymous = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: EdgeInsets.only(left: 25, right: 25, top: 30, bottom: MediaQuery.of(context).viewInsets.bottom + 40),
      decoration: BoxDecoration(color: Theme.of(context).colorScheme.surface, borderRadius: const BorderRadius.vertical(top: Radius.circular(30))),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text("Share Prayer Request", style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          KaelDraftButton(
            title: 'Kael AI prayer draft',
            prompt:
                'Write a sincere, faith-filled prayer request for a church prayer wall'
                '${_controller.text.trim().isEmpty ? '' : ' about "${_controller.text.trim()}"'}. '
                'Keep it under 200 characters, humble and specific, no preamble, '
                'no Scripture citation, and do not promise an outcome.',
            onInsert: (text) {
              _controller.text = text;
              setState(() {});
            },
          ),
          const SizedBox(height: 11),
          TextField(
            controller: _controller,
            maxLines: 4,
            decoration: InputDecoration(
              hintText: "What are we interceding for?",
              filled: true,
              fillColor: Theme.of(context).colorScheme.surfaceContainerHighest.withValues(alpha: 0.3),
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(20), borderSide: BorderSide.none),
            ),
          ),
          const SizedBox(height: 15),
          Row(
            children: [
              const Text("Post Anonymously", style: TextStyle(fontSize: 14)),
              const Spacer(),
              Switch(
                value: _isAnonymous,
                onChanged: (v) => setState(() => _isAnonymous = v),
                activeThumbColor: Theme.of(context).colorScheme.error,
              ),
            ],
          ),
          const SizedBox(height: 25),
          ElevatedButton(
            onPressed: () async {
              if (_controller.text.isEmpty) return;
              try {
                await ref.read(prayerServiceProvider).submitPrayer(
                  _controller.text,
                  _category,
                  "public",
                  _isAnonymous,
                );
                if (!context.mounted) return;
                Navigator.pop(context);
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text("Request added to the wall!")));
              } catch (e) {
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text("Failed to post: $e")));
                }
              }
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: Theme.of(context).primaryColor,
              foregroundColor: Colors.black,
              minimumSize: const Size(double.infinity, 55),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(15)),
            ),
            child: const Text("POST REQUEST", style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }
}

