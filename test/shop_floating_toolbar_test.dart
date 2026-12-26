import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:twon_mobile/core/api.dart';
import 'package:twon_mobile/core/models.dart';
import 'package:twon_mobile/core/theme.dart';
import 'package:twon_mobile/features/shop/shop_cubit.dart';
import 'package:twon_mobile/features/shop/shop_pages.dart';

/// Pack Gear: region, search, basket and categories hide while scrolling down
/// and come back on any scroll up, in one vertical scroll, without refetching.
class _Shop implements AppRepository {
  final calls = <String>[];
  @override
  Future<dynamic> request(
    String path, {
    String method = 'GET',
    Object? body,
    Json? query,
    bool authenticated = true,
    CancelToken? cancel,
  }) async {
    calls.add('$method $path');
    return switch (path) {
      'merch/products' => [
        for (var i = 0; i < 12; i++)
          {
            'id': 'g$i',
            'name': 'Gear item $i',
            'unitAmount': 1500 + i * 100,
            'currency': 'npr',
            'price': 'Rs ${15 + i}.00',
            'image': '',
            'category': i.isEven ? 'Apparel' : 'Accessories',
            'description': 'Synthetic product $i.',
            'sizes': <String>[],
          },
      ],
      'merch/basket' => {'items': <Json>[], 'revision': 1},
      'merch/shop-settings' => <String, dynamic>{},
      _ => null,
    };
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  Future<_Shop> mount(
    WidgetTester tester, {
    Size size = const Size(412, 800),
    double text = 1,
    Brightness brightness = Brightness.dark,
    bool reduceMotion = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = text;
    if (reduceMotion) {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
    }
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final api = _Shop();
    await tester.pumpWidget(
      MaterialApp(
        theme: twonTheme(brightness),
        home: BlocProvider<ShopCubit>(
          create: (_) => ShopCubit(api, prefs, 'NP')..load(),
          child: Scaffold(
            appBar: AppBar(title: const Text('Pack Gear')),
            body: const ShopBody(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return api;
  }

  const appBarBottom = kToolbarHeight; // no status bar in tests
  Finder toolbar() =>
      find.byKey(const ValueKey('shop-toolbar'), skipOffstage: false);
  Rect bar(WidgetTester tester) => tester.getRect(toolbar());
  BoxDecoration edge(WidgetTester tester) =>
      tester.widget<AnimatedContainer>(toolbar()).decoration! as BoxDecoration;
  Finder list() => find.byType(CustomScrollView);
  double scrolled(WidgetTester tester) => tester
      .state<ScrollableState>(find.byType(Scrollable).first)
      .position
      .pixels;
  void expectShown(WidgetTester tester) {
    expect(bar(tester).top, appBarBottom);
    expect(find.text('NPR').hitTestable(), findsOneWidget);
    expect(find.byType(TextField).hitTestable(), findsOneWidget);
    expect(find.byTooltip('Open basket').hitTestable(), findsOneWidget);
    expect(
      find.widgetWithText(ChoiceChip, 'Apparel').hitTestable(),
      findsOneWidget,
    );
  }

  void expectHidden(WidgetTester tester) {
    expect(bar(tester).bottom, lessThanOrEqualTo(appBarBottom));
    expect(find.byType(TextField).hitTestable(), findsNothing);
  }

  testWidgets(
    'shown at the top; hides on scroll down so products take the space; small scroll up reveals it; no refetch',
    (tester) async {
      final api = await mount(tester);
      final fetches = api.calls.length;
      expectShown(tester);
      expect(edge(tester).boxShadow, isEmpty);
      final height = bar(tester).height;

      await tester.drag(list(), const Offset(0, -500));
      await tester.pumpAndSettle();
      expectHidden(tester);
      // No empty gap: the products start right under the app bar.
      final firstCard = find.byType(Card).hitTestable().first;
      expect(tester.getRect(firstCard).top, lessThan(appBarBottom + 24));

      // A small scroll up mid-list brings it back with the finger, then it
      // settles fully in, over the products.
      final mid = scrolled(tester);
      final g = await tester.startGesture(tester.getCenter(list()));
      await g.moveBy(const Offset(0, 30)); // past touch slop
      await g.moveBy(const Offset(0, 30));
      await tester.pump();
      final partial = bar(tester).bottom - appBarBottom;
      expect(partial, greaterThan(0));
      expect(partial, lessThan(height));
      await g.up();
      await tester.pumpAndSettle();
      expectShown(tester);
      expect(scrolled(tester), greaterThan(mid - 100)); // not sent to the top
      expect(scrolled(tester), greaterThan(height));
      expect(edge(tester).boxShadow, isNotEmpty); // products under it

      // Scrolling down again hides it.
      await tester.drag(list(), const Offset(0, -200));
      await tester.pumpAndSettle();
      expectHidden(tester);
      expect(api.calls.length, fetches);
      // One vertical scroll; the categories scroll sideways inside it.
      expect(list(), findsOneWidget);
      expect(
        find.descendant(
          of: toolbar(),
          matching: find.byType(SingleChildScrollView, skipOffstage: false),
        ),
        findsOneWidget,
      );
    },
  );

  testWidgets('rapid direction changes track the finger without flicker', (
    tester,
  ) async {
    await mount(tester);
    await tester.drag(list(), const Offset(0, -500));
    await tester.pumpAndSettle();
    expectHidden(tester);
    final g = await tester.startGesture(tester.getCenter(list()));
    await g.moveBy(const Offset(0, 25)); // past touch slop
    await tester.pump();
    var last = bar(tester).bottom;
    for (final dy in [12.0, -8.0, 10.0, -14.0, 6.0, -4.0, 20.0]) {
      await g.moveBy(Offset(0, dy));
      await tester.pump();
      final now = bar(tester).bottom;
      // Moves with the finger, never more than it, in the same direction.
      expect((now - last - dy).abs(), lessThan(0.01));
      last = now;
    }
    await g.up();
    await tester.pumpAndSettle();
    expectShown(tester); // the last movement was up
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'a scroll up that stops just short of the top brings it fully in',
    (tester) async {
      await mount(tester);
      final height = bar(tester).height;
      await tester.drag(list(), const Offset(0, -500));
      await tester.pumpAndSettle();
      final g = await tester.startGesture(tester.getCenter(list()));
      await g.moveBy(const Offset(0, 30));
      await g.moveBy(Offset(0, 500 - height / 2 - 30)); // stop mid-header
      await tester.pump();
      expect(scrolled(tester), greaterThan(0));
      expect(scrolled(tester), lessThan(height));
      await g.up();
      await tester.pumpAndSettle();
      expectShown(tester);
    },
  );

  testWidgets('a small twitch as the finger lifts does not flip the settle', (
    tester,
  ) async {
    await mount(tester);
    await tester.drag(list(), const Offset(0, -500));
    await tester.pumpAndSettle();
    final g = await tester.startGesture(tester.getCenter(list()));
    await g.moveBy(const Offset(0, 30)); // past touch slop
    await g.moveBy(const Offset(0, 30)); // revealing
    await tester.pump();
    await g.moveBy(const Offset(0, -4)); // lift-off twitch
    await tester.pump();
    await g.up();
    await tester.pumpAndSettle();
    expectShown(tester);
  });

  testWidgets('reaching the top fully expands it', (tester) async {
    await mount(tester);
    await tester.drag(list(), const Offset(0, -900));
    await tester.pumpAndSettle();
    expectHidden(tester);
    await tester.fling(list(), const Offset(0, 1600), 3000);
    await tester.pumpAndSettle();
    expect(scrolled(tester), 0);
    expectShown(tester);
    expect(edge(tester).boxShadow, isEmpty);
  });

  testWidgets(
    'stays visible while search has focus and the keyboard is up; filters without fetching',
    (tester) async {
      final api = await mount(tester);
      final fetches = api.calls.length;
      await tester.tap(find.byType(TextField));
      await tester.pump();
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.resetViewInsets);
      await tester.pumpAndSettle();
      await tester.drag(list(), const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(scrolled(tester), greaterThan(0));
      expect(bar(tester).top, appBarBottom); // still fully shown
      await tester.enterText(find.byType(TextField), 'item 7');
      await tester.pumpAndSettle();
      expect(find.text('Gear item 7'), findsOneWidget);
      expect(find.text('Gear item 6'), findsNothing);
      expect(find.byType(TextField).hitTestable(), findsOneWidget);
      expect(api.calls.length, fetches);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'swiping the category chips sideways keeps it visible and does not scroll',
    (tester) async {
      final api = await mount(tester, size: const Size(320, 700));
      final fetches = api.calls.length;
      final chips = find.descendant(
        of: toolbar(),
        matching: find.byType(SingleChildScrollView),
      );
      await tester.drag(chips, const Offset(-200, 0));
      await tester.pumpAndSettle();
      expect(scrolled(tester), 0);
      expectShownTop(tester) => expect(bar(tester).top, appBarBottom);
      expectShownTop(tester);
      expect(find.byType(TextField).hitTestable(), findsOneWidget);
      // Mid-list too: a sideways swipe on the revealed bar doesn't hide it.
      await tester.drag(list(), const Offset(0, -400));
      await tester.pumpAndSettle();
      await tester.drag(list(), const Offset(0, 120));
      await tester.pumpAndSettle();
      expectShownTop(tester);
      final at = scrolled(tester);
      await tester.drag(chips, const Offset(200, 0));
      await tester.pumpAndSettle();
      expectShownTop(tester);
      expect(scrolled(tester), at);
      expect(api.calls.length, fetches);
    },
  );

  testWidgets(
    'filtering mid-list shows the results from the top, without fetching',
    (tester) async {
      final api = await mount(tester);
      final fetches = api.calls.length;
      await tester.drag(list(), const Offset(0, -700));
      await tester.pumpAndSettle();
      await tester.drag(list(), const Offset(0, 80));
      await tester.pumpAndSettle();
      expectShown(tester);
      await tester.tap(find.widgetWithText(ChoiceChip, 'Accessories'));
      await tester.pumpAndSettle();
      expect(api.calls.length, fetches);
      expect(scrolled(tester), 0);
      expect(find.text('Gear item 1').hitTestable(), findsOneWidget);
      expect(find.text('Gear item 0'), findsNothing);
    },
  );

  testWidgets('products are built lazily, not all at once', (tester) async {
    await mount(tester);
    expect(find.text('Gear item 11', skipOffstage: false), findsNothing);
  });

  testWidgets(
    'narrow phone, 2× text, light theme: fits, hides and comes back',
    (tester) async {
      await mount(
        tester,
        size: const Size(320, 640),
        text: 2,
        brightness: Brightness.light,
      );
      expect(tester.takeException(), isNull);
      expect(bar(tester).top, appBarBottom);
      expect(bar(tester).height, lessThan(640 * .4));
      await tester.drag(list(), const Offset(0, -900));
      await tester.pumpAndSettle();
      expectHidden(tester);
      await tester.drag(list(), const Offset(0, 60));
      await tester.pumpAndSettle();
      expect(bar(tester).top, appBarBottom);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('a product sheet still opens from mid-list', (tester) async {
    await mount(tester);
    await tester.drag(list(), const Offset(0, -500));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Card).hitTestable().first);
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.byType(GearSheetBox), findsOneWidget);
  });

  testWidgets('reduced motion: settles at once, without animating', (
    tester,
  ) async {
    await mount(tester, reduceMotion: true);
    await tester.drag(list(), const Offset(0, -500));
    await tester.pumpAndSettle();
    expectHidden(tester);
    final g = await tester.startGesture(tester.getCenter(list()));
    await g.moveBy(const Offset(0, 30));
    await g.moveBy(const Offset(0, 30));
    await tester.pump();
    await g.up();
    await tester.pump();
    await tester.pump();
    expectShown(tester);
    expect(tester.takeException(), isNull);
  });
}
