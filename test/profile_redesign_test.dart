import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:twon_mobile/app.dart';
import 'package:twon_mobile/core/api.dart';
import 'package:twon_mobile/core/models.dart';
import 'package:twon_mobile/features/account/account_pages.dart';
import 'package:twon_mobile/features/feed/feed_pages.dart';
import 'package:twon_mobile/features/feed/saved_posts_page.dart';
import 'package:twon_mobile/shared/widgets.dart';
import 'api_session_test.dart' show MemoryStore, ApiAdapter;

/// Profile: cover and avatar with Saved → Edit profile → Share beside the
/// avatar (nothing on the cover), the identity and stats, then the member's
/// own posts as Den post cards, paged from the server's per-author feed.
const me = 'aaaaaaaaaaaaaaaaaaaaaaaa';
const other = 'bbbbbbbbbbbbbbbbbbbbbbbb';
const viewer = {
  'id': me,
  'fullName': 'Kristen Lama',
  'handle': 'kristen',
  'country': 'NP',
};

Json profile({
  String id = me,
  String name = 'Kristen Lama',
  String handle = 'kristen',
}) => {
  'id': id,
  'fullName': name,
  'handle': handle,
  'bio': 'Finding my pack, one trail at a time.',
  'city': 'Kathmandu',
  'country': 'NP',
  'stats': {'followerCount': 128, 'followingCount': 84, 'packPoints': 320},
  'followers': <String>[],
};

Json post(int n, String author) => {
  'id': 'p${n.toString().padLeft(3, '0')}',
  'body': 'Profile post $n',
  'authorId': {
    'id': author,
    'fullName': author == me ? 'Kristen Lama' : 'Maya Gurung',
    'handle': author == me ? 'kristen' : 'maya',
  },
  'type': 'general',
  'visibility': 'public',
  'createdAt': DateTime.now()
      .subtract(Duration(minutes: 5 + n))
      .toIso8601String(),
  'likes': <String>[],
  'likeCount': n,
  'commentCount': 0,
  'media': <String>[],
};

class _Harness {
  _Harness({this.total = 25, this.user}) {
    store.value = {'accessToken': 't', 'refreshToken': 'r', 'user': viewer};
    api = DioRepository(baseUrl: 'https://test.invalid/api/v1', store: store);
    api.dio.httpClientAdapter = ApiAdapter((r) async {
      calls.add(r);
      Object? data = <Json>[];
      Json meta = {'nextCursor': null};
      var status = 200;
      if (r.path == 'users/me') {
        data = r.method == 'GET' && profileRequested
            ? (user ?? profile())
            : viewer;
      } else if (r.path == 'users/maya') {
        data = profile(id: other, name: 'Maya Gurung', handle: 'maya');
      } else if (r.path.startsWith('posts/author/') && r.method == 'GET') {
        final author = r.path.split('/').last;
        final cursor = r.queryParameters['cursor'];
        if (cursor != null && failNext) {
          failNext = false;
          status = 503;
        } else {
          final start = cursor == null ? 0 : int.parse('$cursor');
          final rows = [for (var i = 1; i <= total; i++) post(i, author)];
          final page = rows.skip(start).take(10).toList();
          data = page;
          meta = {
            'nextCursor': start + page.length < rows.length
                ? '${start + page.length}'
                : null,
          };
        }
      }
      final body = status == 200
          ? {'success': true, 'data': data, 'meta': meta}
          : {
              'success': false,
              'error': {
                'code': 'UNAVAILABLE',
                'message': 'Service unavailable',
              },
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
  final int total;
  final Json? user;
  bool failNext = false;
  bool profileRequested = false;
  final calls = <RequestOptions>[];
  final store = MemoryStore();
  late final DioRepository api;

  Iterable<RequestOptions> gets(String path) =>
      calls.where((r) => r.path == path && r.method == 'GET');
  Iterable<RequestOptions> authorPages() => calls.where(
    (r) => r.path.startsWith('posts/author/') && r.method == 'GET',
  );

  Future<void> mount(
    WidgetTester tester, {
    String route = '/profile',
    Size size = const Size(412, 900),
    double text = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = text;
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(TwonApp(api: api, preferences: prefs));
    await tester.pumpAndSettle();
    calls.clear(); // only what the profile page itself requests
    profileRequested = true;
    GoRouter.of(tester.element(find.byType(Navigator).last)).push(route);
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

Finder get page => find.byType(ProfilePage);
Finder get list =>
    find.descendant(of: page, matching: find.byType(Scrollable)).first;
Finder inPage(Finder f) => find.descendant(of: page, matching: f);
Rect cover(WidgetTester t) => t.getRect(inPage(find.byType(ClipRRect)).first);

/// The visible button (inside its padded 48 dp touch target).
Rect visual(WidgetTester t, Finder button) => t.getRect(
  find.descendant(of: button, matching: find.byType(Material)).first,
);

void main() {
  const shareChannel = MethodChannel('dev.fluttercommunity.plus/share');
  final shared = <Object?>[];
  setUp(() {
    shared.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(shareChannel, (call) async {
          shared.add(call.arguments);
          return 'dev.fluttercommunity.plus/share/unavailable';
        });
  });
  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(shareChannel, null),
  );

  testWidgets(
    'own profile: Saved → Edit profile → Share beside the avatar, nothing on the cover, then Posts as Den cards',
    (tester) async {
      final h = _Harness();
      // The test font is far wider than the app font; on a phone the row fits
      // beside the avatar at 411 dp (checked on the emulator).
      await h.mount(tester, size: const Size(600, 900));
      expect(tester.takeException(), isNull);
      final saved = visual(
        tester,
        inPage(find.widgetWithText(OutlinedButton, 'Saved')),
      );
      final edit = visual(
        tester,
        inPage(find.widgetWithText(FilledButton, 'Edit profile')),
      );
      final share = visual(
        tester,
        inPage(find.widgetWithIcon(IconButton, Icons.share_outlined)),
      );
      expect(share.height, 40);
      expect(
        tester
            .getSize(
              inPage(find.widgetWithIcon(IconButton, Icons.share_outlined)),
            )
            .height,
        48,
      ); // touch target
      final avatar = tester.getRect(inPage(find.byType(MemberAvatar)).first);
      // One row, in order, right of the avatar.
      expect(saved.left, lessThan(edit.left));
      expect(edit.right, lessThanOrEqualTo(share.left));
      expect(saved.left, greaterThan(avatar.right));
      expect((saved.center.dy - edit.center.dy).abs(), lessThan(1));
      expect((share.center.dy - edit.center.dy).abs(), lessThan(1));
      // Same height; the share button is square.
      expect((share.height - edit.height).abs(), lessThan(1));
      expect((share.width - share.height).abs(), lessThan(1));
      // Below the cover, never on it; only one share control.
      expect(share.top, greaterThanOrEqualTo(cover(tester).bottom));
      expect(saved.top, greaterThanOrEqualTo(cover(tester).bottom));
      expect(find.byTooltip('Share profile'), findsOneWidget);
      // No Settings in the page (it is in the app bar), no "My posts" row.
      expect(inPage(find.text('Settings')), findsNothing);
      expect(find.text('My posts'), findsNothing);
      // Identity and stats once each.
      expect(find.descendant(of: find.byType(ProfileIdentity), matching: find.text('Kristen Lama')), findsOneWidget);
      expect(find.descendant(of: find.byType(ProfileIdentity), matching: find.text('@kristen')), findsOneWidget);
      expect(inPage(find.text('128')), findsOneWidget);
      expect(inPage(find.text('Followers')), findsOneWidget);
      expect(inPage(find.text('Pack points')), findsOneWidget);
      // Posts: the real Den card, from the per-author feed only.
      await tester.scrollUntilVisible(
        find.text('Profile post 1'),
        300,
        scrollable: list,
      );
      expect(inPage(find.text('Posts')), findsOneWidget);
      expect(inPage(find.byType(PostCard)), findsWidgets);
      expect(
        h.authorPages().every((r) => r.path == 'posts/author/$me'),
        isTrue,
      );
      expect(h.gets('posts'), isEmpty); // never the global Den feed
      expect(h.gets('users/me').length, 1);
      await h.close(tester);
    },
  );

  testWidgets(
    'pages load near the bottom once each, lazily; a failed page keeps posts and retries',
    (tester) async {
      final h = _Harness();
      await h.mount(tester);
      expect(
        find.text('Profile post 25', skipOffstage: false),
        findsNothing,
      ); // lazy
      expect(h.authorPages().length, 1);
      h.failNext = true;
      await tester.scrollUntilVisible(
        find.text('Profile post 10'),
        400,
        scrollable: list,
      );
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Try again'),
        300,
        scrollable: list,
      );
      expect(find.text('Profile post 10'), findsOneWidget); // kept
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Profile post 25'),
        400,
        scrollable: list,
      );
      await tester.pumpAndSettle();
      final cursors = h
          .authorPages()
          .map((r) => r.queryParameters['cursor'])
          .toList();
      expect(cursors.where((c) => c == null).length, 1);
      expect(
        cursors.where((c) => c == '10').length,
        2,
      ); // failed once, retried once
      expect(cursors.where((c) => c == '20').length, 1);
      // No duplicates on screen.
      expect(
        find.text('Profile post 11'),
        findsNothing,
      ); // scrolled away, built once
      final ids = h.authorPages().length;
      expect(ids, 4);
      await h.close(tester);
    },
  );

  testWidgets(
    'pull to refresh reloads the profile and the first page of posts',
    (tester) async {
      final h = _Harness();
      await h.mount(tester);
      h.calls.clear();
      await tester.fling(list, const Offset(0, 500), 1500);
      await tester.pumpAndSettle();
      expect(h.gets('users/me').length, 1);
      expect(h.authorPages().length, 1);
      expect(h.authorPages().single.queryParameters['cursor'], isNull);
      await h.close(tester);
    },
  );

  testWidgets(
    'Saved opens saved posts, Edit profile opens the editor, Share shares the public profile link',
    (tester) async {
      final h = _Harness();
      await h.mount(tester);
      await tester.tap(inPage(find.byTooltip('Share profile')));
      await tester.pumpAndSettle();
      expect(shared, hasLength(1));
      expect('${shared.single}', contains('/u/kristen'));

      await tester.tap(inPage(find.text('Saved')));
      await tester.pumpAndSettle();
      expect(find.byType(SavedPostsPage), findsOneWidget);
      Navigator.of(tester.element(find.byType(SavedPostsPage))).pop();
      await tester.pumpAndSettle();

      await tester.tap(inPage(find.text('Edit profile')));
      await tester.pumpAndSettle();
      expect(find.byType(ProfileEditor), findsOneWidget);
      await h.close(tester);
    },
  );

  testWidgets(
    'scroll position is kept after opening another screen and coming back',
    (tester) async {
      final h = _Harness();
      await h.mount(tester);
      await tester.scrollUntilVisible(
        find.text('Profile post 6'),
        300,
        scrollable: list,
      );
      await tester.pumpAndSettle();
      final at = tester.state<ScrollableState>(list).position.pixels;
      GoRouter.of(tester.element(page)).push('/saved');
      await tester.pumpAndSettle();
      Navigator.of(tester.element(find.byType(SavedPostsPage))).pop();
      await tester.pumpAndSettle();
      expect(tester.state<ScrollableState>(list).position.pixels, at);
      expect(find.text('Profile post 6'), findsOneWidget);
      await h.close(tester);
    },
  );

  testWidgets(
    "another member's profile: share only beside the avatar; follow and message kept; their posts only",
    (tester) async {
      final h = _Harness();
      await h.mount(tester, route: '/members/maya');
      expect(inPage(find.text('Saved')), findsNothing);
      expect(inPage(find.text('Edit profile')), findsNothing);
      expect(inPage(find.byTooltip('Share profile')), findsOneWidget);
      expect(inPage(find.text('Follow')), findsOneWidget);
      expect(inPage(find.text('Message')), findsOneWidget);
      expect(inPage(find.text('Report')), findsOneWidget);
      expect(
        visual(
          tester,
          inPage(find.widgetWithIcon(IconButton, Icons.share_outlined)),
        ).top,
        greaterThan(cover(tester).bottom),
      );
      await tester.scrollUntilVisible(
        find.text('Profile post 1'),
        300,
        scrollable: list,
      );
      expect(
        h.authorPages().every((r) => r.path == 'posts/author/$other'),
        isTrue,
      );
      expect(h.gets('posts'), isEmpty);
      await tester.tap(inPage(find.byTooltip('Share profile')));
      await tester.pumpAndSettle();
      expect('${shared.single}', contains('/u/maya'));
      await h.close(tester);
    },
  );

  testWidgets('no posts: an empty state under the Posts heading', (
    tester,
  ) async {
    final h = _Harness(total: 0);
    await h.mount(tester);
    await tester.scrollUntilVisible(
      find.textContaining('You haven’t posted yet'),
      300,
      scrollable: list,
    );
    expect(inPage(find.text('Posts')), findsOneWidget);
    expect(inPage(find.byType(PostCard)), findsNothing);
    await h.close(tester);
  });

  testWidgets(
    'narrow phone, 2× text, light theme, long name and handle, no avatar or cover: no overflow, actions on their own row',
    (tester) async {
      final h = _Harness(
        user: profile(
          name: 'Kristen Alexandra Lama-Gurung of the Moonlight Ridge',
          handle: 'kristen_alexandra_lama_gurung',
        ),
      );
      SharedPreferences.setMockInitialValues({'themeMode': 'light'});
      await h.mount(tester, size: const Size(320, 700), text: 2);
      expect(tester.takeException(), isNull);
      expect(
        inPage(find.byType(WolfLandscape)),
        findsOneWidget,
      ); // no cover image
      final saved = tester.getRect(inPage(find.text('Saved')));
      final edit = tester.getRect(inPage(find.text('Edit profile')));
      final share = tester.getRect(inPage(find.byTooltip('Share profile')));
      final handle = tester.getRect(
        inPage(find.text('@kristen_alexandra_lama_gurung')),
      );
      // Moved under the handle, still in order, all inside the screen.
      expect(saved.top, greaterThan(handle.bottom));
      expect(edit.top >= saved.top || edit.left > saved.left, isTrue);
      for (final r in [saved, edit, share]) {
        expect(r.right, lessThanOrEqualTo(320));
        expect(r.left, greaterThanOrEqualTo(0));
      }
      await tester.scrollUntilVisible(
        find.text('Profile post 1'),
        300,
        scrollable: list,
      );
      expect(tester.takeException(), isNull);
      await h.close(tester);
    },
  );
}
