import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:church_on_app/core/config/env.dart';
import 'package:church_on_app/core/config/remote_config.dart';
import 'package:church_on_app/core/services/platform_settings_service.dart';
import 'package:church_on_app/core/services/tenant_service.dart';
import 'package:church_on_app/core/widgets/premium_toast.dart';
import 'package:church_on_app/features/finance/presentation/lipila_payment_gateway.dart';
import 'package:church_on_app/features/modules/events/data/meeting_service.dart';

class MeetingSubscriptionSheet extends ConsumerStatefulWidget {
  final Future<bool> Function(String planType, double amountZmw, String? paymentRef) onSubscribe;
  const MeetingSubscriptionSheet({super.key, required this.onSubscribe});

  @override
  ConsumerState<MeetingSubscriptionSheet> createState() => _MeetingSubscriptionSheetState();
}

class _MeetingSubscriptionSheetState extends ConsumerState<MeetingSubscriptionSheet> {
  String _selectedPlan = 'monthly';
  bool _isProcessing = false;

  /// Reference of a payment we already started but could not confirm yet.
  ///
  /// The gateway webhook can land a few seconds after the PIN prompt returns, so
  /// activation legitimately fails the first time. Without this the sheet just
  /// stayed open with no feedback and the user had no way to claim the payment
  /// they had already made.
  String? _pendingRef;
  double _pendingAmount = 0;
  String _pendingPlan = 'monthly';
  String? _pendingError;

  // Live prices from platform_settings (server uses the same keys).
  double get _amount => _selectedPlan == 'yearly'
      ? widgetRemoteConfig(ref).getDouble('meeting_pro_yearly_kwacha',
          widgetRemoteConfig(ref).getDouble('meeting_yearly_price', 1500))
      : widgetRemoteConfig(ref).getDouble('meeting_pro_monthly_kwacha',
          widgetRemoteConfig(ref).getDouble('meeting_monthly_price', 150));
  double get _monthlyRate => _selectedPlan == 'yearly'
      ? (_amount / 12).floorToDouble()
      : _amount;
  String get _planLabel => _selectedPlan == 'yearly' ? 'Yearly' : 'Monthly';

  /// Server-verified flow: the server re-derives the price and pre-creates the
  /// pending `coa_payments` anchor; we pay against THAT reference. The client
  /// never declares a price or activates itself.
  Future<void> _payWithMobileMoney() async {
    final tenant = ref.read(currentTenantProvider);
    if (tenant == null) {
      PremiumToast.showError(context, 'Select a church first.');
      return;
    }
    setState(() {
      _isProcessing = true;
      _pendingError = null;
    });
    try {
      final req = await ref
          .read(meetingServiceProvider)
          .requestSubscription(tenantId: tenant.id, plan: _selectedPlan);
      if (!mounted) return;

      // The server (not this client) decides the amount. Remember it so the
      // "verify payment" path reports the same reference and price even if the
      // user changes the selected plan afterwards.
      _pendingRef = req.paymentRef;
      _pendingAmount = req.amountKwacha;
      _pendingPlan = req.plan;

      final settings = ref.read(platformSettingsProvider).value;
      final momoName = (settings?.coaMoMoName.isNotEmpty ?? false)
          ? settings!.coaMoMoName
          : Env.coaMoMoName;
      final momoNumber = (settings?.coaMoMoNumber.isNotEmpty ?? false)
          ? settings!.coaMoMoNumber
          : Env.coaMoMoNumber;

      await showModalBottomSheet(
        context: context,
        isScrollControlled: true,
        backgroundColor: Colors.transparent,
        builder: (ctx) => LipilaPaymentGateway(
          amount: req.amountKwacha,
          reference: req.paymentRef,
          category: 'meeting_subscription',
          description: 'Pro Meeting Suite - $_planLabel',
          paymentReason: 'Pro Meeting Suite',
          recipientName: momoName,
          recipientAccount: momoNumber,
          onComplete: (success, transactionId) async {
            if (!success) return;
            await _confirmPending();
          },
        ),
      );
    } catch (e) {
      if (mounted) PremiumToast.showError(context, '$e');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  /// Activates the payment we already started. Safe to call again: the server
  /// activation is idempotent and only succeeds against a CONFIRMED payment.
  Future<void> _confirmPending() async {
    final ref0 = _pendingRef;
    if (ref0 == null) return;
    if (mounted) setState(() => _isProcessing = true);
    var ok = false;
    try {
      ok = await widget.onSubscribe(_pendingPlan, _pendingAmount, ref0);
    } catch (e) {
      if (mounted) setState(() => _pendingError = '$e');
    }
    if (!mounted) return;
    setState(() {
      _isProcessing = false;
      _pendingError = ok
          ? null
          : 'Payment not confirmed yet. Mobile money confirmations usually '
              'arrive within a minute — tap VERIFY PAYMENT again.';
    });
    if (ok) {
      _pendingRef = null;
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        color: Color(0xFF0F172A),
        borderRadius: BorderRadius.vertical(top: Radius.circular(30)),
      ),
      padding: const EdgeInsets.all(25),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(width: 40, height: 4, decoration: BoxDecoration(color: Colors.white24, borderRadius: BorderRadius.circular(2))),
          const SizedBox(height: 20),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text("Pro Meeting Suite", style: TextStyle(color: Colors.white, fontSize: 22, fontWeight: FontWeight.bold)),
              IconButton(icon: const Icon(LucideIcons.x, color: Colors.white54), onPressed: () => Navigator.pop(context)),
            ],
          ),
          const SizedBox(height: 8),
          Text("Unlock encrypted video meetings, live minutes, voting & more.", style: TextStyle(color: Colors.white.withValues(alpha: 0.6), fontSize: 13)),
          const SizedBox(height: 25),

          Row(
            children: [
              Expanded(child: _buildPlanCard("monthly", "Monthly", "K${_monthlyRate.toStringAsFixed(0)}", "K${_monthlyRate.toStringAsFixed(0)}/month", "Billed monthly")),
              const SizedBox(width: 12),
              Expanded(child: _buildPlanCard("yearly", "Yearly", "K${_amount.toStringAsFixed(0)}", "K${_monthlyRate.toStringAsFixed(0)}/month", "Save 17%")),
            ],
          ),

          const SizedBox(height: 25),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.white.withValues(alpha: 0.05),
              borderRadius: BorderRadius.circular(16),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text("Premium Features", style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 14)),
                const SizedBox(height: 12),
                _featureRow(LucideIcons.video, "Encrypted HD Video Calls"),
                _featureRow(LucideIcons.messageSquare, "Live Meeting Minutes & Notes"),
                _featureRow(LucideIcons.barChart3, "Real-time Voting & Polls"),
                // Keep in step with meeting_entitlement(): Pro returns
                // max_participants = 100. It previously advertised 10, so a
                // paying host was promised a tenth of what they actually got.
                _featureRow(LucideIcons.users, "Up to 100 Participants"),
                _featureRow(LucideIcons.fileText, "Meeting Records & History"),
              ],
            ),
          ),

          const SizedBox(height: 25),
          if (_pendingError != null) ...[
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: Colors.orange.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: Colors.orange.withValues(alpha: 0.4)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(LucideIcons.alertTriangle,
                      color: Colors.orange, size: 16),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _pendingError!,
                      style: const TextStyle(color: Colors.white70, fontSize: 12),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
          ],
          if (_isProcessing)
            const Center(child: CircularProgressIndicator(color: Colors.amber))
          else ...[
            if (_pendingRef != null)
              OutlinedButton.icon(
                onPressed: _confirmPending,
                icon: const Icon(LucideIcons.refreshCw, color: Colors.amber),
                label: const Text("VERIFY PAYMENT",
                    style: TextStyle(color: Colors.amber, fontWeight: FontWeight.bold)),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(double.infinity, 52),
                  side: const BorderSide(color: Colors.amber),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16)),
                ),
              ),
            if (_pendingRef != null) const SizedBox(height: 10),
            ElevatedButton.icon(
              onPressed: _payWithMobileMoney,
              icon: const Icon(LucideIcons.smartphone, color: Colors.black),
              label: Text(
                  _pendingRef != null
                      ? "Pay again with Mobile Money"
                      : "Pay K${_amount.toStringAsFixed(0)} with Mobile Money",
                  style: const TextStyle(fontWeight: FontWeight.bold)),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.amber,
                foregroundColor: Colors.black,
                minimumSize: const Size(double.infinity, 56),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              ),
            ),
          ],
          const SizedBox(height: 16),
        ],
      ),
    );
  }

  Widget _buildPlanCard(String type, String label, String price, String subtitle, String badge) {
    final selected = _selectedPlan == type;
    return GestureDetector(
      onTap: () => setState(() => _selectedPlan = type),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 200),
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: selected ? Colors.amber.withValues(alpha: 0.15) : Colors.white.withValues(alpha: 0.05),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: selected ? Colors.amber : Colors.white12, width: selected ? 2 : 1),
        ),
        child: Column(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: selected ? Colors.amber : Colors.white12,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Text(badge, style: TextStyle(color: selected ? Colors.black : Colors.white54, fontSize: 11, fontWeight: FontWeight.bold)),
            ),
            const SizedBox(height: 12),
            Text(price, style: TextStyle(color: selected ? Colors.amber : Colors.white, fontSize: 28, fontWeight: FontWeight.w900)),
            const SizedBox(height: 4),
            Text(subtitle, style: TextStyle(color: Colors.white.withValues(alpha: 0.6), fontSize: 12)),
            const SizedBox(height: 8),
            Text(label, style: TextStyle(color: selected ? Colors.amber : Colors.white54, fontSize: 11, fontWeight: FontWeight.bold)),
          ],
        ),
      ),
    );
  }

  Widget _featureRow(IconData icon, String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        children: [
          Icon(icon, color: Colors.amber, size: 16),
          const SizedBox(width: 10),
          Text(text, style: TextStyle(color: Colors.white.withValues(alpha: 0.8), fontSize: 13)),
        ],
      ),
    );
  }
}
