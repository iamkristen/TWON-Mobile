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
import 'package:twon_mobile/features/feed/post_engagement_cubit.dart';
import 'api_session_test.dart' show MemoryStore, ApiAdapter;

/// Save Post: one server holds the member's saved posts; every screen shows the
/// same state, failures roll back with clear copy, and nothing is kept only on
/// the device (a restart reads the server again).
const me = 'aaaaaaaaaaaaaaaaaaaaaaaa';
const viewer = {'id': me, 'fullName': 'Kristen Lama', 'handle': 'kristen', 'country': 'NP'};

/// A fake TWON server with real saved-post state (like `post_bookmarks`).
class _Server {
  _Server({List<String>? feed, List<String>? saved}) : feed = feed ?? ['p1'], saved = saved ?? [];
  final List<String> feed;

  /// Newest saved first; a post id appears at most once (unique user+post).
  final List<String> saved;

  /// Posts the viewer can no longer see (deleted, private or blocked).
  final gone = <String>{};
  int pageSize = 20;

  /// Status for the next bookmark write (null: succeed). `applied`: the server
  /// made the change but the answer was lost (e.g. a 503 from a proxy).
  int? failWrite;
  bool applied = false, networkDown = false, readFails = false;

  /// Holds bookmark writes open until it completes (an in-flight request).
  Future<void>? hold;
  final calls = <RequestOptions>[];

  Json post(String id) => {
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
    'bookmarked': saved.contains(id),
  };

  Iterable<RequestOptions> to(String path, [String method = 'GET']) =>
      calls.where((r) => r.path == path && r.method == method);

  ResponseBody _ok(Object? data, {String? next}) => ResponseBody.fromString(
    jsonEncode({'success': true, 'data': data, 'meta': {'nextCursor': next}}),
    200,
    headers: {Headers.contentTypeHeader: ['application/json']},
  );
  ResponseBody _error(int status, String message, [String code = '']) => ResponseBody.fromString(
    jsonEncode({'success': false, 'error': {'message': message, 'code': code}}),
    status,
    headers: {Headers.contentTypeHeader: ['application/json']},
  );

  Future<ResponseBody> respond(RequestOptions r) async {
    calls.add(r);
    final path = r.path;
    if (path.endsWith('/bookmark')) {
      await hold;
      if (networkDown) throw DioException.connectionError(requestOptions: r, reason: 'offline');
      final id = path.split('/')[1];
      final put = r.method == 'PUT';
      final status = failWrite;
      if (status == null || applied) {
        if (put && gone.contains(id)) return _error(404, 'Post not found');
        saved.remove(id);
        if (put) saved.insert(0, id);
      }
      if (status != null) return _error(status, 'Server error');
      return _ok({'postId': id, 'bookmarked': put});
    }
    if (path == 'users/me') return _ok(viewer);
    if (path == 'posts/bookmarks') {
      // Like the Backend: page over saved rows, then leave out posts the
      // viewer can no longer see (so a page may hold fewer items).
      final start = int.tryParse('${r.queryParameters['cursor'] ?? 0}') ?? 0;
      final end = (start + pageSize).clamp(0, saved.length);
      final page = [for (final id in saved.sublist(start, end)) if (!gone.contains(id)) post(id)];
      return _ok(page, next: end < saved.length ? '$end' : null);
    }
    if (path == 'posts' || path.startsWith('posts/author/')) {
      return _ok([for (final id in feed) if (!gone.contains(id)) post(id)]);
    }
    if (path.startsWith('posts/') && path.split('/').length == 2) {
      if (readFails) throw DioException.connectionError(requestOptions: r, reason: 'offline');
      return _ok(post(path.split('/')[1]));
    }
    if (path == 'clans/c1') {
      return _ok({'id': 'c1', 'name': 'Night Wolves', 'handle': 'night-wolves', 'memberCount': 3});
    }
    return _ok(<Object>[]);
  }
}

class _App {
  _App(this.server) {
    store.value = {'accessToken': 't', 'refreshToken': 'r', 'user': viewer};
  }
  final _Server server;
  final store = MemoryStore();
  DioRepository? api;

  /// Mounts a fresh app (a cold start: nothing kept in memory).
  Future<void> start(WidgetTester tester) async {
    await stop(tester);
    final repo = DioRepository(baseUrl: 'https://test.invalid/api/v1', store: store);
    repo.dio.httpClientAdapter = ApiAdapter(server.respond);
    api = repo;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(TwonApp(api: repo, preferences: prefs));
    await tester.pumpAndSettle();
  }

  Future<void> stop(WidgetTester tester) async {
    final repo = api;
    if (repo == null) return;
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await repo.expired.close();
    await repo.tokensChanged.close();
    api = null;
  }

  Future<void> close(WidgetTester tester) async {
    await stop(tester);
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  }

  Future<void> go(WidgetTester tester, String location) async {
    GoRouter.of(tester.element(find.byType(Scaffold).first)).go(location);
    await tester.pumpAndSettle();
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

Json _post(String id, {bool? bookmarked}) => {
  'id': id,
  'body': 'Body of $id',
  'bookmarked': ?bookmarked,
};

Finder _saveButton() => find.text('Save');
Finder _savedButton() => find.text('Saved');

/// Brings a control into the middle of its list (clear of the floating bars), then taps it.
Future<void> _tapVisible(WidgetTester tester, Finder target) async {
  await Scrollable.ensureVisible(tester.element(target), alignment: 0.5);
  await tester.pumpAndSettle();
  await tester.tap(target);
}

void main() {
  group('toggleBookmark: no false success, no false failure', () {
    test('an uncertain failure the server did apply counts as a success', () async {
      final api = _Api((path, method) async {
        if (method == 'PUT') throw const AppFailure('Unavailable', status: 503);
        return _post('p1', bookmarked: true);
      });
      final posts = PostEngagementCubit(api);
      final source = Entity(_post('p1', bookmarked: false));
      await posts.toggleBookmark(source);
      expect(posts.resolve(source).flag('bookmarked'), isTrue);
      expect(api.calls, ['PUT posts/p1/bookmark', 'GET posts/p1']);
      expect(posts.state.busy, isEmpty);
      await posts.close();
    });

    test('an uncertain failure the server did not apply rolls back and reports', () async {
      final api = _Api((path, method) async {
        if (method == 'DELETE') throw const AppFailure('Unavailable', status: 500);
        return _post('p1', bookmarked: true);
      });
      final posts = PostEngagementCubit(api);
      final source = Entity(_post('p1', bookmarked: true));
      await expectLater(posts.toggleBookmark(source), throwsA(isA<AppFailure>()));
      expect(posts.resolve(source).flag('bookmarked'), isTrue);
      await posts.close();
    });

    test('a server that does not report saved state (older Backend) never shows a false save', () async {
      final api = _Api((path, method) async {
        if (method == 'PUT') throw const AppFailure('Unavailable', status: 502);
        return _post('p1'); // no `bookmarked` field at all
      });
      final posts = PostEngagementCubit(api);
      final source = Entity(_post('p1', bookmarked: false));
      await expectLater(posts.toggleBookmark(source), throwsA(isA<AppFailure>()));
      expect(posts.resolve(source).flag('bookmarked'), isFalse);
      await posts.close();
    });

    test('offline (no status) and the re-read fails too: rolls back', () async {
      final api = _Api((path, method) async => throw const AppFailure('Cannot reach TWON.'));
      final posts = PostEngagementCubit(api);
      final source = Entity(_post('p1', bookmarked: false));
      await expectLater(posts.toggleBookmark(source), throwsA(isA<AppFailure>()));
      expect(posts.resolve(source).flag('bookmarked'), isFalse);
      expect(posts.state.busy, isEmpty);
      await posts.close();
    });

    test('refusals (401 expired, 403 private/blocked, 404 deleted) roll back without a re-read', () async {
      for (final status in [401, 403, 404]) {
        final api = _Api((path, method) async => throw AppFailure('No', status: status));
        final posts = PostEngagementCubit(api);
        final source = Entity(_post('p1', bookmarked: false));
        await expectLater(posts.toggleBookmark(source), throwsA(isA<AppFailure>()));
        expect(posts.resolve(source).flag('bookmarked'), isFalse, reason: '$status');
        expect(api.calls, ['PUT posts/p1/bookmark'], reason: '$status');
        await posts.close();
      }
    });

    test('copies of one post on different screens resolve to the same saved state', () async {
      final posts = PostEngagementCubit(_Api((path, method) async => {'postId': 'p1', 'bookmarked': true}));
      final den = Entity({..._post('p1', bookmarked: false), 'clanId': 'c1'});
      final profile = Entity(_post('p1', bookmarked: false));
      await posts.toggleBookmark(den);
      expect(posts.resolve(profile).flag('bookmarked'), isTrue);
      expect(posts.resolve(den).flag('bookmarked'), isTrue);
      await posts.close();
    });

    test('failure copy is clear and never a raw transport message', () {
      String copy(AppFailure e, {bool saving = true}) => bookmarkFailureCopy(e, saving: saving);
      expect(copy(const AppFailure('x', status: 404)), 'This post is no longer available.');
      expect(copy(const AppFailure('x', status: 403)), 'This post is no longer available.');
      expect(copy(const AppFailure('x', status: 401)), 'Please sign in again to manage saved posts.');
      expect(copy(const AppFailure('x', status: 429)), 'Too many actions. Try again in a moment.');
      expect(copy(const AppFailure('x', status: 500)), startsWith('Couldn’t save this post.'));
      expect(copy(const AppFailure('x'), saving: false), startsWith('Couldn’t remove this saved post.'));
      expect(copy(const AppFailure('You can save up to 1000 posts.', status: 409, code: 'BOOKMARK_LIMIT')),
          'You can save up to 1000 posts.');
    });
  });

  group('screens', () {
    testWidgets('Den: save shows the filled icon, label and a subtle confirmation; unsave reverses', (tester) async {
      final semantics = tester.ensureSemantics();
      final server = _Server();
      final app = _App(server);
      await app.start(tester);
      expect(find.byIcon(Icons.bookmark_border_rounded), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp(r'^Save post')), findsOneWidget);
      await tester.tap(_saveButton());
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('bookmark-confirmation')), findsOneWidget);
      expect(find.text('Post saved'), findsOneWidget);
      expect(server.saved, ['p1']);
      expect(find.byIcon(Icons.bookmark_rounded), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp(r'^Remove saved post')), findsOneWidget);
      await tester.tap(_savedButton());
      await tester.pumpAndSettle();
      expect(find.text('Removed from saved posts'), findsOneWidget);
      expect(server.saved, isEmpty);
      expect(find.byIcon(Icons.bookmark_border_rounded), findsOneWidget);
      await app.close(tester);
      semantics.dispose();
    });

    testWidgets('rapid taps send one request and never duplicate the saved post', (tester) async {
      final server = _Server();
      final app = _App(server);
      await app.start(tester);
      final gate = Completer<void>();
      server.hold = gate.future;
      // A double tap in one frame, then more taps while the request is in flight.
      await tester.tap(_saveButton());
      await tester.tap(_saveButton());
      await tester.pump();
      await tester.tap(_savedButton(), warnIfMissed: false);
      await tester.pump();
      await tester.tap(_savedButton(), warnIfMissed: false);
      gate.complete();
      await tester.pumpAndSettle();
      expect(server.to('posts/p1/bookmark', 'PUT'), hasLength(1));
      expect(server.to('posts/p1/bookmark', 'DELETE'), isEmpty);
      expect(server.saved, ['p1']);
      await app.close(tester);
    });

    testWidgets('a deleted post: rolls back to outline with clear copy', (tester) async {
      final server = _Server();
      final app = _App(server);
      await app.start(tester);
      server.gone.add('p1');
      await tester.tap(_saveButton());
      await tester.pumpAndSettle();
      expect(find.text('This post is no longer available.'), findsOneWidget);
      expect(find.byIcon(Icons.bookmark_border_rounded), findsOneWidget);
      expect(server.saved, isEmpty);
      await app.close(tester);
    });

    testWidgets('backend error and offline: roll back, explain, no false "saved"', (tester) async {
      final server = _Server()..failWrite = 500;
      final app = _App(server);
      await app.start(tester);
      await tester.tap(_saveButton());
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('bookmark-error')), findsOneWidget);
      expect(find.textContaining('Couldn’t save this post.'), findsOneWidget);
      expect(find.text('Post saved'), findsNothing);
      expect(find.byIcon(Icons.bookmark_border_rounded), findsOneWidget);

      server
        ..failWrite = null
        ..networkDown = true
        ..readFails = true;
      await tester.tap(_saveButton());
      await tester.pumpAndSettle();
      expect(find.textContaining('Couldn’t save this post.'), findsOneWidget);
      expect(find.byIcon(Icons.bookmark_border_rounded), findsOneWidget);
      expect(server.saved, isEmpty);
      await app.close(tester);
    });

    testWidgets('a lost answer for a save the server applied still shows Saved (no false failure)', (tester) async {
      final server = _Server()
        ..failWrite = 503
        ..applied = true;
      final app = _App(server);
      await app.start(tester);
      await tester.tap(_saveButton());
      await tester.pumpAndSettle();
      expect(find.text('Post saved'), findsOneWidget);
      expect(find.byIcon(Icons.bookmark_rounded), findsOneWidget);
      expect(server.saved, ['p1']);
      await app.close(tester);
    });

    testWidgets('Den save → Saved lists it → unsave there removes it → Den shows outline → restart keeps it', (tester) async {
      final server = _Server();
      final app = _App(server);
      await app.start(tester);
      await tester.tap(_saveButton());
      await tester.pumpAndSettle();

      await app.go(tester, '/saved');
      expect(find.text('Body of p1'), findsOneWidget);
      expect(find.byIcon(Icons.bookmark_rounded), findsOneWidget);

      await app.go(tester, '/feed');
      expect(find.byIcon(Icons.bookmark_rounded), findsOneWidget, reason: 'Den still selected');

      // Cold start: the device kept nothing; the server's saved list remains.
      await app.start(tester);
      expect(find.byIcon(Icons.bookmark_rounded), findsOneWidget);
      await app.go(tester, '/saved');
      expect(find.text('Body of p1'), findsOneWidget);

      await tester.tap(_savedButton());
      await tester.pump();
      expect(find.text('Body of p1'), findsNothing, reason: 'gone from Saved at once');
      await tester.pumpAndSettle();
      expect(find.text('Removed from saved posts'), findsOneWidget);
      expect(find.text('No saved posts yet.'), findsOneWidget);
      expect(server.saved, isEmpty);

      await app.go(tester, '/feed');
      expect(find.byIcon(Icons.bookmark_border_rounded), findsOneWidget);

      await app.start(tester);
      expect(find.byIcon(Icons.bookmark_border_rounded), findsOneWidget, reason: 'unsave persists');
      await app.close(tester);
    });

    testWidgets('a failed unsave on Saved brings the post back', (tester) async {
      final server = _Server(saved: ['p1'])..failWrite = 500;
      final app = _App(server);
      await app.start(tester);
      await app.go(tester, '/saved');
      await tester.tap(_savedButton());
      await tester.pumpAndSettle();
      expect(find.text('Body of p1'), findsOneWidget);
      expect(find.textContaining('Couldn’t remove this saved post.'), findsOneWidget);
      expect(server.saved, ['p1']);
      await app.close(tester);
    });

    testWidgets('Saved pages through the server list and leaves out posts that are gone', (tester) async {
      final ids = [for (var i = 1; i <= 5; i++) 's$i'];
      final server = _Server(saved: ids)
        ..pageSize = 2
        ..gone.add('s2');
      final app = _App(server);
      await app.start(tester);
      await app.go(tester, '/saved');
      expect(find.text('Body of s1'), findsOneWidget);
      expect(find.text('Body of s2'), findsNothing);
      final list = find.descendant(of: find.byType(RefreshIndicator).last, matching: find.byType(Scrollable)).first;
      for (var i = 0; i < 2; i++) {
        await tester.scrollUntilVisible(find.text('Load more'), 300, scrollable: list);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Load more'));
        await tester.pumpAndSettle();
      }
      expect(find.text('Load more'), findsNothing);
      expect(find.text('Body of s2', skipOffstage: false), findsNothing);
      await tester.scrollUntilVisible(find.text('Body of s5'), 300, scrollable: list);
      expect(find.text('Body of s5'), findsOneWidget);
      expect(server.to('posts/bookmarks').map((r) => r.queryParameters['cursor']).toList(), [null, '2', '4']);
      await app.close(tester);
    });

    testWidgets('Profile and Clan posts share the state with Den and Saved', (tester) async {
      final server = _Server();
      final app = _App(server);
      await app.start(tester);

      await app.go(tester, '/profile');
      expect(find.text('Body of p1'), findsOneWidget);
      await _tapVisible(tester, _saveButton());
      await tester.pumpAndSettle();
      expect(server.saved, ['p1']);

      await app.go(tester, '/clans/c1');
      expect(find.text('Saved', skipOffstage: false), findsOneWidget, reason: 'Clan copy shows the Profile save');
      await _tapVisible(tester, find.text('Saved', skipOffstage: false));
      await tester.pumpAndSettle();
      expect(server.saved, isEmpty);

      await app.go(tester, '/feed');
      expect(find.byIcon(Icons.bookmark_border_rounded), findsOneWidget);
      await app.go(tester, '/saved');
      expect(find.text('No saved posts yet.'), findsOneWidget);
      await app.close(tester);
    });
  });
}
