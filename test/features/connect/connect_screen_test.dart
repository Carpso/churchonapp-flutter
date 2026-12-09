import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:church_on_app/features/connect/data/social_service.dart';
import 'package:church_on_app/features/connect/presentation/connect_screen.dart';
import 'package:church_on_app/features/connect/presentation/widgets/stories_bar.dart';

/// The Connect screen mounts the social feed and the stories bar, which both
/// open realtime subscriptions on first build. Against the dummy Supabase client
/// those connections leave a live socket timer behind at teardown
/// ("A Timer is still pending even after the widget tree was disposed").
///
/// These tests are about RENDERING, so the two network-backed providers are
/// overridden with empty values: no socket is opened, the assertions stay
/// deterministic, and the teardown check is meaningful again.
void main() {
  setUpAll(() async {
    // Supabase's auth storage is SharedPreferences-backed, so mock it first.
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://dummy.supabase.co',
      publishableKey: 'dummy-key',
    );
  });

  testWidgets('Connect screen renders without error', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          socialPostsProvider.overrideWith((ref) => Stream.value(<SocialPost>[])),
          storiesProvider.overrideWith((ref) async => <StoryGroup>[]),
        ],
        child: const MaterialApp(home: ConnectScreen()),
      ),
    );
    await tester.pump();
    expect(find.byType(ConnectScreen), findsOneWidget);
  });

  testWidgets('Connect screen has floating action button', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          socialPostsProvider.overrideWith((ref) => Stream.value(<SocialPost>[])),
          storiesProvider.overrideWith((ref) async => <StoryGroup>[]),
        ],
        child: const MaterialApp(home: ConnectScreen()),
      ),
    );
    await tester.pump();
    expect(find.byType(FloatingActionButton), findsOneWidget);
  });
}
