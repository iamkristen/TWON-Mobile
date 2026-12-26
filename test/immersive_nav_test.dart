import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:twon_mobile/features/feed/feed_pages.dart';
import 'package:twon_mobile/shared/immersive_nav.dart';
import 'social_experience_test.dart' show Harness;

final _dock = find.byKey(const ValueKey('floating-dock'));
final _topBar = find.byKey(const ValueKey('den-top-bar'));

AnimatedSlide _slide(WidgetTester t) => t.widget<AnimatedSlide>(
  find.ancestor(of: _dock, matching: find.byType(AnimatedSlide)),
);

bool _dockShown(WidgetTester t) => _slide(t).offset == Offset.zero;

/// The Den top bar's actions are on screen only while it is shown.
bool _topBarShown(WidgetTester t) =>
    find.byTooltip('Your Signals').evaluate().isNotEmpty;

Finder get _feed => find.byType(CustomScrollView);

ScrollUpdateNotification _update(
  double pixels,
  double delta, {
  bool drag = true,
  double max = 4000,
}) {
  final metrics = FixedScrollMetrics(
    minScrollExtent: 0,
    maxScrollExtent: max,
    pixels: pixels,
    viewportDimension: 700,
    axisDirection: AxisDirection.down,
    devicePixelRatio: 1,
  );
  return ScrollUpdateNotification(
    metrics: metrics,
    context: _FakeContext(),
    scrollDelta: delta,
    dragDetails: drag
        ? DragUpdateDetails(globalPosition: Offset.zero, delta: Offset(0, -delta))
        : null,
  );
}

class _FakeContext extends Fake implements BuildContext {}

void main() {
  group('ImmersiveNavController', () {
    test('ignores movement under the threshold, then hides and reveals', () {
      final nav = ImmersiveNavController();
      addTearDown(nav.dispose);
      nav.onScroll(_update(400, 6));
      expect(nav.visible, isTrue, reason: 'a 6 px twitch never hides');
      nav.onScroll(_update(406, 7));
      expect(nav.visible, isFalse, reason: '13 px of reading on hides');
      nav.onScroll(_update(399, -8));
      expect(nav.visible, isFalse);
      nav.onScroll(_update(401, 2)); // a turn back resets the run
      nav.onScroll(_update(393, -8));
      expect(nav.visible, isFalse);
      nav.onScroll(_update(380, -13));
      expect(nav.visible, isTrue, reason: 'any deliberate scroll back reveals');
    });

    test('near the top it always shows; bounce and programmatic moves count for nothing', () {
      final nav = ImmersiveNavController();
      addTearDown(nav.dispose);
      nav.onScroll(_update(600, 40));
      expect(nav.visible, isFalse);
      nav.onScroll(_update(4020, -30, max: 4000)); // iOS bounce past the end
      expect(nav.visible, isFalse);
      nav.onScroll(_update(500, -100, drag: false)); // restored / programmatic
      expect(nav.visible, isFalse);
      nav.onScroll(_update(30, 1));
      expect(nav.visible, isTrue, reason: 'inside the top zone');
    });

    test('a screen reader pins it shown, and reveal() asks the top bar back', () {
      final nav = ImmersiveNavController();
      addTearDown(nav.dispose);
      nav.onScroll(_update(600, 40));
      expect(nav.visible, isFalse);
      nav.screenReader = true;
      expect(nav.visible, isTrue);
      nav.screenReader = false;
      final before = nav.revealRequests.value;
      nav.reveal();
      expect(nav.visible, isTrue);
      expect(nav.revealRequests.value, before + 1);
    });
  });

  group('Den immersive layout', () {
    testWidgets('starts shown; the feed runs behind the dock and its end clears it', (t) async {
      final h = Harness();
      await h.mount(t);
      expect(_topBar, findsOneWidget);
      expect(_dockShown(t), isTrue);
      expect(_topBarShown(t), isTrue);
      // Den has no fixed app bar: its top bar is inside the feed's scroll.
      expect(
        find.ancestor(of: _topBar, matching: find.byType(CustomScrollView)),
        findsOneWidget,
      );
      final screen = t.view.physicalSize.height / t.view.devicePixelRatio;
      expect(t.getRect(_feed).bottom, screen, reason: 'full height, behind the dock');
      final dockTop = t.getRect(find.byKey(const ValueKey('nav-pill'))).top;
      expect(dockTop, lessThan(screen));
      // At the very end the last post's actions and the footer sit above the dock.
      await t.fling(_feed, const Offset(0, -6000), 4000);
      await t.pumpAndSettle();
      await t.drag(_feed, const Offset(0, 40)); // bring the dock back
      await t.pumpAndSettle();
      await t.fling(_feed, const Offset(0, -2000), 3000);
      await t.pumpAndSettle();
      final end = find.text('You’re all caught up.');
      expect(end, findsOneWidget);
      final dockTopNow = t.getRect(find.byKey(const ValueKey('nav-pill'))).top;
      expect(t.getRect(end).bottom, lessThan(dockTopNow));
      await h.close(t);
    });

    testWidgets('reading on hides the top bar and the dock; scrolling back reveals both', (t) async {
      final h = Harness();
      await h.mount(t);
      await t.drag(_feed, const Offset(0, -400));
      await t.pumpAndSettle();
      expect(_dockShown(t), isFalse);
      expect(_topBarShown(t), isFalse);
      // A hidden dock takes no taps and is out of the semantics tree.
      expect(
        t.widget<IgnorePointer>(
          find.ancestor(of: _dock, matching: find.byType(IgnorePointer)).first,
        ).ignoring,
        isTrue,
      );
      final pixels = t.state<ScrollableState>(find.byType(Scrollable).first).position.pixels;
      await t.drag(_feed, const Offset(0, 40));
      await t.pumpAndSettle();
      expect(_dockShown(t), isTrue);
      expect(_topBarShown(t), isTrue);
      final after = t.state<ScrollableState>(find.byType(Scrollable).first).position.pixels;
      expect(after, closeTo(pixels - 40, 1), reason: 'no jump while it slides in');
      expect(after, greaterThan(200), reason: 'revealed without going back to the top');
      await h.close(t);
    });

    testWidgets('a short twitch the other way keeps the current state', (t) async {
      final h = Harness();
      await h.mount(t);
      await t.drag(_feed, const Offset(0, -400));
      await t.pumpAndSettle();
      await t.drag(_feed, const Offset(0, 8));
      await t.pumpAndSettle();
      expect(_dockShown(t), isFalse);
      expect(_topBarShown(t), isFalse);
      await h.close(t);
    });

    testWidgets('changing tab shows everything, and other tabs keep their fixed app bar', (t) async {
      final h = Harness();
      await h.mount(t);
      await t.drag(_feed, const Offset(0, -400));
      await t.pumpAndSettle();
      expect(_dockShown(t), isFalse);
      GoRouter.of(t.element(find.byType(FeedTimeline))).go('/clans');
      await t.pumpAndSettle();
      expect(_dockShown(t), isTrue);
      final clans = t.widget<Scaffold>(
        find.ancestor(of: _dock, matching: find.byType(Scaffold)).first,
      );
      expect(clans.appBar, isNotNull);
      expect(clans.extendBody, isFalse);
      GoRouter.of(t.element(_dock)).go('/feed');
      await t.pumpAndSettle();
      expect(_dockShown(t), isTrue);
      expect(_topBarShown(t), isTrue);
      await h.close(t);
    });

    testWidgets('with a screen reader on nothing hides', (t) async {
      t.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(accessibleNavigation: true);
      addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
      final h = Harness();
      await h.mount(t);
      await t.drag(_feed, const Offset(0, -400));
      await t.pumpAndSettle();
      expect(_dockShown(t), isTrue);
      expect(_topBarShown(t), isTrue);
      await h.close(t);
    });

    testWidgets('reduced motion hides and reveals at once', (t) async {
      t.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(t.platformDispatcher.clearAccessibilityFeaturesTestValue);
      final h = Harness();
      await h.mount(t);
      expect(_slide(t).duration, Duration.zero);
      await t.drag(_feed, const Offset(0, -400));
      await t.pump();
      expect(_dockShown(t), isFalse);
      await h.close(t);
    });
  });
}
