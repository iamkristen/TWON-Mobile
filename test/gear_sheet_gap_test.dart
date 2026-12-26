import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:twon_mobile/core/theme.dart';
import 'package:twon_mobile/features/shop/shop_pages.dart';

/// Pack Gear sheets open in the Gear tab's own navigator, below the app bar
/// (as in the app's StatefulShellRoute). At their tallest they must stop
/// 12–16 dp short of the app bar, keeping the theme's drag handle and corners.
Future<void> open(
  WidgetTester tester, {
  required double fraction,
  Size size = const Size(412, 892),
  double text = 1,
  Brightness brightness = Brightness.dark,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  tester.platformDispatcher.textScaleFactorTestValue = text;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  await tester.pumpWidget(
    MaterialApp(
      theme: twonTheme(brightness),
      home: Scaffold(
        appBar: AppBar(
          key: const ValueKey('bar'),
          title: const Text('Pack Gear'),
        ),
        body: Navigator(
          onGenerateRoute: (_) => MaterialPageRoute(
            builder: (c) => Center(
              child: FilledButton(
                onPressed: () => showModalBottomSheet<void>(
                  context: c,
                  isScrollControlled: true,
                  builder: (_) => GearSheetBox(
                    fraction: fraction,
                    child: ListView(
                      key: const ValueKey('items'),
                      children: [
                        for (var i = 0; i < 40; i++)
                          ListTile(title: Text('Gear item $i')),
                      ],
                    ),
                  ),
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
        bottomNavigationBar: const SizedBox(height: 80),
      ),
    ),
  );
  await tester.tap(find.text('Open'));
  await tester.pumpAndSettle();
}

double gapUnderBar(WidgetTester tester) =>
    tester.getRect(find.byType(BottomSheet)).top -
    tester.getRect(find.byKey(const ValueKey('bar'))).bottom;

void main() {
  for (final fraction in [.8, .85, .9]) {
    testWidgets(
      'at its tallest ($fraction) the sheet stops 12–16 dp below the app bar',
      (tester) async {
        await open(tester, fraction: fraction);
        expect(gapUnderBar(tester), inInclusiveRange(12, 16));
        // The theme's drag handle and rounded top are kept.
        expect(find.byType(BottomSheet), findsOneWidget);
        final sheet = tester.widget<BottomSheet>(find.byType(BottomSheet));
        expect(sheet.showDragHandle ?? true, isTrue);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('a sheet that already fits keeps its share of the screen', (
    tester,
  ) async {
    await open(tester, fraction: .4);
    final items = tester.getRect(find.byKey(const ValueKey('items')));
    expect(items.height, closeTo(892 * .4, .5));
    expect(gapUnderBar(tester), greaterThan(16));
  });

  testWidgets(
    'narrow phone, large text, light theme: gap kept, list scrolls, sheet drags closed',
    (tester) async {
      await open(
        tester,
        fraction: .9,
        size: const Size(320, 640),
        text: 2,
        brightness: Brightness.light,
      );
      expect(gapUnderBar(tester), inInclusiveRange(12, 16));
      expect(tester.takeException(), isNull);
      // Products scroll inside the sheet without moving the sheet.
      final top = tester.getRect(find.byType(BottomSheet)).top;
      await tester.drag(
        find.byKey(const ValueKey('items')),
        const Offset(0, -300),
      );
      await tester.pumpAndSettle();
      expect(tester.getRect(find.byType(BottomSheet)).top, top);
      expect(find.text('Gear item 0'), findsNothing);
      // Dragging the handle down still dismisses it.
      final sheet = tester.getRect(find.byType(BottomSheet));
      await tester.dragFrom(
        Offset(sheet.center.dx, sheet.top + 20),
        const Offset(0, 600),
      );
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
    },
  );
}
