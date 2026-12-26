import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:twon_mobile/core/api.dart';
import 'package:twon_mobile/core/models.dart';
import 'package:twon_mobile/core/realtime.dart';
import 'package:twon_mobile/features/chat/chat_bloc.dart';
import 'package:twon_mobile/shared/widgets.dart';
import 'social_experience_test.dart' show Harness;

/// Pagination on Mobile: shared lists scroll to every record with one request at a
/// time, keep loaded rows when a page fails, and chat history pages older messages
/// without being cancelled by background reloads. Synthetic in-memory data only.
class PagedApi implements AppRepository {
  PagedApi(this.total, {this.quirk = false});

  /// Rows on the server.
  int total;

  /// Like most server lists today: an exactly full last page still has a cursor
  /// (the next request then returns nothing).
  final bool quirk;
  final queries = <Json?>[];
  int inFlight = 0, maxInFlight = 0;
  final failNext = <Object>[];
  Completer<void>? gate;

  @override
  Future<ApiPage> page(String path, {Json? query, CancelToken? cancel}) async {
    queries.add(query);
    inFlight++;
    if (inFlight > maxInFlight) maxInFlight = inFlight;
    try {
      if (gate != null) await gate!.future;
      if (failNext.isNotEmpty) throw failNext.removeAt(0);
      final limit = (query?['limit'] as int?) ?? 20;
      final start = int.tryParse('${query?['cursor'] ?? 0}') ?? 0;
      final end = start + limit > total ? total : start + limit;
      final rows = [
        for (var i = start; i < end; i++) Entity({'_id': 'r$i', 'title': 'Row $i'}),
      ];
      final more = quirk ? rows.length == limit : end < total;
      return ApiPage(rows, more ? '$end' : null);
    } finally {
      inFlight--;
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const offline = AppFailure('Cannot reach TWON.');

Widget app(PagedApi api) => RepositoryProvider<AppRepository>.value(
  value: api,
  child: MaterialApp(
    home: MediaQuery(
      data: const MediaQueryData(size: Size(400, 800), disableAnimations: true),
      child: Scaffold(
        body: CollectionView(
          path: 'notifications',
          empty: 'No notifications yet.',
          builder: (_, e, _) => SizedBox(height: 90, child: Text(e.text('title'))),
        ),
      ),
    ),
  ),
);

Future<void> scrollToEnd(WidgetTester tester, {int times = 12}) async {
  for (var i = 0; i < times; i++) {
    await tester.drag(find.byType(ListView), const Offset(0, -3000));
    await tester.pumpAndSettle();
  }
}

Set<String> shown(WidgetTester tester) => tester
    .widgetList<Text>(find.textContaining('Row '))
    .map((t) => t.data!)
    .toSet();

void main() {
  group('CollectionView (notifications, chats, clans, gatherings, orders…)', () {
    for (final (total, pages) in [(0, 1), (1, 1), (19, 1), (20, 1), (21, 2), (40, 2), (41, 3), (45, 3)]) {
      testWidgets('$total rows: scrolling reaches every row in $pages request(s), no button left', (tester) async {
        final api = PagedApi(total);
        await tester.pumpWidget(app(api));
        await tester.pumpAndSettle();
        await scrollToEnd(tester);
        expect(api.queries, hasLength(pages));
        expect(api.maxInFlight, 1);
        expect(find.text('Load more'), findsNothing);
        if (total == 0) expect(find.text('No notifications yet.'), findsOneWidget);
        // Every request is for the next unseen rows (no repeats).
        final cursors = api.queries.map((q) => q?['cursor']).toList();
        expect(cursors.toSet(), hasLength(cursors.length));
      });
    }

    testWidgets('an exactly full last page with a server cursor: one empty request, then it stops', (tester) async {
      final api = PagedApi(40, quirk: true);
      await tester.pumpWidget(app(api));
      await tester.pumpAndSettle();
      await scrollToEnd(tester);
      expect(api.queries.map((q) => q?['cursor']), [null, '20', '40']);
      expect(find.text('Load more'), findsNothing);
      await tester.drag(find.byType(ListView), const Offset(0, 600));
      await tester.pumpAndSettle();
      expect(shown(tester), isNotEmpty);
    });

    testWidgets('rapid scrolling sends one next-page request at a time', (tester) async {
      final api = PagedApi(100)..gate = Completer<void>();
      api.gate!.complete(); // first page immediately
      await tester.pumpWidget(app(api));
      await tester.pumpAndSettle();
      api.gate = Completer<void>(); // hold the next page
      for (var i = 0; i < 6; i++) {
        await tester.drag(find.byType(ListView), const Offset(0, -3000));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(api.queries, hasLength(2));
      expect(api.maxInFlight, 1);
      api.gate!.complete();
      await tester.pumpAndSettle();
    });

    testWidgets('a failed later page keeps loaded rows; Try again asks for that page', (tester) async {
      final api = PagedApi(45);
      await tester.pumpWidget(app(api));
      await tester.pumpAndSettle();
      api.failNext.add(offline);
      await scrollToEnd(tester, times: 3);
      expect(api.queries.last?['cursor'], '20');
      expect(find.text('Try again'), findsOneWidget);
      expect(api.queries, hasLength(2)); // no retry storm while scrolling
      await tester.drag(find.byType(ListView), const Offset(0, -3000));
      await tester.pumpAndSettle();
      expect(api.queries, hasLength(2));
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(api.queries[2]?['cursor'], '20'); // the failed page, not the first page
      await scrollToEnd(tester);
      expect(api.queries.map((q) => q?['cursor']), [null, '20', '20', '40']);
      expect(find.text('Try again'), findsNothing);
    });

    testWidgets('pull to refresh starts again from the first page', (tester) async {
      final api = PagedApi(45);
      await tester.pumpWidget(app(api));
      await tester.pumpAndSettle();
      await scrollToEnd(tester);
      expect(api.queries, hasLength(3));
      api.total = 50; // new rows arrived
      await tester.fling(find.byType(ListView), const Offset(0, 20000), 5000);
      await tester.pumpAndSettle();
      await tester.fling(find.byType(ListView), const Offset(0, 800), 1500);
      await tester.pumpAndSettle();
      expect(api.queries.last?['cursor'], isNull);
      await scrollToEnd(tester);
      expect(api.queries.where((q) => q?['cursor'] == null), hasLength(2));
      expect(api.queries.last?['cursor'], '40');
    });
  });

  group('Chat history (older pages)', () {
    late Harness harness;
    late RealtimeService realtime;
    setUp(() {
      harness = Harness();
      realtime = RealtimeService(harness.api);
    });
    tearDown(() async {
      await realtime.dispose();
      harness.api.dio.close();
      await harness.api.expired.close();
      await harness.api.tokensChanged.close();
    });

    Entity msg(int n) => Entity({
      '_id': 'm$n',
      'body': '$n',
      'createdAt': '2026-11-25T${(n ~/ 3600).toString().padLeft(2, '0')}:${(n ~/ 60 % 60).toString().padLeft(2, '0')}:${(n % 60).toString().padLeft(2, '0')}Z',
    });

    test('repeated older requests while one runs send one; a background reload does not cancel it', () async {
      final api = _ChatApi([
        ApiPage([for (var n = 100; n > 70; n--) msg(n)], 'c70'),
      ]);
      final bloc = ChatBloc(api, realtime, 'c1');
      await bloc.stream.firstWhere((s) => !s.loading && s.messages.isNotEmpty);
      api.gate = Completer<void>();
      api.pages.add(ApiPage([for (var n = 70; n > 40; n--) msg(n)], 'c40'));
      bloc.add(ChatLoad(older: true));
      bloc.add(ChatLoad(older: true));
      bloc.add(ChatLoad(older: true));
      await Future<void>.delayed(Duration.zero);
      expect(bloc.state.loadingOlder, isTrue);
      // A pushed message reloads the newest page meanwhile (restartable before: it cancelled the older page).
      api.newest = ApiPage([for (var n = 101; n > 71; n--) msg(n)], 'c71');
      bloc.add(ChatLoad());
      await Future<void>.delayed(const Duration(milliseconds: 10));
      api.gate!.complete();
      final done = await bloc.stream.firstWhere((s) => !s.loadingOlder && s.messages.length > 31);
      expect(api.olderQueries, ['c70']); // one older request
      final ids = done.messages.map((m) => m.id).toList();
      expect(ids.toSet(), hasLength(ids.length)); // no duplicates
      expect(ids.first, 'm101');
      expect(ids.last, 'm41');
      expect(done.cursor, 'c40');
      await bloc.close();
    });

    test('a failed older page keeps the messages and the cursor for a retry', () async {
      final api = _ChatApi([ApiPage([for (var n = 100; n > 70; n--) msg(n)], 'c70')]);
      final bloc = ChatBloc(api, realtime, 'c1');
      await bloc.stream.firstWhere((s) => !s.loading && s.messages.isNotEmpty);
      api.fail = offline;
      bloc.add(ChatLoad(older: true));
      final failed = await bloc.stream.firstWhere((s) => s.error != null);
      expect(failed.messages, hasLength(30));
      expect(failed.cursor, 'c70');
      expect(failed.loadingOlder, isFalse);
      api.pages.add(ApiPage([for (var n = 70; n > 60; n--) msg(n)], null));
      bloc.add(ChatLoad(older: true));
      final done = await bloc.stream.firstWhere((s) => s.messages.length == 40);
      expect(done.cursor, isNull);
      await bloc.close();
    });
  });
}

class _ChatApi implements AppRepository {
  _ChatApi(this.pages);
  final List<ApiPage> pages;
  ApiPage? newest;
  Completer<void>? gate;
  Object? fail;
  final olderQueries = <String>[];
  bool _first = true;

  @override
  Future<ApiPage> page(String path, {Json? query, CancelToken? cancel}) async {
    final cursor = query?['cursor'] as String?;
    if (cursor == null) {
      if (_first) {
        _first = false;
        return pages.removeAt(0);
      }
      return newest ?? const ApiPage([], null);
    }
    olderQueries.add(cursor);
    if (gate != null) await gate!.future;
    if (fail != null) {
      final f = fail!;
      fail = null;
      throw f;
    }
    return pages.removeAt(0);
  }

  @override
  Future<dynamic> request(
    String path, {
    String method = 'GET',
    Object? body,
    Json? query,
    bool authenticated = true,
    CancelToken? cancel,
    bool cached = false,
  }) async => null;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
