import 'package:flutter_test/flutter_test.dart';
import 'package:church_on_app/features/marketplace/data/marketplace_service.dart';

/// Regression guard (2026-12-09): the church marketplace must NOT be scoped
/// to the viewer's own tenant. Tenant-scoping made the marketplace
/// permanently empty for every member whose church did not own the seeded
/// items ("no marketplace products"). RLS enforces visibility server-side;
/// only a bookshop storefront is scoped to its own catalogue. See AGENTS.md
/// PERMANENT RULES and `marketplaceScopeTenantId`.
void main() {
  group('marketplaceScopeTenantId', () {
    test('church tenant fetches globally (null scope)', () {
      expect(
        marketplaceScopeTenantId(
          tenantId: 'a7d7ef90-5555-4444-9999-d8c9735d4b53',
          isBookshop: false,
        ),
        isNull,
      );
    });

    test('no tenant fetches globally (null scope)', () {
      expect(
        marketplaceScopeTenantId(tenantId: null, isBookshop: false),
        isNull,
      );
    });

    test('bookshop storefront stays scoped to its own catalogue', () {
      expect(
        marketplaceScopeTenantId(
          tenantId: 'shop-tenant-1',
          isBookshop: true,
        ),
        'shop-tenant-1',
      );
    });

    test('empty tenant id never scopes (even for bookshops)', () {
      expect(
        marketplaceScopeTenantId(tenantId: '', isBookshop: true),
        isNull,
      );
      expect(
        marketplaceScopeTenantId(tenantId: null, isBookshop: true),
        isNull,
      );
    });
  });
}
