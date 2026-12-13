import 'dart:io';
import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:twon_mobile/app.dart';
import 'package:twon_mobile/core/api.dart';
import 'package:twon_mobile/core/theme.dart';
import 'package:twon_mobile/core/token_store.dart';
import 'package:twon_mobile/features/auth/auth_cubit.dart';

/// UX-4D: Android Back on the shell, the top-level title at small widths and
/// large text, tab screen-reader semantics and the Chat heading.
void main() {
  // The real Inter faces, so title widths are true to the device (the test
  // font draws every glyph a full em wide).
  setUpAll(() async {
    final loader = FontLoader('Inter');
    for (final f in ['Regular', 'SemiBold', 'Bold', 'ExtraBold']) {
      final bytes = File('assets/fonts/Inter-$f.ttf').readAsBytesSync();
      loader.addFont(Future.value(ByteData.view(bytes.buffer)));
    }
    await loader.load();
  });

  late List<String> systemCalls;
  late List<bool> frameworkHandlesBack;

  setUp(() {
    systemCalls = [];
    frameworkHandlesBack = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'SystemNavigator.pop') systemCalls.add('exit');
          if (call.method == 'SystemNavigator.setFrameworkHandlesBack') {
            frameworkHandlesBack.add(call.arguments as bool);
          }
          return null;
        });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null);
  });

  /// The app's route shape: five primary branches in a StatefulShellRoute and
  /// secondary pages in their own shell above it. Pages are stand-ins.
  GoRouter buildRouter(String initial) {
    Widget page(String name) => Builder(
      builder: (c) => Center(
        child: TextButton(
          key: ValueKey('sheet-$name'),
          onPressed: () => showModalBottomSheet<void>(
            context: c,
            builder: (_) => const SizedBox(height: 120, child: Text('Sheet')),
          ),
          child: Text('page:$name'),
        ),
      ),
    );
    return GoRouter(
      initialLocation: initial,
      routes: [
        StatefulShellRoute.indexedStack(
          builder: (c, s, shell) =>
              AppShell(path: s.uri.path, navigationShell: shell, child: shell),
          branches: [
            for (final d in AppShell.destinations)
              StatefulShellBranch(
                routes: [GoRoute(path: d.$1, builder: (_, _) => page(d.$1))],
              ),
          ],
        ),
        ShellRoute(
          builder: (c, s, child) => AppShell(path: s.uri.path, child: child),
          routes: [
            GoRoute(
              path: '/notifications',
              builder: (_, _) => page('/notifications'),
            ),
            GoRoute(
              path: '/clans/:id',
              builder: (_, s) => page('/clans/${s.pathParameters['id']}'),
            ),
          ],
        ),
      ],
    );
  }

  Future<GoRouter> mount(
    WidgetTester tester, {
    String initial = '/feed',
    double width = 390,
    double textScale = 1,
    bool reduceMotion = false,
  }) async {
    tester.view.physicalSize = Size(width, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    // Android only reports Back handling to the engine once resumed.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final router = buildRouter(initial);
    addTearDown(router.dispose);
    final api = DioRepository(
      baseUrl: 'https://test.invalid/api/v1',
      store: SecureSessionStore(),
    );
    await tester.pumpWidget(
      BlocProvider<AuthCubit>(
        create: (_) => AuthCubit(api),
        child: MaterialApp.router(
          theme: twonTheme(Brightness.light),
          routerConfig: router,
          builder: (c, child) => MediaQuery(
            data: MediaQuery.of(c).copyWith(
              textScaler: TextScaler.linear(textScale),
              disableAnimations: reduceMotion,
            ),
            child: child!,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return router;
  }

  // The top route, including pushed pages (the configuration's own uri reports
  // the page beneath a push).
  String location(GoRouter r) => r.state.uri.toString();

  Future<void> back(WidgetTester tester) async {
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
  }

  Future<void> tapTab(WidgetTester tester, String path) async {
    await tester.tap(find.byKey(ValueKey('tab-$path')));
    await tester.pumpAndSettle();
  }

  ScaffoldState shellScaffold(WidgetTester tester) =>
      tester.state<ScaffoldState>(find.byType(Scaffold).hitTestable().first);

  Future<void> openDrawer(WidgetTester tester) async {
    final scaffolds = tester.stateList<ScaffoldState>(find.byType(Scaffold));
    // The topmost shell is the last one in the tree.
    scaffolds.last.openDrawer();
    await tester.pumpAndSettle();
    expect(scaffolds.last.isDrawerOpen, isTrue);
  }

  int selectedTab(WidgetTester tester) => tester
      .widget<SocialBottomBar>(find.byType(SocialBottomBar))
      .selectedIndex;

  group('Android Back', () {
    testWidgets('on Den with nothing open, Back is left to the system', (
      tester,
    ) async {
      final r = await mount(tester);
      expect(frameworkHandlesBack.lastOrNull ?? false, isFalse);
      await back(tester);
      expect(systemCalls, ['exit']);
      expect(location(r), '/feed');
    });

    testWidgets('on another primary tab, Back returns to Den, then exits', (
      tester,
    ) async {
      for (final d in AppShell.destinations.skip(1)) {
        systemCalls.clear();
        final r = await mount(tester);
        await tapTab(tester, d.$1);
        expect(location(r), d.$1);
        // Android (including predictive Back) is told the app handles Back.
        expect(frameworkHandlesBack.last, isTrue, reason: d.$1);
        await back(tester);
        expect(location(r), '/feed', reason: d.$1);
        expect(selectedTab(tester), 0);
        expect(systemCalls, isEmpty, reason: d.$1);
        expect(frameworkHandlesBack.last, isFalse, reason: d.$1);
        await back(tester);
        expect(systemCalls, ['exit'], reason: d.$1);
      }
    });

    testWidgets('an open drawer closes first, on Den and on other tabs', (
      tester,
    ) async {
      final r = await mount(tester);
      await openDrawer(tester);
      expect(frameworkHandlesBack.last, isTrue);
      await back(tester);
      expect(shellScaffold(tester).isDrawerOpen, isFalse);
      expect(location(r), '/feed');
      expect(systemCalls, isEmpty);

      await tapTab(tester, '/events');
      await openDrawer(tester);
      await back(tester);
      expect(shellScaffold(tester).isDrawerOpen, isFalse);
      expect(location(r), '/events');
      await back(tester);
      expect(location(r), '/feed');
      expect(systemCalls, isEmpty);
    });

    testWidgets('a pushed page pops back to the tab it came from', (
      tester,
    ) async {
      final r = await mount(tester);
      await tapTab(tester, '/events');
      r.push('/notifications');
      await tester.pumpAndSettle();
      expect(find.text('page:/notifications'), findsOneWidget);
      await back(tester);
      expect(location(r), '/events');
      expect(selectedTab(tester), 3);
      await back(tester);
      expect(location(r), '/feed');
      expect(systemCalls, isEmpty);
    });

    testWidgets('a drawer over a pushed page closes without popping it', (
      tester,
    ) async {
      final r = await mount(tester, initial: '/clans');
      r.push('/clans/c1');
      await tester.pumpAndSettle();
      await openDrawer(tester);
      await back(tester);
      expect(location(r), '/clans/c1');
      expect(find.text('page:/clans/c1'), findsOneWidget);
      await back(tester);
      expect(location(r), '/clans');
      await back(tester);
      expect(location(r), '/feed');
      expect(systemCalls, isEmpty);
    });

    testWidgets('dialogs and sheets close before the tab changes', (
      tester,
    ) async {
      final r = await mount(tester, initial: '/events');
      // A dialog on the root navigator.
      showDialog<void>(
        context: tester.element(find.byType(SocialBottomBar)),
        builder: (_) => const AlertDialog(content: Text('Dialog')),
      );
      await tester.pumpAndSettle();
      await back(tester);
      expect(find.text('Dialog'), findsNothing);
      expect(location(r), '/events');
      // A sheet inside the tab's own navigator.
      await tester.tap(find.byKey(const ValueKey('sheet-/events')));
      await tester.pumpAndSettle();
      expect(find.text('Sheet'), findsOneWidget);
      await back(tester);
      expect(find.text('Sheet'), findsNothing);
      expect(location(r), '/events');
      await back(tester);
      expect(location(r), '/feed');
      expect(systemCalls, isEmpty);
    });

    testWidgets('a deep link to a tab: Back goes to Den, not out of the app', (
      tester,
    ) async {
      final r = await mount(tester, initial: '/merch');
      await back(tester);
      expect(location(r), '/feed');
      await back(tester);
      expect(systemCalls, ['exit']);
    });

    testWidgets('a deep link to a secondary page keeps its existing Back', (
      tester,
    ) async {
      final r = await mount(tester, initial: '/clans/c9');
      await back(tester);
      // Unchanged from before UX-4D: nothing beneath it, so the system acts.
      expect(location(r), '/clans/c9');
      expect(systemCalls, ['exit']);
    });

    testWidgets('Den keeps its state when Back returns to it', (tester) async {
      final r = await mount(tester);
      final denPage = find.text('page:/feed', skipOffstage: false);
      final before = tester.element(denPage);
      await tapTab(tester, '/clans');
      await back(tester);
      expect(location(r), '/feed');
      expect(tester.element(denPage), same(before));
    });

    testWidgets('works with reduced motion', (tester) async {
      final r = await mount(tester, reduceMotion: true);
      await tapTab(tester, '/messages');
      await back(tester);
      expect(location(r), '/feed');
    });
  });

  group('top-level title', () {
    RenderParagraph titleParagraph(WidgetTester tester, String text) =>
        tester.renderObject<RenderParagraph>(
          find.descendant(of: find.byType(AppBar), matching: find.text(text)),
        );

    for (final width in [320.0, 360.0, 390.0, 411.0]) {
      for (final scale in [1.0, 1.15, 1.3, 1.5, 2.0]) {
        testWidgets('Gatherings is whole at $width dp, text x$scale', (
          tester,
        ) async {
          await mount(
            tester,
            initial: '/events',
            width: width,
            textScale: scale,
          );
          final p = titleParagraph(tester, 'Gatherings');
          expect(p.didExceedMaxLines, isFalse);
          final effective = p.textScaler.scale(p.text.style!.fontSize!);
          expect(effective, greaterThanOrEqualTo(ShellTitle.minEffectiveSize));
          // Every action is still there, each at least 48 x 48.
          for (final tip in ['Find members', 'Notifications', 'Settings']) {
            final button = find.descendant(
              of: find.byType(AppBar),
              matching: find.byTooltip(tip),
            );
            expect(button, findsOneWidget, reason: tip);
            final size = tester.getSize(button);
            expect(size.width, greaterThanOrEqualTo(48), reason: tip);
            expect(size.height, greaterThanOrEqualTo(48), reason: tip);
          }
          expect(tester.takeException(), isNull);
        });
      }
    }

    testWidgets('at the full theme size wherever it fits', (tester) async {
      await mount(tester, initial: '/events', width: 411);
      final p = titleParagraph(tester, 'Gatherings');
      expect(p.text.style!.fontSize, 20);
    });

    testWidgets('the title is a heading', (tester) async {
      final handle = tester.ensureSemantics();
      await mount(tester, initial: '/events', width: 320);
      final data = tester
          .getSemantics(
            find.descendant(
              of: find.byType(AppBar),
              matching: find.text('Gatherings'),
            ),
          )
          .getSemanticsData();
      expect(data.label, 'Gatherings');
      expect(data.flagsCollection.isHeader, isTrue);
      handle.dispose();
    });
  });

  group('tab semantics', () {
    testWidgets('a tab bar of tabs; each name once, with state and position', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await mount(tester, initial: '/events');
      final names = [for (final d in AppShell.destinations) d.$2];
      for (var i = 0; i < names.length; i++) {
        final node = tester.getSemantics(
          find.byKey(ValueKey('tab-${AppShell.destinations[i].$1}')),
        );
        final data = node.getSemanticsData();
        expect(data.label, names[i]);
        expect(data.hint, 'Tab ${i + 1} of 5');
        expect(data.tooltip, isEmpty);
        expect(data.role, SemanticsRole.tab);
        expect(
          data.flagsCollection.isSelected,
          i == 3 ? Tristate.isTrue : Tristate.isFalse,
        );
        expect(data.hasAction(SemanticsAction.tap), isTrue);
        expect(node.parent!.getSemanticsData().role, SemanticsRole.tabBar);
      }
      // The visible label is not a second, separate node.
      expect(find.bySemanticsLabel('Gatherings tab'), findsNothing);
      expect(
        find.bySemanticsLabel(RegExp('Gatherings.*Gatherings')),
        findsNothing,
      );
      handle.dispose();
    });

    testWidgets('selection follows the tab', (tester) async {
      final handle = tester.ensureSemantics();
      await mount(tester);
      await tapTab(tester, '/merch');
      expect(
        tester
            .getSemantics(find.byKey(const ValueKey('tab-/merch')))
            .getSemanticsData()
            .flagsCollection
            .isSelected,
        Tristate.isTrue,
      );
      expect(
        tester
            .getSemantics(find.byKey(const ValueKey('tab-/feed')))
            .getSemanticsData()
            .flagsCollection
            .isSelected,
        Tristate.isFalse,
      );
      handle.dispose();
    });
  });

  group('Chat heading', () {
    testWidgets('the Chat tab is headed "Chat"', (tester) async {
      await mount(tester, initial: '/messages');
      expect(
        find.descendant(of: find.byType(AppBar), matching: find.text('Chat')),
        findsOneWidget,
      );
      expect(find.text('Pack Chat'), findsNothing);
    });

    test('other titles and the routes are unchanged', () {
      String t(String p) => AppShell(path: p, child: const SizedBox()).title;
      expect(t('/messages'), 'Chat');
      expect(t('/clans'), 'Clans');
      expect(t('/events'), 'Gatherings');
      expect(t('/merch'), 'Pack Gear');
      expect(t('/feed'), '');
    });
  });
}
