import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_dotenv/flutter_dotenv.dart';
import 'package:lucide_icons/lucide_icons.dart';
import 'package:church_on_app/features/modules/jobs/presentation/jobs_portal_screen.dart';
import 'package:church_on_app/features/modules/jobs/data/jobs_service.dart';
import 'package:church_on_app/features/modules/jobs/data/job_model.dart';

void main() {
  setUp(() {
    dotenv.testLoad(fileInput: 'MAPS_ZAMBIA_URL=');
  });

  testWidgets('JobsPortalScreen renders', (WidgetTester tester) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            jobsPortalProvider.overrideWith((ref) => Stream.value(<Job>[])),
          ],
          child: const MaterialApp(
            home: JobsPortalScreen(),
          ),
        ),
      );
      await tester.pump();
    });
    expect(find.byType(JobsPortalScreen), findsOneWidget);
  });

  testWidgets('JobsPortalScreen shows title', (WidgetTester tester) async {
    await tester.runAsync(() async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            jobsPortalProvider.overrideWith((ref) => Stream.value(<Job>[])),
          ],
          child: const MaterialApp(
            home: JobsPortalScreen(),
          ),
        ),
      );
      await tester.pump();
    });
    expect(find.text('Jobs & Volunteering'), findsOneWidget);
  });

  testWidgets('JobsPortalScreen exposes the inline search field', (WidgetTester tester) async {
    // The portal uses a real inline search TextField (with a leading search
    // icon) that filters openings as you type; there is no app-bar snapshot
    // stub. This asserts the real surface.
    await tester.runAsync(() async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            jobsPortalProvider.overrideWith((ref) => Stream.value(<Job>[])),
          ],
          child: const MaterialApp(
            home: JobsPortalScreen(),
          ),
        ),
      );
      await tester.pump();
    });
    await tester.tap(find.byIcon(LucideIcons.search));
    await tester.pump();

    // The portal's inline search field replaced the old app-bar placeholder
    // snackbar: the search icon is now the field's prefixIcon, and typing
    // filters the visible openings (jobs_portal_screen.dart `_query`).
    expect(find.text('Search jobs, companies, location...'), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
  });
}