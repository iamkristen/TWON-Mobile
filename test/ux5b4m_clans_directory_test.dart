import 'dart:async';
import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:twon_mobile/app.dart';
import 'package:twon_mobile/core/api.dart';
import 'package:twon_mobile/core/models.dart';
import 'package:twon_mobile/features/auth/auth_cubit.dart';
import 'package:twon_mobile/features/clans/clan_pages.dart';
import 'api_session_test.dart' show MemoryStore, ApiAdapter;

/// TWON-UX-5B4m: the Mobile Clans directory adds a "Your clan" shortcut for
/// members, with Create clan unavailable (and explained) for them. Since the
/// membership-aware tab, members land on their own clan and reach the directory
/// with Explore clans; the shortcut comes from `clans/me`, which the tab waits
/// for only briefly ([ClansPage.membershipGrace]).

const viewerA = {
  'id': 'acct-a',
  'fullName': 'Synthetic Alpha',
  'handle': 'synthetic_a',
};
const viewerB = {
  'id': 'acct-b',
  'fullName': 'Synthetic Bravo',
  'handle': 'synthetic_b',
};
const long =
    'The Extraordinarily Long Named Northern Highlands Midnight Wolf Pack Collective';

Json clan(String id, String name, {String country = 'NP', int members = 3}) => {
  'id': id,
  'name': name,
  'handle': id,
  'country': country,
  'memberCount': members,
  'logo': '',
};
Json mine(String id, String name, {String title = 'Pup'}) => {
  'clan': clan(id, name),
  'membership': {'title': title, 'isMember': true},
};

final directory = [
  clan('c-open', 'Open Pack'),
  clan('c-ridge', 'Ridge Runners'),
  clan('c-own', 'Kathmandu Creators'),
];

ResponseBody ok(Object? data) => ResponseBody.fromString(
  jsonEncode({
    'success': true,
    'data': data,
    'meta': {'nextCursor': null},
  }),
  200,
  headers: {
    Headers.contentTypeHeader: ['application/json'],
  },
);
ResponseBody fail() => ResponseBody.fromString(
  jsonEncode({
    'success': false,
    'error': {'message': 'Unavailable'},
  }),
  503,
  headers: {
    Headers.contentTypeHeader: ['application/json'],
  },
);

/// The app with a fake API. `me` answers `clans/me` per account (by access token),
/// so a test can delay, fail, hang or change the answer.
class ClansHarness {
  ClansHarness({bool signedIn = true, Json user = viewerA}) {
    if (signedIn) {
      store.value = {
        'accessToken': 'tok-${user['id']}',
        'refreshToken': 'r',
        'user': user,
      };
    }
    api = DioRepository(baseUrl: 'https://test.invalid/api/v1', store: store);
    api.dio.httpClientAdapter = ApiAdapter((r) async {
      calls.add(r);
      final routed = route?.call(r);
      if (routed != null) return routed;
      final token = '${r.headers['Authorization'] ?? ''}'.replaceFirst(
        'Bearer ',
        '',
      );
      final account = token.replaceFirst('tok-', '');
      if (r.path == 'clans/me') return me(account);
      if (r.path == 'users/me') {
        return ok(account == 'acct-b' ? viewerB : viewerA);
      }
      if (r.path == 'clans' && r.method == 'GET') {
        final q = '${r.queryParameters['q'] ?? ''}'.toLowerCase();
        return ok([
          for (final c in directory)
            if (q.isEmpty || '${c['name']}'.toLowerCase().contains(q)) c,
        ]);
      }
      if (r.path == 'clans' && r.method == 'POST') {
        created = asJson(r.data);
        return ok({'id': 'c-new', ...created!});
      }
      final detail = RegExp(r'^clans/([^/]+)$').firstMatch(r.path);
      if (detail != null) {
        return ok({
          ...directory.firstWhere(
            (c) => c['id'] == detail[1],
            orElse: () => clan(detail[1]!, 'New Pack'),
          ),
          'description': 'About',
          'joinRequirements': {},
        });
      }
      if (RegExp(r'^clans/[^/]+/membership$').hasMatch(r.path)) {
        return ok({'isMember': false});
      }
      return ok([]);
    });
  }
  final store = MemoryStore();

  /// Answers a request first when it returns non-null (per-test endpoints).
  Future<ResponseBody>? Function(RequestOptions r)? route;
  late final DioRepository api;
  final calls = <RequestOptions>[];
  Json? created;

  /// Default: account A is a non-member (the API's empty answer).
  Future<ResponseBody> Function(String account) me = (_) async => ok(null);

  int get meCalls => calls.where((r) => r.path == 'clans/me').length;

  Future<void> mount(
    WidgetTester tester, {
    double width = 390,
    double scale = 1,
    bool openClans = true,
  }) async {
    tester.view.physicalSize = Size(width, 844);
    tester.view.devicePixelRatio = 1;
    if (scale != 1) tester.platformDispatcher.textScaleFactorTestValue = scale;
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(TwonApp(api: api, preferences: prefs));
    await tester.pumpAndSettle();
    if (openClans) {
      await tester.tap(find.byKey(const ValueKey('tab-/clans')));
      await tester.pumpAndSettle();
    }
  }

  AuthCubit auth(WidgetTester tester) =>
      tester.element(find.byType(ClansPage)).read<AuthCubit>();

  /// Another account becomes the signed-in one while Clans is open: a new session is
  /// stored and the profile refresh announces the new user (as after a sign-in).
  /// (AuthCubit.accept also trims chat and draft storage, which needs real file I/O.)
  Future<void> switchTo(WidgetTester tester, Json user) async {
    final saved = api.saveSession({
      'accessToken': 'tok-${user['id']}',
      'refreshToken': 'r',
      'user': user,
    });
    await steps(tester);
    await saved;
    // The request inside needs the test clock to move, so pump while it runs.
    final refreshed = auth(tester).refreshProfile();
    await steps(tester);
    await refreshed;
    await steps(tester);
  }

  /// A bounded settle: a new session starts realtime reconnects that keep scheduling
  /// timers, so pumpAndSettle would never return.
  static Future<void> steps(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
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

final shortcut = find.byKey(const ValueKey('your-clan-shortcut'));
final createEnabled = find.byTooltip('Create clan');
final createUnavailable = find.byTooltip("You're already in a clan");

/// A member's Clans tab opens on their clan; this opens the directory.
final exploreClans = find.byKey(const ValueKey('explore-clans'));
Future<void> explore(WidgetTester tester) async {
  await tester.tap(exploreClans);
  await tester.pumpAndSettle();
}

/// The member's own clan shown inside the Clans tab.
Finder myClan(String id) =>
    find.byWidgetPredicate((w) => w is ClanPage && w.embedded && w.id == id);

/// A clan card in the directory grid.
Finder clanCard(String name) => find.widgetWithText(ClanGridCard, name);

void expectDirectory() {
  expect(find.byType(ClansPage), findsOneWidget);
  expect(find.widgetWithText(TextField, 'Search clans'), findsOneWidget);
  for (final c in directory) {
    expect(clanCard('${c['name']}'), findsWidgets);
  }
}

void main() {
  testWidgets(
    '1. signed out: Clans is not reachable; sign-in is shown and nothing asks for clans/me',
    (tester) async {
      final h = ClansHarness(signedIn: false);
      await h.mount(tester, openClans: false);
      expect(find.byType(ClansPage), findsNothing);
      expect(find.text('Sign in'), findsWidgets);
      expect(h.meCalls, 0);
      await h.close(tester);
    },
  );

  testWidgets('2. non-member: directory, no shortcut, Create clan available', (
    tester,
  ) async {
    final h = ClansHarness();
    await h.mount(tester);
    expectDirectory();
    expect(shortcut, findsNothing);
    expect(find.text("You're already in a clan."), findsNothing);
    expect(createEnabled, findsOneWidget);
    expect(createUnavailable, findsNothing);
    expect(h.meCalls, 1);
    await h.close(tester);
  });

  testWidgets(
    '3. member: "Your clan" shortcut above the list; Create clan unavailable with the reason',
    (tester) async {
      final h = ClansHarness()
        ..me = (_) async => ok(mine('c-own', 'Kathmandu Creators'));
      await h.mount(tester);
      // The tab opens on the member's clan; Explore clans opens the directory.
      expect(myClan('c-own'), findsOneWidget);
      expect(clanCard('Open Pack'), findsNothing);
      await explore(tester);
      expectDirectory();
      expect(shortcut, findsOneWidget);
      expect(
        find.descendant(of: shortcut, matching: find.text('Your clan')),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: shortcut,
          matching: find.text('Kathmandu Creators · Pup'),
        ),
        findsOneWidget,
      );
      // Above the directory list.
      expect(
        tester.getTopLeft(shortcut).dy,
        lessThan(tester.getTopLeft(clanCard('Open Pack').first).dy),
      );
      expect(find.text("You're already in a clan."), findsOneWidget);
      expect(createEnabled, findsNothing);
      final button = tester.widget<IconButton>(
        find.ancestor(of: createUnavailable, matching: find.byType(IconButton)),
      );
      expect(button.onPressed, isNull);
      await h.close(tester);
    },
  );

  testWidgets('4. leader: the shortcut carries the leader title', (
    tester,
  ) async {
    final h = ClansHarness()
      ..me = (_) async =>
          ok(mine('c-own', 'Kathmandu Creators', title: 'Alpha'));
    await h.mount(tester);
    await explore(tester);
    expect(
      find.descendant(
        of: shortcut,
        matching: find.text('Kathmandu Creators · Alpha'),
      ),
      findsOneWidget,
    );
    expect(createUnavailable, findsOneWidget);
    await h.close(tester);
  });

  testWidgets(
    '5 + 14. in Explore, the shortcut returns to your clan inside the tab (no extra page to go back through)',
    (tester) async {
      final h = ClansHarness()
        ..me = (_) async => ok(mine('c-own', 'Kathmandu Creators'));
      await h.mount(tester);
      await explore(tester);
      await tester.tap(shortcut);
      await tester.pumpAndSettle();
      expect(myClan('c-own'), findsOneWidget);
      expect(h.calls.any((r) => r.path == 'clans/c-own'), isTrue);
      expect(GoRouter.of(tester.element(myClan('c-own'))).canPop(), isFalse);
      expect(h.meCalls, 1);
      await h.close(tester);
    },
  );

  testWidgets(
    '6 + 12. accessibility: one shortcut button with the full name; decorative avatar hidden; Create clan reports unavailable with the reason',
    (tester) async {
      final semantics = tester.ensureSemantics();
      final h = ClansHarness()
        ..me = (_) async =>
            ok(mine('c-own', 'Kathmandu Creators', title: 'Alpha'));
      await h.mount(tester);
      await explore(tester);
      expect(
        tester.getSemantics(shortcut),
        isSemantics(
          label: 'Your clan, Kathmandu Creators · Alpha',
          isButton: true,
          hasTapAction: true,
        ),
      );
      // The avatar initial ("K") is not announced separately.
      expect(find.bySemanticsLabel(RegExp(r'^K$')), findsNothing);
      expect(
        tester.getSemantics(createUnavailable),
        isSemantics(
          label: 'Create clan',
          hint: "Unavailable. You're already in a clan.",
          isButton: true,
          hasEnabledState: true,
          isEnabled: false,
          hasTapAction: false,
        ),
      );
      await h.close(tester);
      semantics.dispose();
    },
  );

  testWidgets(
    '7. successful creation: Create clan opens the editor; on return the new clan is your clan',
    (tester) async {
      final h = ClansHarness();
      var created = false;
      h.me = (_) async =>
          ok(created ? mine('c-new', 'New Pack', title: 'Alpha') : null);
      await h.mount(tester);
      await tester.tap(createEnabled);
      await tester.pumpAndSettle();
      expect(find.byType(ClanEditor), findsOneWidget);
      Future<void> fill(String label, String value) async {
        final field = find.widgetWithText(TextFormField, label);
        await tester.ensureVisible(field);
        await tester.enterText(field, value);
      }

      await fill('Clan name', 'New Pack');
      await fill('Handle', 'new_pack');
      await fill('About this clan', 'A synthetic test clan.');
      // Country is a searchable sheet now: open, search, choose.
      final country = find.widgetWithText(TextFormField, 'Country');
      await tester.ensureVisible(country);
      await tester.tap(country);
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('country-search')), 'np');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('country-NP')));
      await tester.pumpAndSettle();
      await fill('City', 'Pokhara');
      created = true; // what the server will answer from now on
      final save = find.widgetWithText(FilledButton, 'Save');
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(h.created?['name'], 'New Pack');
      expect(h.created?['country'], 'Nepal');
      expect(find.byType(ClanEditor), findsNothing);
      // Back in the tab, the new clan is yours: the tab shows it.
      expect(myClan('c-new'), findsOneWidget);
      expect(h.meCalls, 2); // one re-read on return, no polling
      await explore(tester);
      expect(
        find.descendant(of: shortcut, matching: find.text('New Pack · Alpha')),
        findsOneWidget,
      );
      expect(createUnavailable, findsOneWidget);
      await h.close(tester);
    },
  );

  testWidgets(
    '8. loading: after a short wait the directory shows while membership is pending; Create clan stays available',
    (tester) async {
      final pending = Completer<ResponseBody>();
      final h = ClansHarness()..me = (_) => pending.future;
      await h.mount(tester, openClans: false);
      await tester.tap(find.byKey(const ValueKey('tab-/clans')));
      await tester.pump(const Duration(milliseconds: 300));
      // Not yet: no directory flashes before membership is known.
      expect(find.byType(ClanGridCard), findsNothing);
      await tester.pump(ClansPage.membershipGrace);
      await tester.pumpAndSettle();
      expectDirectory();
      expect(shortcut, findsNothing);
      expect(
        createEnabled,
        findsOneWidget,
      ); // not labelled ineligible while unknown
      expect(
        find.byType(CircularProgressIndicator),
        findsNothing,
      ); // no membership spinner in the header
      pending.complete(ok(null));
      await tester.pumpAndSettle();
      await h.close(tester);
    },
  );

  testWidgets(
    '8. failure: no shortcut, no retry icon, Create clan available, directory and search still work',
    (tester) async {
      final h = ClansHarness()..me = (_) async => fail();
      await h.mount(tester);
      expectDirectory();
      expect(shortcut, findsNothing);
      expect(find.byTooltip('Retry gathering permissions'), findsNothing);
      expect(createEnabled, findsOneWidget);
      await tester.enterText(
        find.widgetWithText(TextField, 'Search clans'),
        'ridge',
      );
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
      expect(clanCard('Ridge Runners'), findsOneWidget);
      expect(h.meCalls, 1); // no retry loop or polling
      await h.close(tester);
    },
  );

  testWidgets(
    '8. hung membership request: the directory opens after the short wait and stays usable',
    (tester) async {
      final h = ClansHarness()
        ..me = (_) => Completer<ResponseBody>().future; // never answers
      await h.mount(tester);
      expectDirectory();
      await tester.tap(clanCard('Open Pack').first);
      await tester.pumpAndSettle();
      expect(tester.widget<ClanPage>(find.byType(ClanPage)).id, 'c-open');
      await h.close(tester);
    },
  );

  testWidgets(
    '9. late member answer: the shortcut and the unavailable Create clan appear when it lands',
    (tester) async {
      final pending = Completer<ResponseBody>();
      final h = ClansHarness()..me = (_) => pending.future;
      await h.mount(tester);
      expect(shortcut, findsNothing);
      pending.complete(ok(mine('c-own', 'Kathmandu Creators')));
      await tester.pumpAndSettle();
      // The directory stays (no switch under the user); the shortcut appears.
      expect(myClan('c-own'), findsNothing);
      expect(shortcut, findsOneWidget);
      expect(createUnavailable, findsOneWidget);
      expectDirectory();
      await h.close(tester);
    },
  );

  testWidgets(
    '10. account switch: a late answer for the previous account is dropped; the new account is read',
    (tester) async {
      final forA = Completer<ResponseBody>();
      final h = ClansHarness()
        ..me = (account) =>
            account == 'acct-a' ? forA.future : Future.value(ok(null));
      await h.mount(tester);
      expect(shortcut, findsNothing);
      // Another account signs in while A's membership read is still in flight.
      await h.switchTo(tester, viewerB);
      await ClansHarness.steps(tester);
      expect(
        h.calls.where(
          (r) =>
              r.path == 'clans/me' &&
              '${r.headers['Authorization']}'.contains('acct-b'),
        ),
        hasLength(1),
      );
      forA.complete(ok(mine('c-own', 'Account A Clan')));
      await ClansHarness.steps(tester);
      expect(shortcut, findsNothing);
      expect(find.text('Account A Clan · Pup'), findsNothing);
      expect(createEnabled, findsOneWidget);
      await h.close(tester);
    },
  );

  testWidgets(
    '10. account switch the other way: B is a member, A was not; the shortcut follows the signed-in account',
    (tester) async {
      final h = ClansHarness()
        ..me = (account) async => ok(
          account == 'acct-b'
              ? mine('c-own', 'Bravo Pack', title: 'Alpha')
              : null,
        );
      await h.mount(tester);
      expect(shortcut, findsNothing);
      await h.switchTo(tester, viewerB);
      await ClansHarness.steps(tester);
      // B's tab opens on B's clan; Explore shows B's shortcut.
      expect(myClan('c-own'), findsOneWidget);
      await tester.tap(exploreClans);
      await ClansHarness.steps(tester);
      expect(
        find.descendant(
          of: shortcut,
          matching: find.text('Bravo Pack · Alpha'),
        ),
        findsOneWidget,
      );
      await h.close(tester);
    },
  );

  testWidgets(
    '11. long clan name at 320 dp and 200% text: no overflow, full name kept for screen readers',
    (tester) async {
      final semantics = tester.ensureSemantics();
      final h = ClansHarness()
        ..me = (_) async => ok(mine('c-own', long, title: 'Alpha'));
      await h.mount(tester, width: 320, scale: 2);
      expect(tester.takeException(), isNull);
      await explore(tester);
      expect(tester.takeException(), isNull);
      expect(shortcut, findsOneWidget);
      expect(tester.getSize(shortcut).width, lessThanOrEqualTo(320));
      expect(tester.getSemantics(shortcut).label, 'Your clan, $long · Alpha');
      final text = tester.renderObject<RenderParagraph>(
        find.descendant(of: shortcut, matching: find.text('$long · Alpha')),
      );
      // A11Y-FINAL (V2): at enlarged text the full name wraps (no ellipsis);
      // the two-line clamp now applies at normal text sizes only.
      expect(text.didExceedMaxLines, isFalse);
      expect(createUnavailable, findsOneWidget);
      await h.close(tester);
      semantics.dispose();
    },
  );

  testWidgets('13. search keeps the shortcut and filters the directory', (
    tester,
  ) async {
    final h = ClansHarness()
      ..me = (_) async => ok(mine('c-own', 'Kathmandu Creators'));
    await h.mount(tester);
    await explore(tester);
    await tester.enterText(
      find.widgetWithText(TextField, 'Search clans'),
      'ridge',
    );
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(
      h.calls.any(
        (r) => r.path == 'clans' && r.queryParameters['q'] == 'ridge',
      ),
      isTrue,
    );
    expect(clanCard('Ridge Runners'), findsOneWidget);
    expect(clanCard('Open Pack'), findsNothing);
    expect(shortcut, findsOneWidget);
    expect(h.meCalls, 1); // searching does not re-read membership
    await h.close(tester);
  });

  testWidgets(
    'membership re-read only when a visit could change it (no extra calls)',
    (tester) async {
      final h = ClansHarness()
        ..me = (_) async => ok(mine('c-own', 'Kathmandu Creators'));
      await h.mount(tester);
      expect(h.meCalls, 1);
      await explore(tester);
      expect(h.meCalls, 1); // switching to Explore reads nothing
      // A member visiting another clan can't change membership there: no re-read.
      await tester.tap(clanCard('Open Pack').first);
      await tester.pumpAndSettle();
      GoRouterLike.of(tester).pop();
      await tester.pumpAndSettle();
      expect(h.meCalls, 1);
      // Visiting your own clan (where you could leave): re-read on return.
      h.me = (_) async => ok(null); // left the clan elsewhere
      await tester.tap(clanCard('Kathmandu Creators').first);
      await tester.pumpAndSettle();
      GoRouterLike.of(tester).pop();
      await tester.pumpAndSettle();
      expect(h.meCalls, 2);
      expect(shortcut, findsNothing);
      expect(createEnabled, findsOneWidget);
      await h.close(tester);
    },
  );
}

/// Back, as the app bar's back button does it.
class GoRouterLike {
  GoRouterLike._(this.tester);
  final WidgetTester tester;
  static GoRouterLike of(WidgetTester tester) => GoRouterLike._(tester);
  void pop() => GoRouter.of(tester.element(find.byType(ClanPage))).pop();
}
