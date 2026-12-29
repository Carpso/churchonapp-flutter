import 'package:flutter/material.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:permission_handler/permission_handler.dart';

/// Dialog requesting notification permissions, shown on first launch.
Future<bool> showNotificationPermissionDialog(BuildContext context) async {
  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Theme.of(context).primaryColor.withValues(alpha: 0.1),
              shape: BoxShape.circle,
            ),
            child: Icon(
              LucideIcons.bellRing,
              color: Theme.of(context).primaryColor,
              size: 36,
            ),
          ),
          const SizedBox(height: 20),
          Text(
            'Stay Connected',
            style: Theme.of(context).textTheme.titleLarge?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
          ),
          const SizedBox(height: 8),
          Text(
            'Get notified about prayer requests, events, announcements, '
            'and messages from your church community.',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6),
                ),
          ),
          const SizedBox(height: 24),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(false),
          child: const Text('Not Now'),
        ),
        FilledButton.icon(
          onPressed: () => Navigator.of(ctx).pop(true),
          icon: const Icon(Icons.notifications_active, size: 18),
          label: const Text('Enable Notifications'),
        ),
      ],
    ),
  );
  return result ?? false;
}

/// Shows the in-app "Stay Connected" disclosure if a notification
/// permission request would be triggered, and returns whether the
/// runtime permission request may proceed.
///
/// Google Play "Prominent Disclosure and Consent": the in-app
/// disclosure must appear before any notification permission request.
Future<bool> ensureNotificationPermissionConsent(BuildContext context) async {
  PermissionStatus status;
  try {
    status = await Permission.notification.status;
  } catch (_) {
    // Fail open: preserve the previous behaviour if the status
    // cannot be read.
    return true;
  }
  if (status.isGranted || status.isPermanentlyDenied) {
    return true;
  }
  if (!context.mounted) return false;
  return showNotificationPermissionDialog(context);
}
