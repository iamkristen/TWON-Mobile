// TWON-MOBILE-A11Y-FINAL follow-up: the visual corrections found in isolated
// acceptance (Feed switch at the largest iOS text size, the "Your clan" card at
// 200%, and the Clan page heading semantics).
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:twon_mobile/core/theme.dart';
import 'package:twon_mobile/features/clans/clan_pages.dart';
import 'package:twon_mobile/features/feed/feed_pages.dart';
import 'package:twon_mobile/shared/widgets.dart';

import 'ux5b4m_clans_directory_test.dart';

/// iOS's largest accessibility text size: body text at 53 pt instead of 17 pt.
const iosMaxScale = 53 / 17;

Future<void> loadFont(String family, List<String> files) async {
  final loader = FontLoader(family);
  for (final f in files) {
    final bytes = File('assets/fonts/$f.ttf').readAsBytesSync();
    loader.addFont(Future.value(ByteData.view(bytes.buffer)));
  }
  await loader.load();
}

Future<void> pumpToggle(
  WidgetTester tester, {
  required double width,
  required double scale,
  bool following = false,
  ValueChanged<bool>? onChanged,
}) async {
  tester.view.physicalSize = Size(width, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: twonTheme(Brightness.dark),
      home: MediaQuery(
        data: MediaQueryData(
          size: Size(width, 900),
          textScaler: TextScaler.linear(scale),
        ),
        child: Scaffold(
          body: Padding(
            // The Feed's own 16 dp side padding.
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Align(
              alignment: Alignment.topCenter,
              child: FeedViewToggle(
                following: following,
                onChanged: onChanged ?? (_) {},
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

SegmentedButton<bool> feedSwitch(WidgetTester tester) =>
    tester.widget<SegmentedButton<bool>>(find.byKey(const Key('feed-view')));

/// A label is whole when it is on one line and drawn at the size it asks for
/// (the scale-down guard did not have to shrink it).
void expectWholeLabel(WidgetTester tester, String label) {
  final text = find.text(label);
  final paragraph = tester.renderObject<RenderParagraph>(text);
  expect(paragraph.didExceedMaxLines, isFalse, reason: '$label wrapped');
  final fitted = tester.renderObject<RenderBox>(
    find.ancestor(of: text, matching: find.byType(FittedBox)).first,
  );
  expect(
    paragraph.size.width,
    lessThanOrEqualTo(fitted.size.width + 0.5),
    reason: '$label was scaled down or clipped',
  );
}

void main() {
  group('Feed "Everyone / Following" switch (Inter, as on device)', () {
    setUpAll(
      () => loadFont('Inter', [
        'Inter-Regular',
        'Inter-SemiBold',
        'Inter-Bold',
        'Inter-ExtraBold',
      ]),
    );

    testWidgets('normal text: side by side, unchanged, labels whole', (
      tester,
    ) async {
      for (final width in [320.0, 390.0]) {
        await pumpToggle(tester, width: width, scale: 1);
        expect(feedSwitch(tester).direction, Axis.horizontal);
        expectWholeLabel(tester, 'Everyone');
        expectWholeLabel(tester, 'Following');
        expect(tester.takeException(), isNull);
      }
    });

    for (final width in [320.0, 375.0, 390.0, 430.0]) {
      testWidgets(
        'largest iOS text at $width dp: stacked, labels whole, 48 dp targets',
        (tester) async {
          await pumpToggle(tester, width: width, scale: iosMaxScale);
          expect(tester.takeException(), isNull);
          expect(feedSwitch(tester).direction, Axis.vertical);
          for (final label in ['Everyone', 'Following']) {
            expectWholeLabel(tester, label);
            final segment = tester.getSize(
              find
                  .ancestor(
                    of: find.text(label),
                    matching: find.byType(TextButton),
                  )
                  .first,
            );
            expect(segment.height, greaterThanOrEqualTo(48));
            expect(segment.width, greaterThanOrEqualTo(width - 32 - 2));
          }
        },
      );
    }

    testWidgets('200% text at 320 dp: labels whole either way', (tester) async {
      await pumpToggle(tester, width: 320, scale: 2);
      expect(tester.takeException(), isNull);
      expectWholeLabel(tester, 'Everyone');
      expectWholeLabel(tester, 'Following');
    });

    testWidgets('selection and its semantics survive the stacked layout', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      bool? chosen;
      await pumpToggle(
        tester,
        width: 320,
        scale: iosMaxScale,
        onChanged: (v) => chosen = v,
      );
      expect(
        tester.getSemantics(find.text('Everyone')),
        matchesSemantics(
          label: 'Everyone',
          isButton: true,
          isInMutuallyExclusiveGroup: true,
          hasSelectedState: true,
          isSelected: true,
          hasEnabledState: true,
          isEnabled: true,
          isFocusable: true,
          hasTapAction: true,
          hasFocusAction: true,
        ),
      );
      await tester.tap(find.text('Following'));
      await tester.pumpAndSettle();
      expect(chosen, isTrue);
      semantics.dispose();
    });

    test('the stacking rule only engages when a label cannot fit its half', () {
      final style = twonTheme(Brightness.dark).textTheme.labelLarge;
      expect(FeedViewToggle.stacks(358, style, TextScaler.noScaling), isFalse);
      expect(FeedViewToggle.stacks(288, style, TextScaler.noScaling), isFalse);
      expect(
        FeedViewToggle.stacks(100, style, TextScaler.noScaling),
        isFalse,
      ); // never at 100%
      expect(
        FeedViewToggle.stacks(288, style, const TextScaler.linear(iosMaxScale)),
        isTrue,
      );
    });
  });

  group('"Your clan" card at large text', () {
    const seeded = 'Himalayan Trail Pack · Demo';

    for (final name in [seeded, long]) {
      testWidgets(
        '320 dp at 200%: "${name.substring(0, 12)}…" shown in full, no ellipsis',
        (tester) async {
          final semantics = tester.ensureSemantics();
          final h = ClansHarness()
            ..me = (_) async => ok(mine('c-own', name, title: 'Alpha'));
          await h.mount(tester, width: 320, scale: 2);
          await explore(
            tester,
          ); // members land on their clan; open the directory
          expect(tester.takeException(), isNull);
          final text = tester.renderObject<RenderParagraph>(
            find.descendant(of: shortcut, matching: find.text('$name · Alpha')),
          );
          expect(text.didExceedMaxLines, isFalse);
          expect(tester.getSize(shortcut).width, lessThanOrEqualTo(320));
          expect(
            tester.getSemantics(shortcut).label,
            'Your clan, $name · Alpha',
          );
          await h.close(tester);
          semantics.dispose();
        },
      );
    }

    testWidgets('normal text keeps the two-line clamp for a very long name', (
      tester,
    ) async {
      final h = ClansHarness()
        ..me = (_) async => ok(mine('c-own', long, title: 'Alpha'));
      await h.mount(tester, width: 320);
      await explore(tester); // members land on their clan; open the directory
      final text = tester.renderObject<RenderParagraph>(
        find.descendant(of: shortcut, matching: find.text('$long · Alpha')),
      );
      expect(text.didExceedMaxLines, isTrue);
      expect(text.maxLines, 2);
      await h.close(tester);
    });

    testWidgets('the grown card still opens the viewer\'s clan', (
      tester,
    ) async {
      final h = ClansHarness()
        ..me = (_) async => ok(mine('c-own', seeded, title: 'Alpha'));
      await h.mount(tester, width: 320, scale: 2);
      await explore(tester); // members land on their clan; open the directory
      await tester.tap(shortcut);
      await tester.pumpAndSettle();
      final page = tester.widget<ClanPage>(find.byType(ClanPage));
      expect(page.id, 'c-own');
      await h.close(tester);
    });
  });

  group('Clan page heading semantics', () {
    SemanticsNode? headerAncestor(SemanticsNode node) {
      for (var n = node.parent; n != null; n = n.parent) {
        if (n.getSemanticsData().flagsCollection.isHeader) return n;
      }
      return null;
    }

    testWidgets(
      'only the name is the heading; details and actions stay separate',
      (tester) async {
        final semantics = tester.ensureSemantics();
        final h = ClansHarness()
          ..me = (_) async =>
              ok(mine('c-own', 'Kathmandu Creators', title: 'Alpha'));
        await h.mount(tester);
        await explore(tester); // members land on their clan; open the directory
        await tester.tap(shortcut);
        await tester.pumpAndSettle();
        final heading = tester.getSemantics(find.text('Kathmandu Creators'));
        expect(heading.getSemanticsData().flagsCollection.isHeader, isTrue);
        expect(heading.label, 'Kathmandu Creators');
        expect(heading.getSemanticsData().flagsCollection.isImage, isFalse);
        final details = tester.getSemantics(
          find.byKey(const ValueKey('clan-hero-meta')),
        );
        expect(details.label, contains('Level'));
        expect(details.getSemanticsData().flagsCollection.isHeader, isFalse);
        expect(tester.getSemantics(find.text('About')).label, 'About');
        // Read in visual order: nothing is spoken before the heading (a group
        // node's own text is read before its children), and the details are a
        // separate node after it, not folded into that group.
        final group = heading.parent!;
        expect(group.label, isEmpty);
        expect(details.parent, same(group));
        final order = <int>[];
        group.visitChildren((n) {
          order.add(n.id);
          return true;
        });
        expect(order.indexOf(heading.id), lessThan(order.indexOf(details.id)));
        for (final (action, finder) in [
          (
            'Join',
            find.textContaining(
              RegExp(r'^(Join clan|Request to join|Invite only)$'),
            ),
          ),
          ('More clan actions', find.byTooltip('More clan actions')),
        ]) {
          final node = tester.getSemantics(finder);
          expect(
            node.getSemanticsData().flagsCollection.isButton,
            isTrue,
            reason: action,
          );
          expect(
            headerAncestor(node),
            isNull,
            reason: '$action sits inside a heading',
          );
        }
        await h.close(tester);
        semantics.dispose();
      },
    );

    testWidgets('the decorative banner adds no image role to the page', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final h = ClansHarness()
        ..me = (_) async => ok(mine('c-logo', 'Banner Pack', title: 'Alpha'));
      await h.mount(tester);
      await explore(tester); // members land on their clan; open the directory
      // Only the clan's own page has the banner (a loading network image never
      // settles, so pump a bounded number of frames from here on).
      directory.add({
        ...clan('c-logo', 'Banner Pack'),
        'logo': 'https://test.invalid/banner.png',
      });
      addTearDown(() => directory.removeWhere((c) => c['id'] == 'c-logo'));
      await tester.tap(shortcut);
      await ClansHarness.steps(tester);
      // Only the logo tile shows the clan's picture (the banner is its colour); decorative.
      expect(find.byType(BrandImage), findsOneWidget);
      for (final image in find.byType(BrandImage).evaluate()) {
        expect(
          find.ancestor(
            of: find.byWidget(image.widget),
            matching: find.byType(ExcludeSemantics),
          ),
          findsWidgets,
        );
      }
      // In tests the network image cannot load, so its image role (seen on the
      // emulator as one page-sized ImageView) never appears; assert the banner
      // is excluded from semantics directly.
      expect(
        find.ancestor(
          of: find.byType(BrandImage),
          matching: find.byType(ExcludeSemantics),
        ),
        findsWidgets,
      );
      final heading = tester.getSemantics(find.text('Banner Pack'));
      expect(heading.label, 'Banner Pack');
      for (var n = heading.parent; n != null; n = n.parent) {
        expect(n.getSemanticsData().flagsCollection.isImage, isFalse);
      }
      final images = <SemanticsNode>[];
      void walk(SemanticsNode n) {
        if (n.getSemanticsData().flagsCollection.isImage &&
            n.label != 'The Wolves of Nepal') {
          images.add(n);
        }
        n.visitChildren((c) {
          walk(c);
          return true;
        });
      }

      var root = heading;
      while (root.parent != null) {
        root = root.parent!;
      }
      walk(root);
      expect(images, isEmpty, reason: 'banner exposed as an image');
      await h.close(tester);
      semantics.dispose();
    });

    testWidgets(
      'PageHeading: the title is its own heading node, description separate',
      (tester) async {
        final semantics = tester.ensureSemantics();
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ListView(
                children: const [
                  PageHeading('Saved posts', 'Only you can see.'),
                  Text('Body'),
                ],
              ),
            ),
          ),
        );
        final title = tester.getSemantics(find.text('Saved posts'));
        expect(title.getSemanticsData().flagsCollection.isHeader, isTrue);
        expect(title.label, 'Saved posts');
        expect(
          tester
              .getSemantics(find.text('Only you can see.'))
              .getSemanticsData()
              .flagsCollection
              .isHeader,
          isFalse,
        );
        expect(
          tester
              .getSemantics(find.text('Body'))
              .getSemanticsData()
              .flagsCollection
              .isHeader,
          isFalse,
        );
        semantics.dispose();
      },
    );
  });
}
