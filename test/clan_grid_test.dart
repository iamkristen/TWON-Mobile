import 'package:cached_network_image/cached_network_image.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:twon_mobile/core/api.dart';
import 'package:twon_mobile/core/models.dart';
import 'package:twon_mobile/core/theme.dart';
import 'package:twon_mobile/features/clans/clan_pages.dart';
import 'package:twon_mobile/shared/widgets.dart';
import 'pagination_test.dart' show PagedApi, offline;

/// Clans directory grid (WebApp-style cards): columns for the screen and text
/// size, equal card heights, long names and missing images, join mode in words,
/// and the shared list's paging unchanged inside a grid. Synthetic data only.
Json clan(
  int n, {
  String? name,
  String logo = '',
  String description = 'Treks and momo nights.',
  bool recruiting = true,
  bool approval = false,
  String city = 'Kathmandu',
}) => {
  '_id': 'clan$n',
  'name': name ?? 'Clan $n',
  'handle': 'clan$n',
  'description': description,
  'logo': logo,
  'color': '#1d4ed8',
  'cityId': city,
  'country': 'Nepal',
  'memberCount': n,
  'level': 3,
  'isRecruiting': recruiting,
  'joinRequirements': {'requireApproval': approval},
};

class ClanApi implements AppRepository {
  ClanApi(this.rows);
  final List<Json> rows;
  @override
  Future<ApiPage> page(String path, {Json? query, CancelToken? cancel}) async =>
      ApiPage([for (final r in rows) Entity(r)], null);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget grid(
  AppRepository api, {
  double width = 390,
  double scale = 1,
  Brightness brightness = Brightness.dark,
  List<String>? opened,
  Widget Function(BuildContext, Entity)? card,
}) => RepositoryProvider<AppRepository>.value(
  value: api,
  child: MaterialApp(
    theme: twonTheme(brightness),
    home: MediaQuery(
      data: MediaQueryData(
        size: Size(width, 900),
        textScaler: TextScaler.linear(scale),
        disableAnimations: true,
      ),
      child: Scaffold(
        body: Builder(
          builder: (c) => CollectionView(
            path: 'clans',
            columns: (w) =>
                clanGridColumns(w, MediaQuery.textScalerOf(c).scale(1)),
            builder: (d, e, _) =>
                card?.call(d, e) ??
                ClanGridCard(
                  e,
                  mine: e.id == 'clan2',
                  onTap: () => opened?.add(e.id),
                ),
          ),
        ),
      ),
    ),
  ),
);

void main() {
  test(
    'columns: two on usual phones, one when narrow or with large text, more on tablets',
    () {
      double content(double screen) => screen - 32;
      expect(clanGridColumns(content(360), 1), 2);
      expect(clanGridColumns(content(390), 1), 2);
      expect(clanGridColumns(content(412), 1), 2);
      expect(clanGridColumns(content(320), 1), 1);
      expect(clanGridColumns(content(412), 1.3), 1);
      expect(clanGridColumns(content(412), 2), 1);
      expect(clanGridColumns(content(600), 1), 3);
      expect(clanGridColumns(content(800), 1), 4);
      expect(clanGridColumns(content(1280), 1), 4);
    },
  );

  for (final brightness in Brightness.values) {
    testWidgets(
      'two cards per row at 390 dp ($brightness), equal heights within each row, no overflow',
      (tester) async {
        tester.view.physicalSize = const Size(390, 900);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          grid(
            ClanApi([
              clan(
                1,
                name:
                    'The Extraordinarily Long-Named Himalayan Moonlight Wolves Pack of Kathmandu',
              ),
              clan(2, description: ''),
              clan(3, logo: '🐺', description: 'A short line.'),
              clan(4, recruiting: false),
            ]),
            brightness: brightness,
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final cards = find.byType(ClanGridCard);
        expect(cards, findsNWidgets(4));
        final boxes = [for (var i = 0; i < 4; i++) tester.getRect(cards.at(i))];
        // Two per row, side by side.
        expect(boxes[0].top, boxes[1].top);
        expect(boxes[1].left, greaterThan(boxes[0].right));
        expect(boxes[2].top, greaterThan(boxes[0].bottom));
        // Long name / no description, emoji logo / invite-only: one height per row.
        expect(boxes[0].height, boxes[1].height);
        expect(boxes[2].height, boxes[3].height);
        expect(boxes[0].width, closeTo(boxes[1].width, .01));
      },
    );
  }

  testWidgets(
    'narrow screen with large text: one card per row, nothing overflows',
    (tester) async {
      tester.view.physicalSize = const Size(320, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        grid(
          ClanApi([
            clan(
              1,
              name:
                  'The Extraordinarily Long-Named Himalayan Moonlight Wolves Pack',
            ),
            clan(2),
          ]),
          width: 320,
          scale: 2,
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final a = tester.getRect(find.byType(ClanGridCard).at(0));
      final b = tester.getRect(find.byType(ClanGridCard).at(1));
      expect(a.left, b.left);
      expect(b.top, greaterThan(a.bottom));
    },
  );

  testWidgets(
    'status chip in words, icon figures, no "View clan"; one button announcing the whole card; tap opens the clan',
    (tester) async {
      tester.view.physicalSize = const Size(390, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final opened = <String>[];
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        grid(
          ClanApi([
            clan(1),
            clan(2, approval: true),
            clan(3, recruiting: false),
            clan(4, approval: true),
          ]),
          opened: opened,
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('OPEN TO JOIN'), findsOneWidget);
      expect(find.text('APPROVAL REQUIRED'), findsOneWidget);
      expect(find.text('INVITE ONLY'), findsOneWidget);
      // Your own clan shows "Your clan" as its status chip, in place of its join mode.
      expect(find.text('YOUR CLAN'), findsOneWidget);
      // Figures are icons with values; the old labels and the link text are gone.
      expect(find.byIcon(Icons.pets_rounded), findsNWidgets(4));
      expect(find.byIcon(Icons.military_tech_outlined), findsNWidgets(4));
      expect(find.byIcon(Icons.place_outlined), findsNWidgets(4));
      for (final gone in ['WOLVES', 'LEVEL', 'CITY', 'View clan']) {
        expect(find.textContaining(gone), findsNothing);
      }
      final data = tester
          .getSemantics(find.byType(ClanGridCard).first)
          .getSemanticsData();
      expect(
        data.label,
        startsWith(
          'Clan 1. @clan1. Open to join. 1 member. Level 3. City: Kathmandu, Nepal',
        ),
      );
      expect(data.hasAction(SemanticsAction.tap), isTrue);
      expect(
        find.bySemanticsLabel(
          RegExp(
            r'^Clan 2\. @clan2\. Your clan\. Approval required\. 2 members\. Level 3\. City: ',
          ),
        ),
        findsOneWidget,
      );
      // No join buttons in the directory: joining stays on the clan page.
      expect(find.textContaining('Join'), findsNothing);
      await tester.tap(find.byType(ClanGridCard).at(2));
      expect(opened, ['clan3']);
      handle.dispose();
    },
  );

  testWidgets(
    'long name and long city: city shortened only, figures kept, no overflow',
    (tester) async {
      tester.view.physicalSize = const Size(360, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        grid(
          ClanApi([
            {
              ...clan(
                1234,
                name:
                    'The Extraordinarily Long-Named Himalayan Moonlight Wolves Pack',
                city: 'Thiruvananthapuram Metropolitan Region',
              ),
              'level': 27,
            },
            clan(2, city: ''),
          ]),
          width: 360,
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('1.2K'), findsOneWidget);
      expect(
        find.bySemanticsLabel(
          RegExp(r'1234 members\. Level 27\. City: Thiruvananthapuram'),
        ),
        findsOneWidget,
      );
      expect(find.text('27'), findsOneWidget);
      final city = tester.widget<Text>(
        find.text('Thiruvananthapuram Metropolitan Region'),
      );
      expect(city.overflow, TextOverflow.ellipsis);
      expect(city.maxLines, 1);
      // City falls back to the country when the clan has none.
      expect(find.text('Nepal'), findsOneWidget);
      final cards = find.byType(ClanGridCard);
      expect(
        tester.getSize(cards.at(0)).height,
        tester.getSize(cards.at(1)).height,
      );
    },
  );

  testWidgets('press: card scales down slightly while held, back on release', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(grid(ClanApi([clan(1), clan(3)]), opened: []));
    await tester.pumpAndSettle();
    double scale() => tester
        .widget<AnimatedScale>(
          find.descendant(
            of: find.byType(ClanGridCard).first,
            matching: find.byType(AnimatedScale),
          ),
        )
        .scale;
    expect(scale(), 1);
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(ClanGridCard).first),
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(scale(), lessThan(1));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(scale(), 1);
  });

  group('paging inside the grid (shared list logic unchanged)', () {
    Widget paged(PagedApi api) => grid(
      api,
      card: (_, e) => SizedBox(height: 220, child: Text(e.text('title'))),
    );
    Set<String> rows(WidgetTester t) => t
        .widgetList<Text>(find.textContaining('Row '))
        .map((e) => e.data!)
        .toSet();
    Future<void> toEnd(WidgetTester t) async {
      for (var i = 0; i < 12; i++) {
        await t.drag(find.byType(ListView), const Offset(0, -3000));
        await t.pumpAndSettle();
      }
    }

    testWidgets(
      '45 clans: every card reached by scrolling in 3 requests, one at a time, no duplicates',
      (tester) async {
        final api = PagedApi(45);
        final seen = <String>{};
        await tester.pumpWidget(paged(api));
        await tester.pumpAndSettle();
        for (var i = 0; i < 14; i++) {
          seen.addAll(rows(tester));
          await tester.drag(find.byType(ListView), const Offset(0, -700));
          await tester.pumpAndSettle();
        }
        seen.addAll(rows(tester));
        expect(seen, hasLength(45));
        expect(api.queries.map((q) => q?['cursor']), [null, '20', '40']);
        expect(api.maxInFlight, 1);
        expect(find.text('Load more'), findsNothing);
      },
    );

    testWidgets(
      'a failed page keeps loaded cards; Try again asks for that page; refresh starts over',
      (tester) async {
        final api = PagedApi(45);
        await tester.pumpWidget(paged(api));
        await tester.pumpAndSettle();
        api.failNext.add(offline);
        await toEnd(tester);
        expect(find.text('Try again'), findsOneWidget);
        expect(api.queries.map((q) => q?['cursor']), [null, '20']);
        expect(rows(tester), isNotEmpty);
        await tester.tap(find.text('Try again'));
        await tester.pumpAndSettle();
        expect(api.queries.last?['cursor'], '20');
        await toEnd(tester);
        expect(find.text('Try again'), findsNothing);
        // Pull to refresh: back to the top, then the first page again.
        for (var i = 0; i < 12; i++) {
          await tester.drag(find.byType(ListView), const Offset(0, 3000));
          await tester.pumpAndSettle();
        }
        await tester.fling(find.byType(ListView), const Offset(0, 500), 1000);
        await tester.pumpAndSettle();
        expect(api.queries.last?['cursor'], isNull);
      },
    );
  });

  group('clan logos (grid, shortcut, clan page)', () {
    Widget host(Widget child) => MaterialApp(
      theme: twonTheme(Brightness.dark),
      home: Scaffold(body: Center(child: child)),
    );
    testWidgets(
      'emoji shows as emoji; no logo shows the initial; never a broken image',
      (tester) async {
        await tester.pumpWidget(
          host(
            const Column(
              children: [
                ClanLogo('🐺', name: 'Moon Pack'),
                ClanLogo('', name: 'moon pack'),
                ClanLogo('  ', name: ''),
              ],
            ),
          ),
        );
        expect(find.text('🐺'), findsOneWidget);
        expect(find.text('M'), findsOneWidget);
        expect(find.text('P'), findsOneWidget);
        expect(find.byType(BrandImage), findsNothing);
        expect(find.byIcon(Icons.broken_image_outlined), findsNothing);
      },
    );

    testWidgets(
      'a URL or upload path is drawn as an image; one that fails shows the initial',
      (tester) async {
        await tester.pumpWidget(
          host(
            const Column(
              children: [
                ClanLogo('https://img.test.invalid/a.png', name: 'Ridge'),
                ClanLogo('/uploads/b.png', name: 'Summit'),
              ],
            ),
          ),
        );
        expect(find.byType(BrandImage), findsNWidgets(2));
        // What a failed load shows (images aren't fetched in tests): the
        // clan's initial, in place of the broken-image icon.
        final ctx = tester.element(find.byType(CachedNetworkImage).first);
        final images = tester
            .widgetList<CachedNetworkImage>(find.byType(CachedNetworkImage))
            .toList();
        final shown = [
          for (final image in images)
            image.errorWidget!(ctx, image.imageUrl, Exception('offline')),
        ];
        await tester.pumpWidget(host(Column(children: shown)));
        expect(find.byIcon(Icons.broken_image_outlined), findsNothing);
        expect(find.text('R'), findsOneWidget);
        expect(find.text('S'), findsOneWidget);
      },
    );

    testWidgets(
      'clan page banner: emoji on the clan colour band; image URL as the banner; none keeps the landscape',
      (tester) async {
        Widget banner(Json data) =>
            host(SizedBox(width: 360, child: ClanBanner(Entity(data))));
        await tester.pumpWidget(banner(clan(1, logo: '🦊')));
        expect(find.text('🦊'), findsOneWidget);
        expect(find.byType(BrandImage), findsNothing);
        expect(find.byIcon(Icons.broken_image_outlined), findsNothing);
        await tester.pumpWidget(
          banner(clan(2, logo: 'https://img.test.invalid/banner.png')),
        );
        expect(find.byType(BrandImage), findsOneWidget);
        expect(
          tester.widget<BrandImage>(find.byType(BrandImage)).fallback,
          isNotNull,
        );
        await tester.pumpWidget(banner(clan(3)));
        expect(find.byType(BrandImage), findsNothing);
        expect(find.byType(ClanLogo), findsNothing);
      },
    );

    testWidgets('grid card uses the same logo: emoji card shows the emoji', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(grid(ClanApi([clan(1, logo: '🐺'), clan(2)])));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(ClanGridCard).first,
          matching: find.byType(ClanLogo),
        ),
        findsOneWidget,
      );
      expect(find.text('🐺'), findsOneWidget);
      expect(find.byIcon(Icons.broken_image_outlined), findsNothing);
    });
  });
}
