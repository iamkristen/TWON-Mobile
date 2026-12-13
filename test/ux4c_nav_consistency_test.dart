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
    test('equal slots while every label fits', () {
      expect(SocialBottomBar.slotWidths([30, 40, 35, 50, 30], 300), [
        60,
        60,
        60,
        60,
        60,
      ]);
    });

    test('a long label gets its width; the rest share what is left', () {
      final slots = SocialBottomBar.slotWidths([31, 40, 35, 76, 36], 284);
      expect(slots[3], 76);
      for (final i in [0, 1, 2, 4]) {
        expect(slots[i], closeTo(52, 1e-9));
      }
      expect(slots.reduce((a, b) => a + b), closeTo(284, 1e-9));
    });

    test('a short label never takes another tab\'s room', () {
      final slots = SocialBottomBar.slotWidths([10, 10, 10, 200, 10], 300);
      expect(slots[3], 200);
      expect(slots[0], 25);
    });

    test('when nothing can fit, slots stay equal (label ellipsises)', () {
      expect(
        SocialBottomBar.slotWidths([80, 80, 80, 120, 80], 284),
        List<double>.filled(5, 284 / 5),
      );
    });
  });

  testWidgets('with the device font, every label fits at 320 dp and 48 dp '
      'touch targets remain', (tester) async {
    // The bar's labels use the platform font: Roboto on Android (bundled here
    // for measuring). The track is 320 - 2*12 - 2*6 = 284 dp wide.
    final loader = FontLoader('Roboto');
    for (final f in ['Regular', 'Medium', 'Bold']) {
      final bytes = File('assets/fonts/Roboto-$f.ttf').readAsBytesSync();
      loader.addFont(Future.value(ByteData.view(bytes.buffer)));
    }
    await loader.load();
    const style = TextStyle(fontFamily: 'Roboto', fontSize: 12, height: 1.1);
    final needs = [
      for (final d in AppShell.destinations)
        SocialBottomBar.labelSlotWidth(d.$2, style, TextScaler.noScaling),
    ];
    // Equal fifths would cut "Gatherings" off.
    expect(needs[3], greaterThan(284 / 5));
    final slots = SocialBottomBar.slotWidths(needs, 284);
    for (var i = 0; i < 5; i++) {
      expect(slots[i], greaterThanOrEqualTo(needs[i]));
      expect(slots[i], greaterThanOrEqualTo(48));
    }
    // Still fits at 130% text size.
    final scaled = [
      for (final d in AppShell.destinations)
        SocialBottomBar.labelSlotWidth(
          d.$2,
          style,
          const TextScaler.linear(1.3),
        ),
    ];
    final scaledSlots = SocialBottomBar.slotWidths(scaled, 284);
    for (var i = 0; i < 5; i++) {
      expect(scaledSlots[i], greaterThanOrEqualTo(scaled[i]));
    }
  });

  testWidgets('the bar gives the long label its room and is not ellipsised', (
    tester,
  ) async {
    // The test font draws every glyph 1em wide, so "Gatherings" needs 130 dp:
    // more than an equal fifth of this 464 dp track.
    await mountBar(tester, width: 500, selected: 3);
    final gatherings = tester.getRect(
      find.byKey(const ValueKey('tab-/events')),
    );
    final den = tester.getRect(find.byKey(const ValueKey('tab-/feed')));
    expect(gatherings.width, greaterThan(464 / 5));
    expect(gatherings.width, greaterThan(den.width));
    expect(labelOf(tester, 'Gatherings').didExceedMaxLines, isFalse);
    // The pill sits exactly under the selected (wider) tab.
    final pill = tester.getRect(find.byKey(const ValueKey('nav-pill')));
    expect(pill.left, closeTo(gatherings.left, 0.5));
    expect(pill.width, closeTo(gatherings.width, 0.5));
    expect(tester.takeException(), isNull);
  });

  testWidgets('equal tabs when every label fits', (tester) async {
    await mountBar(tester, width: 900);
    final first = tester.getRect(find.byKey(const ValueKey('tab-/feed'))).width;
    for (final d in AppShell.destinations) {
      expect(
        tester.getRect(find.byKey(ValueKey('tab-${d.$1}'))).width,
        closeTo(first, 1e-6),
        reason: d.$2,
      );
    }
  });

  testWidgets('screen-reader names use the shared labels with selected state', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await mountBar(tester, width: 900, selected: 3);
    for (final d in AppShell.destinations) {
      expect(
        find.bySemanticsLabel(RegExp('^${d.$2} tab\n${d.$2}\$')),
        findsOneWidget,
        reason: d.$2,
      );
    }
    expect(
      tester.getSemantics(find.byKey(const ValueKey('tab-/events'))),
      matchesSemantics(
        // The tab's name, then its visible text (as before Batch C).
        label: 'Gatherings tab\nGatherings',
        isButton: true,
        isSelected: true,
        hasSelectedState: true,
        hasTapAction: true,
        hasFocusAction: true,
        isFocusable: true,
        tooltip: 'Gatherings',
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
