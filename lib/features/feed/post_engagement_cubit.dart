import 'post_limits.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../core/api.dart';
import '../../core/models.dart';

/// 4xx except 408/429: the server refused the action (roll back). Anything
/// else is uncertain: the request may have been applied (re-read instead).
bool isDefinitiveFailure(AppFailure error) {
  final status = error.status;
  return status != null &&
      status >= 400 &&
      status < 500 &&
      status != 408 &&
      status != 429;
}

class PostEngagementState {
  const PostEngagementState({this.posts = const {}, this.busy = const {}});
  final Map<String, Entity> posts;
  final Set<String> busy;
}

/// Clear copy for a failed save or un-save (never the raw transport error).
String bookmarkFailureCopy(Object error, {required bool saving}) {
  final status = error is AppFailure ? error.status : null;
  final code = error is AppFailure ? error.code : '';
  if (code == 'BOOKMARK_LIMIT') return error.toString();
  return switch (status) {
    401 => 'Please sign in again to manage saved posts.',
    403 || 404 => 'This post is no longer available.',
    429 => 'Too many actions. Try again in a moment.',
    _ => saving
        ? 'Couldn’t save this post. Check your connection and try again.'
        : 'Couldn’t remove this saved post. Check your connection and try again.',
  };
}

/// Shared by feed, profile and detail cards; cleared when the signed-in user changes.
class PostEngagementCubit extends Cubit<PostEngagementState> {
  PostEngagementCubit(this.api) : super(const PostEngagementState());
  final AppRepository api;
  int _session = 0;
  int get session => _session;
  void reset() {
    _session++;
    emit(const PostEngagementState());
  }

  Entity resolve(Entity source) {
    final saved = state.posts[source.id];
    if (saved == null) return source;
    final incomingTime = DateTime.tryParse(source.text('updatedAt'));
    final savedTime = DateTime.tryParse(saved.text('updatedAt'));
    if (incomingTime != null &&
        savedTime != null &&
        incomingTime.isAfter(savedTime)) {
      return source;
    }
    return Entity({...source.data, ...saved.data});
  }

  void accept(Entity post) {
    if (isClosed || post.id.isEmpty) return;
    final previous = state.posts[post.id];
    final oldTime = previous == null
        ? null
        : DateTime.tryParse(previous.text('updatedAt'));
    final newTime = DateTime.tryParse(post.text('updatedAt'));
    if (oldTime != null && newTime != null && newTime.isBefore(oldTime)) return;
    // Only engagement fields are cached; populated author/profile data stays intact.
    final patch = Entity({
      ...?previous?.data,
      '_id': post.id,
      for (final key in [
        'likes',
        'likeCount',
        'commentCount',
        'shareCount',
        'likePreview',
        'updatedAt',
        // POST-4E: the viewer's own saved state (from the server).
        'bookmarked',
      ])
        if (post.data.containsKey(key)) key: post.data[key],
    });
    emit(
      PostEngagementState(
        posts: {...state.posts, post.id: patch},
        busy: state.busy,
      ),
    );
  }

  void acceptCommentCount(String id, int count) {
    accept(Entity({'_id': id, 'commentCount': count}));
  }

  Future<void> recordShare(String id) async {
    final session = _session;
    final result = await api.request('posts/$id/share-event', method: 'POST');
    if (!isClosed && session == _session) accept(Entity(asJson(result)));
  }

  Future<void> refresh(String id) async {
    final session = _session;
    final post = Entity(asJson(await api.request('posts/$id')));
    if (!isClosed && session == _session) accept(post);
  }

  /// Task 11: optimistic like/unlike. The card changes at once and one request
  /// is sent; further taps on that post are ignored until it settles (as
  /// before), so a double tap never sends a second, opposite request. A refused
  /// request (4xx) rolls back to the confirmed state; an uncertain one
  /// (network, 5xx, 429) re-reads the post instead of guessing.
  Future<void> toggleLike(
    Entity source,
    String userId, {
    bool onlyLike = false,
  }) async {
    final post = resolve(source);
    if (state.busy.contains(post.id) || userId.isEmpty) return;
    final liked = post.strings('likes').contains(userId);
    if (onlyLike && liked) return;
    final session = _session;
    final confirmed = Entity({...post.data});
    emit(
      PostEngagementState(posts: state.posts, busy: {...state.busy, post.id}),
    );
    _patchLike(post, userId, !liked);
    try {
      final result = Entity(
        asJson(
          await api.request(
            'posts/${post.id}/like',
            method: liked ? 'DELETE' : 'POST',
          ),
        ),
      );
      if (!isClosed && session == _session) accept(result);
    } on AppFailure catch (error) {
      if (isClosed || session != _session) rethrow;
      if (isDefinitiveFailure(error)) {
        _restoreLike(post.id, confirmed);
      } else {
        try {
          await refresh(post.id);
        } catch (_) {
          _restoreLike(post.id, confirmed);
        }
      }
      rethrow;
    } finally {
      if (!isClosed && session == _session) {
        emit(
          PostEngagementState(
            posts: state.posts,
            busy: {...state.busy}..remove(post.id),
          ),
        );
      }
    }
  }

  /// POST-4E (D-P17 a): save or un-save a post for this account only. The card
  /// changes at once and one request per post is sent at a time (further taps
  /// are ignored). A refused request (4xx: the post is no longer visible, or the
  /// list is full) restores the saved state; an uncertain one re-reads the post
  /// and keeps whatever the server holds (success if the change was applied).
  Future<void> toggleBookmark(Entity source) async {
    final post = resolve(source);
    final key = 'bookmark:${post.id}';
    if (post.id.isEmpty || state.busy.contains(key)) return;
    final saved = post.flag('bookmarked');
    final session = _session;
    emit(PostEngagementState(posts: state.posts, busy: {...state.busy, key}));
    _setEngagement(post.id, {'bookmarked': !saved});
    try {
      await api.request(
        'posts/${post.id}/bookmark',
        method: saved ? 'DELETE' : 'PUT',
      );
    } on AppFailure catch (error) {
      if (isClosed || session != _session) rethrow;
      if (isDefinitiveFailure(error)) {
        _setEngagement(post.id, {'bookmarked': saved});
        rethrow;
      }
      // Uncertain (network, 5xx, 429): ask the server what it holds. Only its
      // answer counts; without one the confirmed state comes back.
      bool? held;
      try {
        final fresh = Entity(asJson(await api.request('posts/${post.id}')));
        if (!isClosed && session == _session && fresh.data['bookmarked'] is bool) {
          accept(fresh);
          held = fresh.flag('bookmarked');
        }
      } catch (_) {
        /* Unknown: restore below. */
      }
      if (isClosed || session != _session) rethrow;
      if (held == null) _setEngagement(post.id, {'bookmarked': saved});
      // The change did reach the server: that is a success, not an error.
      if (held != !saved) rethrow;
    } finally {
      if (!isClosed && session == _session) {
        emit(
          PostEngagementState(
            posts: state.posts,
            busy: {...state.busy}..remove(key),
          ),
        );
      }
    }
  }

  void _patchLike(Entity post, String userId, bool like) {
    final current = state.posts[post.id] ?? post;
    final likes = current.strings('likes');
    final has = likes.contains(userId);
    if (has == like) return;
    final count = current.data['likeCount'] is num
        ? (current.data['likeCount'] as num).toInt()
        : likes.length;
    _setEngagement(post.id, {
      'likes': like
          ? [...likes, userId]
          : likes.where((id) => id != userId).toList(),
      'likeCount': (count + (like ? 1 : -1)).clamp(0, 1 << 31),
    });
  }

  void _restoreLike(String id, Entity confirmed) {
    _setEngagement(id, {
      'likes': confirmed.data['likes'] ?? const <String>[],
      if (confirmed.data.containsKey('likeCount'))
        'likeCount': confirmed.data['likeCount'],
    });
  }

  void _setEngagement(String id, Json fields) {
    if (isClosed) return;
    final previous = state.posts[id];
    emit(
      PostEngagementState(
        posts: {
          ...state.posts,
          id: Entity({...?previous?.data, '_id': id, ...fields}),
        },
        busy: state.busy,
      ),
    );
  }
}

/// POST-4C: a thread's replies on the server: how many, and where they continue.
class CommentThreadInfo {
  const CommentThreadInfo(this.replyCount, this.repliesCursor);
  final int replyCount;
  final String? repliesCursor;
}

class CommentsState {
  const CommentsState({
    this.items = const [],
    this.loading = false,
    this.busy = false,
    this.error,
    this.nextCursor,
    this.count,
    this.threads = const {},
    this.loadingMore = const {},
    this.moreError,
  });

  /// Loaded comments (threads and their loaded replies), oldest first.
  final List<Entity> items;
  final bool loading, busy;
  final String? error;

  /// POST-4C: where earlier threads continue (null: all loaded).
  final String? nextCursor;

  /// POST-4C: comments this viewer can see on the post (not all are loaded).
  final int? count;
  final Map<String, CommentThreadInfo> threads;

  /// `threads` or `replies:<id>` while loading more.
  final Set<String> loadingMore;
  final String? moreError;

  CommentsState copyWith({
    List<Entity>? items,
    bool? loading,
    bool? busy,
    String? error,
    String? nextCursor,
    bool clearCursor = false,
    int? count,
    Map<String, CommentThreadInfo>? threads,
    Set<String>? loadingMore,
    String? moreError,
    bool clearMoreError = false,
  }) => CommentsState(
    items: items ?? this.items,
    loading: loading ?? false,
    busy: busy ?? false,
    // As before: an error shows until the next change of state.
    error: error,
    nextCursor: clearCursor ? null : (nextCursor ?? this.nextCursor),
    count: count ?? this.count,
    threads: threads ?? this.threads,
    loadingMore: loadingMore ?? this.loadingMore,
    moreError: clearMoreError ? null : (moreError ?? this.moreError),
  );
}

/// POST-4C page sizes: threads per page (newest first), replies shown with each, replies per further page.
const commentPageThreads = 20, commentPreviewReplies = 3, commentPageReplies = 50;

/// The thread a comment belongs to (the server names it; its own id for a thread).
String commentThreadOf(Entity c) {
  final t = c.text('threadId');
  return t.isEmpty ? c.id : t;
}

/// Comments are read by page (POST-4C) and each change returns just the changed
/// comment, applied in place. Writes are serialized so an older response cannot
/// overwrite a newer reply or deletion.
class CommentsCubit extends Cubit<CommentsState> {
  CommentsCubit(this.api, this.postId, this.posts)
    : _session = posts.session,
      super(const CommentsState());
  final AppRepository api;
  final String postId;
  final PostEngagementCubit posts;
  final int _session;
  bool get active => !isClosed && posts.session == _session;
  int _generation = 0;
  static const _compact = {'result': 'comment'};

  static List<Entity> _merge(List<Entity> held, Iterable<Json> incoming) {
    final have = {for (final c in held) c.id};
    final out = [...held, for (final c in incoming) if (have.add(entityId(c))) Entity(c)];
    // Oldest first, as the thread has always been shown.
    out.sort((a, b) {
      final t = a.text('createdAt').compareTo(b.text('createdAt'));
      return t != 0 ? t : a.id.compareTo(b.id);
    });
    return out;
  }

  static Map<String, CommentThreadInfo> _threads(Map<String, CommentThreadInfo> into, Object? rows) => {
    ...into,
    for (final t in asRows(rows))
      '${t['id']}': CommentThreadInfo((t['replyCount'] as num?)?.toInt() ?? 0, t['repliesCursor'] as String?),
  };

  /// Loads the newest page of threads; a reload re-fills as many threads as were open.
  Future<void> load() async {
    if (!active || state.busy || state.loading) return;
    final generation = ++_generation;
    final open = state.items.where((c) => commentThreadOf(c) == c.id).length;
    final want = open > commentPageThreads ? open : commentPageThreads;
    emit(state.copyWith(loading: true));
    try {
      var items = <Entity>[];
      var threads = <String, CommentThreadInfo>{};
      String? cursor;
      var count = 0, got = 0;
      do {
        final left = want - got;
        final page = asJson(await api.request('posts/$postId/comments/threads', query: {
          'order': 'newest',
          'limit': left > 30 ? 30 : left,
          'replies': commentPreviewReplies,
          'cursor': ?cursor,
        }));
        items = _merge(items, asRows(page['comments']));
        threads = _threads(threads, page['threads']);
        got += asRows(page['threads']).length;
        cursor = page['nextCursor'] as String?;
        count = (page['count'] as num?)?.toInt() ?? items.length;
        // Further pages only to re-fill what was open (a first load is one page).
      } while (cursor != null && got < open);
      if (active && generation == _generation) {
        emit(CommentsState(items: items, nextCursor: cursor, count: count, threads: threads));
        posts.acceptCommentCount(postId, count);
      }
    } catch (error) {
      if (active && generation == _generation) {
        emit(state.copyWith(error: error.toString()));
      }
    }
  }

  Future<void> _more(String key, Future<void> Function() work) async {
    if (!active || state.loadingMore.contains(key)) return;
    emit(state.copyWith(loadingMore: {...state.loadingMore, key}, clearMoreError: true));
    try {
      await work();
    } catch (_) {
      if (active) emit(state.copyWith(moreError: key));
    } finally {
      if (active) emit(state.copyWith(loadingMore: {...state.loadingMore}..remove(key)));
    }
  }

  /// Earlier threads (before the oldest loaded).
  Future<void> loadEarlier() => _more('threads', () async {
    final cursor = state.nextCursor;
    if (cursor == null) return;
    final page = asJson(await api.request('posts/$postId/comments/threads', query: {
      'order': 'newest', 'limit': commentPageThreads, 'replies': commentPreviewReplies, 'cursor': cursor,
    }));
    if (!active) return;
    emit(CommentsState(
      items: _merge(state.items, asRows(page['comments'])),
      nextCursor: page['nextCursor'] as String?,
      count: (page['count'] as num?)?.toInt() ?? state.count,
      threads: _threads(state.threads, page['threads']),
      loadingMore: state.loadingMore,
    ));
  });

  /// A thread's further replies.
  Future<void> loadReplies(String threadId) => _more('replies:$threadId', () async {
    final cursor = state.threads[threadId]?.repliesCursor;
    if (cursor == null) return;
    final page = asJson(await api.request('posts/$postId/comments/$threadId/replies', query: {'cursor': cursor, 'limit': commentPageReplies}));
    if (!active) return;
    emit(state.copyWith(
      items: _merge(state.items, asRows(page['comments'])),
      count: (page['count'] as num?)?.toInt(),
      threads: {...state.threads, threadId: CommentThreadInfo((page['replyCount'] as num?)?.toInt() ?? 0, page['nextCursor'] as String?)},
    ));
  });

  /// One change; the server answers with just the changed comment (or what was removed).
  Future<void> write(
    String path, {
    required String method,
    Json? body,
    bool creates = false,
    bool refreshPost = true,
  }) async {
    if (!active) throw const AppFailure('Please reopen comments.');
    if (state.busy) {
      throw const AppFailure('Please wait for the current comment action.');
    }
    ++_generation;
    emit(state.copyWith(busy: true));
    try {
      final result = asJson(await api.request(path, method: method, body: body, query: _compact));
      if (posts.session != _session) return;
      final count = (result['count'] as num?)?.toInt();
      // A dismissed sheet must still update the cards behind it.
      if (count != null) posts.acceptCommentCount(postId, count);
      if (isClosed) return;
      if (result.containsKey('removedIds')) {
        final gone = {for (final id in (result['removedIds'] as List? ?? const [])) '$id'};
        final threads = {...state.threads};
        for (final c in state.items.where((c) => gone.contains(c.id))) {
          final thread = commentThreadOf(c);
          if (thread == c.id) {
            threads.remove(thread);
          } else if (!gone.contains(thread) && threads[thread] != null) {
            final t = threads[thread]!;
            threads[thread] = CommentThreadInfo(t.replyCount > 0 ? t.replyCount - 1 : 0, t.repliesCursor);
          }
        }
        emit(state.copyWith(items: state.items.where((c) => !gone.contains(c.id)).toList(), threads: threads, count: count));
      } else {
        final comment = asJson(result['comment']);
        if (comment.isEmpty) {
          // It can no longer be shown here: read the comments again.
          emit(state.copyWith());
          await load();
          return;
        }
        final fresh = Entity(comment);
        final threads = {...state.threads};
        if (creates) {
          final thread = commentThreadOf(fresh);
          if (thread == fresh.id) {
            threads[thread] = const CommentThreadInfo(0, null);
          } else if (threads[thread] != null) {
            final t = threads[thread]!;
            threads[thread] = CommentThreadInfo(t.replyCount + 1, t.repliesCursor);
          }
        }
        emit(state.copyWith(
          items: creates
              ? _merge(state.items, [comment])
              : [for (final c in state.items) c.id == fresh.id ? fresh : c],
          threads: threads,
          count: count,
        ));
      }
      if (!creates && refreshPost) {
        try {
          await posts.refresh(postId);
        } catch (_) {
          /* Keep the confirmed comment. */
        }
      }
    } catch (error) {
      if (active) {
        emit(state.copyWith(error: error.toString()));
      }
      rethrow;
    }
  }

  /// POST-2 (POST-12): a retried comment carries the same request id (stored once).
  final _sendId = RequestIdSlot();
  Future<void> send(Json body) async {
    await write(
      'posts/$postId/comments',
      method: 'POST',
      body: {...body, 'clientRequestId': _sendId.idFor(body)},
      creates: true,
    );
    _sendId.clear();
  }
  Future<void> edit(String id, Json body) =>
      write('posts/$postId/comments/$id', method: 'PATCH', body: body);
  Future<void> remove(String id) =>
      write('posts/$postId/comments/$id', method: 'DELETE');

  /// Task 11: the heart changes at once; the server snapshot replaces it. A
  /// refused like rolls back, an uncertain one reloads the comments. Likes do
  /// not change post counts, so the post is not re-read afterwards.
  Future<void> toggleLike(Entity comment, String userId) async {
    if (state.busy || userId.isEmpty) return;
    final latest = state.items.firstWhere(
      (item) => item.id == comment.id,
      orElse: () => comment,
    );
    final liked = latest.strings('likes').contains(userId);
    final before = state.items;
    final count = latest.data['likeCount'] is num
        ? (latest.data['likeCount'] as num).toInt()
        : latest.strings('likes').length;
    emit(
      state.copyWith(
        items: [
          for (final item in state.items)
            if (item.id == comment.id)
              Entity({
                ...item.data,
                'likes': liked
                    ? item.strings('likes').where((id) => id != userId).toList()
                    : [...item.strings('likes'), userId],
                'likeCount': (count + (liked ? -1 : 1)).clamp(0, 1 << 31),
              })
            else
              item,
        ],
      ),
    );
    try {
      await write(
        'posts/$postId/comments/${comment.id}/like',
        method: liked ? 'DELETE' : 'POST',
        refreshPost: false,
      );
    } on AppFailure catch (error) {
      if (!active) rethrow;
      if (isDefinitiveFailure(error)) {
        emit(state.copyWith(items: before, error: error.toString()));
      } else {
        await load();
      }
      rethrow;
    }
  }
}
