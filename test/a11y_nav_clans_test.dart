// A11Y-FINAL (commit B): the bottom bar at large text, the clan card's
// reading order and the Clans search hint.
// Automated checks only; they do not replace a TalkBack/VoiceOver pass.
import 'dart:io';
import 'dart:ui' show Tristate;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:twon_mobile/app.dart';
import 'package:twon_mobile/core/theme.dart';
import 'package:twon_mobile/features/clans/clan_pages.dart';

import 'ux5b4m_clans_directory_test.dart' show ClansHarness, clanCard;

Future<void> loadFont(String family, List<String> files) async {
  final loader = FontLoader(family);
  for (final f in files) {
    final bytes = File('assets/fonts/$f.ttf').readAsBytesSync();
    loader.addFont(Future.value(ByteData.view(bytes.buffer)));
  }
  await loader.load();
}

/// The bar's track: the screen less the bar's margin (12 + 12), its border
/// (1 + 1) and its inner padding (6 + 6).
double trackWidth(double screen) => screen - 38;

final labels = [for (final d in AppShell.destinations) d.$2];

Future<void> mountBar(
  WidgetTester tester, {
  required double width,
  double textScale = 1,
  int selected = 0,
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
        theme: twonTheme(Brightness.dark),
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

void main() {
  group('bottom bar at large text (app font: Inter)', () {
    setUpAll(
      () =>
          loadFont('Inter', ['Inter-Regular', 'Inter-SemiBold', 'Inter-Bold']),
    );
    const base = TextStyle(fontFamily: 'Inter');

    double drawn(String line, double size, TextScaler s) {
      final p = TextPainter(
        text: TextSpan(
          text: line,
          style: base.merge(SocialBottomBar.labelStyle(size)),
        ),
        textDirection: TextDirection.ltr,
        textScaler: s,
      )..layout();
      final w = p.width;
      p.dispose();
      return w;
    }

    for (final width in [320.0, 360.0, 390.0, 411.0]) {
      for (final scale in [1.0, 1.3, 1.5, 1.75, 2.0]) {
        test('any selected label whole beside four 48 dp tabs at $width dp, '
            'text x$scale', () {
          final s = TextScaler.linear(scale);
          final l = SocialBottomBar.layoutFor(labels, s, width, base: base);
          final track = width - 2 * (l.margin + l.inset + 1);
          for (var i = 0; i < labels.length; i++) {
            final reveal = [
              for (var j = 0; j < labels.length; j++) j == i ? 1.0 : 0.0,
            ];
            final slots = SocialBottomBar.slotWidths(reveal, l, track);
            expect(
              slots.fold(0.0, (a, b) => a + b),
              lessThanOrEqualTo(track + .01),
              reason: labels[i],
            );
            for (final w in slots) {
              expect(w, greaterThanOrEqualTo(48), reason: labels[i]);
            }
            for (final line in l.lines[i]) {
              expect(
                drawn(line, l.fontSize, s),
                lessThanOrEqualTo(l.labelWidths[i] + .01),
                reason: '"$line" is cut short',
              );
            }
            expect(l.lines[i].join().replaceAll('-', ''), labels[i]);
          }
          // Never smaller than the user's size, or the floor once eased.
          expect(
            s.scale(l.fontSize),
            greaterThanOrEqualTo(
              scale == 1 ? 13 : SocialBottomBar.minEffectiveLabelSize,
            ),
          );
          // Icon or every label line fits the track, with room to spare.
          final line = s.scale(l.fontSize) * 1.15;
          expect(l.maxLines * line, lessThanOrEqualTo(l.trackHeight));
          expect(l.trackHeight, greaterThanOrEqualTo(52));
        });
      }
    }

    test('normal text: one line, 13 px, a 56 dp track (a 40 dp pill), at every width', () {
      for (final width in [320.0, 360.0, 390.0, 411.0]) {
        final l = SocialBottomBar.layoutFor(
          labels,
          TextScaler.noScaling,
          width,
          base: base,
        );
        expect(l.fontSize, 13, reason: '$width');
        expect(l.maxLines, 1, reason: '$width');
        expect(l.trackHeight, 56);
        expect(l.pillHeight, 40);
      }
    });

    test('decorative padding is reduced before any label is', () {
      final roomy = SocialBottomBar.layoutFor(
        labels,
        TextScaler.noScaling,
        411,
        base: base,
      );
      expect(roomy.margin, 12);
      expect((roomy.inset, roomy.pad, roomy.gap), (12, 16, 8));
      final narrow = SocialBottomBar.layoutFor(
        labels,
        TextScaler.noScaling,
        320,
        base: base,
      );
      expect(narrow.margin, lessThan(12));
      expect(narrow.fontSize, 13);
      expect(narrow.maxLines, 1);
    });

    test('320 dp at 200%: "Gatherings" breaks onto two lines', () {
      const s = TextScaler.linear(2);
      final l = SocialBottomBar.layoutFor(labels, s, 320, base: base);
      expect(l.lines[3], ['Gather-', 'ings']);
      for (final i in [0, 1, 2, 4]) {
        expect(l.lines[i], hasLength(1));
      }
      expect(s.scale(l.fontSize), greaterThanOrEqualTo(14));
      final line = s.scale(l.fontSize) * 1.15;
      expect(2 * line, lessThanOrEqualTo(l.trackHeight));
    });
  });

  group('bottom bar on screen (test font: wider than any real font)', () {
    for (final width in [320.0, 360.0, 390.0]) {
      for (final scale in [1.0, 1.3, 2.0]) {
        testWidgets('no overflow; tabs >= 48 x 48; full names, state and '
            'position spoken at $width dp, text x$scale', (tester) async {
          final handle = tester.ensureSemantics();
          await mountBar(tester, width: width, textScale: scale, selected: 3);
          expect(tester.takeException(), isNull);
          for (var i = 0; i < AppShell.destinations.length; i++) {
            final d = AppShell.destinations[i];
            final size = tester.getSize(find.byKey(ValueKey('tab-${d.$1}')));
            expect(size.width, greaterThanOrEqualTo(48), reason: d.$2);
            expect(size.height, greaterThanOrEqualTo(48), reason: d.$2);
            final node = tester.getSemantics(
              find.byKey(ValueKey('tab-${d.$1}')),
            );
            final data = node.getSemanticsData();
            expect(data.label, d.$2);
            expect(data.hint, 'Tab ${i + 1} of 5');
            expect(data.flagsCollection.isSelected == Tristate.isTrue, i == 3);
          }
          handle.dispose();
        });
      }
    }

    testWidgets(
      'changing the text size while open never overflows mid-change',
      (tester) async {
        for (final steps in [
          [1.0, 1.3],
          [1.3, 2.0],
          [2.0, 1.0],
          [1.0, 2.0],
        ]) {
          await mountBar(tester, width: 320, textScale: steps[0], selected: 3);
          await tester.pumpWidget(
            MediaQuery(
              data: MediaQueryData(
                size: const Size(320, 800),
                textScaler: TextScaler.linear(steps[1]),
              ),
              child: MaterialApp(
                theme: twonTheme(Brightness.dark),
                home: Scaffold(
                  body: Align(
                    alignment: Alignment.bottomCenter,
                    child: SocialBottomBar(selectedIndex: 3, onSelect: (_) {}),
                  ),
                ),
              ),
            ),
          );
          for (var f = 0; f < 30; f++) {
            await tester.pump(const Duration(milliseconds: 16));
            expect(tester.takeException(), isNull, reason: '$steps frame $f');
          }
        }
      },
    );
  });

  group('Clans at large text', () {
    setUpAll(
      () => loadFont('Inter', [
        'Inter-Regular',
        'Inter-SemiBold',
        'Inter-Bold',
        'Inter-ExtraBold',
      ]),
    );

    testWidgets('a clan card is announced by its name, not the avatar letter', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      final h = ClansHarness();
      await h.mount(tester);
      final label = tester
          .getSemantics(clanCard('Open Pack'))
          .getSemanticsData()
          .label;
      expect(label, startsWith('Open Pack'));
      expect(label, isNot(startsWith('O\n')));
      handle.dispose();
      await h.close(tester);
    });

    testWidgets('the search hint is whole at 320 dp and 200% text (app font)', (
      tester,
    ) async {
      final h = ClansHarness();
      await h.mount(tester, width: 320, scale: 2);
      final hint = tester.renderObject<RenderParagraph>(
        find.text('Search clans'),
      );
      expect(hint.didExceedMaxLines, isFalse);
      expect(tester.takeException(), isNull);
      await h.close(tester);
    });

    testWidgets(
      'system Back from Clans returns to Den at 320 dp and 200% text',
      (tester) async {
        final h = ClansHarness();
        await h.mount(tester, width: 320, scale: 2);
        expect(find.byType(ClansPage), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byType(ClansPage), findsNothing);
        expect(tester.takeException(), isNull);
        await h.close(tester);
      },
    );
  });
}
