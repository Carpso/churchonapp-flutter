import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:church_on_app/core/services/supabase_service.dart';
import 'package:church_on_app/core/services/sms_service.dart';
import 'package:church_on_app/core/providers/profile_provider.dart';

class TitheAutomationService {
  final SupabaseClient _client;
  final Ref _ref;

  TitheAutomationService(this._client, this._ref);

  /// Scans for members who haven't tithed in the current month and sends a gentle reminder.
  Future<void> sendMonthlyReminders() async {
    final now = DateTime.now();
    final currentPeriod = "${_getMonthName(now.month)} ${now.year}";

    // Tenant-scoped: only remind the calling admin's own congregation.
    final tenantId = _ref.read(profileProvider).value?.tenantId;

    // 1. Get all members with phone numbers (scoped to tenant when available)
    var query = _client
        .from('profiles')
        .select('id, full_name, phone_number')
        .not('phone_number', 'is', null);
    if (tenantId != null && tenantId.isNotEmpty) {
      query = query.eq('tenant_id', tenantId);
    }
    final profiles = await query;

    final smsService = _ref.read(smsServiceProvider);
    final reminderIds = <String>[];

    for (var profile in profiles) {
      final userId = profile['id'];
      
      // 2. Check if they have a record for this period
      final existing = await _client
          .from('tithe_records')
          .select('id')
          .eq('user_id', userId)
          .eq('period', currentPeriod)
          .maybeSingle();

      if (existing == null) {
        // 3. Send gentle reminder with a link to the giving/paywall page
        final name = profile['full_name'];
        final phone = profile['phone_number'];
        final message = "Peace be with you $name. As we conclude $currentPeriod, this is a gentle reminder to honor your Tithe. Give in seconds on Church On App: https://churchonapp.carpsosolutions.store/giving . God bless your faithfulness!";
        
        await smsService.sendLogisticsAlert(phoneNumber: phone, message: message);
        
        // Log the reminder in notifications too
        await _client.from('notifications').insert({
          'user_id': userId,
          'title': 'Stewardship Reminder',
          'body': 'A gentle reminder to honor your tithing for $currentPeriod.',
          'is_read': false,
        });
        reminderIds.add(userId.toString());
      }
    }

    // Also PUSH the reminder to those members' phones (one batched call — the
    // per-caller rate limit applies per invocation, so a single call with many
    // userIds works). Previously this was in-app + SMS only.
    if (reminderIds.isNotEmpty) {
      try {
        await _client.functions.invoke('push-notifications', body: {
          'userIds': reminderIds,
          'title': 'Stewardship Reminder',
          'body': 'A gentle reminder to honor your tithing for $currentPeriod.',
          'data': {
            'type': 'tithe_reminder',
            'channel_id': 'coa_payments',
          },
        });
      } catch (e) {
        debugPrint('Tithe reminder push failed (non-fatal): $e');
      }
    }
  }

  String _getMonthName(int month) {
    const months = [
      "Jan", "Feb", "Mar", "Apr", "May", "Jun", 
      "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"
    ];
    return months[month - 1];
  }
}

final titheAutomationServiceProvider = Provider((ref) {
  final client = ref.watch(supabaseServiceProvider).client;
  return TitheAutomationService(client, ref);
});

