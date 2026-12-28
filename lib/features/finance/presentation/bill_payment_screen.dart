import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import 'package:church_on_app/core/config/remote_config.dart';
import 'package:church_on_app/core/services/tenant_service.dart';
import 'package:church_on_app/core/utils/money.dart';
import 'lipila_payment_gateway.dart';

/// Billers available in the Bills flow (Give tab → Bills). Amounts are paid
/// through the existing Lenco collection gateway (category `bill_payment`,
/// platform income server-side) — no separate bill-payment rails exist, so
/// this records the purchase against the confirmed payment.
class _Biller {
  final String name;
  final IconData icon;
  final String accountLabel;
  const _Biller(this.name, this.icon, this.accountLabel);
}

const _billers = [
  _Biller('ZESCO Electricity', LucideIcons.zap, 'Meter / account number'),
  _Biller('Water Utility', LucideIcons.droplets, 'Account number'),
  _Biller('MTN Airtime', LucideIcons.smartphone, 'Phone number to top up'),
  _Biller('Airtel Airtime', LucideIcons.smartphone, 'Phone number to top up'),
  _Biller('Zamtel Airtime', LucideIcons.smartphone, 'Phone number to top up'),
  _Biller('DSTV', LucideIcons.tv, 'Smartcard / account number'),
  _Biller('GOtv', LucideIcons.tv, 'Smartcard / account number'),
];

class BillPaymentScreen extends ConsumerStatefulWidget {
  const BillPaymentScreen({super.key});

  @override
  ConsumerState<BillPaymentScreen> createState() => _BillPaymentScreenState();
}

class _BillPaymentScreenState extends ConsumerState<BillPaymentScreen> {
  _Biller _biller = _billers.first;
  final _accountCtrl = TextEditingController();
  final _amountCtrl = TextEditingController();
  bool _paying = false;
  List<Map<String, dynamic>> _history = [];
  bool _historyLoaded = false;

  @override
  void initState() {
    super.initState();
    _loadHistory();
  }

  @override
  void dispose() {
    _accountCtrl.dispose();
    _amountCtrl.dispose();
    super.dispose();
  }

  User? get _user =>
      Supabase.instance.client.auth.currentUser ??
      Supabase.instance.client.auth.currentSession?.user;

  Future<void> _loadHistory() async {
    final user = _user;
    if (user == null) return;
    try {
      final rows = await Supabase.instance.client
          .from('bill_payments')
          .select('id, biller, account_number, amount, status, created_at')
          .eq('user_id', user.id)
          .order('created_at', ascending: false)
          .limit(10);
      if (mounted) {
        setState(() {
          _history = List<Map<String, dynamic>>.from(rows as List);
          _historyLoaded = true;
        });
      }
    } catch (e) {
      debugPrint('Bill history load failed (non-fatal): $e');
      if (mounted) setState(() => _historyLoaded = true);
    }
  }

  Future<void> _pay() async {
    final account = _accountCtrl.text.trim();
    final amount = double.tryParse(_amountCtrl.text.trim());
    if (account.length < 4) {
      _toast('Enter a valid ${_biller.accountLabel.toLowerCase()}.');
      return;
    }
    if (amount == null || amount <= 0) {
      _toast('Enter an amount greater than K0.');
      return;
    }
    final user = _user;
    if (user == null) {
      _toast('Please sign in to pay a bill.');
      return;
    }
    final reference =
        'BILL-${DateTime.now().year}${const Uuid().v4().substring(0, 8).toUpperCase()}';
    setState(() => _paying = true);
    try {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        builder: (sheetCtx) => LipilaPaymentGateway(
          amount: amount,
          description: 'Bill payment — ${_biller.name}',
          category: 'bill_payment',
          reference: reference,
          recipientName: _biller.name,
          paymentReason: 'Bill payment',
          onComplete: (success, txId) async {
            Navigator.pop(sheetCtx);
            if (!success) {
              if (mounted) _toast('Bill payment was not completed.');
              return;
            }
            // Record the purchase against the confirmed payment (non-blocking:
            // the coa_payments anchor already settled server-side).
            try {
              await Supabase.instance.client.from('bill_payments').insert({
                'user_id': user.id,
                'tenant_id': ref.read(currentTenantProvider)?.id,
                'biller': _biller.name,
                'account_number': account,
                'amount': amount,
                'payment_ref': txId ?? reference,
                'status': 'completed',
              });
            } catch (e) {
              debugPrint('Bill record insert failed (non-fatal): $e');
            }
            if (mounted) {
              _toast('Bill payment successful.');
              _loadHistory();
            }
          },
        ),
      );
    } finally {
      if (mounted) setState(() => _paying = false);
    }
  }

  void _toast(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    final enabled =
        widgetRemoteConfig(ref).getBool('bill_payment_enabled', false);
    return Scaffold(
      appBar: AppBar(title: const Text('Pay Bills')),
      body: !enabled
          ? const Center(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: Text(
                  'Bill payment is not available yet. Please check back soon.',
                  textAlign: TextAlign.center,
                ),
              ),
            )
          : ListView(
              padding: const EdgeInsets.all(20),
              children: [
                const Text('Choose a biller',
                    style:
                        TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final b in _billers)
                      ChoiceChip(
                        avatar: Icon(b.icon, size: 16),
                        label: Text(b.name),
                        selected: _biller == b,
                        onSelected: (_) => setState(() => _biller = b),
                      ),
                  ],
                ),
                const SizedBox(height: 20),
                TextField(
                  controller: _accountCtrl,
                  decoration: InputDecoration(
                    labelText: _biller.accountLabel,
                    border: const OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _amountCtrl,
                  keyboardType:
                      const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(
                    labelText: 'Amount (K)',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: _paying ? null : _pay,
                  icon: const Icon(LucideIcons.receipt),
                  label: Text(_paying ? 'Processing…' : 'Pay bill'),
                ),
                const SizedBox(height: 24),
                const Text('Recent bills',
                    style:
                        TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                const SizedBox(height: 8),
                if (!_historyLoaded)
                  const Center(child: CircularProgressIndicator())
                else if (_history.isEmpty)
                  const Text('No bills paid yet.',
                      style: TextStyle(color: Colors.grey))
                else
                  for (final h in _history)
                    ListTile(
                      leading: const Icon(LucideIcons.receipt),
                      title: Text('${h['biller'] ?? ''}'),
                      subtitle: Text(
                          '${h['account_number'] ?? ''} • ${DateTime.tryParse('${h['created_at'] ?? ''}')?.toLocal().toString().split('.').first ?? ''}'),
                      trailing: Text(formatKwacha(
                          (h['amount'] as num?)?.toDouble() ?? 0)),
                    ),
              ],
            ),
    );
  }
}
