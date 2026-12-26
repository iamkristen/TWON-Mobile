import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:twon_mobile/app.dart';
import 'package:twon_mobile/core/theme.dart';

/// The liquid-pill bottom bar: inactive tabs show their icon only; the
/// selected one shows icon and label in a pill that slides between tabs.

/// Mirrors how the shell drives the bar: the parent owns `selectedIndex` and
/// rebuilds when the bar reports a new tab.
class _BarHost extends StatefulWidget {
  const _BarHost();
  @override
  State<_BarHost> createState() => _BarHostState();
}

class _BarHostState extends State<_BarHost> {
  int index = 0;
  @override
  Widget build(BuildContext c) => Scaffold(
    body: Align(
      alignment: Alignment.bottomCenter,
      child: SocialBottomBar(
        selectedIndex: index,
        onSelect: (i) => setState(() => index = i),
      ),
    ),
  );
}

Finder tab(String route) => find.byKey(ValueKey('tab-$route'));
Rect pill(WidgetTester t) => t.getRect(find.byKey(const ValueKey('nav-pill')));

/// The labels drawn (visible) in the bar.
List<String> shownLabels(WidgetTester t) => [
  for (final e in find.byType(Text).evaluate())
    if (e.widget is Text &&
        (find
            .ancestor(
              of: find.byWidget(e.widget),
              matching: find.byType(Opacity),
            )
            .evaluate()
            .any((o) => (o.widget as Opacity).opacity > 0)))
      (e.widget as Text).data!.replaceAll('-\n', ''),
];

void main() {
  Future<void> host(
    WidgetTester tester, {
    double width = 360,
    double text = 1,
    Brightness brightness = Brightness.dark,
    bool reduceMotion = false,
  }) async {
    tester.view.physicalSize = Size(width, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MediaQuery(
        data: MediaQueryData(
          size: Size(width, 800),
          textScaler: TextScaler.linear(text),
          disableAnimations: reduceMotion,
        ),
        child: MaterialApp(
          theme: twonTheme(brightness),
          home: const _BarHost(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'only the selected tab shows its label; the others are icons only',
    (tester) async {
      await host(tester);
      for (final d in AppShell.destinations) {
        expect(tab(d.$1), findsOneWidget);
      }
      expect(shownLabels(tester), ['Den']);
      expect(find.byType(Icon), findsNWidgets(5));
      // The pill is the selected tab.
      expect(pill(tester).left, closeTo(tester.getRect(tab('/feed')).left, .5));
      expect(
        pill(tester).width,
        closeTo(tester.getRect(tab('/feed')).width, .5),
      );

      await tester.tap(tab('/events'));
      await tester.pumpAndSettle();
      expect(shownLabels(tester), ['Gatherings']);
      final g = tester.getRect(tab('/events'));
      expect(pill(tester).left, closeTo(g.left, .5));
      expect(pill(tester).width, closeTo(g.width, .5));
      // Inactive tabs are evenly spaced, each at least a 48 dp target.
      final widths = [
        for (final r in ['/feed', '/clans', '/messages', '/merch'])
          tester.getSize(tab(r)).width,
      ];
      for (final w in widths) {
        expect(w, closeTo(widths.first, .01));
        expect(w, greaterThanOrEqualTo(48));
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'the pill slides in both directions, stretching a little on the way',
    (tester) async {
      await host(tester, width: 411);
      final start = pill(tester);
      await tester.tap(tab('/merch'));
      await tester.pump();
      Future<Rect> end() async {
        await tester.pumpAndSettle();
        return pill(tester);
      }

      // Mid-way: between the two tabs, the leading (right) edge ahead.
      await tester.pump(const Duration(milliseconds: 90));
      final mid = pill(tester);
      final finalRect = await end();
      expect(mid.left, greaterThan(start.left));
      expect(mid.right, lessThan(finalRect.right + .5));
      expect(mid.width, greaterThan(start.width)); // stretched
      expect(finalRect.left, closeTo(tester.getRect(tab('/merch')).left, .5));
      // Back to the left: the left edge leads.
      await tester.tap(tab('/clans'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 90));
      final back = pill(tester);
      expect(back.left, lessThan(finalRect.left));
      expect(back.width, greaterThan(48));
      await tester.pumpAndSettle();
      expect(
        pill(tester).left,
        closeTo(tester.getRect(tab('/clans')).left, .5),
      );
      expect(shownLabels(tester), ['Clans']);
    },
  );

  testWidgets('the whole change takes about 200 ms, without stretching', (
    tester,
  ) async {
    await host(tester);
    final start = pill(tester).width;
    await tester.tap(tab('/messages'));
    await tester.pump();
    final widths = <double>[];
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 25));
      widths.add(pill(tester).width);
    }
    expect(
      pill(tester).left,
      isNot(closeTo(tester.getRect(tab('/messages')).left, .5)),
    ); // still on its way at 100 ms
    await tester.pump(const Duration(milliseconds: 110));
    final settled = pill(tester);
    expect(settled.left, closeTo(tester.getRect(tab('/messages')).left, .5));
    // Both edges glide together: the width only moves between its start and
    // end values, never past them (no liquid stretch).
    final end = settled.width;
    for (final w in widths) {
      expect(w, inInclusiveRange(math.min(start, end) - .5, math.max(start, end) + .5));
    }
    await tester.pump(const Duration(milliseconds: 100));
    expect(pill(tester), settled); // done by ~200 ms
  });

  for (final (width, text) in [(411.0, 1.0), (320.0, 1.0), (320.0, 2.0)]) {
    testWidgets('the pill is inset in the navy bar at either end '
        '($width dp, text x$text)', (tester) async {
      await host(tester, width: width, text: text);
      final bar = tester.getRect(find.byKey(const ValueKey('nav-bar')));
      for (final r in ['/feed', '/merch', '/events']) {
        await tester.tap(tab(r));
        await tester.pumpAndSettle();
        final p = pill(tester);
        // The test font is wider than Inter, so this checks the tightest
        // level's side inset; the roomy level's 12 dp is in a11y_nav_clans.
        const side = 5.0;
        expect(p.left - bar.left, greaterThanOrEqualTo(side + 1 - .01), reason: r);
        expect(bar.right - p.right, greaterThanOrEqualTo(side + 1 - .01), reason: r);
        expect(p.top - bar.top, closeTo(SocialBottomBar.pillInset + 1, .01));
        expect(bar.bottom - p.bottom, closeTo(SocialBottomBar.pillInset + 1, .01));
        // Vertically centred, and never the bar's full height.
        expect(p.center.dy, closeTo(bar.center.dy, .01));
        expect(p.height, lessThan(bar.height - 16));
        expect(tester.takeException(), isNull);
      }
    });
  }

  testWidgets('rapid taps never jump or glitch and settle on the last tab', (
    tester,
  ) async {
    await host(tester, width: 320);
    var last = pill(tester);
    for (final r in ['/events', '/clans', '/merch', '/feed', '/events']) {
      await tester.tap(tab(r));
      for (var f = 0; f < 4; f++) {
        await tester.pump(const Duration(milliseconds: 16));
        final now = pill(tester);
        // Continuous: a frame never moves an edge by more than a slot.
        expect((now.left - last.left).abs(), lessThan(70));
        expect(now.width, greaterThan(0));
        expect(tester.takeException(), isNull);
        last = now;
      }
    }
    await tester.pumpAndSettle();
    expect(shownLabels(tester), ['Gatherings']);
    expect(pill(tester).left, closeTo(tester.getRect(tab('/events')).left, .5));
  });

  testWidgets('tapping the already selected tab does not fire again', (
    tester,
  ) async {
    var calls = 0;
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: twonTheme(Brightness.dark),
        home: Scaffold(
          body: SocialBottomBar(selectedIndex: 1, onSelect: (_) => calls++),
        ),
      ),
    );
    await tester.tap(tab('/clans'));
    await tester.pumpAndSettle();
    expect(calls, 0);
  });

  testWidgets('reduced motion: the change is immediate', (tester) async {
    await host(tester, reduceMotion: true);
    await tester.tap(tab('/events'));
    await tester.pump();
    await tester.pump();
    expect(shownLabels(tester), ['Gatherings']);
    expect(pill(tester).left, closeTo(tester.getRect(tab('/events')).left, .5));
  });

  testWidgets('320 dp, 2× text, light theme: every tab fits, 48 dp targets', (
    tester,
  ) async {
    await host(tester, width: 320, text: 2, brightness: Brightness.light);
    for (final r in ['/events', '/merch', '/messages']) {
      await tester.tap(tab(r));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: r);
      for (final d in AppShell.destinations) {
        final rect = tester.getRect(tab(d.$1));
        expect(rect.width, greaterThanOrEqualTo(48), reason: d.$2);
        expect(rect.height, greaterThanOrEqualTo(48), reason: d.$2);
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(320));
      }
    }
  });
}
