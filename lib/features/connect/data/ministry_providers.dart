import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:church_on_app/core/providers/profile_provider.dart';
import 'package:church_on_app/core/services/tenant_service.dart';

/// Shared ministry providers.
///
/// These used to be declared TWICE (in `ministries_screen.dart` and in
/// `ministry_management_screen.dart`) with slightly different behaviour: the
/// admin copy called `.order()` on a realtime `.stream()` (a refresh-loop
/// bug) while the member copy sorted client-side. One definition now, imported
/// by both screens.

final ministriesStreamProvider = StreamProvider<List<Map<String, dynamic>>>((
  ref,
) {
  final tenant = ref.watch(currentTenantProvider);
  if (tenant == null) return const Stream.empty();
  final client = Supabase.instance.client;
  return client
      .from('ministries')
      .stream(primaryKey: ['id'])
      .eq('tenant_id', tenant.id)
      .map((data) {
        final list = List<Map<String, dynamic>>.from(data);
        // Realtime streams must NOT use server-side .order() — sort client-side
        // to avoid refresh loops / disappearing content.
        list.sort(
          (a, b) => (a['name']?.toString() ?? '')
              .toLowerCase()
              .compareTo((b['name']?.toString() ?? '').toLowerCase()),
        );
        return list;
      });
});

/// Number of members in a ministry (per-card pill).
final ministryMembersCountProvider = FutureProvider.autoDispose
    .family<int, String>((ref, ministryId) async {
      final res = await Supabase.instance.client
          .from('ministry_members')
          .select('id')
          .eq('ministry_id', ministryId);
      return (res as List).length;
    });

/// Leader profile for a ministry card (per-card pill).
final ministryLeaderProvider = FutureProvider.autoDispose
    .family<Map<String, dynamic>?, String>((ref, leaderId) async {
      if (leaderId.isEmpty) return null;
      return await Supabase.instance.client
          .from('profiles')
          .select('id, full_name, avatar_url')
          .eq('id', leaderId)
          .maybeSingle();
    });

/// Ministry ids the signed-in user belongs to.
///
/// Reactive (watches the profile) instead of a one-shot future loaded in
/// `initState`, so a church/user switch re-syncs the Join / Joined buttons.
final myMinistryMembershipsProvider = FutureProvider<Set<String>>((ref) async {
  final profile = ref.watch(profileProvider.select((p) => p.value));
  final user = Supabase.instance.client.auth.currentUser;
  final profileId = profile?.id ?? user?.id;
  if (profileId == null) return <String>{};
  final res = await Supabase.instance.client
      .from('ministry_members')
      .select('ministry_id')
      .eq('profile_id', profileId);
  return (res as List).map((r) => r['ministry_id'].toString()).toSet();
});
