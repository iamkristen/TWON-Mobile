import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:twon_mobile/core/api.dart';
import 'package:twon_mobile/core/models.dart';
import 'package:twon_mobile/core/realtime.dart';
import 'package:twon_mobile/features/account/account_pages.dart';
import 'package:twon_mobile/features/account/notifications.dart';
import 'package:twon_mobile/features/feed/feed_pages.dart'
    show AnonymousWolfAvatar;

/// NOTIFICATION-1D on Mobile: clan, gathering and post notifications open the
/// right page (clan handles from older rows are resolved to the id), rows with
/// nothing to open say so, actors are labelled (Anonymous Wolf, "A member"),
/// and the badge shows the server's unread count, refreshed across sessions.
/// Synthetic data only.
const clanId = 'cccccccccccccccccccccccc';
const gatheringId = 'eeeeeeeeeeeeeeeeeeeeeeee';
const anonymous = {
  '_id': 'aaaaaaaaaaaaaaaaaaaaaaaa',
  'handle': '',
  'fullName': 'Anonymous Wolf',
  'avatar': '',
  'isPostAuthor': true,
};
const gone = {
  '_id': '000000000000000000000000',
  'handle': '',
  'fullName': 'A member',
  'avatar': '',
};
Json maya() => {'_id': 'm1', 'handle': 'maya', 'fullName': 'Maya Gurung'};

class NotificationsApi implements AppRepository {
  NotificationsApi({this.rows = const [], this.counts = const [0]});
  List<Json> rows;
  List<int> counts;
  final calls = <String>[];
  final clanHandles = <String, String>{'old-pack': clanId};
  Completer<void>? holdCount;
  @override
  Future<ApiPage> page(String path, {Json? query, CancelToken? cancel}) async {
    calls.add('PAGE $path');
    return ApiPage(rows.map(Entity.new).toList(), null);
  }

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
    if (path == 'notifications/unread-count') {
      final hold = holdCount;
      if (hold != null) await hold.future;
      final n = counts.length > 1 ? counts.removeAt(0) : counts.first;
      return {'count': n};
    }
    if (path.startsWith('clans/handle/')) {
      final id = clanHandles[Uri.decodeComponent(path.substring(13))];
      if (id == null) throw Exception('Clan not found');
      return {'_id': id, 'handle': path.substring(13)};
    }
    return {'message': 'ok'};
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Json row(String id, Json over) => {
  '_id': id,
  'type': 'clan',
  'actorId': maya(),
  'postId': null,
  'clanId': null,
  'content': 'sent an update.',
  'isRead': false,
  'createdAt': '2026-11-29T10:00:00Z',
  ...over,
};

Future<GoRouter> pumpPage(
  WidgetTester tester,
  NotificationsApi api,
  NotificationCounter counter,
) async {
  Widget page(String text) => Scaffold(body: Text(text));
  final router = GoRouter(
    initialLocation: '/notifications',
    routes: [
      GoRoute(
        path: '/notifications',
        builder: (_, _) => const Scaffold(body: NotificationsPage()),
      ),
      GoRoute(
        path: '/clans/:id',
        builder: (_, s) => page('clan ${s.pathParameters['id']}'),
      ),
      GoRoute(
        path: '/events/:id',
        builder: (_, s) => page('gathering ${s.pathParameters['id']}'),
      ),
      GoRoute(
        path: '/posts/:id',
        builder: (_, s) => page('post ${s.pathParameters['id']}'),
      ),
      GoRoute(
        path: '/members/:h',
        builder: (_, s) => page('member ${s.pathParameters['h']}'),
      ),
    ],
  );
  await tester.pumpWidget(
    MultiRepositoryProvider(
      providers: [
        RepositoryProvider<AppRepository>.value(value: api),
        RepositoryProvider<NotificationCounter>.value(value: counter),
      ],
      child: MaterialApp.router(routerConfig: router),
    ),
  );
  await tester.pumpAndSettle();
  return router;
}

void main() {
  group('labels and links (pure)', () {
    test(
      'actor label: name, @handle, Someone; masked actors as the server sends them',
      () {
        expect(notificationActorLabel({'actorId': maya()}), 'Maya Gurung');
        expect(
          notificationActorLabel({
            'actorId': {'handle': 'wolf'},
          }),
          '@wolf',
        );
        expect(
          notificationActorLabel({
            'actorId': {'handle': '  '},
          }),
          'Someone',
        );
        expect(notificationActorLabel({'actorId': null}), 'Someone');
        expect(
          notificationActorLabel({'actorId': anonymous, 'actorHidden': true}),
          'Anonymous Wolf',
        );
        expect(
          notificationActorLabel({'actorId': gone, 'actorUnavailable': true}),
          'A member',
        );
      },
    );

    test(
      'member page only for a real handle, never for Anonymous Wolf or "A member"',
      () {
        expect(notificationActorHandle({'actorId': maya()}), 'maya');
        expect(
          notificationActorHandle({
            'actorId': {'handle': ''},
          }),
          isNull,
        );
        expect(
          notificationActorHandle({
            'actorId': {'handle': '   '},
          }),
          isNull,
        );
        expect(
          notificationActorHandle({'actorId': anonymous, 'actorHidden': true}),
          isNull,
        );
        // Even if a handle were present, a hidden or unavailable actor is not opened.
        expect(
          notificationActorHandle({
            'actorId': {...anonymous, 'handle': 'leak'},
            'actorHidden': true,
          }),
          isNull,
        );
        expect(
          notificationActorHandle({
            'actorId': {...gone, 'handle': 'leak'},
            'actorUnavailable': true,
          }),
          isNull,
        );
      },
    );

    test(
      'destinations: post, gathering, clan id, clan handle resolved to id, member; unavailable is null',
      () async {
        final api = NotificationsApi();
        Future<String?> to(Json n) => notificationDestination(n, api);
        expect(await to({'postId': 'p1', 'clanId': clanId}), '/posts/p1');
        expect(
          await to({'gatheringId': gatheringId, 'clanId': clanId}),
          '/events/$gatheringId',
        );
        expect(await to({'clanId': clanId}), '/clans/$clanId');
        expect(await to({'clanId': 'old-pack'}), '/clans/$clanId');
        expect(api.calls, contains('GET clans/handle/old-pack'));
        expect(await to({'clanId': 'disbanded'}), isNull);
        expect(await to({'actorId': maya()}), '/members/maya');
        expect(await to({'actorId': gone, 'actorUnavailable': true}), isNull);
        expect(
          await to({
            'targetAvailable': false,
            'actorId': maya(),
            'postId': null,
            'clanId': null,
          }),
          isNull,
        );
        expect(notificationExpectsTarget({'targetAvailable': false}), isTrue);
        expect(notificationExpectsTarget({'actorId': gone}), isFalse);
        expect(unreadBadgeLabel(7), '7');
        expect(unreadBadgeLabel(140), '99+');
      },
    );
  });

  group('NotificationCounter', () {
    test(
      'shows the server count; realtime events refresh it once per burst',
      () async {
        final events = StreamController<RealtimeEvent>.broadcast();
        final api = NotificationsApi(counts: [3, 1]);
        final counter = NotificationCounter(
          api,
          events: events.stream,
          delay: const Duration(milliseconds: 20),
        );
        counter.setActive(true);
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(counter.count, 3);
        final reloads = counter.remoteChanged.value;
        for (var i = 0; i < 10; i++) {
          events.add(const RealtimeEvent('notification:sync', {'at': 1}));
        }
        await Future<void>.delayed(const Duration(milliseconds: 60));
        expect(counter.count, 1); // the other session read two
        expect(
          api.calls.where((c) => c == 'GET notifications/unread-count'),
          hasLength(2),
        );
        expect(
          counter.remoteChanged.value,
          reloads + 10,
        ); // open lists reload (each coalesced by the list itself)
        events.add(const RealtimeEvent('chat:message', {}));
        await Future<void>.delayed(const Duration(milliseconds: 40));
        expect(
          api.calls.where((c) => c == 'GET notifications/unread-count'),
          hasLength(2),
        ); // unrelated events ignored
        counter.dispose();
        await events.close();
      },
    );

    test(
      'reconnects and new notifications refresh; signed out shows nothing and asks nothing',
      () async {
        final events = StreamController<RealtimeEvent>.broadcast();
        final api = NotificationsApi(counts: [2]);
        final counter = NotificationCounter(
          api,
          events: events.stream,
          delay: Duration.zero,
        );
        events.add(const RealtimeEvent('notification:new', {'at': 1}));
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(api.calls, isEmpty); // not signed in
        counter.setActive(true);
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(counter.count, 2);
        events.add(const RealtimeEvent('connect', {}));
        events.add(const RealtimeEvent('notification:new', {'at': 2}));
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(api.calls.length, 2); // one coalesced refresh
        counter.setActive(false);
        expect(counter.count, 0);
        counter.dispose();
        await events.close();
      },
    );

    test(
      "an account switch never shows the previous account's late count",
      () async {
        final api = NotificationsApi(counts: [9])
          ..holdCount = Completer<void>();
        final counter = NotificationCounter(api, delay: Duration.zero);
        counter.setActive(true); // account A: request in flight
        counter.setActive(false); // signed out / switching
        api.holdCount!.complete();
        await Future<void>.delayed(const Duration(milliseconds: 10));
        expect(counter.count, 0);
        counter.dispose();
      },
    );
  });

  group('Signals page', () {
    testWidgets(
      'rows show the actor; clan handle rows open the clan by id; gatherings open the gathering',
      (tester) async {
        final api = NotificationsApi(
          rows: [
            row('n1', {
              'clanId': 'old-pack',
              'content': 'invited you to Old Pack.',
            }),
            row('n2', {
              'clanId': clanId,
              'gatheringId': gatheringId,
              'content': 'changed a gathering.',
              'isRead': true,
            }),
          ],
          counts: [1],
        );
        final counter = NotificationCounter(api, delay: Duration.zero)
          ..setActive(true);
        final router = await pumpPage(tester, api, counter);
        expect(
          find.text('Maya Gurung invited you to Old Pack.', findRichText: true),
          findsOneWidget,
        );
        await tester.tap(
          find.text('Maya Gurung invited you to Old Pack.', findRichText: true),
        );
        await tester.pumpAndSettle();
        expect(
          api.calls,
          containsAllInOrder([
            'PATCH notifications/n1/read',
            'GET clans/handle/old-pack',
          ]),
        );
        expect(find.text('clan $clanId'), findsOneWidget);
        router.pop();
        await tester.pumpAndSettle();
        final before = api.calls.length;
        await tester.tap(
          find.text('Maya Gurung changed a gathering.', findRichText: true),
        );
        await tester.pumpAndSettle();
        expect(find.text('gathering $gatheringId'), findsOneWidget);
        expect(
          api.calls.sublist(before).where((c) => c.startsWith('PATCH')),
          isEmpty,
        ); // already read: no request
        counter.dispose();
      },
    );

    testWidgets(
      'Anonymous Wolf and "A member" rows never open a profile; unavailable targets say so',
      (tester) async {
        final api = NotificationsApi(
          rows: [
            row('n1', {
              'type': 'comment',
              'actorId': anonymous,
              'actorHidden': true,
              'content': 'replied to your comment.',
              'targetAvailable': false,
            }),
            row('n2', {
              'type': 'follow',
              'actorId': gone,
              'actorUnavailable': true,
              'content': 'followed you.',
            }),
          ],
        );
        final counter = NotificationCounter(api, delay: Duration.zero)
          ..setActive(true);
        await pumpPage(tester, api, counter);
        expect(find.byType(AnonymousWolfAvatar), findsOneWidget);
        expect(
          find.bySemanticsLabel(
            'Unread. Anonymous Wolf replied to your comment. (no longer available)',
          ),
          findsOneWidget,
        );
        await tester.tap(
          find.text(
            'Anonymous Wolf replied to your comment.',
            findRichText: true,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('This is no longer available.'), findsOneWidget);
        await tester.tap(
          find.text('A member followed you.', findRichText: true),
        );
        await tester.pumpAndSettle();
        expect(
          find.byType(NotificationsPage),
          findsOneWidget,
        ); // stayed: no empty member page
        expect(
          api.calls.where((c) => c.contains('members') || c.contains('users/')),
          isEmpty,
        );
        counter.dispose();
      },
    );

    testWidgets('another session reading reloads the open list and the badge', (
      tester,
    ) async {
      final events = StreamController<RealtimeEvent>.broadcast();
      final api = NotificationsApi(
        rows: [
          row('n1', {'clanId': clanId}),
        ],
        counts: [1, 0],
      );
      final counter = NotificationCounter(
        api,
        events: events.stream,
        delay: Duration.zero,
      )..setActive(true);
      await pumpPage(tester, api, counter);
      expect(counter.count, 1);
      api.rows = [
        row('n1', {'clanId': clanId, 'isRead': true}),
      ];
      events.add(const RealtimeEvent('notification:sync', {'at': 1}));
      await tester.pumpAndSettle();
      expect(api.calls.where((c) => c == 'PAGE notifications'), hasLength(2));
      expect(
        find.bySemanticsLabel('Maya Gurung sent an update.'),
        findsOneWidget,
      ); // now read
      expect(counter.count, 0);
      counter.dispose();
      await events.close();
    });

    testWidgets('the bell shows the unread count from the server', (
      tester,
    ) async {
      final api = NotificationsApi(counts: [5]);
      final counter = NotificationCounter(api, delay: Duration.zero)
        ..setActive(true);
      await tester.pumpWidget(
        RepositoryProvider<NotificationCounter>.value(
          value: counter,
          child: const MaterialApp(home: Scaffold(body: NotificationBell())),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('5'), findsOneWidget);
      expect(find.byTooltip('Notifications, 5 unread'), findsOneWidget);
      counter.dispose();
    });
  });
}
