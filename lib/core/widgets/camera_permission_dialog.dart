import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';

/// In-app Prominent Disclosure + Consent for camera access (Google Play
/// User Data policy). Mirrors [LocationPermissionHelper]: the dialog is
/// non-dismissible and requires an explicit "AGREE & ACCEPT" tap before
/// any camera permission request is made.
///
/// [purpose] describes what the camera is used for, e.g.
/// "take your selfie for KYC verification".
Future<bool> showCameraPermissionDisclosure(
  BuildContext context, {
  required String purpose,
}) async {
  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => PopScope(
      canPop: false,
      child: AlertDialog(
        backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(24)),
        contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 20),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: const Color(0xFFD4820A).withValues(alpha: 0.1),
                shape: BoxShape.circle,
              ),
              child: const Icon(LucideIcons.camera, color: Color(0xFFD4820A), size: 24),
            ),
            const SizedBox(width: 12),
            const Expanded(
              child: Text(
                "Camera Access",
                style: TextStyle(
                  color: Color(0xFF2C1A04),
                  fontWeight: FontWeight.bold,
                  fontSize: 18,
                  letterSpacing: 0.2,
                ),
              ),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                "Church On App needs camera access to enable this feature.",
                style: TextStyle(color: Color(0xFF2C1A04), fontWeight: FontWeight.bold, fontSize: 13, height: 1.45),
              ),
              const SizedBox(height: 8),
              Text(
                "The camera is used only for $purpose.",
                style: TextStyle(color: Colors.grey.shade700, fontSize: 12, height: 1.4),
              ),
              const SizedBox(height: 16),
              const Text(
                "Data Privacy Commitment:",
                style: TextStyle(
                  color: Color(0xFF2C1A04),
                  fontWeight: FontWeight.bold,
                  fontSize: 12,
                  letterSpacing: 0.5,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                "Camera access is used only for $purpose and is never used for anything else.",
                style: TextStyle(color: Colors.grey.shade600, fontSize: 11.5, height: 1.45),
              ),
              const SizedBox(height: 20),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(
              "DECLINE",
              style: TextStyle(color: Colors.grey.shade600, fontWeight: FontWeight.bold, fontSize: 12),
            ),
          ),
          const SizedBox(width: 8),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFFD4820A),
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
              elevation: 0,
            ),
            child: const Text(
              "AGREE & ACCEPT",
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
            ),
          ),
        ],
      ),
    ),
  );
  return result ?? false;
}
