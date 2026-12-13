import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:twon_mobile/features/auth/auth_cubit.dart';
import 'package:twon_mobile/features/auth/auth_return.dart';

/// TWON-UX-4 Batch A4 (S10): sign-in returns to the page it interrupted.
void main() {
  const starting = AuthState();
  const signedOut = AuthState(status: AuthStatus.signedOut);
  const expired = AuthState(status: AuthStatus.signedOut, expired: true);
  const twoFactor = AuthState(status: AuthStatus.twoFactor, challenge: 'c');
  AuthState user(String id) =>
      AuthState(status: AuthStatus.authenticated, user: {'_id': id});
  Uri u(String s) => Uri.parse(s);

  group('safeTarget', () {
    for (final ok in {
      '/feed': '/feed',
      '/clans/twon_demo_clan_0/members': '/clans/twon_demo_clan_0/members',
      '/posts/abc?comment=9': '/posts/abc?comment=9',
      '/settings/2fa': '/settings/2fa',
      '/pair?t=pairing-token': '/pair?t=pairing-token',
      '/identity/pair?t=x&code=1': '/identity/pair?t=x',
      '/verification/capture': '/verification',
      '/messages/abc?token=secret&ref=push': '/messages/abc?ref=push',
    }.entries) {
      test('accepts ${ok.key}', () {
        expect(AuthReturn.safeTarget(u(ok.key)), ok.value);
      });
    }
    for (final bad in [
      '/auth/login',
      '/starting',
      '/unknown',
      '/',
      '//evil.example/feed',
      '/clans//x',
      'https://evil.example/feed',
      '/feed%2F%2Fevil',
      'feed',
    ]) {
      test('rejects $bad', () {
        expect(AuthReturn.safeTarget(u(bad)), isNull);
      });
    }
    test('dot segments are resolved by Uri.parse and stay inside the app', () {
      expect(AuthReturn.safeTarget(u('/clans/../settings')), '/settings');
      // Uri.parse also turns a backslash into a slash: still an in-app path.
      expect(AuthReturn.safeTarget(u('/feed\\evil')), '/feed/evil');
    });
    test('a twon:// identity link keeps its pairing token', () {
      expect(
        AuthReturn.safeTarget(u('twon://identity/pair?t=tok')),
        '/pair?t=tok',
      );
    });
    test('every allowed section is a real top-level route', () {
      expect(
        AuthReturn.sections,
        containsAll(['feed', 'clans', 'messages', 'events', 'merch']),
      );
      expect(AuthReturn.sections.contains('auth'), isFalse);
      expect(AuthReturn.sections.contains('starting'), isFalse);
    });
  });

  group('redirect', () {
    test('cold start: a protected deep link survives start-up and sign-in', () {
      final r = AuthReturn();
      expect(r.redirect(starting, u('/clans/abc')), '/starting');
      expect(r.redirect(starting, u('/starting')), isNull);
      expect(r.redirect(signedOut, u('/starting')), '/auth/login');
      expect(r.redirect(signedOut, u('/auth/login')), isNull);
      expect(r.redirect(user('u1'), u('/auth/login')), '/clans/abc');
      expect(r.redirect(user('u1'), u('/clans/abc')), isNull);
      expect(r.redirect(user('u1'), u('/clans/abc/members')), isNull);
      expect(r.pending, isNull, reason: 'used once the person moves on');
    });

    test(
      'a repeated evaluation before landing still restores (bootstrap emits twice)',
      () {
        final r = AuthReturn();
        expect(
          r.redirect(starting, u('twon://identity/pair?t=tok')),
          '/starting',
        );
        expect(r.redirect(user('u1'), u('/starting')), '/pair?t=tok');
        expect(r.redirect(user('u1'), u('/starting')), '/pair?t=tok');
        expect(r.redirect(user('u1'), u('/pair?t=tok')), isNull);
        // The stale /starting re-evaluation after the target resolves to it again.
        expect(r.redirect(user('u1'), u('/starting')), '/pair?t=tok');
        expect(r.redirect(user('u1'), u('/verification/capture')), isNull);
        expect(r.pending, isNull);
        expect(
          r.redirect(user('u1'), u('/starting')),
          '/feed',
          reason: 'not restored a second time',
        );
      },
    );

    test('cold start with a saved session goes straight to the deep link', () {
      final r = AuthReturn();
      expect(r.redirect(starting, u('/events/e1')), '/starting');
      expect(r.redirect(user('u1'), u('/starting')), '/events/e1');
    });

    test('no deep link keeps the feed as the landing page', () {
      final r = AuthReturn();
      expect(r.redirect(starting, u('/feed')), '/starting');
      expect(r.redirect(user('u1'), u('/starting')), '/feed');
      final r2 = AuthReturn();
      expect(r2.redirect(signedOut, u('/auth/login')), isNull);
      expect(r2.redirect(user('u1'), u('/auth/login')), '/feed');
    });

    test(
      'warm start: a deep link while signed out is restored after sign-in',
      () {
        final r = AuthReturn();
        expect(r.redirect(signedOut, u('/auth/login')), isNull);
        expect(r.redirect(signedOut, u('/pair?t=tok')), '/auth/login');
        expect(r.redirect(user('u1'), u('/auth/login')), '/pair?t=tok');
      },
    );

    test('two-step sign-in keeps the destination until it completes', () {
      final r = AuthReturn();
      r.redirect(signedOut, u('/orders'));
      expect(r.redirect(twoFactor, u('/auth/login')), isNull);
      expect(r.redirect(user('u1'), u('/auth/login')), '/orders');
    });

    test('an expired session returns the same account to where it was', () {
      final r = AuthReturn();
      expect(r.redirect(user('u1'), u('/messages/m1')), isNull);
      expect(r.redirect(expired, u('/messages/m1')), '/auth/login');
      expect(r.redirect(expired, u('/auth/login')), isNull);
      expect(r.redirect(user('u1'), u('/auth/login')), '/messages/m1');
    });

    test('an expired session never hands its page to a different account', () {
      final r = AuthReturn();
      r.redirect(user('u1'), u('/messages/m1'));
      r.redirect(expired, u('/messages/m1'));
      expect(r.redirect(user('u2'), u('/auth/login')), '/feed');
    });

    test(
      'a deliberate sign-out forgets the page; the next sign-in uses the feed',
      () {
        final r = AuthReturn();
        r.redirect(user('u1'), u('/settings/sessions'));
        expect(r.redirect(signedOut, u('/settings/sessions')), '/auth/login');
        expect(r.pending, isNull);
        expect(r.redirect(user('u2'), u('/auth/login')), '/feed');
      },
    );

    test('unsafe or unknown destinations fall back to the feed', () {
      for (final bad in ['/unknown', '/clans/../x', '/auth/register']) {
        final r = AuthReturn();
        r.redirect(starting, u(bad));
        expect(r.redirect(user('u1'), u('/starting')), '/feed', reason: bad);
      }
    });

    test('signed-in navigation is never redirected', () {
      final r = AuthReturn();
      expect(r.redirect(user('u1'), u('/clans/abc/members')), isNull);
      expect(
        r.redirect(user('u1'), u('/unknown')),
        isNull,
        reason: 'errorBuilder handles it',
      );
    });
  });

  group('go_router integration', () {
    late ValueNotifier<AuthState> state;
    GoRouter build(String initial) {
      final returnTo = AuthReturn();
      Widget page(String name) => Scaffold(body: Text('page:$name'));
      return GoRouter(
        initialLocation: initial,
        refreshListenable: state,
        redirect: (_, s) => returnTo.redirect(state.value, s.uri),
        errorBuilder: (_, _) => page('unavailable'),
        routes: [
          GoRoute(path: '/starting', builder: (_, _) => page('starting')),
          GoRoute(path: '/auth/:mode', builder: (_, _) => page('login')),
          GoRoute(path: '/feed', builder: (_, _) => page('feed')),
          GoRoute(
            path: '/clans/:id',
            builder: (_, s) => page('clan ${s.pathParameters['id']}'),
          ),
          GoRoute(
            path: '/pair',
            builder: (_, s) => page('pair ${s.uri.queryParameters['t']}'),
          ),
        ],
      );
    }

    setUp(() => state = ValueNotifier(starting));
    tearDown(() => state.dispose());

    testWidgets('cold-start deep link → sign in → original page', (
      tester,
    ) async {
      final router = build('/clans/abc');
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      expect(find.text('page:starting'), findsOneWidget);
      state.value = signedOut;
      await tester.pumpAndSettle();
      expect(find.text('page:login'), findsOneWidget);
      state.value = user('u1');
      await tester.pumpAndSettle();
      expect(find.text('page:clan abc'), findsOneWidget);
    });

    testWidgets(
      'saved session: authenticated emitted twice still opens the link',
      (tester) async {
        final router = build('/pair?t=tok');
        await tester.pumpWidget(MaterialApp.router(routerConfig: router));
        expect(find.text('page:starting'), findsOneWidget);
        // AuthCubit.bootstrap emits authenticated, then again after refreshProfile.
        state.value = user('u1');
        state.value = user('u1');
        await tester.pumpAndSettle();
        expect(find.text('page:pair tok'), findsOneWidget);
      },
    );

    testWidgets('warm-start identity pairing link survives sign-in', (
      tester,
    ) async {
      final router = build('/feed');
      await tester.pumpWidget(MaterialApp.router(routerConfig: router));
      state.value = signedOut;
      await tester.pumpAndSettle();
      router.go('/pair?t=tok');
      await tester.pumpAndSettle();
      expect(find.text('page:login'), findsOneWidget);
      state.value = user('u1');
      await tester.pumpAndSettle();
      expect(find.text('page:pair tok'), findsOneWidget);
    });

    testWidgets(
      'expiry, then sign-out by choice, then sign-in lands on the feed',
      (tester) async {
        final router = build('/feed');
        await tester.pumpWidget(MaterialApp.router(routerConfig: router));
        state.value = user('u1');
        await tester.pumpAndSettle();
        router.go('/clans/abc');
        await tester.pumpAndSettle();
        state.value = expired;
        await tester.pumpAndSettle();
        expect(find.text('page:login'), findsOneWidget);
        state.value = user('u1');
        await tester.pumpAndSettle();
        expect(find.text('page:clan abc'), findsOneWidget);
        state.value = signedOut;
        await tester.pumpAndSettle();
        state.value = user('u2');
        await tester.pumpAndSettle();
        expect(find.text('page:feed'), findsOneWidget);
      },
    );
  });
}
