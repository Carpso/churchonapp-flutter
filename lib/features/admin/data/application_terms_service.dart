import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

/// One editable terms document (`writer`, `seller`, `driver`).
class ApplicationTerms {
  final String key;
  final String title;
  final String body;
  final int version;
  final bool isRequired;

  const ApplicationTerms({
    required this.key,
    required this.title,
    required this.body,
    required this.version,
    required this.isRequired,
  });

  factory ApplicationTerms.fromMap(Map<String, dynamic> m) => ApplicationTerms(
        key: (m['key'] ?? '').toString(),
        title: (m['title'] ?? 'Terms').toString(),
        body: (m['body'] ?? '').toString(),
        version: (m['version'] as num?)?.toInt() ?? 1,
        isRequired: m['is_required'] != false,
      );
}

/// Reads the application terms and lets the COA team edit them.
///
/// The terms used to be a hardcoded sentence in each form, which the owner
/// could not change without a new app release.
class ApplicationTermsService {
  final SupabaseClient _client;
  ApplicationTermsService(this._client);

  Future<ApplicationTerms?> fetch(String key) async {
    final row = await _client
        .from('platform_terms')
        .select('key, title, body, version, is_required')
        .eq('key', key)
        .maybeSingle();
    return row == null ? null : ApplicationTerms.fromMap(row);
  }

  Future<List<ApplicationTerms>> fetchAll() async {
    final rows = await _client
        .from('platform_terms')
        .select('key, title, body, version, is_required')
        .order('key');
    return (rows as List)
        .map((r) => ApplicationTerms.fromMap(Map<String, dynamic>.from(r as Map)))
        .toList();
  }

  /// COA-only. Returns the new version number.
  Future<int> update({
    required String key,
    required String title,
    required String body,
  }) async {
    final res = await _client.rpc('update_platform_terms', params: {
      'p_key': key,
      'p_title': title,
      'p_body': body,
    });
    final map = res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
    if (map['ok'] != true) {
      throw Exception((map['reason'] ?? 'could_not_save').toString().replaceAll('_', ' '));
    }
    return (map['version'] as num?)?.toInt() ?? 1;
  }
}

final applicationTermsServiceProvider = Provider<ApplicationTermsService>(
  (ref) => ApplicationTermsService(Supabase.instance.client),
);

final applicationTermsProvider =
    FutureProvider.autoDispose.family<ApplicationTerms?, String>(
  (ref, key) => ref.watch(applicationTermsServiceProvider).fetch(key),
  retry: (_, __) => null,
);

final allApplicationTermsProvider =
    FutureProvider.autoDispose<List<ApplicationTerms>>(
  (ref) => ref.watch(applicationTermsServiceProvider).fetchAll(),
  retry: (_, __) => null,
);
