import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:twon_mobile/core/api.dart';
import 'package:twon_mobile/core/models.dart';
import 'package:twon_mobile/core/protected_media.dart';
import 'package:twon_mobile/features/feed/post_engagement_cubit.dart';
import 'social_experience_test.dart' show Harness;

/// POST-4C (Mobile): comments load by page (newest threads first, earlier ones and
/// further replies on request), changes apply the server's comment (`result=comment`),
/// and a comment picture's link is renewed through that one comment. Synthetic data only.

typedef Call = ({String path, String method, Json? query, Object? body});

class PagedApi implements AppRepository {
  PagedApi(this.respond);
  final FutureOr<dynamic> Function(Call call) respond;
  final calls = <Call>[];
  @override
  Future<dynamic> request(String path, {String method = 'GET', Object? body, Json? query, bool authenticated = true, CancelToken? cancel}) async {
    final call = (path: path, method: method, query: query, body: body);
    calls.add(call);
    return respond(call);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

String at(int minute) => DateTime.utc(2026, 12, 1, 10, minute).toIso8601String();
Json comment(String id, int minute, {String? parent, String? thread}) => {
  '_id': id,
  'text': 'text $id',
  'authorId': 'author',
  'parentCommentId': ?parent,
  'threadId': thread ?? id,
  'createdAt': at(minute),
  'likes': <String>[],
  'likeCount': 0,
};
Json thread(String id, int replies, [String? cursor]) => {'id': id, 'replyCount': replies, 'repliesCursor': cursor};
Json page(List<Json> comments, List<Json> threads, {String? next, int? count}) => {
  'comments': comments,
  'threads': threads,
  'nextCursor': next,
  'count': count ?? comments.length,
  'threadCount': threads.length,
};

/// N top-level threads, newest first (as `order=newest` sends them), cut into pages.
FutureOr<dynamic> Function(Call) threadsServer(int total) => (call) {
  if (call.path != 'posts/post/comments/threads') throw AppFailure('unexpected ${call.path}');
  final limit = call.query!['limit'] as int;
  final start = call.query!['cursor'] == null ? 0 : int.parse('${call.query!['cursor']}');
  final ids = [for (var i = total - 1; i >= 0; i--) 't$i'];
  final slice = ids.skip(start).take(limit).toList();
  final end = start + slice.length;
  return page(
    [for (final id in slice) comment(id, int.parse(id.substring(1)))],
    [for (final id in slice) thread(id, 0)],
    next: end < total ? '$end' : null,
    count: total,
  );
};

void main() {
  group('CommentsCubit pages', () {
    test('the first load asks for the newest page and keeps the server count and thread info', () async {
      final api = PagedApi((call) => page(
        [comment('a', 1), comment('r1', 2, parent: 'a', thread: 'a'), comment('b', 3)],
        [thread('b', 0), thread('a', 7, 'RC')],
        next: 'NEXT',
        count: 42,
      ));
      final posts = PostEngagementCubit(api);
      final cubit = CommentsCubit(api, 'post', posts);
      await cubit.load();
      expect(api.calls.single.path, 'posts/post/comments/threads');
      expect(api.calls.single.query, {'order': 'newest', 'limit': 20, 'replies': 3});
      expect(cubit.state.items.map((c) => c.id), ['a', 'r1', 'b'], reason: 'shown oldest first');
      expect(cubit.state.nextCursor, 'NEXT');
      expect(cubit.state.count, 42);
      expect(cubit.state.threads['a']!.replyCount, 7);
      expect(cubit.state.threads['a']!.repliesCursor, 'RC');
      expect(posts.resolve(Entity({'_id': 'post'})).number('commentCount'), 42);
      await cubit.close();
      await posts.close();
    });

    test('earlier threads join without duplicates; a failure can be retried', () async {
      var fail = true;
      final server = threadsServer(25);
      final api = PagedApi((call) {
        if (call.query!['cursor'] != null && fail) {
          fail = false;
          throw const AppFailure('offline');
        }
        return server(call);
      });
      final posts = PostEngagementCubit(api);
      final cubit = CommentsCubit(api, 'post', posts);
      await cubit.load();
      expect(cubit.state.items, hasLength(20));
      await cubit.loadEarlier();
      expect(cubit.state.moreError, 'threads');
      expect(cubit.state.items, hasLength(20));
      expect(cubit.state.loadingMore, isEmpty);
      await cubit.loadEarlier();
      expect(cubit.state.moreError, isNull);
      expect(cubit.state.items.map((c) => c.id), [for (var i = 0; i < 25; i++) 't$i']);
      expect(cubit.state.nextCursor, isNull);
      expect(api.calls.last.query, {'order': 'newest', 'limit': 20, 'replies': 3, 'cursor': '20'});
      // At the end nothing more is asked for.
      final before = api.calls.length;
      await cubit.loadEarlier();
      expect(api.calls, hasLength(before));
      await cubit.close();
      await posts.close();
    });

    test('a reload re-fills every open thread (30 + 15 for 45), and no more', () async {
      final api = PagedApi(threadsServer(60));
      final posts = PostEngagementCubit(api);
      final cubit = CommentsCubit(api, 'post', posts);
      await cubit.load();
      await cubit.loadEarlier();
      await cubit.loadEarlier();
      expect(cubit.state.items, hasLength(60));
      api.calls.clear();
      // Pretend 15 threads were never opened: a reload of 45.
      final api45 = PagedApi(threadsServer(60));
      final c45 = CommentsCubit(api45, 'post', posts);
      c45.emit(CommentsState(items: cubit.state.items.skip(15).toList()));
      await c45.load();
      expect(api45.calls.map((c) => c.query!['limit']), [30, 15]);
      expect(c45.state.items, hasLength(45));
      expect(c45.state.nextCursor, '45');
      await cubit.load();
      expect(api.calls.map((c) => c.query!['limit']), [30, 30]);
      expect(cubit.state.items, hasLength(60));
      await c45.close();
      await cubit.close();
      await posts.close();
    });

    test('a thread\'s further replies use its cursor and keep the server\'s reply count', () async {
      final api = PagedApi((call) {
        if (call.path == 'posts/post/comments/threads') {
          return page([comment('a', 1), comment('r1', 2, parent: 'a', thread: 'a')], [thread('a', 3, 'RC')]);
        }
        expect(call.path, 'posts/post/comments/a/replies');
        expect(call.query, {'cursor': 'RC', 'limit': 50});
        return {
          'comments': [comment('r1', 2, parent: 'a', thread: 'a'), comment('r2', 3, parent: 'r1', thread: 'a'), comment('r3', 4, parent: 'a', thread: 'a')],
          'nextCursor': null,
          'replyCount': 3,
          'count': 4,
        };
      });
      final posts = PostEngagementCubit(api);
      final cubit = CommentsCubit(api, 'post', posts);
      await cubit.load();
      await cubit.loadReplies('a');
      expect(cubit.state.items.map((c) => c.id), ['a', 'r1', 'r2', 'r3']);
      expect(cubit.state.threads['a']!.repliesCursor, isNull);
      expect(cubit.state.threads['a']!.replyCount, 3);
      expect(cubit.state.count, 4);
      await cubit.loadReplies('a');
      expect(api.calls.where((c) => c.path.endsWith('/replies')), hasLength(1), reason: 'none left');
      await cubit.close();
      await posts.close();
    });
  });

  group('changes apply the server\'s comment', () {
    late PagedApi api;
    late PostEngagementCubit posts;
    late CommentsCubit cubit;
    late FutureOr<dynamic> Function(Call) onWrite;
    setUp(() async {
      api = PagedApi((call) {
        if (call.method == 'GET' && call.path == 'posts/post/comments/threads') {
          return page(
            [comment('a', 1), comment('r1', 2, parent: 'a', thread: 'a'), comment('b', 3)],
            [thread('b', 0), thread('a', 4, 'RC')],
            count: 10,
          );
        }
        if (call.method == 'GET' && call.path == 'posts/post') return {'_id': 'post', 'commentCount': 9};
        return onWrite(call);
      });
      posts = PostEngagementCubit(api);
      cubit = CommentsCubit(api, 'post', posts);
      await cubit.load();
      api.calls.clear();
    });
    tearDown(() async {
      await cubit.close();
      await posts.close();
    });

    test('a reply asks for the compact result, joins its thread and counts, without a reload', () async {
      onWrite = (call) => {'comment': comment('r9', 9, parent: 'r1', thread: 'a'), 'count': 11};
      await cubit.send({'text': 'hi', 'parentCommentId': 'r1'});
      final write = api.calls.single;
      expect(write.method, 'POST');
      expect(write.path, 'posts/post/comments');
      expect(write.query, {'result': 'comment'});
      expect(cubit.state.items.map((c) => c.id), ['a', 'r1', 'b', 'r9']);
      expect(cubit.state.threads['a']!.replyCount, 5);
      expect(cubit.state.threads['a']!.repliesCursor, 'RC');
      expect(cubit.state.count, 11);
      expect(posts.resolve(Entity({'_id': 'post'})).number('commentCount'), 11);
    });

    test('a new top-level comment starts its own thread', () async {
      onWrite = (call) => {'comment': comment('c', 9), 'count': 11};
      await cubit.send({'text': 'hi'});
      expect(cubit.state.threads['c']!.replyCount, 0);
      expect(cubit.state.items.last.id, 'c');
    });

    test('an edit replaces just that comment', () async {
      onWrite = (call) => {'comment': {...comment('r1', 2, parent: 'a', thread: 'a'), 'text': 'edited'}, 'count': 10};
      await cubit.edit('r1', {'text': 'edited'});
      expect(api.calls.first.query, {'result': 'comment'});
      expect(cubit.state.items.firstWhere((c) => c.id == 'r1').text('text'), 'edited');
      expect(cubit.state.items, hasLength(3));
    });

    test('an edit that can no longer be shown reads the comments again', () async {
      onWrite = (call) => {'comment': null, 'count': null};
      await cubit.edit('r1', {'text': 'edited'});
      expect(api.calls.where((c) => c.path == 'posts/post/comments/threads'), hasLength(1));
      expect(cubit.state.busy, isFalse);
    });

    test('a deleted reply leaves its thread with one reply fewer; a deleted thread goes with its replies', () async {
      onWrite = (call) => {'removedIds': ['r1'], 'count': 9};
      await cubit.remove('r1');
      expect(api.calls.first.query, {'result': 'comment'});
      expect(cubit.state.items.map((c) => c.id), ['a', 'b']);
      expect(cubit.state.threads['a']!.replyCount, 3);
      expect(cubit.state.count, 9);
      onWrite = (call) => {'removedIds': ['a'], 'count': 5};
      await cubit.remove('a');
      expect(cubit.state.items.map((c) => c.id), ['b']);
      expect(cubit.state.threads.containsKey('a'), isFalse);
      expect(posts.resolve(Entity({'_id': 'post'})).number('commentCount'), isNot(10));
    });

    test('a comment like takes the server\'s comment', () async {
      onWrite = (call) => {'comment': {...comment('b', 3), 'likes': ['viewer'], 'likeCount': 1}, 'count': 10};
      await cubit.toggleLike(cubit.state.items.firstWhere((c) => c.id == 'b'), 'viewer');
      expect(api.calls.single.path, 'posts/post/comments/b/like');
      expect(api.calls.single.query, {'result': 'comment'});
      expect(cubit.state.items.firstWhere((c) => c.id == 'b').number('likeCount'), 1);
    });
  });

  group('comment picture links', () {
    String link(int e, {String user = 'aaaaaaaaaaaaaaaaaaaaaaaa'}) {
      final payload = base64Url.encode(utf8.encode(jsonEncode({
        'r': '/api/v1/post-media/images/cccccccccccccccccccccccc/11111111-2222-4333-8444-555555555555.webp',
        'u': user, 'v': 0, 's': 's1', 'e': e,
      }))).replaceAll('=', '');
      return '/api/v1/post-media/open/$payload.c2lnbmF0dXJl/m.webp';
    }

    test('are renewed by reading that one comment; access ended gives no link', () async {
      final reads = <String>[];
      Object? answer;
      final store = ProtectedMediaStore(fetch: (_) async => throw const ProtectedMediaUnreachable())..useAccount('aaaaaaaaaaaaaaaaaaaaaaaa');
      ProtectedLinkRefresher refresher() => ProtectedLinkRefresher((path) async {
        reads.add(path);
        final a = answer;
        if (a is Exception) throw a;
        return answer;
      }, store, origin: 'https://api.test/api/v1');
      final old = readPrivateLink(link(1))!;
      answer = {'_id': 'c1', 'attachmentUrl': link(3)};
      expect(await refresher().renew(const ProtectedMediaSource.comment('p1', 'c1'), old), 'https://api.test${link(3)}');
      expect(reads, ['posts/p1/comments/c1']);
      for (final ended in <Object?>[const AppFailure('gone', status: 404), {'_id': 'c1'}, {'_id': 'c1', 'attachmentUrl': link(3, user: 'bbbbbbbbbbbbbbbbbbbbbbbb')}]) {
        answer = ended;
        expect(await refresher().renew(const ProtectedMediaSource.comment('p1', 'c1'), old), isNull, reason: '$ended');
      }
    });
  });

  group('comments sheet', () {
    Future<void> open(WidgetTester tester, Harness h) async {
      await h.mount(tester, width: 390);
      await tester.ensureVisible(find.byIcon(Icons.chat_bubble_outline_rounded).first);
      await tester.tap(find.byIcon(Icons.chat_bubble_outline_rounded).first);
      await tester.pumpAndSettle();
    }

    Json c(String id, String text, {String? parent, String thread = 'c1', int minute = 0}) => {
      'id': id,
      'authorId': {'id': 'maya', 'fullName': 'Maya'},
      'text': text,
      'parentCommentId': ?parent,
      'threadId': parent == null ? id : thread,
      'createdAt': at(minute),
      'likes': [],
      'likeCount': 0,
    };

    testWidgets('earlier comments load on request; a thread\'s further replies load on expand', (tester) async {
      final h = Harness(fixtures: {
        'posts/post-0/comments/threads': {
          'comments': [c('c1', 'Newest thread', minute: 5), c('r1', 'First reply', parent: 'c1', minute: 6)],
          'threads': [{'id': 'c1', 'replyCount': 4, 'repliesCursor': 'RC'}],
          'nextCursor': 'EARLIER',
          'count': 7,
        },
        'posts/post-0/comments/threads:EARLIER': {
          'comments': [c('c0', 'Older thread', minute: 1)],
          'threads': [{'id': 'c0', 'replyCount': 0, 'repliesCursor': null}],
          'nextCursor': null,
          'count': 7,
        },
        'posts/post-0/comments/c1/replies:RC': {
          'comments': [c('r2', 'Second reply', parent: 'c1', minute: 7), c('r3', 'Third reply', parent: 'r2', minute: 8)],
          'nextCursor': 'RC2',
          'replyCount': 4,
          'count': 7,
        },
      });
      await open(tester, h);
      expect(find.text('Newest thread'), findsOneWidget);
      expect(find.text('Older thread'), findsNothing);
      expect(find.text('Show all replies (4)'), findsOneWidget, reason: 'the server\'s count, not the loaded replies');

      await tester.tap(find.text('Load earlier comments'));
      await tester.pumpAndSettle();
      expect(h.calls.last.queryParameters, containsPair('cursor', 'EARLIER'));
      expect(find.text('Older thread'), findsOneWidget);
      expect(find.text('Load earlier comments'), findsNothing);
      expect(tester.getTopLeft(find.text('Older thread')).dy, lessThan(tester.getTopLeft(find.text('Newest thread')).dy));

      await tester.tap(find.text('Show all replies (4)'));
      await tester.pumpAndSettle();
      expect(h.calls.where((r) => r.path == 'posts/post-0/comments/c1/replies').single.queryParameters, containsPair('cursor', 'RC'));
      expect(find.text('Second reply'), findsOneWidget);
      expect(find.text('Third reply'), findsOneWidget, reason: 'a reply to a reply stays in its thread');
      expect(find.text('Load more replies (1)', skipOffstage: false), findsOneWidget);
      expect(tester.takeException(), isNull);
      await h.close(tester);
    });

    testWidgets('a reply page that fails can be tried again', (tester) async {
      final h = Harness(failing: {'posts/post-0/comments/c1/replies'}, fixtures: {
        'posts/post-0/comments/threads': {
          'comments': [c('c1', 'Thread', minute: 5), c('r1', 'First reply', parent: 'c1', minute: 6)],
          'threads': [{'id': 'c1', 'replyCount': 3, 'repliesCursor': 'RC'}],
          'nextCursor': null,
          'count': 4,
        },
      });
      await open(tester, h);
      await tester.tap(find.text('Show all replies (3)'));
      await tester.pumpAndSettle();
      final retry = find.text('Could not load replies. Try again', skipOffstage: false);
      expect(retry, findsOneWidget);
      expect(find.text('First reply'), findsOneWidget, reason: 'what was shown stays');
      await tester.ensureVisible(retry);
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(h.calls.where((r) => r.path == 'posts/post-0/comments/c1/replies'), hasLength(2));
      expect(find.text('Load earlier comments'), findsNothing);
      expect(tester.takeException(), isNull);
      await h.close(tester);
    });
  });
}
