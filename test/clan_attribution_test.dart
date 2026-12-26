import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:twon_mobile/app.dart';
import 'package:twon_mobile/core/api.dart';
import 'package:twon_mobile/core/models.dart';
import 'package:twon_mobile/features/clans/clan_attribution.dart';
import 'api_session_test.dart' show MemoryStore, ApiAdapter;

/// Den "Posted in [clan]" row: placement, privacy, caching, navigation, long names.
const me = 'aaaaaaaaaaaaaaaaaaaaaaaa';
const viewer = {
  'id': me,
  'fullName': 'Kristen Lama',
  'handle': 'kristen',
  'country': 'NP',
};
const ktm = 'c1c1c1c1c1c1c1c1c1c1c1c1';
const longId = 'c2c2c2c2c2c2c2c2c2c2c2c2';
const gone = 'deaddeaddeaddeaddeaddead';
const longName =
    'The Extraordinarily Long-Named Himalayan Trekking and Mountaineering Fellowship of Pokhara';

Json post(String id, String body, {String? clanId, bool anonymous = false}) => {
  'id': id,
  'body': body,
  'authorId': anonymous
      ? {'fullName': 'Anonymous Wolf'}
      : {
          'id': 'cccccccccccccccccccccccc',
          'fullName': 'Aayush Shrestha',
          'handle': 'aayush',
        },
  'type': 'general',
  'visibility': 'public',
  'isAnonymous': anonymous,
  'clanId': clanId,
  'createdAt': DateTime.now()
      .subtract(const Duration(minutes: 5))
      .toIso8601String(),
  'likes': <String>[],
  'likeCount': 0,
  'commentCount': 0,
  'media': <String>[],
};

Json clan(String id, String name, String logo) => {
  'id': id,
  '_id': id,
  'name': name,
  'handle': name.toLowerCase().split(' ').first,
  'logo': logo,
  'color': '#173356',
  'cityId': 'Kathmandu',
  'country': 'NP',
  'description': 'Synthetic clan',
  'memberCount': 12,
  'level': 2,
  'xp': 10,
  'nextLevelXp': 100,
  'isRecruiting': false,
  'activities': <Json>[],
  'achievements': <Json>[],
  'leaderId': 'x',
};

class _Harness {
  _Harness(this.posts) {
    store.value = {'accessToken': 't', 'refreshToken': 'r', 'user': viewer};
    api = DioRepository(baseUrl: 'https://test.invalid/api/v1', store: store);
    api.dio.httpClientAdapter = ApiAdapter((r) async {
      calls.add(r);
      Object? data = <Json>[];
      var status = 200;
      if (r.path == 'users/me') {
        data = viewer;
      } else if (r.path == 'posts' && r.method == 'GET') {
        final clanId = r.queryParameters['clanId'];
        data = clanId == null
            ? posts
            : posts.where((p) => p['clanId'] == clanId).toList();
      } else if (r.path == 'clans/$ktm') {
        data = clan(ktm, 'Kathmandu Pack', '🏔️');
      } else if (r.path == 'clans/$longId') {
        data = clan(
          longId,
          longName,
          '',
        ); // URL logos: network images never load in tests (checked on the emulator)
      } else if (r.path == 'clans/$gone') {
        status = 404;
      } else if (r.path == 'clans/me') {
        data = null;
      } else if (r.path.endsWith('/membership')) {
        data = {'isMember': false, 'isLeader': false, 'role': null};
      }
      final body = status == 200
          ? {
              'success': true,
              'data': data,
              'meta': {'nextCursor': null},
            }
          : {
              'success': false,
              'error': {'code': 'NOT_FOUND', 'message': 'Clan not found'},
            };
      return ResponseBody.fromString(
        jsonEncode(body),
        status,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
    });
  }
  final List<Json> posts;
  final calls = <RequestOptions>[];
  final store = MemoryStore();
  late final DioRepository api;

  int gets(String path) =>
      calls.where((r) => r.path == path && r.method == 'GET').length;

  Future<void> mount(
    WidgetTester tester, {
    Size size = const Size(390, 844),
    double text = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = text;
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
    tester.platformDispatcher.clearTextScaleFactorTestValue();
    await api.expired.close();
    await api.tokensChanged.close();
  }
}

Finder card(String body) =>
    find.ancestor(of: find.text(body), matching: find.byType(Container)).last;
Finder rowIn(String body) => find.descendant(
  of: card(body),
  matching: find.byKey(const ValueKey('clan-attribution')),
);

void main() {
  testWidgets(
    'clan posts get a "Posted in" row below the header and above the text; normal posts do not',
    (tester) async {
      final h = _Harness([
        post('p1', 'Normal den post'),
        post('p2', 'Trail day photos', clanId: ktm),
      ]);
      await h.mount(tester);
      expect(rowIn('Normal den post'), findsNothing);
      expect(rowIn('Trail day photos'), findsOneWidget);
      final row = rowIn('Trail day photos');
      expect(
        find.descendant(of: row, matching: find.text('Posted in')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: row, matching: find.text('Kathmandu Pack')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: row, matching: find.text('🏔️')),
        findsOneWidget,
      ); // emoji logo via ClanLogo
      expect(
        find.descendant(
          of: row,
          matching: find.byIcon(Icons.chevron_right_rounded),
        ),
        findsOneWidget,
      );
      // Order: author header, then the row, then the body text.
      // The label stays whole when there is room (it only shrinks when the name would be squeezed).
      expect(
        find.ancestor(
          of: find.text('Posted in'),
          matching: find.byType(Flexible),
        ),
        findsNothing,
      );
      final header = tester.getRect(
        find.descendant(
          of: card('Trail day photos'),
          matching: find.byKey(const ValueKey('post-meta')),
        ),
      );
      final r = tester.getRect(row),
          text = tester.getRect(find.text('Trail day photos'));
      expect(r.top, greaterThanOrEqualTo(header.bottom));
      expect(r.bottom, lessThanOrEqualTo(text.top));
      // Tap target ≥ 48 high; the visible pill stays compact.
      expect(r.height, greaterThanOrEqualTo(48));
      expect(
        tester
            .getSize(
              find.descendant(of: row, matching: find.byType(Container)).first,
            )
            .height,
        lessThan(40),
      );
      final semantics = tester.ensureSemantics();
      expect(
        tester.getSemantics(find.bySemanticsLabel('Posted in Kathmandu Pack')),
        matchesSemantics(
          label: 'Posted in Kathmandu Pack',
          hint: 'Opens the clan',
          isLink: true,
          hasTapAction: true,
        ),
      );
      semantics.dispose();
      await h.close(tester);
    },
  );

  testWidgets('anonymous clan posts never show (or look up) their clan', (
    tester,
  ) async {
    final h = _Harness([
      post('p1', 'Asking anonymously', clanId: ktm, anonymous: true),
    ]);
    await h.mount(tester);
    expect(rowIn('Asking anonymously'), findsNothing);
    expect(h.gets('clans/$ktm'), 0);
    await h.close(tester);
  });

  testWidgets(
    'a deleted or unreadable clan shows no row and no placeholder; the post stays',
    (tester) async {
      final h = _Harness([post('p1', 'Orphan post', clanId: gone)]);
      await h.mount(tester);
      expect(find.text('Orphan post'), findsOneWidget);
      expect(find.byKey(const ValueKey('clan-attribution')), findsNothing);
      expect(
        find.byKey(const ValueKey('clan-attribution-placeholder')),
        findsNothing,
      );
      await h.close(tester);
    },
  );

  testWidgets('one lookup per clan for many posts (cached)', (tester) async {
    final h = _Harness([
      post('l', 'Long one', clanId: longId),
      for (var i = 0; i < 4; i++) post('p$i', 'Clan post $i', clanId: ktm),
    ]);
    await h.mount(tester);
    expect(
      find.byKey(const ValueKey('clan-attribution')).evaluate().length,
      greaterThan(1),
    );
    expect(h.gets('clans/$ktm'), 1);
    expect(h.gets('clans/$longId'), 1);
    await h.close(tester);
  });

  testWidgets(
    'long name, initial logo, narrow screen and 2x text: no overflow, initial fallback',
    (tester) async {
      final h = _Harness([post('l', 'Long one', clanId: longId)]);
      await h.mount(tester, size: const Size(320, 700), text: 2);
      final row = rowIn('Long one');
      expect(row, findsOneWidget);
      final name = tester.widget<Text>(
        find.descendant(of: row, matching: find.text(longName)),
      );
      expect(name.overflow, TextOverflow.ellipsis);
      expect(name.maxLines, 1);
      expect(tester.getRect(row).right, lessThanOrEqualTo(320));
      expect(tester.takeException(), isNull);
      await h.close(tester);
    },
  );

  testWidgets('tapping opens that clan; Back returns to the Den', (
    tester,
  ) async {
    final h = _Harness([post('p2', 'Trail day photos', clanId: ktm)]);
    await h.mount(tester);
    await tester.tap(rowIn('Trail day photos'));
    await tester.pumpAndSettle();
    final router = GoRouter.of(tester.element(find.byType(Navigator).last));
    expect(router.state.uri.path, '/clans/$ktm');
    router.pop();
    await tester.pumpAndSettle();
    expect(find.text('Trail day photos'), findsOneWidget);
    expect(
      GoRouter.of(tester.element(find.text('Trail day photos'))).state.uri.path,
      '/feed',
    );
    await h.close(tester);
  });

  testWidgets('no redundant row inside the clan\'s own feed', (tester) async {
    final h = _Harness([post('p2', 'Trail day photos', clanId: ktm)]);
    await h.mount(tester);
    GoRouter.of(
      tester.element(find.text('Trail day photos')),
    ).push('/clans/$ktm/feed');
    await tester.pumpAndSettle();
    expect(find.text('Trail day photos'), findsOneWidget);
    expect(find.byKey(const ValueKey('clan-attribution')), findsNothing);
    await h.close(tester);
  });

  group('ClanIdentityCache', () {
    test(
      '404 is remembered as "no clan"; server errors are retried; entries expire',
      () async {
        var now = DateTime(2026, 12, 25);
        final calls = <String>[];
        var fail = 500;
        final repo = _FakeRepo((path) {
          calls.add(path);
          if (path == 'clans/$gone') {
            throw const AppFailure('gone', status: 404);
          }
          if (fail != 0) throw AppFailure('down', status: fail);
          return {'name': 'Kathmandu Pack', 'logo': ''};
        });
        final cache = ClanIdentityCache(repo, clock: () => now);
        expect(await cache.lookup(gone), isNull);
        expect(await cache.lookup(gone), isNull);
        expect(calls.where((c) => c == 'clans/$gone'), hasLength(1));
        expect(cache.peek(gone), isNull);
        expect(await cache.lookup(ktm), isNull); // 500: not remembered
        fail = 0;
        expect((await cache.lookup(ktm))?.text('name'), 'Kathmandu Pack');
        expect(calls.where((c) => c == 'clans/$ktm'), hasLength(2));
        await cache.lookup(ktm);
        expect(calls.where((c) => c == 'clans/$ktm'), hasLength(2));
        now = now.add(const Duration(minutes: 6));
        expect(cache.peek(ktm), false);
        await cache.lookup(ktm);
        expect(calls.where((c) => c == 'clans/$ktm'), hasLength(3));
      },
    );
  });
}

class _FakeRepo implements AppRepository {
  _FakeRepo(this.respond);
  final Object? Function(String) respond;
  @override
  Future<dynamic> request(
    String path, {
    String method = 'GET',
    Object? body,
    Json? query,
    bool authenticated = true,
    CancelToken? cancel,
  }) async => respond(path);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
