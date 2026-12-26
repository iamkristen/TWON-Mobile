import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:twon_mobile/core/theme.dart';
import 'package:twon_mobile/shared/brand_logo.dart';
import 'package:twon_mobile/shared/widgets.dart';

Widget host(Widget child, {Brightness brightness = Brightness.light}) =>
    MaterialApp(
      theme: ThemeData(brightness: brightness),
      home: Scaffold(body: Center(child: child)),
    );

String? shownAsset(WidgetTester t) {
  final loader = t.widget<SvgPicture>(find.byType(SvgPicture)).bytesLoader;
  return loader is SvgAssetLoader ? loader.assetName : null;
}

Finder tile() => find.byWidgetPredicate(
  (w) =>
      w is DecoratedBox &&
      w.decoration is BoxDecoration &&
      (w.decoration as BoxDecoration).color == TwonPalette.midnight,
);

void main() {
  test(
    'both bundled logos are the official TWON_Logo artwork, unchanged',
    () async {
      for (final (bundledPath, sourceName) in [
        (BrandLogo.asset, 'The_Wolves_of_Nepal.svg'),
        (BrandLogo.lightAsset, 'The_Wolves_of_Nepal_Light.svg'),
      ]) {
        final bundled = await rootBundle.loadString(bundledPath);
        expect(bundled, contains('viewBox="0 0 1254 1254"'));
        expect(bundled, isNot(contains('<rect')), reason: 'transparent');
        final source = File('../TWON_Logo/$sourceName');
        if (source.existsSync()) expect(bundled, source.readAsStringSync());
      }
    },
  );

  test('no code still uses the legacy logo assets', () {
    final legacy = RegExp(r'branding/(logo\.png|navbar-logo(-dark)?\.svg)');
    for (final f in Directory(
      'lib',
    ).listSync(recursive: true).whereType<File>()) {
      if (!f.path.endsWith('.dart')) continue;
      expect(legacy.hasMatch(f.readAsStringSync()), isFalse, reason: f.path);
    }
  });

  testWidgets('BrandLogo follows the theme, untiled, and switches live', (
    t,
  ) async {
    await t.pumpWidget(host(const BrandLogo(size: 48)));
    expect(shownAsset(t), BrandLogo.lightAsset);
    expect(tile(), findsNothing);
    expect(t.getSize(find.byType(BrandLogo)), const Size(48, 48));

    // Same widget tree, theme flipped: no rebuild of the page needed.
    await t.pumpWidget(
      host(const BrandLogo(size: 48), brightness: Brightness.dark),
    );
    await t.pumpAndSettle(); // MaterialApp animates the theme change
    expect(shownAsset(t), BrandLogo.asset);
    expect(tile(), findsNothing);
    expect(t.getSize(find.byType(BrandLogo)), const Size(48, 48));
  });

  testWidgets('onDark keeps the white wolf on an always-dark surface', (
    t,
  ) async {
    await t.pumpWidget(host(const BrandLogo(onDark: true)));
    expect(shownAsset(t), BrandLogo.asset);
  });

  testWidgets('BrandLogo is decorative unless it is given a name', (t) async {
    final handle = t.ensureSemantics();
    await t.pumpWidget(host(const BrandLogo()));
    expect(find.bySemanticsLabel('The Wolves of Nepal'), findsNothing);
    await t.pumpWidget(
      host(const BrandLogo(semanticLabel: 'The Wolves of Nepal')),
    );
    expect(find.bySemanticsLabel('The Wolves of Nepal'), findsOneWidget);
    handle.dispose();
  });

  testWidgets('BrandWordmark pairs the logo with TWON and keeps its box', (
    t,
  ) async {
    final handle = t.ensureSemantics();
    for (final b in Brightness.values) {
      await t.pumpWidget(host(const BrandWordmark(width: 104), brightness: b));
      await t.pumpAndSettle();
      expect(find.byType(BrandLogo), findsOneWidget);
      expect(find.text('TWON'), findsOneWidget);
      expect(t.getSize(find.byType(BrandWordmark)), Size(104, 104 * .34));
      expect(find.bySemanticsLabel('The Wolves of Nepal'), findsOneWidget);
      expect(t.takeException(), isNull);
    }
    handle.dispose();
  });
}
