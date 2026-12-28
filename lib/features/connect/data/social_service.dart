import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../core/providers/auth_provider.dart';
import '../../../core/services/supabase_service.dart';

String _resolveSocialName(dynamic profiles, dynamic userId) {
  // PostgREST can return a joined row as a Map or as a single-item List.
  Map<String, dynamic>? row;
  if (profiles is Map) {
    row = Map<String, dynamic>.from(profiles);
  } else if (profiles is List && profiles.isNotEmpty && profiles.first is Map) {
    row = Map<String, dynamic>.from(profiles.first as Map);
  }
  if (row != null) {
    final name =
        row['full_name'] ??
        row['display_name'] ??
        row['name'] ??
        row['username'];
    final text = name?.toString().trim() ?? '';
    if (text.isNotEmpty && text.toLowerCase() != 'null') return text;
  }
  final uid = userId?.toString() ?? '';
  if (uid.length >= 6) return 'Member ${uid.substring(0, 6).toUpperCase()}';
  return 'Member';
}

class SocialPost {
  final String id;
  final String userId;
  final String? tenantId;
  final String? content;
  final String? mediaUrl;
  final List<String> images;
  final String? mediaType;
  final int likesCount;
  final int commentsCount;
  final DateTime createdAt;
  final String? userName;
  final String? userAvatar;
  final bool isModerated;
  final double propheticWeight;
  final String category;

  /// Total unique views (one per user).
  final int viewsCount;

  /// How many times this post has been reposted.
  final int repostCount;

  /// When set, this post is a REPOST of another post (its id).
  final String? repostOf;

  /// Optional text-post background preset key (e.g. "theme", "sunset").
  final String? backgroundStyle;

  SocialPost({
    required this.id,
    required this.userId,
    this.tenantId,
    this.content,
    this.mediaUrl,
    this.images = const [],
    this.mediaType,
    this.likesCount = 0,
    this.commentsCount = 0,
    required this.createdAt,
    this.userName,
    this.userAvatar,
    this.isModerated = false,
    this.propheticWeight = 0.0,
    this.category = 'general',
    this.viewsCount = 0,
    this.repostCount = 0,
    this.repostOf,
    this.backgroundStyle,
  });

  factory SocialPost.fromMap(Map<String, dynamic> map) {
    return SocialPost(
      id: map['id']?.toString() ?? '',
      userId: map['user_id']?.toString() ?? '',
      tenantId: map['tenant_id']?.toString(),
      content: map['content'] ?? '',
      mediaUrl: map['media_url'],
      images: map['images'] != null ? List<String>.from(map['images']) : [],
      mediaType: map['media_type'],
      likesCount: map['likes_count'] ?? 0,
      commentsCount: map['comments_count'] ?? 0,
      createdAt: map['created_at'] != null
          ? DateTime.parse(map['created_at'])
          : DateTime.now(),
      userName: _resolveSocialName(
        map['profiles'] ??
            {'full_name': map['user_name'] ?? map['author_name']},
        map['user_id'],
      ),
      userAvatar:
          (map['profiles'] is Map
              ? map['profiles']['avatar_url']
              : (map['profiles'] is List &&
                        (map['profiles'] as List).isNotEmpty &&
                        (map['profiles'] as List).first is Map
                    ? ((map['profiles'] as List).first as Map)['avatar_url']
                    : null)) ??
          map['user_avatar'] ??
          map['avatar_url'],
      isModerated: map['is_moderated'] ?? false,
      propheticWeight: (map['prophetic_weight'] as num?)?.toDouble() ?? 0.0,
      category: map['category'] ?? 'general',
      viewsCount: (map['views_count'] as num?)?.toInt() ?? 0,
      repostCount: (map['repost_count'] as num?)?.toInt() ?? 0,
      repostOf: map['repost_of']?.toString(),
      backgroundStyle: map['background_style']?.toString(),
    );
  }
}

class SocialComment {
  final String id;
  final String postId;
  final String userId;
  final String content;
  final DateTime createdAt;
  final String? userName;
  final String? userAvatar;

  SocialComment({
    required this.id,
    required this.postId,
    required this.userId,
    required this.content,
    required this.createdAt,
    this.userName,
    this.userAvatar,
  });

  factory SocialComment.fromMap(Map<String, dynamic> map) {
    return SocialComment(
      id: map['id']?.toString() ?? '',
      postId: map['post_id']?.toString() ?? '',
      userId: map['user_id']?.toString() ?? '',
      content: map['content'] ?? '',
      createdAt: map['created_at'] != null
          ? DateTime.parse(map['created_at'])
          : DateTime.now(),
      userName: _resolveSocialName(
        map['profiles'] ??
            {'full_name': map['user_name'] ?? map['author_name']},
        map['user_id'],
      ),
      userAvatar:
          (map['profiles'] is Map
              ? map['profiles']['avatar_url']
              : (map['profiles'] is List &&
                        (map['profiles'] as List).isNotEmpty &&
                        (map['profiles'] as List).first is Map
                    ? ((map['profiles'] as List).first as Map)['avatar_url']
                    : null)) ??
          map['user_avatar'] ??
          map['avatar_url'],
    );
  }
}

class SocialService {
  final SupabaseClient _client;
  SocialService(this._client);

  /// Fetches public display fields for profiles. Uses a SECURITY DEFINER RPC
  /// (no phone/email/tokens exposed) so names resolve even when row-level
  /// profile SELECT is restricted. Falls back to a direct select.
  Future<Map<String, Map<String, dynamic>>> fetchProfileCards(
    Iterable<String> userIds,
  ) async {
    final ids = userIds
        .map((e) => e.toString())
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList();
    if (ids.isEmpty) return {};
    final out = <String, Map<String, dynamic>>{};

    // 1) RPC: public card fields for any author, across tenants.
    try {
      final res = await _client.rpc(
        'get_public_profile_cards',
        params: {'p_user_ids': ids},
      );
      for (final row in (res as List)) {
        final map = Map<String, dynamic>.from(row as Map);
        final id = map['id']?.toString() ?? '';
        if (id.isNotEmpty) out[id] = map;
      }
    } catch (e) {
      final msg = e.toString().toLowerCase();
      if (!(msg.contains('401') ||
          msg.contains('403') ||
          msg.contains('42501') ||
          msg.contains('permission denied') ||
          msg.contains('jwt'))) {
        debugPrint('social_service: profile RPC error: $e');
      }
    }

    // 2) Fill EVERY author the RPC did not return. Previously a partial RPC
    //    result returned early, so those authors fell back to "Member XXXX".
    //    The signed-in user's own row is always readable (profiles_select_own).
    final missing = ids.where((id) => !out.containsKey(id)).toList();
    if (missing.isNotEmpty) {
      try {
        final res = await _client
            .from('profiles')
            .select('id, full_name, avatar_url, role')
            .inFilter('id', missing);
        for (final row in (res as List)) {
          final map = Map<String, dynamic>.from(row);
          final id = map['id']?.toString() ?? '';
          if (id.isNotEmpty) out[id] = map;
        }
      } catch (e) {
        debugPrint('social_service: profile select fallback error: $e');
      }
    }
    return out;
  }

  Future<List<SocialPost>> fetchPosts({
    String? tenantId,
    int limit = 15,
    int offset = 0,
  }) async {
    try {
      var query = _client
          .from('social_posts')
          .select('*, profiles(full_name, avatar_url, role)');

      if (tenantId != null && tenantId.isNotEmpty) {
        // Cast to text for comparison since profiles.tenant_id is text but social_posts.tenant_id is uuid
        query = query.filter('tenant_id::text', 'eq', tenantId);
      }

      final response = await query
          .order('created_at', ascending: false)
          .range(offset, offset + limit - 1);
      return (response as List).map((map) => SocialPost.fromMap(map)).toList();
    } catch (e) {
      debugPrint("social_service: Error fetching social posts: $e");
      return [];
    }
  }

  Stream<List<SocialPost>> streamPosts({String? tenantId}) {
    final hasTenant = tenantId != null && tenantId.isNotEmpty;
    final stream = _client.from('social_posts').stream(primaryKey: ['id']);

    // Realtime streams do NOT support the `profiles(...)` join, so we fetch
    // author names/avatars separately and enrich each post.
    // NOTE: no `.order()`/`.limit()` on the realtime stream — like chat,
    // server-side ordering on realtime channels caused refresh loops and
    // disappearing posts. We sort + cap client-side instead.
    Stream<List<Map<String, dynamic>>> baseStream = stream;
    if (hasTenant) {
      baseStream = stream.eq('tenant_id', tenantId);
    }

    return baseStream
        .asyncMap((data) async {
          final raw = (data as List).cast<Map<String, dynamic>>();
          final posts = [...raw]
            ..sort((a, b) {
              final at = a['created_at']?.toString() ?? '';
              final bt = b['created_at']?.toString() ?? '';
              return bt.compareTo(at);
            });
          final capped = posts.take(50).toList();
          final userIds = capped
              .map((p) => p['user_id']?.toString())
              .whereType<String>()
              .where((id) => id.isNotEmpty)
              .toSet();
          final profiles = await fetchProfileCards(userIds);
          return capped.map((map) {
            final enriched = Map<String, dynamic>.from(map);
            final pid = map['user_id']?.toString() ?? '';
            final profile = profiles[pid];
            if (profile != null) {
              enriched['profiles'] = profile;
              // Keep a stable key for avatar rendering fallbacks.
              enriched['user_name'] ??= _resolveSocialName(profile, pid);
            }
            return SocialPost.fromMap(enriched);
          }).toList();
        })
        .handleError((error) {
          debugPrint(
            'social_service: Stream error (${hasTenant ? "tenant" : "global"}): $error',
          );
          return <SocialPost>[];
        });
  }

  Future<void> createPost({
    String? content,
    String? mediaUrl,
    List<String>? images,
    String? mediaType,
    String? backgroundStyle,
  }) async {
    final user = _client.auth.currentUser ?? _client.auth.currentSession?.user;
    if (user == null) throw Exception("User not authenticated");

    final profile = await _client
        .from('profiles')
        .select('tenant_id')
        .eq('id', user.id)
        .maybeSingle();

    final payload = <String, dynamic>{
      'user_id': user.id,
      'content': content,
      'media_url': mediaUrl,
      'images': images ?? [],
      'media_type': mediaType,
      'tenant_id': profile?['tenant_id'],
    };
    if (backgroundStyle != null && backgroundStyle.isNotEmpty) {
      payload['background_style'] = backgroundStyle;
    }
    await _client.from('social_posts').insert(payload);
  }

  Future<bool> hasLiked(String postId) async {
    final user = _client.auth.currentUser ?? _client.auth.currentSession?.user;
    if (user == null) return false;
    try {
      final res = await _client
          .from('social_likes')
          .select('id')
          .eq('post_id', postId)
          .eq('user_id', user.id)
          .maybeSingle();
      return res != null;
    } catch (_) {
      return false;
    }
  }

  Future<bool> toggleLike(String postId) async {
    final user = _client.auth.currentUser ?? _client.auth.currentSession?.user;
    if (user == null) return false;

    try {
      final existing = await _client
          .from('social_likes')
          .select('id')
          .eq('post_id', postId)
          .eq('user_id', user.id)
          .maybeSingle();

      if (existing != null) {
        await _client
            .from('social_likes')
            .delete()
            .eq('post_id', postId)
            .eq('user_id', user.id);
        await _bumpPostLikes(postId, -1);
        return false;
      } else {
        await _client.from('social_likes').insert({
          'post_id': postId,
          'user_id': user.id,
        });
        await _bumpPostLikes(postId, 1);
        // Notify post author (fire-and-forget)
        _notifyPostOwner(postId, 'liked your post');
        return true;
      }
    } catch (_) {
      return false;
    }
  }

  // Atomic server-side counter so the like count survives concurrent taps.
  Future<void> _bumpPostLikes(String postId, int delta) async {
    try {
      await _client.rpc(
        'increment_post_likes',
        params: {'p_post_id': postId, 'p_delta': delta},
      );
    } catch (e) {
      debugPrint("social_service: failed to sync like count: $e");
    }
  }

  Future<bool> isSaved(String postId) async {
    final user = _client.auth.currentUser ?? _client.auth.currentSession?.user;
    if (user == null) return false;
    try {
      final res = await _client
          .from('saved_posts')
          .select('id')
          .eq('post_id', postId)
          .eq('user_id', user.id)
          .maybeSingle();
      return res != null;
    } catch (_) {
      return false;
    }
  }

  Future<bool> toggleSave(String postId) async {
    final user = _client.auth.currentUser ?? _client.auth.currentSession?.user;
    if (user == null) return false;
    try {
      final existing = await _client
          .from('saved_posts')
          .select('id')
          .eq('post_id', postId)
          .eq('user_id', user.id)
          .maybeSingle();
      if (existing != null) {
        await _client
            .from('saved_posts')
            .delete()
            .eq('post_id', postId)
            .eq('user_id', user.id);
        return false;
      }
      await _client.from('saved_posts').insert({
        'post_id': postId,
        'user_id': user.id,
      });
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<List<SocialComment>> fetchComments(
    String postId, {
    int limit = 50,
  }) async {
    try {
      final res = await _client
          .from('social_comments')
          .select('*, profiles(full_name, avatar_url, role)')
          .eq('post_id', postId)
          .order('created_at', ascending: true)
          .limit(limit);
      final rows = (res as List).cast<Map<String, dynamic>>();
      final profiles = await fetchProfileCards(
        rows
            .map((m) => m['user_id']?.toString() ?? '')
            .where((id) => id.isNotEmpty),
      );
      return rows.map((m) {
        final enriched = Map<String, dynamic>.from(m);
        final pid = m['user_id']?.toString() ?? '';
        final profile = profiles[pid];
        if (profile != null) enriched['profiles'] = profile;
        return SocialComment.fromMap(enriched);
      }).toList();
    } catch (e) {
      debugPrint("social_service: Error fetching comments: $e");
      return [];
    }
  }

  Future<void> addComment(String postId, String content) async {
    final user = _client.auth.currentUser ?? _client.auth.currentSession?.user;
    if (user == null) return;

    await _client.from('social_comments').insert({
      'post_id': postId,
      'user_id': user.id,
      'content': content,
    });

    // Keep the post's comment counter in sync so counts show everywhere.
    // Atomic server-side bump (the old read-modify-write lost updates).
    try {
      await _client.rpc(
        'increment_post_comments',
        params: {'p_post_id': postId, 'p_delta': 1},
      );
    } catch (e) {
      debugPrint("social_service: failed to increment comment count: $e");
    }

    // Notify post author (fire-and-forget)
    _notifyPostOwner(postId, 'commented on your post');
  }

  Future<List<SocialPost>> fetchUserPosts(
    String userId, {
    int limit = 50,
  }) async {
    try {
      final res = await _client
          .from('social_posts')
          .select('*, profiles(full_name, avatar_url, role)')
          .eq('user_id', userId)
          .order('created_at', ascending: false)
          .limit(limit);
      final rows = (res as List).cast<Map<String, dynamic>>();
      final profiles = await fetchProfileCards(
        rows
            .map((m) => m['user_id']?.toString() ?? '')
            .where((id) => id.isNotEmpty),
      );
      return rows.map((map) {
        final enriched = Map<String, dynamic>.from(map);
        final pid = map['user_id']?.toString() ?? '';
        final profile = profiles[pid];
        if (profile != null) enriched['profiles'] = profile;
        return SocialPost.fromMap(enriched);
      }).toList();
    } catch (e) {
      debugPrint("social_service: Error fetching user posts: $e");
      return [];
    }
  }

  Future<void> updatePost(String postId, {String? content}) async {
    final user = _client.auth.currentUser ?? _client.auth.currentSession?.user;
    if (user == null) throw Exception("Not authenticated");
    await _client
        .from('social_posts')
        .update({'content': content})
        .eq('id', postId)
        .eq('user_id', user.id);
  }

  Future<void> deletePost(String postId) async {
    final user = _client.auth.currentUser ?? _client.auth.currentSession?.user;
    if (user == null) throw Exception("Not authenticated");
    // Child cleanup is BEST-EFFORT: RLS lets a member delete only their own
    // likes/comments, and FK cascade removes the rest with the post. A staff
    // moderator (superadmin/coa_employee) deleting someone ELSE's post must
    // not die here — the post-row delete below is the authoritative one.
    try {
      await _client.from('social_likes').delete().eq('post_id', postId);
    } catch (e) {
      debugPrint('deletePost: likes cleanup skipped (non-fatal): $e');
    }
    try {
      await _client.from('social_comments').delete().eq('post_id', postId);
    } catch (e) {
      debugPrint('deletePost: comments cleanup skipped (non-fatal): $e');
    }
    // No `.eq('user_id', user.id)` filter: RLS decides (owner policy OR the
    // staff-moderation policy from 20261287). Filtering by owner made staff
    // deletes silently remove zero rows. `.select()` proves a row went.
    final deleted = await _client
        .from('social_posts')
        .delete()
        .eq('id', postId)
        .select('id');
    if ((deleted as List).isEmpty) {
      throw Exception('Could not delete this post (no permission)');
    }
  }

  bool isPostOwner(SocialPost post) {
    final user = _client.auth.currentUser ?? _client.auth.currentSession?.user;
    return user != null && user.id == post.userId;
  }

  /// Notify post author when someone likes/comments (fire-and-forget).
  Future<void> _notifyPostOwner(String postId, String action) async {
    try {
      final currentUser = _client.auth.currentUser;
      if (currentUser == null) return;
      final postRow = await _client
          .from('social_posts')
          .select('user_id')
          .eq('id', postId)
          .maybeSingle();
      final postAuthorId = postRow?['user_id']?.toString();
      if (postAuthorId == null || postAuthorId == currentUser.id) return;
      final myName = currentUser.userMetadata?['full_name'] ?? 'Someone';
      await _client.functions.invoke(
        'push-notifications',
        body: {
          'userId': postAuthorId,
          'title': myName,
          'body': action,
          'type': 'post',
          'referenceId': postId,
        },
      );
    } catch (_) {}
  }
}

final socialServiceProvider = Provider((ref) {
  final client = ref.watch(supabaseServiceProvider).client;
  return SocialService(client);
});

enum SocialFeedFilter { all, church, friends }

class SocialFilterNotifier extends Notifier<SocialFeedFilter> {
  @override
  SocialFeedFilter build() => SocialFeedFilter.all;

  void setFilter(SocialFeedFilter filter) => state = filter;
}

final socialFilterProvider =
    NotifierProvider<SocialFilterNotifier, SocialFeedFilter>(
      SocialFilterNotifier.new,
    );

/// Posts provider with realtime updates
final socialPostsProvider = StreamProvider<List<SocialPost>>((ref) async* {
  // Restart the stream (and its name enrichment) when the signed-in user
  // changes — including session recovery after a lost/expired token — so
  // posts re-resolve real names instead of staying on "Member…" placeholders
  // fetched while unauthenticated (2026-12-09).
  ref.watch(authProvider.select((a) => a.user?.id));
  final service = ref.watch(socialServiceProvider);
  final filter = ref.watch(socialFilterProvider);
  final client = Supabase.instance.client;

  final userId = (client.auth.currentUser ?? client.auth.currentSession?.user)?.id;
  String? tenantId;
  if (filter == SocialFeedFilter.church || filter == SocialFeedFilter.friends) {
    if (userId != null) {
      final profileRes = await client
          .from('profiles')
          .select('tenant_id')
          .eq('id', userId)
          .maybeSingle();
      tenantId = profileRes?['tenant_id']?.toString();
      debugPrint('social_posts_provider: filter=$filter, tenantId=$tenantId');
    }
  }

  // If user has no tenant_id for church/friends filter, yield empty
  if ((filter == SocialFeedFilter.church ||
          filter == SocialFeedFilter.friends) &&
      (tenantId == null || tenantId.isEmpty)) {
    yield [];
    return;
  }

  if (filter == SocialFeedFilter.friends && userId != null) {
    // "Friends" = people the user actually follows (not same-tenant strangers).
    final followsRes = await client
        .from('user_follows')
        .select('following_id')
        .eq('follower_id', userId);
    final followedIds = (followsRes as List)
        .map((m) => m['following_id']?.toString())
        .whereType<String>()
        .toSet();
    if (followedIds.isEmpty) {
      yield [];
      return;
    }
    // Stream global posts and keep only followed authors (includes cross-tenant
    // follows, which matches the follow system).
    yield* service.streamPosts().map(
      (posts) => posts.where((p) => followedIds.contains(p.userId)).toList(),
    );
  } else {
    yield* service.streamPosts(tenantId: tenantId).handleError((error) {
      debugPrint(
        'socialPostsProvider: stream error for filter=$filter: $error',
      );
      return <SocialPost>[];
    });
  }
});
