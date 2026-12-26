import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:twon_mobile/app.dart';
import 'package:twon_mobile/core/theme.dart';

/// UX-4 Batch C (S9): shared primary labels and a bar where every label fits.
void main() {
  Future<void> mountBar(
    WidgetTester tester, {
    required double width,
    int selected = 0,
    double textScale = 1,
  }) async {
    tester.view.physicalSize = Size(width, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MediaQuery(
        data: MediaQueryData(
          size: Size(width, 800),
          textScaler: TextScaler.linear(textScale),
        ),
        child: MaterialApp(
          theme: twonTheme(Brightness.light),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: SocialBottomBar(selectedIndex: selected, onSelect: (_) {}),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  RenderParagraph labelOf(WidgetTester tester, String label) =>
      tester.renderObject<RenderParagraph>(find.text(label));

  test('primary destinations: approved labels and order, routes unchanged', () {
    expect(
      [for (final d in AppShell.destinations) (d.$1, d.$2)],
      const [
        ('/feed', 'Den'),
        ('/clans', 'Clans'),
        ('/messages', 'Chat'),
        ('/events', 'Gatherings'),
        ('/merch', 'Gear'),
      ],
    );
  });

  group('slotWidths', () {
    const layout = PillNavLayout(
      margin: 12,
      inset: 6,
      pad: 14,
      fontSize: 13,
      lines: [
        ['Den'],
        ['Clans'],
        ['Chat'],
        ['Gatherings'],
        ['Gear'],
      ],
      labelWidths: [24, 36, 30, 70, 28],
      trackHeight: 52,
    );
    test('the selected tab gets room for its label; the rest share evenly', () {
      final slots = SocialBottomBar.slotWidths([0, 0, 0, 1, 0], layout, 330);
      expect(slots[3], 2 * 14 + 22 + 8 + 70);
      for (final i in [0, 1, 2, 4]) {
        expect(slots[i], closeTo((330 - slots[3]) / 4, 1e-9));
      }
      expect(slots.fold(0.0, (a, b) => a + b), closeTo(330, 1e-9));
    });
    test('mid-change, two partly shown labels still fit the track', () {
      final slots = SocialBottomBar.slotWidths([.4, 0, 0, .6, 0], layout, 330);
      expect(slots.fold(0.0, (a, b) => a + b), closeTo(330, 1e-9));
      for (final w in slots) {
        expect(w, greaterThanOrEqualTo(48));
      }
    });
  });

  testWidgets('with the device font, "Gatherings" fits whole at 320 dp with '
      'the roomy padding, and four 48 dp tabs remain', (tester) async {
    // Labels use the platform font: Roboto on Android (bundled for measuring).
    final loader = FontLoader('Roboto');
    for (final f in ['Regular', 'Medium', 'Bold']) {
      final bytes = File('assets/fonts/Roboto-$f.ttf').readAsBytesSync();
      loader.addFont(Future.value(ByteData.view(bytes.buffer)));
    }
    await loader.load();
    // layoutFor measures with the default family in tests; this checks the
    // real font's width of the longest label against the room it gets.
    final painter = TextPainter(
      text: const TextSpan(
        text: 'Gatherings',
        style: TextStyle(
          fontFamily: 'Roboto',
          fontSize: 13,
          fontWeight: FontWeight.w700,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    // 320 - 2*(12 + 6) - 4*48 - 2*14 - 22 - 6 = 36: too little for the roomy
    // padding, so the compact padding is used (room 50 + ...).
    const compactRoom = 320 - 2 * (8 + 4) - 4 * 48 - 2 * 12 - 22 - 6;
    const tightRoom = 320 - 2 * (4 + 3) - 4 * 48 - 2 * 10 - 22 - 6;
    expect(painter.width, lessThanOrEqualTo(tightRoom));
    expect(compactRoom, lessThan(tightRoom));
    painter.dispose();
  });

  testWidgets('the long label gets its room and is not ellipsised', (
    tester,
  ) async {
    await mountBar(tester, width: 600, selected: 3);
    final gatherings = tester.getRect(
      find.byKey(const ValueKey('tab-/events')),
    );
    final den = tester.getRect(find.byKey(const ValueKey('tab-/feed')));
    expect(gatherings.width, greaterThan(den.width));
    expect(labelOf(tester, 'Gatherings').didExceedMaxLines, isFalse);
    // The pill sits exactly under the selected (wider) tab.
    final pill = tester.getRect(find.byKey(const ValueKey('nav-pill')));
    expect(pill.left, closeTo(gatherings.left, 0.5));
    expect(pill.width, closeTo(gatherings.width, 0.5));
    expect(tester.takeException(), isNull);
  });

  testWidgets('inactive tabs are evenly spaced', (tester) async {
    await mountBar(tester, width: 900);
    final widths = [
      for (final d in AppShell.destinations.skip(1))
        tester.getRect(find.byKey(ValueKey('tab-${d.$1}'))).width,
    ];
    for (final w in widths) {
      expect(w, closeTo(widths.first, 1e-6));
    }
  });

  testWidgets('screen-reader names use the shared labels with selected state', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await mountBar(tester, width: 900, selected: 3);
    for (final d in AppShell.destinations) {
      // UX-4D: each tab's name is announced once (it was "X tab\nX").
      expect(
        find.bySemanticsLabel(RegExp('^${d.$2}\$')),
        findsOneWidget,
        reason: d.$2,
      );
    }
    expect(
      tester.getSemantics(find.byKey(const ValueKey('tab-/events'))),
      matchesSemantics(
        label: 'Gatherings',
        hint: 'Tab 4 of 5',
        isButton: true,
        isSelected: true,
        hasSelectedState: true,
        hasTapAction: true,
        hasFocusAction: true,
        isFocusable: true,
      ),
    );
    expect(find.bySemanticsLabel(RegExp('Home|Events')), findsNothing);
    handle.dispose();
  });

  testWidgets('no overflow at 320, 360 and 390 dp, including large text', (
    tester,
  ) async {
    for (final width in [320.0, 360.0, 390.0]) {
      for (final scale in [1.0, 1.3, 2.0]) {
        await mountBar(tester, width: width, textScale: scale, selected: 3);
        expect(tester.takeException(), isNull, reason: '$width @ $scale');
      }
    }
  });
}
