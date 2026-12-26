import 'dart:async';
import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:twon_mobile/app.dart';
import 'package:twon_mobile/core/api.dart';
import 'package:twon_mobile/core/models.dart';
import 'package:twon_mobile/core/response_cache.dart';
import 'package:twon_mobile/features/auth/auth_cubit.dart';
import 'package:twon_mobile/features/feed/feed_pages.dart';
import 'package:twon_mobile/features/feed/post_drafts.dart';
import 'package:twon_mobile/features/feed/post_engagement_cubit.dart';
import 'package:twon_mobile/features/feed/post_limits.dart';
import 'api_session_test.dart' show MemoryStore, ApiAdapter;

/// POST-4E: following feed, saved posts (bookmarks) and local-only drafts.
const me = 'aaaaaaaaaaaaaaaaaaaaaaaa';
const other = 'bbbbbbbbbbbbbbbbbbbbbbbb';
const viewer = {'id': me, 'fullName': 'Kristen Lama', 'handle': 'kristen', 'country': 'NP'};

Json post(String id, {bool bookmarked = false}) => {
  'id': id,
  'body': 'Body of $id',
  'authorId': {'id': 'cccccccccccccccccccccccc', 'fullName': 'Aayush Shrestha', 'handle': 'aayush'},
  'type': 'general',
  'visibility': 'public',
  'createdAt': DateTime.now().subtract(const Duration(minutes: 5)).toIso8601String(),
  'likes': <String>[],
  'likeCount': 0,
  'commentCount': 0,
  'media': <String>[],
  'bookmarked': bookmarked,
};

class _Store implements PostDraftStore {
  String? value;
  bool failWrites = false;
  int writes = 0;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String v) async {
    writes++;
    if (failWrites) throw StateError('disk full');
    value = v;
  }

  @override
  Future<void> clear() async {
    if (failWrites) throw StateError('storage unavailable');
    value = null;
  }
}

class _Api implements AppRepository {
  _Api(this.respond);
  final Future<dynamic> Function(String, String) respond;
  final calls = <String>[];
  @override
  Future<dynamic> request(String path, {String method = 'GET', Object? body, Json? query, bool authenticated = true, CancelToken? cancel}) {
    calls.add('$method $path');
    return respond(path, method);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Harness {
  _Harness({this.following = const [], this.saved = const []}) {
    store.value = {'accessToken': 't', 'refreshToken': 'r', 'user': viewer};
    api = DioRepository(baseUrl: 'https://test.invalid/api/v1', store: store);
    api.dio.httpClientAdapter = ApiAdapter((r) async {
      calls.add(r);
      Object? data = [];
      if (r.path == 'users/me') {
        data = viewer;
      } else if (r.path == 'posts' && r.method == 'GET') {
        data = [post('p-everyone')];
      } else if (r.path == 'posts/following') {
        data = following;
      } else if (r.path == 'posts/bookmarks') {
        data = saved;
      } else if (r.path.endsWith('/bookmark')) {
        data = {'postId': r.path.split('/')[1], 'bookmarked': r.method == 'PUT'};
      } else if (r.path == 'posts' && r.method == 'POST') {
        data = {'id': 'published', ...asJson(r.data)};
      }
      return ResponseBody.fromString(jsonEncode({'success': true, 'data': data, 'meta': {'nextCursor': null}}), 200, headers: {
        Headers.contentTypeHeader: ['application/json'],
      });
    });
  }
  final List<Json> following, saved;
  final calls = <RequestOptions>[];
  final store = MemoryStore();
  late final DioRepository api;

  Iterable<RequestOptions> to(String path, [String method = 'GET']) => calls.where((r) => r.path == path && r.method == method);

  Future<void> mount(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(TwonApp(api: api, preferences: prefs));
    await tester.pumpAndSettle();
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
    await api.expired.close();
    await api.tokensChanged.close();
  }
}

Future<(DraftSave, PostDraft?)> _save(PostDrafts d, String account, String body, {String? id, String? clanId, String visibility = 'public'}) =>
    d.save(account, id: id, body: body, type: 'general', visibility: visibility, anonymous: false, clanId: clanId);

void main() {
  group('drafts store (D-P18 a: local only, per account)', () {
    late _Store store;
    late PostDrafts drafts;
    var now = DateTime.utc(2026, 12, 9, 12);
    setUp(() {
      now = DateTime.utc(2026, 12, 9, 12);
      store = _Store();
      drafts = PostDrafts(store, clock: () => now);
    });

    test('one account never sees another account\'s drafts', () async {
      await _save(drafts, me, 'mine');
      await _save(drafts, other, 'theirs');
      expect((await drafts.list(me)).map((d) => d.body), ['mine']);
      expect((await drafts.list(other)).map((d) => d.body), ['theirs']);
      expect(await drafts.list(''), isEmpty);
      // Deleting by id with the wrong account removes nothing.
      final theirs = (await drafts.list(other)).single;
      await drafts.delete(me, theirs.id);
      expect(await drafts.list(other), hasLength(1));
    });

    test('signed out: nothing is saved', () async {
      final (r, d) = await _save(drafts, '', 'text');
      expect(r, DraftSave.signedOut);
      expect(d, isNull);
      expect(store.writes, 0);
    });

    test('another account signing in keeps only its drafts; sign-out clears all', () async {
      await _save(drafts, me, 'mine');
      await _save(drafts, other, 'theirs');
      await drafts.keepOnly(other);
      expect(await drafts.list(me), isEmpty);
      expect(await drafts.list(other), hasLength(1));
      expect(store.value, isNot(contains('mine')));
      await drafts.clear();
      expect(store.value, isNull);
    });

    test('drafts are scoped to their composer (home vs clan)', () async {
      await _save(drafts, me, 'home');
      await _save(drafts, me, 'clan', clanId: 'dddddddddddddddddddddddd', visibility: 'clan');
      expect((await drafts.list(me)).map((d) => d.body), ['home']);
      expect((await drafts.list(me, clanId: 'dddddddddddddddddddddddd')).map((d) => d.body), ['clan']);
    });

    test('update keeps the id; newest first', () async {
      final (_, a) = await _save(drafts, me, 'first');
      now = now.add(const Duration(minutes: 1));
      await _save(drafts, me, 'second');
      now = now.add(const Duration(minutes: 1));
      final (r, updated) = await _save(drafts, me, 'first, edited', id: a!.id);
      expect(r, DraftSave.saved);
      expect(updated!.id, a.id);
      expect((await drafts.list(me)).map((d) => d.body), ['first, edited', 'second']);
    });

    test('empty text, the per-account maximum and the text limit', () async {
      expect((await _save(drafts, me, '   \n')).$1, DraftSave.empty);
      for (var i = 0; i < postDraftsMax; i++) {
        expect((await _save(drafts, me, 'd$i')).$1, DraftSave.saved);
      }
      expect((await _save(drafts, me, 'one more')).$1, DraftSave.full);
      // The maximum is per account.
      expect((await _save(drafts, other, 'theirs')).$1, DraftSave.saved);
      await drafts.clear();
      final (_, long) = await _save(drafts, me, 'x' * (postTextMax + 50));
      expect(long!.body.length, postTextMax);
    });

    test('malformed, foreign-shaped and expired entries are dropped on read', () async {
      final good = PostDraft(id: 'd-goodgood1', account: me, body: 'ok', type: 'general', visibility: 'public', anonymous: false, clanId: null, updatedAt: now);
      store.value = jsonEncode([
        good.toJson(),
        {...good.toJson(), 'id': 'd-old00001', 'updatedAt': now.subtract(postDraftMaxAge + const Duration(minutes: 1)).toIso8601String()},
        {...good.toJson(), 'id': 'd-badtype1', 'type': 'script'},
        {...good.toJson(), 'id': 'd-badvis01', 'visibility': 'everyone'},
        {...good.toJson(), 'id': '../../etc', 'body': 'bad id'},
        {...good.toJson(), 'id': 'd-badacct1', 'account': 'not-an-id'},
        {...good.toJson(), 'id': 'd-badclan1', 'clanId': 42},
        {...good.toJson(), 'id': 'd-badanon1', 'isAnonymous': 'yes'},
        {...good.toJson(), 'id': 'd-toolong1', 'body': 'x' * (postTextMax + 1)},
        'not a map',
      ]);
      expect((await drafts.list(me)).map((d) => d.id), ['d-goodgood1']);
      // The next write keeps only well-formed entries (nothing malformed survives on disk).
      await _save(drafts, me, 'another');
      expect(store.value, isNot(contains('not-an-id')));
      expect(store.value, isNot(contains('d-old00001')));
      expect((jsonDecode(store.value!) as List), hasLength(2));
      store.value = '{not json';
      expect(await drafts.list(me), isEmpty);
    });

    test('drafts never keep media: only text and choices are written', () async {
      await _save(drafts, me, 'text only');
      final stored = (jsonDecode(store.value!) as List).single as Map;
      expect(stored.keys.toSet(), {'id', 'account', 'body', 'type', 'visibility', 'isAnonymous', 'clanId', 'updatedAt'});
    });

    test('a failed write is reported, not thrown, and nothing is lost', () async {
      await _save(drafts, me, 'kept');
      store.failWrites = true;
      final (r, d) = await _save(drafts, me, 'not kept');
      expect(r, DraftSave.failed);
      expect(d, isNull);
      expect((await drafts.list(me)).map((d) => d.body), ['kept']);
      expect(await drafts.delete(me, (await drafts.list(me)).single.id), isFalse);
    });

    test('draft ids are random and well-formed', () {
      final ids = {for (var i = 0; i < 200; i++) newDraftId()};
      expect(ids, hasLength(200));
      expect(ids.every((id) => RegExp(r'^[A-Za-z0-9-]{8,64}$').hasMatch(id)), isTrue);
    });
  });

  group('sign-in and sign-out wiring', () {
    late PostDrafts saved;
    setUp(() => saved = PostDrafts.shared);
    tearDown(() => PostDrafts.shared = saved);

    test('signing out removes every draft from the device', () async {
      final store = _Store();
      PostDrafts.shared = PostDrafts(store);
      await _save(PostDrafts.shared, me, 'mine');
      final auth = AuthCubit(_Harness().api);
      await auth.bootstrap();
      expect(await PostDrafts.shared.list(me), hasLength(1));
      await auth.logout();
      expect(auth.state.status, AuthStatus.signedOut);
      expect(store.value, isNull);
      await auth.close();
    });

    test('restoring a session keeps only that account\'s drafts', () async {
      final store = _Store();
      PostDrafts.shared = PostDrafts(store);
      await _save(PostDrafts.shared, other, 'previous account');
      await _save(PostDrafts.shared, me, 'mine');
      final auth = AuthCubit(_Harness().api);
      await auth.bootstrap();
      expect(await PostDrafts.shared.list(other), isEmpty);
      expect(await PostDrafts.shared.list(me), hasLength(1));
      expect(store.value, isNot(contains('previous account')));
      await auth.close();
    });
  });

  group('bookmark toggle (D-P17 a)', () {
    test('saves with PUT, removes with DELETE', () async {
      final api = _Api((path, method) async => {'postId': 'p1', 'bookmarked': method == 'PUT'});
      final posts = PostEngagementCubit(api);
      final source = Entity(post('p1'));
      await posts.toggleBookmark(source);
      expect(posts.resolve(source).flag('bookmarked'), isTrue);
      await posts.toggleBookmark(source);
      expect(posts.resolve(source).flag('bookmarked'), isFalse);
      expect(api.calls, ['PUT posts/p1/bookmark', 'DELETE posts/p1/bookmark']);
      await posts.close();
    });

    test('a refusal (404 not visible, 409 limit) rolls back; no re-read', () async {
      for (final status in [404, 409]) {
        final api = _Api((path, method) async => throw AppFailure('No', status: status));
        final posts = PostEngagementCubit(api);
        final source = Entity(post('p1'));
        await expectLater(posts.toggleBookmark(source), throwsA(isA<AppFailure>()));
        expect(posts.resolve(source).flag('bookmarked'), isFalse);
        expect(api.calls, ['PUT posts/p1/bookmark']);
        expect(posts.state.busy, isEmpty);
        await posts.close();
      }
    });

    test('an uncertain outcome (503) re-reads the post for the truth', () async {
      final api = _Api((path, method) async {
        if (method == 'PUT') throw const AppFailure('Unavailable', status: 503);
        return post('p1', bookmarked: true);
      });
      final posts = PostEngagementCubit(api);
      final source = Entity(post('p1'));
      // The server holds the save: that is a success, not an error.
      await posts.toggleBookmark(source);
      expect(api.calls, ['PUT posts/p1/bookmark', 'GET posts/p1']);
      expect(posts.resolve(source).flag('bookmarked'), isTrue);
      await posts.close();
    });

    test('duplicate taps make one request', () async {
      final response = Completer<dynamic>();
      final api = _Api((path, method) => response.future);
      final posts = PostEngagementCubit(api);
      final source = Entity(post('p1'));
      final first = posts.toggleBookmark(source);
      await posts.toggleBookmark(source);
      expect(api.calls, hasLength(1));
      response.complete({'postId': 'p1', 'bookmarked': true});
      await first;
      expect(posts.state.busy, isEmpty);
      await posts.close();
    });

    test('a response for a signed-out session cannot repopulate the cache', () async {
      final response = Completer<dynamic>();
      final posts = PostEngagementCubit(_Api((path, method) => response.future));
      final pending = posts.toggleBookmark(Entity(post('p1')));
      posts.reset();
      response.complete({'postId': 'p1', 'bookmarked': true});
      await pending;
      expect(posts.state.posts, isEmpty);
      await posts.close();
    });
  });

  test('the following feed and the saved list are never cached on the device', () {
    for (final path in ['posts/following', 'posts/bookmarks', 'posts/aaaaaaaaaaaaaaaaaaaaaaaa/bookmark']) {
      expect(ResponseCache.cacheable(path, null), isFalse, reason: path);
      expect(ResponseCache.cacheable(path, {'limit': 20}), isFalse, reason: path);
    }
  });

  group('screens', () {
    late PostDrafts saved;
    late _Store store;
    setUp(() {
      saved = PostDrafts.shared;
      store = _Store();
      PostDrafts.shared = PostDrafts(store);
    });
    tearDown(() => PostDrafts.shared = saved);

    testWidgets('Following reads posts/following (never cached); Everyone returns to posts', (tester) async {
      final h = _Harness(following: [post('p-followed')]);
      await h.mount(tester);
      expect(h.to('posts/following'), isEmpty);
      expect(find.text('Body of p-everyone'), findsOneWidget);
      await tester.tap(find.text('Following'));
      await tester.pumpAndSettle();
      expect(h.to('posts/following'), hasLength(1));
      expect(find.text('Body of p-followed'), findsOneWidget);
      expect(find.text('Body of p-everyone'), findsNothing);
      await tester.tap(find.text('Everyone'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Following'));
      await tester.pumpAndSettle();
      // Read from the server again each time.
      expect(h.to('posts/following'), hasLength(2));
      await h.close(tester);
    });

    testWidgets('an empty following feed explains how to fill it', (tester) async {
      final h = _Harness();
      await h.mount(tester);
      await tester.tap(find.text('Following'));
      await tester.pumpAndSettle();
      expect(find.text('Nothing from your pack yet.'), findsOneWidget);
      await h.close(tester);
    });

    testWidgets('Save on a post: PUT, then "Saved" with an accessible label; again: DELETE', (tester) async {
      final semantics = tester.ensureSemantics();
      final h = _Harness();
      await h.mount(tester);
      expect(find.bySemanticsLabel(RegExp(r'^Save post')), findsOneWidget);
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(h.to('posts/p-everyone/bookmark', 'PUT'), hasLength(1));
      expect(find.text('Saved'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp(r'^Remove saved post')), findsOneWidget);
      await tester.tap(find.text('Saved'));
      await tester.pumpAndSettle();
      expect(h.to('posts/p-everyone/bookmark', 'DELETE'), hasLength(1));
      expect(find.text('Save'), findsOneWidget);
      await h.close(tester);
      semantics.dispose();
    });

    testWidgets('Saved posts reads posts/bookmarks from the server; empty state', (tester) async {
      final h = _Harness(saved: [post('p-saved', bookmarked: true)]);
      await h.mount(tester);
      GoRouter.of(tester.element(find.byType(FeedTimeline))).go('/saved');
      await tester.pumpAndSettle();
      expect(h.to('posts/bookmarks'), hasLength(1));
      expect(find.text('Body of p-saved'), findsOneWidget);
      expect(find.text('Saved'), findsOneWidget);
      await h.close(tester);

      final empty = _Harness();
      await empty.mount(tester);
      GoRouter.of(tester.element(find.byType(FeedTimeline))).go('/saved');
      await tester.pumpAndSettle();
      expect(find.text('No saved posts yet.'), findsOneWidget);
      await empty.close(tester);
    });

    Future<void> openEditor(WidgetTester tester) async {
      await tester.tap(find.text('What’s on your mind?'));
      await tester.pumpAndSettle();
      expect(find.byType(PostEditor), findsOneWidget);
    }

    testWidgets('Save as draft keeps it on the device only: no upload, no post', (tester) async {
      final h = _Harness();
      await h.mount(tester);
      await openEditor(tester);
      await tester.enterText(find.byType(TextField).first, 'Half a thought.');
      await tester.pump();
      final before = h.calls.length;
      await tester.ensureVisible(find.byKey(const Key('save-draft')));
      await tester.tap(find.byKey(const Key('save-draft')));
      await tester.pumpAndSettle();
      expect(h.calls.skip(before).where((r) => r.method != 'GET'), isEmpty);
      expect(h.calls.where((r) => r.path.contains('upload') || r.path.contains('media')), isEmpty);
      expect(find.byType(PostEditor), findsNothing);
      expect((await PostDrafts.shared.list(me)).single.body, 'Half a thought.');
      await h.close(tester);
    });

    testWidgets('resume a draft, then publish: the draft is deleted after the post', (tester) async {
      await _save(PostDrafts.shared, me, 'Resume me.');
      final h = _Harness();
      await h.mount(tester);
      await openEditor(tester);
      await tester.tap(find.byKey(const Key('post-drafts')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Resume me.'));
      await tester.pumpAndSettle();
      expect(find.text('Update draft'), findsOneWidget);
      expect(h.to('posts', 'POST'), isEmpty);
      await tester.ensureVisible(find.text('Share with the pack'));
      await tester.tap(find.text('Share with the pack'));
      await tester.pumpAndSettle();
      expect(asJson(h.to('posts', 'POST').single.data)['body'], 'Resume me.');
      expect(await PostDrafts.shared.list(me), isEmpty);
      await h.close(tester);
    });

    testWidgets('a draft is deleted only when the member deletes it', (tester) async {
      await _save(PostDrafts.shared, me, 'Delete me.');
      final h = _Harness();
      await h.mount(tester);
      await openEditor(tester);
      await tester.tap(find.byKey(const Key('post-drafts')));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Delete draft'));
      await tester.pumpAndSettle();
      expect(await PostDrafts.shared.list(me), isEmpty);
      expect(h.calls.where((r) => r.method != 'GET'), isEmpty);
      await h.close(tester);
    });
  });
}
