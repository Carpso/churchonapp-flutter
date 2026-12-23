import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:church_on_app/features/connect/data/social_service.dart';
import 'package:church_on_app/features/events/data/event_service.dart';
import 'package:church_on_app/features/home/data/news_service.dart';
import 'package:church_on_app/features/marketplace/data/marketplace_service.dart';
import 'package:church_on_app/features/modules/bible_quiz/data/bible_quiz_service.dart';
import 'package:church_on_app/features/modules/media/data/radio_service.dart';

/// Live production-surface regression guard (manual/on-demand).
///
/// 2026-12-09: social author names, marketplace products, events, news,
/// radio stations and quiz questions were all reported broken at once. The
/// data + RLS + RPCs were healthy; the failures were client-side (stale
/// builds, a tenant-scoped marketplace query, enrichment drift). This test
/// exercises the REAL client paths against the REAL project so any future
/// regression in these surfaces fails loudly instead of reaching users.
///
/// It is skipped unless defines are provided (CI has none):
///
/// ```bash
/// flutter test test/live/production_surfaces_live_test.dart \
///   --dart-define=LIVE_SUPABASE_URL=... \
///   --dart-define=LIVE_SUPABASE_ANON_KEY=... \
///   --dart-define=LIVE_TEST_EMAIL=... \
///   --dart-define=LIVE_TEST_PASSWORD=...
/// ```
///
/// Requires a throwaway signed-up user in the target project (sign-up must
/// return a session, i.e. email confirmation disabled or pre-confirmed).
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const url = String.fromEnvironment('LIVE_SUPABASE_URL');
  const anonKey = String.fromEnvironment('LIVE_SUPABASE_ANON_KEY');
  const email = String.fromEnvironment('LIVE_TEST_EMAIL');
  const password = String.fromEnvironment('LIVE_TEST_PASSWORD');
  final configured =
      url.isNotEmpty && anonKey.isNotEmpty && email.isNotEmpty && password.isNotEmpty;

  test(
    'production surfaces resolve real data with a signed-in session',
    () async {
      // flutter_test installs a mock HttpClient that answers 400 to
      // everything; restore the real one for this live-only test.
      HttpOverrides.global = null;
      SharedPreferences.setMockInitialValues({});

      await Supabase.initialize(url: url, publishableKey: anonKey);
      final client = Supabase.instance.client;
      // GoTrue rate-limits sign-ins (429) and can hiccup with a 5xx. A retry
      // keeps a transient auth error from looking like a product regression.
      AuthResponse? auth;
      Object? lastError;
      for (var attempt = 0; attempt < 3 && auth?.user == null; attempt++) {
        try {
          auth = await client.auth.signInWithPassword(
            email: email,
            password: password,
          );
        } catch (e) {
          lastError = e;
          final retryable = e is AuthRetryableFetchException ||
              (e is AuthException && '${e.statusCode ?? ''}'.contains('429')) ||
              '${e}'.contains('rate limit');
          if (!retryable || attempt == 2) rethrow;
          await Future<void>.delayed(Duration(seconds: 10 * (attempt + 1)));
        }
      }
      expect(auth?.user, isNotNull,
          reason: 'live probe sign-in failed: ${lastError ?? 'no session'}');
      addTearDown(() async => client.auth.signOut());

      // Church Social: stream enrichment must deliver REAL author names.
      final social = SocialService(client);
      final streamed = await social.streamPosts().first.timeout(
            const Duration(seconds: 45),
          );
      expect(streamed, isNotEmpty, reason: 'social stream delivered no posts');
      final named = streamed
          .where((p) => p.userId.isNotEmpty)
          .every((p) => !p.userName!.startsWith('Member'));
      expect(
        named,
        isTrue,
        reason: 'a post with an author id resolved to the Member placeholder: '
            '${streamed.take(3).map((p) => p.userName).toList()}',
      );

      // Marketplace: global (RLS-visible) fetch must return products.
      final products = await MarketplaceService(client).fetchProducts(
        limit: 30,
      );
      expect(products, isNotEmpty, reason: 'marketplace returned no products');
      expect(products.every((p) => p.name.isNotEmpty), isTrue);

      // Events: hub stream must deliver rows.
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final events = await container
          .read(eventServiceProvider)
          .getEventsStream()
          .first
          .timeout(const Duration(seconds: 45));
      expect(events, isNotEmpty, reason: 'events stream delivered no rows');

      // News: realtime kingdom_news stream must deliver articles.
      final news = await NewsService(client)
          .streamNews()
          .first
          .timeout(const Duration(seconds: 45));
      expect(news, isNotEmpty, reason: 'news stream delivered no articles');

      // Radio: playable stations must survive cleanup (DB rows or the
      // verified offline fallback — either way the list must be usable).
      final stations = await RadioService(null).fetchStations();
      expect(
        stations.length,
        greaterThanOrEqualTo(8),
        reason: 'radio returned ${stations.length} stations',
      );
      expect(
        stations.every((s) => s.streamUrl.startsWith('http')),
        isTrue,
      );

      // Quiz: bank must load from DB, not silently fall back to local data.
      final quiz = BibleQuizService();
      expect(
        await quiz.getQuestionBankTotal(),
        greaterThan(0),
        reason: 'quiz question bank is empty/unreadable',
      );
      final questions = await quiz.getRandomQuestions(5);
      expect(questions, isNotEmpty, reason: 'quiz returned no questions');
      expect(questions.every((q) => q.question.isNotEmpty), isTrue);
    },
    skip: configured
        ? false
        : 'Set LIVE_SUPABASE_URL / LIVE_SUPABASE_ANON_KEY / LIVE_TEST_EMAIL / '
              'LIVE_TEST_PASSWORD dart-defines to run this live guard.',
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
