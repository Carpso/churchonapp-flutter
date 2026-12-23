import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';
import 'package:church_on_app/core/widgets/shimmer_loader.dart';
import 'package:church_on_app/core/widgets/app_image.dart';
import 'package:church_on_app/core/widgets/kael_explain_sheet.dart';
import '../data/testimony_service.dart';
import 'package:intl/intl.dart';

class TestimoniesScreen extends ConsumerStatefulWidget {
  const TestimoniesScreen({super.key});

  @override
  ConsumerState<TestimoniesScreen> createState() => _TestimoniesScreenState();
}

class _TestimoniesScreenState extends ConsumerState<TestimoniesScreen> {
  void _shareTestimony() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => _buildAddTestimonySheet(),
    );
  }

  Widget _buildAddTestimonySheet() {
    final controller = TextEditingController();
    return Container(
      padding: EdgeInsets.only(left: 25, right: 25, top: 30, bottom: MediaQuery.of(context).viewInsets.bottom + 40),
      decoration: const BoxDecoration(color: Colors.white, borderRadius: BorderRadius.vertical(top: Radius.circular(30))),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text("Share Your Testimony", style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
          const SizedBox(height: 4),
          KaelDraftButton(
            title: 'Kael AI testimony draft',
            prompt:
                'Write a short, genuine Christian testimony for a church feed'
                '${controller.text.trim().isEmpty ? '' : ' about "${controller.text.trim()}"'}. '
                'Under 220 characters, first person, grateful and glorifying to God, '
                'no hashtags, no preamble, and do not invent specific medical or financial details.',
            onInsert: (text) => controller.text = text,
          ),
          const SizedBox(height: 11),
          TextField(
            controller: controller,
            maxLines: 4,
            decoration: InputDecoration(
              hintText: "What has the Lord done for you?",
              filled: true,
              fillColor: Colors.grey.shade50,
              border: OutlineInputBorder(borderRadius: BorderRadius.circular(20), borderSide: BorderSide.none),
            ),
          ),
          const SizedBox(height: 25),
          ElevatedButton(
            onPressed: () async {
              final text = controller.text.trim();
              if (text.isEmpty) return;
              final messenger = ScaffoldMessenger.of(context);
              final navigator = Navigator.of(context);
              try {
                await ref.read(testimonyServiceProvider).submitTestimony(text, null);
                if (!mounted) return;
                navigator.pop();
                messenger.showSnackBar(
                  const SnackBar(content: Text("Testimony shared! To God be the glory.")),
                );
              } catch (e) {
                if (!mounted) return;
                messenger.showSnackBar(
                  SnackBar(content: Text("Could not share testimony: $e")),
                );
              }
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: Theme.of(context).primaryColor,
              foregroundColor: Colors.black,
              minimumSize: const Size(double.infinity, 55),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(15)),
            ),
            child: const Text("POST PRAISE REPORT", style: TextStyle(fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final testimoniesAsync = ref.watch(testimonyStreamProvider);

    return Scaffold(
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      appBar: AppBar(
        title: const Text("Testimonies", style: TextStyle(fontWeight: FontWeight.bold)),
        actions: [
          IconButton(icon: const Icon(LucideIcons.plusCircle), onPressed: _shareTestimony),
        ],
      ),
      body: testimoniesAsync.when(
        data: (testimonies) => testimonies.isEmpty 
          ? const Center(child: Text("No testimonies yet. Be the first to share!"))
          : ListView.builder(
            padding: const EdgeInsets.all(20),
            itemCount: testimonies.length,
            itemBuilder: (context, index) {
              return _buildTestimonyCard(testimonies[index]);
            },
          ),
        loading: () => const ListSkeleton(count: 3),
        error: (err, stack) => Center(child: Text("Error: $err")),
      ),
    );
  }

  Widget _buildTestimonyCard(Testimony testimony) {
    return Container(
      margin: const EdgeInsets.only(bottom: 20),
      padding: const EdgeInsets.all(25),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(25),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.05), blurRadius: 10)],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              CircleAvatar(
                backgroundColor: const Color(0xFF1A1A1A),
                backgroundImage: null,
                child: (testimony.userPhoto != null && testimony.userPhoto!.isNotEmpty)
                    ? ClipOval(
                        child: AppImage(
                          testimony.userPhoto!,
                          width: 36,
                          height: 36,
                          fit: BoxFit.cover,
                        ),
                      )
                    : Text(
                        testimony.userName.isNotEmpty ? testimony.userName[0].toUpperCase() : 'T',
                        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
                      ),
              ),
              const SizedBox(width: 15),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(testimony.userName, style: const TextStyle(fontWeight: FontWeight.bold)),
                  Text(DateFormat.yMMMd().format(testimony.createdAt), style: const TextStyle(color: Colors.grey, fontSize: 11)),
                ],
              ),
            ],
          ),
          const SizedBox(height: 15),
          Text(testimony.content, style: const TextStyle(fontSize: 15, height: 1.5)),
          if (testimony.imageUrl != null && testimony.imageUrl!.isNotEmpty) ...[
            const SizedBox(height: 15),
            ClipRRect(
              borderRadius: BorderRadius.circular(15),
              child: AppImage(testimony.imageUrl!, height: 200, width: double.infinity, fit: BoxFit.cover),
            ),
          ],
          const SizedBox(height: 20),
          Row(
            children: [
              _buildActionButton(LucideIcons.flame, "GLORY TO GOD", Colors.orange, () {
                ref.read(testimonyServiceProvider).praiseTestimony(testimony.id, testimony.praisedBy);
              }),
              const SizedBox(width: 15),
              Text("${testimony.praiseCount} PRAISES", style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.grey)),
              const Spacer(),
              IconButton(
                tooltip: 'Share this testimony',
                visualDensity: VisualDensity.compact,
                icon: const Icon(LucideIcons.share2, size: 18),
                onPressed: () => _shareToOthers(testimony),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// Shares THIS testimony (the app bar "+" only composes a new one).
  Future<void> _shareToOthers(Testimony testimony) async {
    try {
      await SharePlus.instance.share(ShareParams(
        text: '"${testimony.content}"\n\n— ${testimony.userName} · testimony from Church On App',
        subject: 'Testimony',
      ));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('Could not share: $e')));
      }
    }
  }

  Widget _buildActionButton(IconData icon, String label, Color color, VoidCallback onTap) {    return InkWell(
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
    );
  }
}

