import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:twon_mobile/core/theme.dart';

/// TWON-UX-2: button roles match the WebApp. Primary is crimson with white in
/// both themes (never the dark scheme's pink text ink as a fill), outlined is a
/// neutral secondary, and destructive actions use the error ink, not crimson.
void main() {
  double contrast(Color a, Color b) {
    final la = a.computeLuminance(), lb = b.computeLuminance();
    final hi = la > lb ? la : lb, lo = la > lb ? lb : la;
    return (hi + 0.05) / (lo + 0.05);
  }

  for (final brightness in Brightness.values) {
    group('${brightness.name} theme', () {
      final theme = twonTheme(brightness);
      final scheme = theme.colorScheme;

      test('the FAB theme is crimson with a white glyph', () {
        expect(theme.floatingActionButtonTheme.backgroundColor, TwonPalette.crimson);
        expect(theme.floatingActionButtonTheme.foregroundColor, Colors.white);
      });

      test('outlined buttons are neutral, not the primary or error ink', () {
        final fg = theme.outlinedButtonTheme.style!.foregroundColor!.resolve({});
        expect(fg, scheme.onSurface);
        expect(fg, isNot(scheme.primary));
        expect(fg, isNot(scheme.error));
      });

      test('destructive text and outline use the error ink at AA on the surface', () {
        final text = TwonButtonStyles.dangerText(scheme).foregroundColor!.resolve({});
        final outline = TwonButtonStyles.dangerOutline(scheme).foregroundColor!.resolve({});
        expect(text, scheme.error);
        expect(outline, scheme.error);
        expect(text, isNot(scheme.primary));
        expect(contrast(scheme.error, scheme.surface), greaterThanOrEqualTo(4.5));
      });

      test('negative control: the dark primary ink would fail as a fill under white', () {
        // Why the messages FAB must not take scheme.primary as its fill.
        if (brightness == Brightness.dark) {
          expect(contrast(Colors.white, scheme.primary), lessThan(3));
        }
      });
    });
  }

  testWidgets('the messages FAB without overrides renders the theme crimson in dark mode', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: twonTheme(Brightness.dark),
      home: Scaffold(
        floatingActionButton: FloatingActionButton(
          tooltip: 'New message',
          onPressed: () {},
          child: const Icon(Icons.add_rounded),
        ),
      ),
    ));
    final material = tester.widget<Material>(
      find.descendant(of: find.byType(FloatingActionButton), matching: find.byType(Material)).first,
    );
    expect(material.color, TwonPalette.crimson);
    expect(find.byTooltip('New message'), findsOneWidget);
  });

  test('the app shell messages FAB takes no colour override (regression guard)', () {
    final src = File('lib/app.dart').readAsStringSync();
    final start = src.indexOf("tooltip: 'New message'");
    expect(start, greaterThan(0));
    final fab = src.substring(src.lastIndexOf('FloatingActionButton(', start), src.indexOf(')', src.indexOf("c.push('/messages/new')")));
    expect(fab.contains('backgroundColor'), isFalse);
    expect(fab.contains('foregroundColor'), isFalse);
    // negative control: the baseline override is detected by the same check
    const baseline = "FloatingActionButton(tooltip: 'New message', backgroundColor: scheme.primary, foregroundColor: scheme.onPrimary, onPressed: () => c.push('/messages/new')";
    expect(baseline.contains('backgroundColor'), isTrue);
  });
}
