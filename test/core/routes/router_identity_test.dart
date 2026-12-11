import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

/// Regression guard for the "tap a bottom-nav tab and the app flickers back to
/// Home" bug (root-caused 2026-12-11).
///
/// `redirect` is a closure OWNED by `routerProvider`. Calling `ref.watch(...)`
/// inside it registers the watched provider as a dependency of the ROUTER, so
/// every emission rebuilds `routerProvider` → a BRAND-NEW `GoRouter` →
/// `MaterialApp.router` swaps configs → `StatefulShellRoute.indexedStack` is
/// remounted on branch 0 (Home).
///
/// The fix is `ref.read(...)` inside `redirect` (the MFA gate still
/// re-evaluates because `_RouterRefresh` listens to `mfaEnrolledProvider` and
/// pings `GoRouter.refresh()`).
void main() {
  group('router redirect contract', () {
    late final String routerSource = File(
      'lib/core/routes/app_router.dart',
    ).readAsStringSync();

    test('the redirect never ref.watch()es (it would recreate the GoRouter)', () {
      expect(
        routerSource.contains('ref.watch(mfaEnrolledProvider)'),
        isFalse,
        reason:
            'ref.watch(mfaEnrolledProvider) inside redirect rebuilds '
            'routerProvider and resets navigation to Home. Use ref.read().',
      );
      expect(
        routerSource.contains('ref.read(mfaEnrolledProvider)'),
        isTrue,
        reason: 'the MFA enrollment gate must still be evaluated',
      );
    });

    test('routerProvider only watches the stable refresh notifier', () {
      // Scan real code lines only — doc comments legitimately *mention*
      // `ref.watch()` when explaining why it is forbidden here.
      final codeLines = routerSource.split('\n').where((line) {
        final t = line.trim();
        return !(t.startsWith('//') || t.startsWith('*') || t.startsWith('/*'));
      });

      final watchSites = <String>[
        for (final line in codeLines)
          if (line.contains('ref.watch(')) line.trim(),
      ];

      expect(
        watchSites,
        ['final refresh = ref.watch(_routerRefreshProvider);'],
        reason:
            'The router must only watch the dependency-free refresh '
            'notifier; anything else recreates the GoRouter mid-session.',
      );
    });
  });

  group('shell survives provider emissions', () {
    testWidgets('an auth emission does not recreate the router or reset tabs',
        (tester) async {
      var routerBuilds = 0;
      final refresh = _RefreshNotifier();
      final container = ProviderContainer();
      addTearDown(container.dispose);

      final routerProvider = Provider<GoRouter>((ref) {
        routerBuilds++;
        return GoRouter(
          refreshListenable: refresh,
          initialLocation: '/',
          redirect: (context, state) {
            // The CORRECT pattern: read, never watch.
            ref.read(_sessionProvider);
            return null;
          },
          routes: [
            StatefulShellRoute.indexedStack(
              builder: (context, state, shell) => Scaffold(
                body: shell,
                bottomNavigationBar: BottomNavigationBar(
                  currentIndex: shell.currentIndex,
                  onTap: (i) => shell.goBranch(
                    i,
                    initialLocation: i == shell.currentIndex,
                  ),
                  items: const [
                    BottomNavigationBarItem(
                      icon: Icon(Icons.home),
                      label: 'Home',
                    ),
                    BottomNavigationBarItem(
                      icon: Icon(Icons.play_arrow),
                      label: 'Sermons',
                    ),
                  ],
                ),
              ),
              branches: [
                StatefulShellBranch(
                  routes: [
                    GoRoute(path: '/', builder: (c, s) => const Text('HOME')),
                  ],
                ),
                StatefulShellBranch(
                  routes: [
                    GoRoute(
                      path: '/sermons',
                      builder: (c, s) => const Text('SERMONS'),
                    ),
                  ],
                ),
              ],
            ),
          ],
        );
      });

      final firstRouter = container.read(routerProvider);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: Consumer(
            builder: (context, ref, _) =>
                MaterialApp.router(routerConfig: ref.watch(routerProvider)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Sermons'));
      await tester.pumpAndSettle();
      expect(find.text('SERMONS'), findsOneWidget);

      // Simulate an auth emission (token refresh / session recovery).
      container.read(_sessionProvider.notifier).bump();
      await tester.pumpAndSettle();

      expect(
        identical(container.read(routerProvider), firstRouter),
        isTrue,
        reason: 'routerProvider must not be rebuilt by redirect dependencies',
      );
      expect(routerBuilds, 1);
      expect(
        find.text('SERMONS'),
        findsOneWidget,
        reason: 'the shell must stay on the tab the user picked',
      );
    });
  });
}

class _RefreshNotifier extends ChangeNotifier {}

class _SessionNotifier extends Notifier<int> {
  @override
  int build() => 0;

  void bump() => state = state + 1;
}

final _sessionProvider =
    NotifierProvider<_SessionNotifier, int>(_SessionNotifier.new);
