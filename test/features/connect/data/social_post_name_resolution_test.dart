import 'package:flutter_test/flutter_test.dart';
import 'package:church_on_app/features/connect/data/social_service.dart';

/// Regression guard (2026-12-09): Church Social posts must show the author's
/// REAL profile name. Enrichment happens in `SocialService` (RPC
/// `get_public_profile_cards` + direct-select fallback, applied in
/// `streamPosts`/`fetchPosts`/`fetchComments`/`fetchUserPosts`) and lands in
/// the `profiles` map consumed here. These tests pin the name-resolution
/// contract so a future refactor cannot silently regress every post to the
/// "Member …" placeholder. The placeholder itself is a last resort for
/// genuinely unnamed/deleted authors only. See AGENTS.md PERMANENT RULES.
void main() {
  Map<String, dynamic> postMap({Map<String, dynamic>? overrides}) => {
        'id': 'post-1',
        'user_id': '6fbd2f98-3520-480e-b35f-5e1ce39ed4b2',
        'content': 'hello',
        'created_at': '2026-12-06T23:21:57Z',
        ...?overrides,
      };

  group('SocialPost author name resolution', () {
    test('joined profiles map resolves the real name', () {
      final post = SocialPost.fromMap(postMap(overrides: {
        'profiles': {'full_name': 'Somethemba', 'avatar_url': 'a.jpg'},
      }));
      expect(post.userName, 'Somethemba');
      expect(post.userAvatar, 'a.jpg');
    });

    test('joined profiles list (PostgREST shape) resolves the real name', () {
      final post = SocialPost.fromMap(postMap(overrides: {
        'profiles': [
          {'full_name': 'Godfrey Kalambo'}
        ],
      }));
      expect(post.userName, 'Godfrey Kalambo');
    });

    test('RPC card keys (id/full_name/role) resolve', () {
      final post = SocialPost.fromMap(postMap(overrides: {
        'profiles': {
          'id': '6fbd2f98-3520-480e-b35f-5e1ce39ed4b2',
          'full_name': 'Somethemba',
          'avatar_url': 'a.jpg',
          'role': 'pastor',
        },
      }));
      expect(post.userName, 'Somethemba');
    });

    test('stored user_name snapshot is used when no join is present', () {
      final post = SocialPost.fromMap(postMap(overrides: {
        'user_name': 'Snapshot Name',
      }));
      expect(post.userName, 'Snapshot Name');
    });

    test('placeholder is a last resort only (no name anywhere)', () {
      final post = SocialPost.fromMap(postMap());
      expect(post.userName, 'Member 6FBD2F');
    });

    test('null-string name never leaks to the UI', () {
      final post = SocialPost.fromMap(postMap(overrides: {
        'profiles': {'full_name': 'null'},
      }));
      expect(post.userName, isNot('null'));
    });
  });

  group('SocialComment author name resolution', () {
    test('joined profiles map resolves the real name', () {
      final comment = SocialComment.fromMap({
        'id': 'c1',
        'post_id': 'post-1',
        'user_id': 'u1',
        'content': 'Amen!',
        'created_at': '2026-12-06T23:21:57Z',
        'profiles': {'full_name': 'Kaly', 'avatar_url': null},
      });
      expect(comment.userName, 'Kaly');
    });
  });
}
