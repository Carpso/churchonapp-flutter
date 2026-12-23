import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';

import 'package:church_on_app/core/widgets/app_feedback.dart';
import 'package:church_on_app/core/widgets/premium_toast.dart';
import 'package:church_on_app/features/admin/data/application_terms_service.dart';

/// COA-only editor for the terms applicants must accept (writer, seller,
/// driver/rider). Saving bumps the version, so an old acceptance stays
/// distinguishable from an acceptance of the current text.
class ApplicationTermsAdminScreen extends ConsumerWidget {
  const ApplicationTermsAdminScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(allApplicationTermsProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Application Terms', style: TextStyle(fontWeight: FontWeight.bold)),
        actions: [
          IconButton(
            icon: const Icon(LucideIcons.refreshCw),
            onPressed: () => ref.invalidate(allApplicationTermsProvider),
          ),
        ],
      ),
      body: async.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text('Could not load the terms.\n$e',
                textAlign: TextAlign.center, style: const TextStyle(color: Colors.grey)),
          ),
        ),
        data: (terms) => ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Colors.amber.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(14),
              ),
              child: const Row(children: [
                Icon(LucideIcons.info, size: 16, color: Colors.amber),
                SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'Applicants must tick these before submitting. Editing the text bumps its version - existing acceptances keep the version they agreed to.',
                    style: TextStyle(fontSize: 11.5),
                  ),
                ),
              ]),
            ),
            const SizedBox(height: 14),
            ...terms.map((t) => _termsCard(context, ref, t)),
          ],
        ),
      ),
    );
  }

  Widget _termsCard(BuildContext context, WidgetRef ref, ApplicationTerms t) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.grey.withValues(alpha: 0.2)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(LucideIcons.scrollText, size: 18, color: Theme.of(context).primaryColor),
          const SizedBox(width: 8),
          Expanded(
            child: Text(t.title, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
          ),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: Theme.of(context).primaryColor.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text('v${t.version} · ${t.key}',
                style: const TextStyle(fontSize: 9, fontWeight: FontWeight.bold)),
          ),
        ]),
        const SizedBox(height: 8),
        Text(
          t.body,
          maxLines: 4,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 11.5, color: Colors.grey.shade700, height: 1.4),
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            onPressed: () => _edit(context, ref, t),
            icon: const Icon(LucideIcons.pencil, size: 15),
            label: const Text('EDIT', style: TextStyle(fontSize: 11)),
          ),
        ),
      ]),
    );
  }

  Future<void> _edit(BuildContext context, WidgetRef ref, ApplicationTerms t) async {
    final titleC = TextEditingController(text: t.title);
    final bodyC = TextEditingController(text: t.body);
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Edit ${t.key} terms'),
        content: SizedBox(
          width: double.maxFinite,
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
              controller: titleC,
              decoration: const InputDecoration(labelText: 'Title', border: OutlineInputBorder()),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: bodyC,
              maxLines: 12,
              minLines: 6,
              decoration: const InputDecoration(labelText: 'Terms text', border: OutlineInputBorder()),
            ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('CANCEL')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('SAVE')),
        ],
      ),
    );
    if (saved != true) {
      titleC.dispose();
      bodyC.dispose();
      return;
    }
    try {
      final version = await ref.read(applicationTermsServiceProvider).update(
            key: t.key,
            title: titleC.text.trim(),
            body: bodyC.text,
          );
      ref.invalidate(allApplicationTermsProvider);
      ref.invalidate(applicationTermsProvider(t.key));
      if (context.mounted) {
        PremiumToast.showSuccess(context, 'Saved as version $version');
      }
    } catch (e) {
      if (context.mounted) {
        showAppSnackBar(context, 'Could not save: $e', status: AppStatus.error);
      }
    } finally {
      titleC.dispose();
      bodyC.dispose();
    }
  }
}
