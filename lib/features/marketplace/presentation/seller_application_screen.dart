import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:church_on_app/core/services/tenant_service.dart';
import 'package:church_on_app/core/widgets/app_feedback.dart';
import 'package:church_on_app/features/admin/presentation/widgets/terms_acceptance.dart';
import 'package:church_on_app/features/give/presentation/widgets/momo_phone_input_widget.dart';

/// The signed-in user's latest seller application.
final mySellerApplicationProvider =
    FutureProvider.autoDispose<Map<String, dynamic>?>((ref) async {
  final user = Supabase.instance.client.auth.currentUser;
  if (user == null) return null;
  final row = await Supabase.instance.client
      .from('seller_applications')
      .select('id, business_name, seller_type, status, rejection_reason, terms_version, created_at')
      .eq('user_id', user.id)
      .order('created_at', ascending: false)
      .limit(1)
      .maybeSingle();
  return row == null ? null : Map<String, dynamic>.from(row);
}, retry: (_, __) => null);

/// Seller verification application.
///
/// A seller becomes verified by applying here: the COA team reviews it and
/// `profiles.seller_verified` is set on approval (which is what
/// `verified_seller_ids()` and the VERIFIED SELLER badge read).
class SellerApplicationScreen extends ConsumerStatefulWidget {
  const SellerApplicationScreen({super.key});

  @override
  ConsumerState<SellerApplicationScreen> createState() => _SellerApplicationScreenState();
}

class _SellerApplicationScreenState extends ConsumerState<SellerApplicationScreen> {
  final _formKey = GlobalKey<FormState>();
  final _businessC = TextEditingController();
  final _phoneC = TextEditingController();
  final _momoC = TextEditingController();
  final _notesC = TextEditingController();
  String _sellerType = 'individual';
  String _network = 'mtn';
  bool _accepted = false;
  int? _termsVersion;
  bool _submitting = false;

  @override
  void dispose() {
    _businessC.dispose();
    _phoneC.dispose();
    _momoC.dispose();
    _notesC.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    if (!_accepted) {
      showAppSnackBar(context, 'Please accept the seller terms first.', status: AppStatus.warning);
      return;
    }
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) {
      showAppSnackBar(context, 'Sign in to apply.', status: AppStatus.warning);
      return;
    }
    setState(() => _submitting = true);
    try {
      final tenantId = ref.read(currentTenantProvider)?.id;
      await Supabase.instance.client.from('seller_applications').insert({
        'user_id': user.id,
        'tenant_id': tenantId != null && tenantId.contains('-') ? tenantId : null,
        'business_name': _businessC.text.trim(),
        'seller_type': _sellerType,
        'phone': _phoneC.text.trim(),
        'payout_momo_number': _momoC.text.trim(),
        'payout_network': _network,
        'notes': _notesC.text.trim(),
        'terms_version': _termsVersion,
        'terms_accepted_at': DateTime.now().toUtc().toIso8601String(),
      });
      ref.invalidate(mySellerApplicationProvider);
      if (mounted) {
        showAppSnackBar(context, 'Application submitted. The COA team will review it.',
            status: AppStatus.success);
      }
    } catch (e) {
      final msg = e.toString();
      if (mounted) {
        showAppSnackBar(
          context,
          msg.contains('23505') || msg.contains('duplicate')
              ? 'You already have an application under review.'
              : 'Could not submit: $msg',
          status: AppStatus.error,
        );
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final existing = ref.watch(mySellerApplicationProvider);
    return Scaffold(
      appBar: AppBar(title: const Text('Apply as Seller', style: TextStyle(fontWeight: FontWeight.bold))),
      body: existing.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (e, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text('Could not load your application status.\n$e',
                textAlign: TextAlign.center, style: const TextStyle(color: Colors.grey)),
          ),
        ),
        data: (app) {
          final status = (app?['status'] ?? '').toString();
          if (app != null && (status == 'pending' || status == 'approved')) {
            return _statusView(app);
          }
          return _buildForm();
        },
      ),
    );
  }

  Widget _statusView(Map<String, dynamic> app) {
    final approved = app['status'] == 'approved';
    final color = approved ? Colors.green : Colors.amber;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(approved ? LucideIcons.badgeCheck : LucideIcons.clock, size: 72, color: color),
            const SizedBox(height: 20),
            Text(
              approved ? 'You are a verified seller' : 'Application under review',
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 10),
            Text(
              approved
                  ? 'Your listings now show the verified seller badge.'
                  : 'The COA team is reviewing "${app['business_name']}". You will be notified when it is done.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.grey.shade600),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildForm() {
    final theme = Theme.of(context);
    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Form(
        key: _formKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: theme.primaryColor,
                borderRadius: BorderRadius.circular(20),
              ),
              child: const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(LucideIcons.store, color: Colors.white, size: 30),
                  SizedBox(height: 10),
                  Text('Become a Verified Seller',
                      style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 20)),
                  SizedBox(height: 4),
                  Text('Sell with a verified badge and get paid to your own number.',
                      style: TextStyle(color: Colors.white70, fontSize: 12)),
                ],
              ),
            ),
            const SizedBox(height: 22),
            TextFormField(
              controller: _businessC,
              textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(
                labelText: 'Business / shop name *',
                prefixIcon: Icon(LucideIcons.store, size: 18),
                border: OutlineInputBorder(),
              ),
              validator: (v) => (v ?? '').trim().length < 2 ? 'Required' : null,
            ),
            const SizedBox(height: 14),
            const Text('I am selling as', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                for (final t in const ['individual', 'bookshop'])
                  ChoiceChip(
                    label: Text(t == 'individual' ? 'An individual' : 'A bookshop'),
                    selected: _sellerType == t,
                    onSelected: (_) => setState(() => _sellerType = t),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            TextFormField(
              controller: _phoneC,
              keyboardType: TextInputType.phone,
              decoration: const InputDecoration(
                labelText: 'Contact phone *',
                prefixIcon: Icon(LucideIcons.phone, size: 18),
                border: OutlineInputBorder(),
              ),
              validator: (v) =>
                  (v ?? '').replaceAll(RegExp(r'\D'), '').length < 10 ? 'Min 10 digits' : null,
            ),
            const SizedBox(height: 14),
            TextFormField(
              controller: _momoC,
              keyboardType: TextInputType.phone,
              decoration: const InputDecoration(
                labelText: 'Your payout mobile-money number *',
                helperText: 'Your money is paid here - never to the church or COA account.',
                prefixIcon: Icon(LucideIcons.smartphone, size: 18),
                border: OutlineInputBorder(),
              ),
              validator: (v) => MomoPhoneInputWidget.validateZambianPhone(v),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                for (final n in const ['mtn', 'airtel', 'zamtel'])
                  ChoiceChip(
                    label: Text(n.toUpperCase()),
                    selected: _network == n,
                    onSelected: (_) => setState(() => _network = n),
                  ),
              ],
            ),
            const SizedBox(height: 14),
            TextFormField(
              controller: _notesC,
              maxLines: 3,
              decoration: const InputDecoration(
                labelText: 'What do you sell? (optional)',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 18),
            TermsAcceptance(
              termsKey: 'seller',
              accepted: _accepted,
              activeColor: theme.primaryColor,
              onChanged: (accepted, version) => setState(() {
                _accepted = accepted;
                _termsVersion = version;
              }),
            ),
            const SizedBox(height: 18),
            SizedBox(
              width: double.infinity,
              height: 50,
              child: ElevatedButton.icon(
                onPressed: _submitting ? null : _submit,
                icon: const Icon(LucideIcons.send, size: 18),
                label: Text(_submitting ? 'Submitting…' : 'Submit Application'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
