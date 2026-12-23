import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';

import '../../data/application_terms_service.dart';

/// Terms & Conditions acceptance for an application form.
///
/// The text comes from `platform_terms` (editable by the COA team), not from a
/// string in the app, and the accepted VERSION is reported back so the
/// application row records exactly which version was agreed to.
class TermsAcceptance extends ConsumerWidget {
  final String termsKey;
  final bool accepted;
  final void Function(bool accepted, int? version) onChanged;
  final Color? activeColor;

  const TermsAcceptance({
    super.key,
    required this.termsKey,
    required this.accepted,
    required this.onChanged,
    this.activeColor,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(applicationTermsProvider(termsKey));
    final terms = async.value;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Checkbox(
          value: accepted,
          activeColor: activeColor ?? Theme.of(context).primaryColor,
          onChanged: (v) => onChanged(v ?? false, terms?.version),
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(top: 12),
            child: GestureDetector(
              onTap: () => onChanged(!accepted, terms?.version),
              child: async.when(
                loading: () => const Text('Loading terms…', style: TextStyle(fontSize: 12)),
                error: (e, _) => Text(
                  'Could not load the terms. Pull to retry.',
                  style: TextStyle(fontSize: 12, color: Colors.red.shade400),
                ),
                data: (t) => t == null
                    ? const Text('I accept the application terms.', style: TextStyle(fontSize: 12))
                    : Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text('I have read and accept the ',
                              style: TextStyle(fontSize: 12, color: Colors.grey.shade700)),
                          GestureDetector(
                            onTap: () => _showTerms(context, t),
                            child: Text(
                              '${t.title} (v${t.version})',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                                decoration: TextDecoration.underline,
                                color: Theme.of(context).primaryColor,
                              ),
                            ),
                          ),
                        ],
                      ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  void _showTerms(BuildContext context, ApplicationTerms t) {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.7,
        maxChildSize: 0.95,
        builder: (ctx, controller) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(LucideIcons.scrollText, size: 18, color: Theme.of(ctx).primaryColor),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text('${t.title} · v${t.version}',
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
                  ),
                  IconButton(
                    icon: const Icon(LucideIcons.x, size: 18),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                ],
              ),
              const Divider(),
              Expanded(
                child: SingleChildScrollView(
                  controller: controller,
                  child: SelectableText(t.body, style: const TextStyle(fontSize: 13, height: 1.5)),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
