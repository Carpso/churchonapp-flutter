import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:church_on_app/core/widgets/qr_code_with_logo.dart';
import 'package:church_on_app/core/widgets/premium_toast.dart';
import 'package:church_on_app/core/widgets/premium_confirmation_sheet.dart';
import 'package:church_on_app/core/services/code_generator_service.dart';
import 'package:church_on_app/features/finance/data/finance_service.dart';
import 'package:church_on_app/core/services/tenant_service.dart';
import 'package:church_on_app/features/finance/presentation/lipila_payment_gateway.dart';

class QrPaymentScreen extends ConsumerStatefulWidget {
  final double amount;
  final String description;
  final String recipient;

  const QrPaymentScreen({
    super.key,
    required this.amount,
    required this.description,
    required this.recipient,
  });

  @override
  ConsumerState<QrPaymentScreen> createState() => _QrPaymentScreenState();
}

class _QrPaymentScreenState extends ConsumerState<QrPaymentScreen> {
  late final Future<String> _refCodeFuture;

  @override
  void initState() {
    super.initState();
    _refCodeFuture = ref.read(codeGeneratorProvider).generatePaymentRef();
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<String>(
      future: _refCodeFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Scaffold(
            backgroundColor: Color(0xFF0F172A),
            body: Center(child: CircularProgressIndicator(color: Colors.amber)),
          );
        }
        if (snapshot.hasError || !snapshot.hasData) {
          return Scaffold(
            backgroundColor: const Color(0xFF0F172A),
            body: Center(child: Text("Error: ${snapshot.error ?? 'Could not generate payment reference'}", style: const TextStyle(color: Colors.red))),
          );
        }
        final refCode = snapshot.data!;
        final qrData = 'churchonapp://pay?ref=$refCode&amount=${widget.amount.toStringAsFixed(2)}&recipient=${Uri.encodeComponent(widget.recipient)}';

        return Scaffold(
          backgroundColor: const Color(0xFF0F172A),
          appBar: AppBar(
            backgroundColor: Colors.transparent,
            elevation: 0,
            title: const Text("PAY", style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
            leading: IconButton(
              icon: const Icon(LucideIcons.arrowLeft, color: Colors.white),
              onPressed: () => Navigator.pop(context),
            ),
          ),
          body: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(30),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _buildQrCard(context, qrData, refCode),
                  const SizedBox(height: 40),
                  _buildPaymentDetails(),
                  const SizedBox(height: 50),
                  _buildActionButtons(context, ref, refCode),
                  const SizedBox(height: 20),
                  const Text(
                    "Scan this QR at any Hub or with your Banking App to settle the transaction via our sovereign ledger.",
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Colors.white38, fontSize: 11),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildQrCard(BuildContext context, String qrData, String refCode) {
    return Container(
      padding: const EdgeInsets.all(30),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(40),
        boxShadow: [
          BoxShadow(color: Theme.of(context).primaryColor.withValues(alpha: 0.3), blurRadius: 40, spreadRadius: 10),
        ],
      ),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(LucideIcons.landmark, color: Theme.of(context).primaryColor, size: 20),
              const SizedBox(width: 10),
              Text(
                "VERIFIED HUB PAYMENT",
                style: TextStyle(color: Theme.of(context).primaryColor, fontWeight: FontWeight.w900, fontSize: 11, letterSpacing: 1.5),
              ),
            ],
          ),
          const SizedBox(height: 30),
          QrCodeWithLogo(
            data: qrData,
            size: 220,
            logoSize: 44,
          ),
          const SizedBox(height: 30),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 8),
            decoration: BoxDecoration(color: Colors.grey.shade100, borderRadius: BorderRadius.circular(10)),
            child: Text(
              "REF: $refCode",
              style: const TextStyle(color: Colors.grey, fontWeight: FontWeight.bold, fontSize: 11),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPaymentDetails() {
    return Column(
      children: [
        Text(
          "K ${widget.amount.toStringAsFixed(2)}",
          style: const TextStyle(color: Colors.white, fontSize: 42, fontWeight: FontWeight.w900),
        ),
        const SizedBox(height: 8),
        Text(
          widget.description.toUpperCase(),
          style: const TextStyle(color: Colors.amber, fontWeight: FontWeight.bold, fontSize: 12, letterSpacing: 1.2),
        ),
        const SizedBox(height: 20),
        Text(
          "Recipient: ${widget.recipient}",
          style: const TextStyle(color: Colors.white70, fontSize: 14),
        ),
      ],
    );
  }

  Widget _buildActionButtons(BuildContext context, WidgetRef ref, String refCode) {
    return Column(
      children: [
        ElevatedButton(
          onPressed: () async {
            final tenant = ref.read(currentTenantProvider);
            // REAL payment flow: run the Lipila gateway against the QR's own
            // reference so a coa_payments anchor is created server-side. The
            // old flow wrote a transactions row directly — money was never
            // actually collected.
            final result = await showModalBottomSheet<String>(
              context: context,
              isScrollControlled: true,
              backgroundColor: Colors.transparent,
              builder: (ctx) => LipilaPaymentGateway(
                amount: widget.amount,
                description: widget.description,
                category: 'giving',
                reference: refCode,
                recipientName: widget.recipient,
                paymentReason: widget.description,
                onComplete: (success, txId) {
                  Navigator.pop(ctx, success && txId != null ? txId : null);
                },
              ),
            );
            if (result == null || !context.mounted) return; // cancelled
            try {
              await ref.read(financeServiceProvider).logTransaction(
                widget.amount,
                'qr_payment',
                result,
                tenantId: tenant?.id,
                recipientName: widget.recipient,
              );
              if (context.mounted) {
                PremiumConfirmationSheet.show(
                  context: context,
                  title: "Payment Recorded!",
                  message: "Your payment of K${widget.amount.toStringAsFixed(2)} to ${widget.recipient} has been received.",
                  referenceId: result,
                  type: ConfirmationType.success,
                  primaryLabel: "DONE",
                  onPrimary: () => Navigator.pop(context),
                );
              }
            } catch (e) {
              if (context.mounted) {
                PremiumToast.showError(context, "Payment recorded but history write failed: ${e.toString().replaceFirst("Exception: ", "")}");
              }
            }
          },
          style: ElevatedButton.styleFrom(
            backgroundColor: Colors.amber,
            foregroundColor: Colors.black,
            minimumSize: const Size(double.infinity, 60),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          ),
          child: const Text("PAY NOW", style: TextStyle(fontWeight: FontWeight.bold)),
        ),
        const SizedBox(height: 15),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text("CANCEL TRANSACTION", style: TextStyle(color: Colors.white38, fontWeight: FontWeight.bold)),
        ),
      ],
    );
  }
}
