import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart' hide fail;
import 'package:go_router/go_router.dart';
import 'package:twon_mobile/features/clans/clan_pages.dart';
import 'ux5b4m_clans_directory_test.dart'
    show
        ClansHarness,
        ok,
        fail,
        mine,
        clan,
        clanCard,
        myClan,
        exploreClans,
        explore,
        shortcut,
        createEnabled,
        expectDirectory;

/// Membership-aware Clans tab: members land on their clan, others on Explore;
/// a confirmed leave goes to Explore, a failed one stays; owner, pending,
/// invite-only and direct-link rules are unchanged. Synthetic data only.

/// A harness whose clan endpoints answer from per-test state.
class Nav {
  Nav({
    Json? me,
    this.membership = const {'isMember': true, 'title': 'Pup'},
    this.leaveFails = false,
    this.staleAfterLeave = false,
  }) : _me = me {
    h = ClansHarness()..me = (_) async => ok(_me);
    h.route = (r) {
      final m = RegExp(r'^clans/([^/]+)/membership$').firstMatch(r.path);
      if (m != null) {
        final own = _me != null && m[1] == entityOf(_me!);
        return Future.value(
          ok(own ? membership : nonMember[m[1]] ?? {'isMember': false}),
        );
      }
      if (r.method == 'DELETE' && r.path.endsWith('/leave')) {
        leaves++;
        if (leaveFails) return Future.value(fail());
        if (!staleAfterLeave) _me = null; // the server confirmed: no clan now
        return Future.value(ok({}));
      }
      if (r.method == 'POST' && r.path.endsWith('/join')) {
        final id = r.path.split('/')[1];
        _me = mine(id, 'Joined Pack');
        return Future.value(ok({}));
      }
      if (r.method == 'POST' && r.path.endsWith('/requests')) {
        requests++;
        nonMember[r.path.split('/')[1]] = {
          'isMember': false,
          'requestStatus': 'pending',
        };
        return Future.value(ok({}));
      }
      final detail = RegExp(r'^clans/([^/]+)$').firstMatch(r.path);
      if (detail != null && details.containsKey(detail[1])) {
        return Future.value(ok(details[detail[1]]));
      }
      return null;
    };
  }
  late final ClansHarness h;
  Json? _me;
  set me(Json? value) => _me = value;
  final Json membership;
  final bool leaveFails;

  /// The membership read lags behind a confirmed leave.
  final bool staleAfterLeave;
  int leaves = 0;
  int requests = 0;
  final nonMember = <String, Json>{};
  final details = <String, Json>{};
  static String entityOf(Json me) => '${(me['clan'] as Map)['id']}';
}

typedef Json = Map<String, dynamic>;

Future<void> openTab(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('tab-/clans')));
  await tester.pumpAndSettle();
}

/// Leave from the clan's "More clan actions" menu (the redesigned header), then confirm.
Future<void> leave(WidgetTester tester) async {
  await tester.tap(find.byTooltip('More clan actions').last);
  await tester.pumpAndSettle();
  await tester.tap(find.text('Leave clan'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Confirm'));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => clanMembershipChanges.left = null);

  testWidgets(
    'member opens Clans: their clan, with Explore clans; no Explore flash first',
    (tester) async {
      final answer = Completer<ResponseBody>();
      final h = ClansHarness()..me = (_) => answer.future;
      await h.mount(tester, openClans: false);
      await tester.tap(find.byKey(const ValueKey('tab-/clans')));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byType(ClanGridCard), findsNothing);
      expect(find.widgetWithText(TextField, 'Search clans'), findsNothing);
      expect(
        find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.label == 'Loading clans',
        ),
        findsOneWidget,
      );
      answer.complete(ok(mine('c-own', 'Kathmandu Creators')));
      await tester.pumpAndSettle();
      expect(myClan('c-own'), findsOneWidget);
      expect(exploreClans, findsOneWidget);
      expect(find.byType(ClanGridCard), findsNothing);
      expect(h.meCalls, 1);
      await h.close(tester);
    },
  );

  testWidgets('non-member opens Clans: Explore grid; nothing else first', (
    tester,
  ) async {
    final answer = Completer<ResponseBody>();
    final h = ClansHarness()..me = (_) => answer.future;
    await h.mount(tester, openClans: false);
    await tester.tap(find.byKey(const ValueKey('tab-/clans')));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(ClanPage), findsNothing);
    answer.complete(ok(null));
    await tester.pumpAndSettle();
    expectDirectory();
    expect(find.byType(ClanPage), findsNothing);
    expect(shortcut, findsNothing);
    await h.close(tester);
  });

  testWidgets(
    'successful leave (server confirmed): membership re-read, Explore opens, former clan not shown as yours',
    (tester) async {
      final n = Nav(me: mine('c-own', 'Kathmandu Creators'));
      await n.h.mount(tester);
      expect(myClan('c-own'), findsOneWidget);
      await leave(tester);
      expect(n.leaves, 1);
      expect(n.h.meCalls, 2); // one fresh read after the leave
      expectDirectory();
      expect(find.byType(ClanPage), findsNothing);
      expect(shortcut, findsNothing);
      expect(createEnabled, findsOneWidget);
      // The former clan's card is not marked as yours.
      expect(
        find.descendant(
          of: clanCard('Kathmandu Creators'),
          matching: find.text('YOUR CLAN'),
        ),
        findsNothing,
      );
      await n.h.close(tester);
    },
  );

  testWidgets(
    'a stale answer still naming the clan just left is not shown as yours',
    (tester) async {
      final n = Nav(
        me: mine('c-own', 'Kathmandu Creators'),
        staleAfterLeave: true,
      );
      await n.h.mount(tester);
      // The server's membership read lags: it still names the clan.
      await leave(tester);
      expectDirectory();
      expect(myClan('c-own'), findsNothing);
      expect(shortcut, findsNothing);
      await n.h.close(tester);
    },
  );

  testWidgets(
    'failed leave: stays on the clan with the error; membership not cleared',
    (tester) async {
      final n = Nav(me: mine('c-own', 'Kathmandu Creators'), leaveFails: true);
      await n.h.mount(tester);
      await leave(tester);
      expect(n.leaves, 1);
      expect(myClan('c-own'), findsOneWidget);
      expect(
        find.text('Unavailable'),
        findsOneWidget,
      ); // the existing error notice
      expect(find.byType(ClanGridCard), findsNothing);
      expect(n.h.meCalls, 1);
      expect(clanMembershipChanges.left, isNull);
      await n.h.close(tester);
    },
  );

  testWidgets(
    'clan owner (leader): no Leave clan; owner transfer rules untouched',
    (tester) async {
      final n = Nav(
        me: mine('c-own', 'Kathmandu Creators', title: 'Alpha'),
        membership: const {
          'isMember': true,
          'isLeader': true,
          'title': 'Alpha',
        },
      );
      await n.h.mount(tester);
      expect(myClan('c-own'), findsOneWidget);
      expect(find.text('Leave clan'), findsNothing);
      await n.h.close(tester);
    },
  );

  testWidgets(
    'pending join request: Explore; the request is not membership and does not switch the tab',
    (tester) async {
      final n = Nav();
      n.details['c-ridge'] = {
        ...clan('c-ridge', 'Ridge Runners'),
        'isRecruiting': true,
        'joinRequirements': {'requireApproval': true},
      };
      await n.h.mount(tester);
      expectDirectory();
      await tester.tap(clanCard('Ridge Runners').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Request to join'));
      await tester.pumpAndSettle();
      expect(n.requests, 1);
      expect(
        find.text('Request sent · waiting for Alpha approval'),
        findsOneWidget,
      );
      final calls = n.h.meCalls;
      GoRouter.of(tester.element(find.byType(ClanPage))).pop();
      await tester.pumpAndSettle();
      expectDirectory(); // still Explore: a request awaiting approval isn't membership
      expect(find.byType(ClanPage), findsNothing);
      expect(n.h.meCalls, calls + 1); // the existing single re-read on return
      await n.h.close(tester);
    },
  );

  testWidgets('invite-only clan: Explore; joining stays unavailable', (
    tester,
  ) async {
    final n = Nav();
    n.details['c-open'] = {
      ...clan('c-open', 'Open Pack'),
      'isRecruiting': false,
      'joinRequirements': {},
    };
    await n.h.mount(tester);
    await tester.tap(clanCard('Open Pack').first);
    await tester.pumpAndSettle();
    // Labelled "Invite only" (as on the WebApp) and disabled.
    final join = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Invite only'),
    );
    expect(join.onPressed, isNull);
    expect(find.text('Invite only · not recruiting right now'), findsOneWidget);
    await n.h.close(tester);
  });

  testWidgets(
    'direct link to another clan is not overridden by My Clan; leaving from a pushed own-clan page goes to Explore',
    (tester) async {
      final n = Nav(me: mine('c-own', 'Kathmandu Creators'));
      await n.h.mount(tester);
      final router = GoRouter.of(tester.element(myClan('c-own')));
      router.push('/clans/c-open');
      await tester.pumpAndSettle();
      final shown = tester.widget<ClanPage>(find.byType(ClanPage).last);
      expect(shown.id, 'c-open');
      expect(shown.embedded, isFalse);
      router.pop();
      await tester.pumpAndSettle();
      // Your own clan opened from a link (a pushed page): leaving goes to Explore.
      router.push('/clans/c-own');
      await tester.pumpAndSettle();
      await leave(tester);
      expectDirectory();
      expect(find.byType(ClanPage), findsNothing);
      expect(router.canPop(), isFalse);
      await n.h.close(tester);
    },
  );

  testWidgets(
    'membership changes while open: joining a clan opens it as yours on return; pull to refresh notices removal',
    (tester) async {
      final n = Nav(membership: const {'isMember': true, 'title': 'Pup'});
      n.details['c-open'] = {
        ...clan('c-open', 'Open Pack'),
        'isRecruiting': true,
        'joinRequirements': {'requireApproval': false},
      };
      await n.h.mount(tester);
      expectDirectory();
      await tester.tap(clanCard('Open Pack').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Join clan'));
      await tester.pumpAndSettle();
      GoRouter.of(tester.element(find.byType(ClanPage).last)).pop();
      await tester.pumpAndSettle();
      expect(myClan('c-open'), findsOneWidget);
      expect(n.h.meCalls, 2); // one fresh read after the join, none extra
      // Removed elsewhere; pull to refresh re-reads membership and opens Explore.
      n.me = null;
      await tester.fling(
        find.byType(Scrollable).last,
        const Offset(0, 400),
        1000,
      );
      await tester.pumpAndSettle();
      expectDirectory();
      expect(find.byType(ClanPage), findsNothing);
      await n.h.close(tester);
    },
  );

  testWidgets(
    'Back without loops: Explore ↔ your clan stay in the tab; Back from Clans goes to Den',
    (tester) async {
      final h = ClansHarness()
        ..me = (_) async => ok(mine('c-own', 'Kathmandu Creators'));
      await h.mount(tester);
      await explore(tester);
      await tester.tap(shortcut);
      await tester.pumpAndSettle();
      expect(myClan('c-own'), findsOneWidget);
      expect(GoRouter.of(tester.element(myClan('c-own'))).canPop(), isFalse);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(
        find.byType(ClansPage).hitTestable(),
        findsNothing,
      ); // Den, not another clan page
      await openTab(tester);
      expect(myClan('c-own'), findsOneWidget);
      expect(h.meCalls, 1); // switching tabs reads nothing again
      await h.close(tester);
    },
  );

  group('refresh on resume (membership changed on another device)', () {
    /// Background and back, in the order the platform reports it.
    void cycle(WidgetTester tester) {
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
    }

    Future<void> resume(WidgetTester tester) async {
      cycle(tester);
      await tester.pumpAndSettle();
    }

    testWidgets('unchanged: one quiet read, no notice, same page', (
      tester,
    ) async {
      final n = Nav(me: mine('c-own', 'Kathmandu Creators'));
      await n.h.mount(tester);
      await resume(tester);
      expect(n.h.meCalls, 2);
      expect(myClan('c-own'), findsOneWidget);
      expect(find.byType(SnackBar), findsNothing);
      await n.h.close(tester);
    });

    testWidgets(
      'removed elsewhere while on your clan: Explore, with a notice',
      (tester) async {
        final n = Nav(me: mine('c-own', 'Kathmandu Creators'));
        await n.h.mount(tester);
        n.me = null;
        await resume(tester);
        expect(n.h.meCalls, 2);
        expectDirectory();
        expect(find.byType(ClanPage), findsNothing);
        expect(
          find.text("You're no longer a member of Kathmandu Creators."),
          findsOneWidget,
        );
        await n.h.close(tester);
      },
    );

    testWidgets(
      'joined elsewhere while on Explore: stays on Explore, shortcut and notice',
      (tester) async {
        final n = Nav();
        await n.h.mount(tester);
        n.me = mine('c-ridge', 'Ridge Runners');
        await resume(tester);
        expectDirectory();
        expect(find.byType(ClanPage), findsNothing);
        expect(shortcut, findsOneWidget);
        expect(
          find.text('You are now a member of Ridge Runners.'),
          findsOneWidget,
        );
        await n.h.close(tester);
      },
    );

    testWidgets(
      'viewing another clan when removed elsewhere: that page stays; the Clans tab shows Explore after',
      (tester) async {
        final n = Nav(me: mine('c-own', 'Kathmandu Creators'));
        await n.h.mount(tester);
        final router = GoRouter.of(tester.element(myClan('c-own')));
        router.push('/clans/c-open');
        await tester.pumpAndSettle();
        n.me = null;
        await resume(tester);
        final top = tester.widget<ClanPage>(find.byType(ClanPage).last);
        expect(top.id, 'c-open'); // not navigated away
        expect(
          find.text("You're no longer a member of Kathmandu Creators."),
          findsOneWidget,
        );
        router.pop();
        await tester.pumpAndSettle();
        expectDirectory();
        expect(find.byType(ClanPage), findsNothing);
        await n.h.close(tester);
      },
    );

    testWidgets(
      'no duplicate reads: a resume while a read runs, or a failed read, changes nothing',
      (tester) async {
        final slow = Completer<ResponseBody>();
        var calls = 0;
        final h = ClansHarness()
          ..me = (_) {
            calls++;
            return calls == 1
                ? Future.value(ok(mine('c-own', 'Kathmandu Creators')))
                : slow.future;
          };
        await h.mount(tester);
        cycle(tester);
        await ClansHarness.steps(tester);
        cycle(tester);
        await ClansHarness.steps(tester);
        expect(h.meCalls, 2); // the second resume found a read running
        expect(myClan('c-own'), findsOneWidget); // no loader while it runs
        slow.complete(fail());
        await tester.pumpAndSettle();
        expect(
          myClan('c-own'),
          findsOneWidget,
        ); // a failed read keeps what was known
        expect(find.byType(SnackBar), findsNothing);
        await h.close(tester);
      },
    );
  });
}
