// TWON-MOBILE-A11Y-TAG-1: the post category badge ("General Howl" and the
// other types) at large text. Before the fix the badge was squeezed into the
// space left beside the time and visibility icon, so its label broke mid-word
// ("Ge/ner/al Ho…") at 200% on a 320 dp phone and at the largest iOS size.
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:twon_mobile/features/feed/post_type_badge.dart';

import 'a11y_visual_followup_test.dart' show loadFont, iosMaxScale;
import 'social_experience_test.dart' show Harness, samplePost;

const types = ['general', 'housing', 'visa', 'fraud', 'scam', 'help'];

Finder firstMeta() => find.byKey(const ValueKey('post-meta')).first;

Finder badgeIn(Finder meta) =>
    find.descendant(of: meta, matching: find.byType(PostTypeBadge));

/// Indexes where a new visual line begins (each character's box top jumps).
List<int> lineStarts(RenderParagraph p, String text) {
  double? lastTop;
  final starts = <int>[];
  for (var i = 0; i < text.length; i++) {
    if (text[i] == ' ') continue; // a trailing space may sit on either line
    final boxes = p.getBoxesForSelection(
      TextSelection(baseOffset: i, extentOffset: i + 1),
    );
    if (boxes.isEmpty) continue;
    final top = boxes.first.top;
    if (lastTop != null && top > lastTop + 1) starts.add(i);
    lastTop = top;
  }
  return starts;
}

/// The label is whole: nothing dropped or ellipsised, no line limit hit,
/// every line break between words (never inside one), and the badge stays
/// inside its line. Unless [allowShrink], no word was scaled down to fit.
void expectWholeBadge(
  WidgetTester tester,
  Finder badge, {
  bool allowShrink = false,
}) {
  final label = postTypeDisplayLabel(tester.widget<PostTypeBadge>(badge).type);
  final texts = find.descendant(of: badge, matching: find.byType(Text));
  final parts = [for (final e in texts.evaluate()) (e.widget as Text).data!];
  expect(parts.join(' '), label, reason: 'label changed or shortened');
  final badgeRect = tester.getRect(badge);
  for (var i = 0; i < parts.length; i++) {
    final t = texts.at(i);
    final p = tester.renderObject<RenderParagraph>(t);
    expect(p.didExceedMaxLines, isFalse, reason: '"${parts[i]}" cut short');
    for (final start in lineStarts(p, parts[i])) {
      expect(
        start > 0 && parts[i][start - 1] == ' ',
        isTrue,
        reason: '"${parts[i]}" broke inside a word at index $start',
      );
    }
    final r = tester.getRect(t);
    expect(r.left, greaterThanOrEqualTo(badgeRect.left - 0.5));
    expect(
      r.right,
      lessThanOrEqualTo(badgeRect.right + 0.5),
      reason: 'clipped',
    );
    if (!allowShrink) {
      expect(
        r.width,
        closeTo(p.size.width, 0.5),
        reason: '"${parts[i]}" was scaled down to fit',
      );
    }
  }
  final meta = tester.getRect(
    find.ancestor(of: badge, matching: find.byKey(const ValueKey('post-meta'))),
  );
  expect(badgeRect.left, greaterThanOrEqualTo(meta.left - 0.5));
  expect(
    badgeRect.right,
    lessThanOrEqualTo(meta.right + 0.5),
    reason: 'clipped',
  );
}

void expectOneLine(WidgetTester tester, Finder badge) {
  final texts = find.descendant(of: badge, matching: find.byType(Text));
  final tops = {
    for (final e in texts.evaluate())
      tester.getRect(find.byWidget(e.widget)).top.round(),
  };
  expect(tops.length, 1, reason: 'badge label wrapped');
  for (final e in texts.evaluate()) {
    final w = e.widget as Text;
    expect(
      lineStarts(
        tester.renderObject<RenderParagraph>(find.byWidget(w)),
        w.data!,
      ),
      isEmpty,
      reason: '"${w.data}" wrapped',
    );
  }
}

Finder badgeOfType(String type) => find.byWidgetPredicate(
  (w) => w is PostTypeBadge && w.type == type,
  skipOffstage: false,
);

Future<void> checkAllTypes(
  WidgetTester tester, {
  bool allowShrink = false,
  String? only,
}) async {
  for (final type in only == null ? types : [only]) {
    await tester.scrollUntilVisible(
      badgeOfType(type),
      200,
      scrollable: find
          .ancestor(of: firstMeta(), matching: find.byType(Scrollable))
          .first,
    );
    await tester.pumpAndSettle();
    expectWholeBadge(tester, badgeOfType(type).first, allowShrink: allowShrink);
  }
}

/// Runs [body], failing on any layout error except the Feed's existing
/// "You’re all caught up." footer overflow (a separate pre-existing issue,
/// outside this task), which is identified by its own render object.
Future<void> expectNoErrorsButFooter(
  WidgetTester tester,
  Future<void> Function() body,
) async {
  final errors = <FlutterErrorDetails>[];
  final original = FlutterError.onError;
  FlutterError.onError = errors.add;
  try {
    await body();
  } finally {
    FlutterError.onError = original;
  }
  // The footer is the only Row placed straight in a Padding in the Feed's
  // closing Column (the top Column holds the composer and switch only).
  const footerPath =
      'Row ← Padding ← Column ← SliverToBoxAdapter ← SliverPadding';
  expect(
    find.text('You’re all caught up.', skipOffstage: false),
    errors.isEmpty ? anything : findsOneWidget,
  );
  for (final e in errors) {
    final text = [
      e.exceptionAsString(),
      ...?e.informationCollector?.call().map((n) => n.toString()),
    ].join('\n');
    expect(
      text.contains('debugCreator: $footerPath'),
      isTrue,
      reason: 'unexpected error: ${e.exceptionAsString()}',
    );
  }
}

Harness typedHarness() => Harness(
  fixtures: {
    'posts': [
      // 24 posts (each type four times) so the checks never reach the
      // feed's end, whose "all caught up" line is outside this task.
      for (var i = 0; i < 24; i++)
        {...samplePost(i), 'type': types[i % types.length]},
    ],
  },
);

void main() {
  setUpAll(
    () => loadFont('Inter', [
      'Inter-Regular',
      'Inter-SemiBold',
      'Inter-Bold',
      'Inter-ExtraBold',
    ]),
  );

  testWidgets('normal text, 390 dp: unchanged single line beside the time', (
    tester,
  ) async {
    final h = Harness();
    await h.mount(tester, width: 390);
    final meta = firstMeta();
    final badge = badgeIn(meta);
    final time = find.descendant(of: meta, matching: find.byType(Row)).first;
    expect(
      (tester.getCenter(badge).dy - tester.getCenter(time).dy).abs(),
      lessThan(2),
      reason: 'badge left the time line',
    );
    expect(
      tester.getRect(badge).left,
      greaterThanOrEqualTo(tester.getRect(time).right - 0.5),
    );
    expectWholeBadge(tester, badge);
    expectOneLine(tester, badge);
    // Same badge size as before TAG-1 (99.2 x 23 with Inter).
    expect(tester.getSize(badge).height, closeTo(23, 0.5));
    expect(tester.takeException(), isNull);
    await h.close(tester);
  });

  testWidgets(
    'normal text, 320 dp: badge whole on one line (was "Genera/l Howl")',
    (tester) async {
      final h = Harness();
      await h.mount(tester, width: 320);
      final badge = badgeIn(firstMeta());
      expectWholeBadge(tester, badge);
      expectOneLine(tester, badge);
      expect(tester.takeException(), isNull);
      await h.close(tester);
    },
  );

  testWidgets('200% on a 320 dp phone: "General Howl" whole, never mid-word', (
    tester,
  ) async {
    final h = Harness();
    await h.mount(tester, width: 320, scale: 2);
    final badge = badgeIn(firstMeta());
    expectWholeBadge(tester, badge);
    // The badge moved below the time line rather than being squeezed.
    final time = find
        .descendant(of: firstMeta(), matching: find.byType(Row))
        .first;
    expect(
      tester.getRect(badge).top,
      greaterThanOrEqualTo(tester.getRect(time).bottom - 0.5),
    );
    expect(tester.takeException(), isNull);
    await h.close(tester);
  });

  testWidgets('200% on a 411 dp phone: badge whole', (tester) async {
    final h = Harness();
    await h.mount(tester, width: 411, scale: 2);
    expectWholeBadge(tester, badgeIn(firstMeta()));
    expect(tester.takeException(), isNull);
    await h.close(tester);
  });

  testWidgets('largest iOS text size: every category label whole', (
    tester,
  ) async {
    // iPhone widths: SE (375 pt) and 17e (390 pt).
    for (final width in [375.0, 390.0]) {
      final h = typedHarness();
      await h.mount(tester, width: width, scale: iosMaxScale);
      await checkAllTypes(tester);
      expect(tester.takeException(), isNull);
      await h.close(tester);
    }
  });

  testWidgets(
    'largest iOS size on a 320 dp screen: a word too wide for the line shrinks, never splits',
    (tester) async {
      final h = typedHarness();
      await h.mount(tester, width: 320, scale: iosMaxScale);
      await expectNoErrorsButFooter(
        tester,
        () => checkAllTypes(tester, allowShrink: true),
      );
      await h.close(tester);
    },
  );

  testWidgets('200%: every category label whole at 320 dp', (tester) async {
    final h = typedHarness();
    await h.mount(tester, width: 320, scale: 2);
    await checkAllTypes(tester);
    expect(tester.takeException(), isNull);
    await h.close(tester);
  });

  testWidgets('badge is still announced with the post header', (tester) async {
    final handle = tester.ensureSemantics();
    final h = Harness();
    await h.mount(tester, width: 320, scale: 2);
    expect(find.bySemanticsLabel(RegExp('General Howl')), findsWidgets);
    await h.close(tester);
    handle.dispose();
  });
}
