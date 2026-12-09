import 'package:church_on_app/core/providers/profile_provider.dart';
import 'package:church_on_app/core/services/deep_links.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('DeepLinks klips', () {
    test('klip() builds a real per-klip share link', () {
      expect(
        DeepLinks.klip('abc-123'),
        '${DeepLinks.base}/klips/abc-123',
      );
    });

    test('klips() points at the feed', () {
      expect(DeepLinks.klips(), '${DeepLinks.base}/klips');
    });
  });

  group('canPostKlips mirrors the klips RLS leadership policy', () {
    UserProfile profileWithRole(String role) => UserProfile(
          id: 'u1',
          name: 'Test User',
          role: role,
        );

    test('allowed leadership roles can post', () {
      const allowed = [
        'superadmin',
        'super_admin',
        'coa_employee',
        'employee',
        'pastor',
        'bishop',
        'apostle',
        'prophet',
        'general_secretary',
        'general_treasurer',
        'treasurer',
        'admin',
        'leader',
        'department_leader',
        'worship_leader',
        'praise_team_leader',
      ];
      for (final role in allowed) {
        expect(profileWithRole(role).canPostKlips, isTrue, reason: role);
      }
    });

    test('ordinary members cannot post', () {
      for (final role in [
        'member',
        'user',
        'usher',
        'driver',
        'rider',
        'vendor',
        'praise_team_member',
        'assistant_pastor',
      ]) {
        expect(profileWithRole(role).canPostKlips, isFalse, reason: role);
      }
    });
  });
}
