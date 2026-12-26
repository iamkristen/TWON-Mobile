import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:twon_mobile/app.dart';
import 'package:twon_mobile/core/api.dart';
import 'package:twon_mobile/core/models.dart';
import 'package:twon_mobile/features/clans/clan_pages.dart';
import 'package:twon_mobile/features/feed/feed_pages.dart';
import 'api_session_test.dart' show MemoryStore, ApiAdapter;

/// Clan page: header, then the clan's own posts in one scrolling list.
const me = 'aaaaaaaaaaaaaaaaaaaaaaaa';
const viewer = {'id': me, 'fullName': 'Kristen Lama', 'handle': 'kristen', 'country': 'NP'};
const clanId = 'c1c1c1c1c1c1c1c1c1c1c1c1';

Json post(int n) => {
  'id': 'p${n.toString().padLeft(3, '0')}',
  'body': 'Clan post $n',
  'authorId': {'id': 'cccccccccccccccccccccccc', 'fullName': 'Aayush Shrestha', 'handle': 'aayush'},
  'type': 'general',
  'visibility': n == 2 ? 'clan' : 'public',
  'clanId': clanId,
  'createdAt': DateTime.now().subtract(Duration(minutes: 5 + n)).toIso8601String(),
  'likes': <String>[],
  'likeCount': 0,
  'commentCount': 0,
  'media': <String>[],
};

Json clan({List<Json> activities = const []}) => {
  'id': clanId, '_id': clanId, 'name': 'Kathmandu Pack', 'handle': 'ktm_pack', 'logo': '🏔️', 'color': '#173356',
  'cityId': 'Kathmandu', 'country': 'Nepal', 'description': 'Weekend treks and momo nights.', 'memberCount': 128,
  'level': 4, 'xp': 10, 'nextLevelXp': 100, 'isRecruiting': true, 'activities': activities, 'achievements': <Json>[],
  'leaderId': 'x', 'clanRules': 'Be kind.', 'joinRequirements': {'requireApproval': false},
};

class _Harness {
  _Harness({this.member = true, this.leader = false, this.total = 25, this.activities = const []}) {
    store.value = {'accessToken': 't', 'refreshToken': 'r', 'user': viewer};
    api = DioRepository(baseUrl: 'https://test.invalid/api/v1', store: store);
    api.dio.httpClientAdapter = ApiAdapter((r) async {
      calls.add(r);
      Object? data = <Json>[];
      Json meta = {'nextCursor': null};
      var status = 200;
      if (r.path == 'users/me') {
        data = viewer;
      } else if (r.path == 'posts' && r.method == 'GET') {
        final cursor = r.queryParameters['cursor'];
        if (cursor != null && failNext) {
          failNext = false;
          status = 503;
        } else {
          final start = cursor == null ? 0 : int.parse('$cursor');
          final rows = [for (var i = 1; i <= total; i++) post(i)];
          final page = rows.skip(start).take(10).toList();
          data = page;
          meta = {'nextCursor': start + page.length < rows.length ? '${start + page.length}' : null};
        }
      } else if (r.path == 'clans/$clanId') {
        data = clan(activities: activities);
      } else if (r.path == 'clans/$clanId/membership') {
        data = {
          'isMember': member, 'isLeader': leader, 'role': member ? (leader ? 'leader' : 'member') : null,
          'title': 'Howler', 'titleScore': 40, 'titleProgress': 40, 'canEditClan': leader, 'canInvite': leader,
        };
      } else if (r.path == 'clans/me') {
        data = null;
      }
      final body = status == 200
          ? {'success': true, 'data': data, 'meta': meta}
          : {'success': false, 'error': {'code': 'UNAVAILABLE', 'message': 'Service unavailable'}};
      return ResponseBody.fromString(jsonEncode(body), status, headers: {
        Headers.contentTypeHeader: ['application/json'],
      });
    });
  }
  final bool member, leader;
  final int total;
  final List<Json> activities;
  bool failNext = false;
  final calls = <RequestOptions>[];
  final store = MemoryStore();
  late final DioRepository api;

  Iterable<RequestOptions> gets(String path) => calls.where((r) => r.path == path && r.method == 'GET');

  Future<void> mount(WidgetTester tester, {Size size = const Size(390, 844), double text = 1}) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = text;
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(TwonApp(api: api, preferences: prefs));
    await tester.pumpAndSettle();
    calls.clear(); // count only what the clan page itself requests (not the Den home feed)
    GoRouter.of(tester.element(find.byType(Navigator).last)).push('/clans/$clanId');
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

Finder get list => find.byType(Scrollable).last;

void main() {
  testWidgets('member: header, actions, then the clan\'s own posts below it (no "Posted in" rows)', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    expect(find.text('Kathmandu Pack'), findsWidgets);
    expect(find.text('@ktm_pack'), findsOneWidget);
    expect(find.text("You're a member · Howler"), findsOneWidget);
    expect(find.text('Write a post'), findsOneWidget);
    expect(find.text('Members'), findsOneWidget);
    expect(find.text('Your title · Howler'), findsOneWidget);
    expect(find.text('Clan rules'), findsOneWidget);
    // The posts follow in the same list.
    await tester.scrollUntilVisible(find.text('Clan post 1'), 300, scrollable: list);
    expect(find.text('Clan posts'), findsOneWidget);
    expect(find.byType(PostCard), findsWidgets);
    expect(find.byKey(const ValueKey('clan-attribution')), findsNothing);
    // Only this clan's posts, never the unfiltered Den feed; no separate posts screen.
    expect(h.gets('posts').every((r) => r.queryParameters['clanId'] == clanId), isTrue);
    expect(h.gets('posts'), isNotEmpty);
    await tester.scrollUntilVisible(find.text('Clan post 2'), 300, scrollable: list);
    expect(find.text('Clan post 2'), findsOneWidget); // a clan-only post the server returned
    await h.close(tester);
  });

  testWidgets('compact hero (WebApp identity section): clan colour into navy, logo beside name, handle, place and level only', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    final hero = tester.getRect(find.byKey(const ValueKey('clan-hero')));
    final logo = tester.getRect(find.byKey(const ValueKey('clan-hero-logo')));
    final name = tester.getRect(find.text('Kathmandu Pack').last);
    // One panel: the logo sits beside the name, inside the hero.
    expect(hero.contains(logo.center), isTrue);
    expect(logo.right, lessThan(name.left));
    expect(name.top, lessThan(logo.bottom));
    expect(find.text('CLAN'), findsOneWidget);
    // The clan's picture is drawn once, in the logo tile.
    expect(find.text('🏔️'), findsOneWidget);
    expect(find.byType(ClanBanner), findsNothing);
    // The clan's own colour, fading into Midnight navy.
    final wash = tester.widget<DecoratedBox>(find.byKey(const ValueKey('clan-hero-wash')));
    expect((wash.decoration as BoxDecoration).color, const Color(0xff173356));
    // Handle, place, level and members, announced as one phrase.
    expect(find.text('@ktm_pack'), findsOneWidget);
    expect(find.text('Kathmandu, Nepal'), findsOneWidget);
    expect(find.text('Lvl 4'), findsOneWidget);
    expect(
      tester.getSemantics(find.byKey(const ValueKey('clan-hero-meta'))).label,
      '@ktm_pack · Kathmandu, Nepal · Level 4',
    );
    // Identity only in the coloured hero: status, members, description and
    // actions follow below it, each shown once.
    for (final below in [
      find.text("You're a member · Howler"),
      find.text('128 members'),
      find.text('Weekend treks and momo nights.'),
      find.text('Write a post'),
      find.text('Members'),
      find.byTooltip('More clan actions'),
    ]) {
      expect(below, findsOneWidget);
      expect(tester.getRect(below).top, greaterThan(hero.bottom));
    }
    expect(find.descendant(of: find.byKey(const ValueKey('clan-hero')), matching: find.byType(ButtonStyleButton)), findsNothing);
    // Compact: the hero is not a tall desktop panel.
    expect(hero.height, lessThan(200)); // test font is wider than the device font
    await h.close(tester);
  });

  testWidgets('member menu: Report and Leave; leader: permitted admin actions and no Leave', (tester) async {
    var h = _Harness();
    await h.mount(tester);
    await tester.tap(find.byTooltip('More clan actions'));
    await tester.pumpAndSettle();
    expect(find.text('Report clan'), findsOneWidget);
    expect(find.text('Leave clan'), findsOneWidget);
    expect(find.text('Clan settings'), findsNothing);
    await h.close(tester);

    h = _Harness(leader: true);
    await h.mount(tester);
    expect(find.text('You lead this clan'), findsOneWidget);
    await tester.tap(find.byTooltip('More clan actions'));
    await tester.pumpAndSettle();
    expect(find.text('Clan settings'), findsOneWidget);
    expect(find.text('Invite a member'), findsOneWidget);
    expect(find.text('Leave clan'), findsNothing);
    await h.close(tester);
  });

  testWidgets('non-member: join and report; no member-only actions; posts still listed', (tester) async {
    final h = _Harness(member: false);
    await h.mount(tester);
    expect(find.text('Join clan'), findsOneWidget);
    expect(find.text('Open to join'), findsOneWidget);
    expect(find.text('Write a post'), findsNothing);
    expect(find.text('Members'), findsNothing);
    // Report lives in More; visitors have nothing to leave.
    await tester.tap(find.byTooltip('More clan actions'));
    await tester.pumpAndSettle();
    expect(find.text('Report clan'), findsOneWidget);
    expect(find.text('Leave clan'), findsNothing);
    expect(find.text('Clan settings'), findsNothing);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Clan post 1'), 300, scrollable: list);
    await h.close(tester);
  });

  testWidgets('posts load page by page while scrolling; a failed page keeps earlier posts and retries', (tester) async {
    final h = _Harness(total: 25)..failNext = true;
    await h.mount(tester);
    await tester.scrollUntilVisible(find.text('Clan post 10'), 400, scrollable: list);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Service unavailable'), 400, scrollable: list);
    expect(find.text('Clan post 10'), findsOneWidget);
    await tester.tap(find.text('Try again').last);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(find.text('Clan post 25'), 400, scrollable: list);
    final cursors = h.gets('posts').map((r) => r.queryParameters['cursor']).toList();
    expect(cursors, [null, '10', '10', '20']);
    // Lazily built: not every post is in the tree at once.
    expect(find.descendant(of: list, matching: find.text('Clan post 1', skipOffstage: false)), findsNothing);
    await h.close(tester);
  });

  testWidgets('scrolling away from the header and back does not read the clan or membership again', (tester) async {
    final h = _Harness(total: 25);
    await h.mount(tester);
    await tester.scrollUntilVisible(find.text('Clan post 15'), 400, scrollable: list);
    await tester.scrollUntilVisible(find.text('@ktm_pack'), -400, scrollable: list);
    expect(h.gets('clans/$clanId'), hasLength(1));
    expect(h.gets('clans/$clanId/membership'), hasLength(1));
    await h.close(tester);
  });

  testWidgets('pull to refresh reloads the clan, membership and first page of posts', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    await tester.fling(list, const Offset(0, 500), 1200);
    await tester.pumpAndSettle();
    expect(h.gets('clans/$clanId'), hasLength(2));
    expect(h.gets('clans/$clanId/membership'), hasLength(2));
    expect(h.gets('posts').where((r) => r.queryParameters['cursor'] == null), hasLength(2));
    await h.close(tester);
  });

  testWidgets('Clan Activities: collapsed section with progress when the clan has them; absent otherwise', (tester) async {
    var h = _Harness(activities: [
      {'_id': 'a1', 'type': 'quest', 'title': 'Welcome five wolves', 'description': 'Invite members.', 'progress': 3, 'target': 5, 'reward': '+50 XP'},
    ]);
    await h.mount(tester);
    expect(find.text('Clan Activities (1)'), findsOneWidget);
    expect(find.text('Welcome five wolves'), findsNothing);
    await tester.tap(find.text('Clan Activities (1)'));
    await tester.pumpAndSettle();
    expect(find.text('Welcome five wolves'), findsOneWidget);
    expect(find.text('3/5'), findsOneWidget);
    expect(find.text('+50 XP'), findsOneWidget);
    await h.close(tester);

    h = _Harness();
    await h.mount(tester);
    expect(find.textContaining('Clan Activities'), findsNothing);
    await h.close(tester);
  });

  testWidgets('narrow phone at 2x text: no overflow', (tester) async {
    final h = _Harness(leader: true);
    await h.mount(tester, size: const Size(320, 700), text: 2);
    expect(tester.takeException(), isNull);
    await tester.scrollUntilVisible(find.text('Clan post 1'), 300, scrollable: list);
    expect(tester.takeException(), isNull);
    await h.close(tester);
  });

  testWidgets('Back from a pushed clan returns to where it was opened', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    final router = GoRouter.of(tester.element(find.byType(Navigator).last));
    expect(router.state.uri.path, '/clans/$clanId');
    router.pop();
    await tester.pumpAndSettle();
    expect(GoRouter.of(tester.element(find.byType(Navigator).last)).state.uri.path, '/feed');
    await h.close(tester);
  });
}
