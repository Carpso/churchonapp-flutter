import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:church_on_app/core/services/supabase_service.dart';

class MinistryScheduleEntry {
  final String id;
  final String ministryName;
  final DateTime date;
  final TimeOfDay time;
  final TimeOfDay? endTime;
  final String location;
  final String leader;
  final String? notes;
  final String recurrence;

  MinistryScheduleEntry({
    required this.id,
    required this.ministryName,
    required this.date,
    required this.time,
    this.endTime,
    required this.location,
    required this.leader,
    this.notes,
    this.recurrence = 'none',
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'ministry_name': ministryName,
        'scheduled_for': date.toIso8601String().substring(0, 10),
        'start_time': _timeToString(time),
'end_time': endTime != null ? _timeToString(endTime!) : null,
        'location': location,
        'leader': leader,
        'notes': notes,
        'recurrence': recurrence,
      };

  factory MinistryScheduleEntry.fromJson(Map<String, dynamic> json) => MinistryScheduleEntry(
        id: (json['id'] ?? '').toString(),
        ministryName: (json['ministry_name'] ?? '').toString(),
        // Unguarded DateTime.parse crashed the whole month view on one bad row.
        date: DateTime.tryParse((json['scheduled_for'] ?? '').toString()) ?? DateTime.now(),
        time: _parseTime(json['start_time']),
        endTime: json['end_time'] != null ? _parseTime(json['end_time']) : null,
        location: (json['location'] ?? '').toString(),
        leader: (json['leader'] ?? '').toString(),
        notes: json['notes']?.toString(),
        recurrence: (json['recurrence'] ?? 'none').toString(),
      );
}

String _timeToString(TimeOfDay t) =>
    '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}:00';

TimeOfDay _parseTime(dynamic value, [TimeOfDay fallback = const TimeOfDay(hour: 9, minute: 0)]) {
  if (value == null) return fallback;
  if (value is int) return TimeOfDay(hour: value ~/ 60, minute: value % 60);
  final parts = value.toString().split(':');
  if (parts.length < 2) return fallback;
  final hour = int.tryParse(parts[0]) ?? fallback.hour;
  final minute = int.tryParse(parts[1]) ?? fallback.minute;
  return TimeOfDay(hour: hour.clamp(0, 23), minute: minute.clamp(0, 59));
}

class MinistryScheduleService {
  final SupabaseClient _client;
  MinistryScheduleService(this._client);

  String get _userId {
    final user = _client.auth.currentUser ?? _client.auth.currentSession?.user;
    if (user == null) {
      throw Exception('Please sign in again to save the schedule.');
    }
    return user.id;
  }

  /// Fetch all ministry schedules for the given tenant within [month] (bounded).
  ///
  /// Errors are RETHROWN: returning `[]` made a failed query look like
  /// "no schedules this month" and the screen's error/retry state was dead.
  Future<List<MinistryScheduleEntry>> fetchForMonth(String tenantId, DateTime month) async {
    final start = DateTime(month.year, month.month, 1);
    final end = DateTime(month.year, month.month + 1, 1);
    final res = await _client
        .from('ministry_schedules')
        .select()
        .eq('tenant_id', tenantId)
        .gte('scheduled_for', start.toIso8601String().substring(0, 10))
        .lt('scheduled_for', end.toIso8601String().substring(0, 10))
        .order('scheduled_for', ascending: false);
    return (res as List)
        .map((e) => MinistryScheduleEntry.fromJson(Map<String, dynamic>.from(e)))
        .toList();
  }

  Future<MinistryScheduleEntry?> create({
    required String tenantId,
    required String ministryName,
    required DateTime date,
    required TimeOfDay time,
    TimeOfDay? endTime,
    String location = '',
    String leader = '',
    String? notes,
    String recurrence = 'none',
  }) async {
    final id = const Uuid().v4();
    final payload = {
      'id': id,
      'tenant_id': tenantId,
      'ministry_name': ministryName,
      'scheduled_for': date.toIso8601String().substring(0, 10),
      'start_time': _timeToString(time),
      'end_time': endTime != null ? _timeToString(endTime) : null,
      'location': location,
      'leader': leader,
      'notes': notes,
      'recurrence': recurrence,
      'created_by': _userId,
    };
    final res = await _client.from('ministry_schedules').insert(payload).select().maybeSingle();
    return res != null ? MinistryScheduleEntry.fromJson(Map<String, dynamic>.from(res)) : null;
  }

  /// Update an entry. Returns false when no row was written (missing row or
  /// RLS denial). `clearEndTime` / `clearNotes` explicitly null those columns,
  /// since a `null` argument means "leave unchanged".
  Future<bool> update(String id, {
    String? ministryName,
    DateTime? date,
    TimeOfDay? time,
    TimeOfDay? endTime,
    bool clearEndTime = false,
    String? location,
    String? leader,
    String? notes,
    bool clearNotes = false,
    String? recurrence,
  }) async {
    final payload = <String, dynamic>{'updated_at': DateTime.now().toIso8601String()};
    if (ministryName != null) payload['ministry_name'] = ministryName;
    if (date != null) payload['scheduled_for'] = date.toIso8601String().substring(0, 10);
    if (time != null) payload['start_time'] = _timeToString(time);
    if (endTime != null) payload['end_time'] = _timeToString(endTime);
    if (clearEndTime) payload['end_time'] = null;
    if (location != null) payload['location'] = location;
    if (leader != null) payload['leader'] = leader;
    if (notes != null) payload['notes'] = notes;
    if (clearNotes) payload['notes'] = null;
    if (recurrence != null) payload['recurrence'] = recurrence;
    final rows = await _client
        .from('ministry_schedules')
        .update(payload)
        .eq('id', id)
        .select('id');
    return (rows as List).isNotEmpty;
  }

  /// Returns false when nothing was deleted (missing row or RLS denial).
  Future<bool> delete(String id) async {
    final rows = await _client
        .from('ministry_schedules')
        .delete()
        .eq('id', id)
        .select('id');
    return (rows as List).isNotEmpty;
  }
}

final ministryScheduleServiceProvider = Provider<MinistryScheduleService>((ref) {
  final client = ref.watch(supabaseServiceProvider).client;
  return MinistryScheduleService(client);
});

/// Month-scoped, tenant-scoped provider. Bounded to one month for
/// mega-church scale.
///
/// The family key is a Dart RECORD (value equality). The old `'tenant|year|month'`
/// string was split and `int.parse`d, which threw on any malformed key.
typedef MinistryMonthKey = ({String tenantId, int year, int month});

final ministryScheduleMonthProvider =
    FutureProvider.autoDispose.family<List<MinistryScheduleEntry>, MinistryMonthKey>(
        (ref, key) async {
  final service = ref.watch(ministryScheduleServiceProvider);
  return service.fetchForMonth(
    key.tenantId,
    DateTime(key.year, key.month, 1),
  );
});

/// Convenience key builder.
MinistryMonthKey ministryMonthKey(String tenantId, DateTime month) =>
    (tenantId: tenantId, year: month.year, month: month.month);
