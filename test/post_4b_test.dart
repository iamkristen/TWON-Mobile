import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:twon_mobile/core/api.dart';
import 'package:twon_mobile/core/legacy_media_cache.dart';
import 'package:twon_mobile/core/models.dart';
import 'package:twon_mobile/core/protected_media.dart';
import 'package:twon_mobile/core/token_store.dart';
import 'package:twon_mobile/shared/protected_image.dart';
import 'package:twon_mobile/shared/widgets.dart';

/// POST-4B (Mobile): private post media are memory-only and per account (F1),
/// and expired links are renewed once through the post, never looped (F6).
/// Synthetic accounts, links and bytes only.

const userA = 'aaaaaaaaaaaaaaaaaaaaaaaa';
const userB = 'bbbbbbbbbbbbbbbbbbbbbbbb';
const owner = 'cccccccccccccccccccccccc';
const ref1 =
    '/api/v1/post-media/images/$owner/11111111-2222-4333-8444-555555555555.webp';
const ref2 =
    '/api/v1/post-media/images/$owner/66666666-7777-4888-9999-aaaaaaaaaaaa.webp';

/// A link as the server mints it (payload readable; the signature is not checked here).
String link({
  String ref = ref1,
  String? user = userA,
  String? sid = 's1',
  int e = 2000000000,
  String? grant,
}) {
  final payload = base64Url
      .encode(
        utf8.encode(
          jsonEncode({
            'r': ref,
            'u': user,
            'v': 0,
            's': sid,
            'e': e,
            'g': ?grant,
          }),
        ),
      )
      .replaceAll('=', '');
  return '/api/v1/post-media/open/$payload.c2lnbmF0dXJl/m.webp';
}

String abs(String l) => 'https://api.test$l';

final png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);

/// Fetches by URL: refused, unreachable, or bytes.
class Files {
  final fetched = <String>[];
  final refused = <String>{};
  bool offline = false;
  Future<Uint8List> call(String url) async {
    fetched.add(url);
    if (offline) throw const ProtectedMediaUnreachable();
    if (refused.contains(url)) throw const ProtectedMediaRefused(404);
    return Uint8List.fromList(png);
  }
}

class _Store implements SessionStore {
  Json? value;
  @override
  Future<Json?> read() async => value;
  @override
  Future<void> write(Json session) async => value = session;
  @override
  Future<void> clear() async => value = null;
}

class _Adapter implements HttpClientAdapter {
  _Adapter(this.respond);
  final Future<ResponseBody> Function(RequestOptions) respond;
  @override
  Future<ResponseBody> fetch(
    RequestOptions o,
    Stream<Uint8List>? s,
    Future<void>? c,
  ) => respond(o);
  @override
  void close({bool force = false}) {}
}

ResponseBody _ok(Object? data) => ResponseBody.fromString(
  jsonEncode({'success': true, 'data': data}),
  200,
  headers: {
    Headers.contentTypeHeader: ['application/json'],
  },
);

void main() {
  setUp(() {
    protectedMedia.useAccount(null);
    protectedMedia.purge();
  });

  group('links (read without the key; no access decision)', () {
    test(
      'file, viewer, sign-in and expiry; identity per viewer and sign-in',
      () {
        final l = readPrivateLink(abs(link(e: 1700000000)))!;
        expect(l.ref, ref1);
        expect(l.viewer, userA);
        expect(l.session, 's1');
        expect(
          l.expiresAt,
          DateTime.fromMillisecondsSinceEpoch(1700000000 * 1000, isUtc: true),
        );
        expect(l.staffGrant, isFalse);
        expect(
          readPrivateLink(link(e: 1))!.identity,
          l.identity,
          reason: 'renewed link: same file',
        );
        expect(readPrivateLink(link(user: userB))!.identity, isNot(l.identity));
        expect(readPrivateLink(link(sid: 's2'))!.identity, isNot(l.identity));
        expect(readPrivateLink(link(grant: 'grant:1'))!.staffGrant, isTrue);
      },
    );

    test('anything else is not a private link', () {
      for (final url in [
        'https://cdn.test/images/$owner/x_r.webp',
        '/api/v1/post-media/open/not-base64!/m.webp',
        '/api/v1/post-media/open/eyJyIjoieCJ9.c2ln/m.webp', // r is not a reference
        ref1, // a stored reference, not a link
        '',
      ]) {
        expect(readPrivateLink(url), isNull, reason: url);
      }
    });

    test('refusals versus everything else', () {
      for (final s in [401, 403, 404, 410]) {
        expect(classifyMediaFailure(s), isA<ProtectedMediaRefused>());
      }
      for (final s in [null, 429, 500, 503]) {
        expect(classifyMediaFailure(s), isA<ProtectedMediaUnreachable>());
      }
    });

    test('the image never prints its link', () {
      final l = abs(link());
      expect(
        ProtectedImage(l, 'id', 0, protectedMedia).toString(),
        isNot(contains('post-media')),
      );
    });
  });

  group('memory store (F1)', () {
    test(
      'one download per file and sign-in; a renewed link reuses it',
      () async {
        final files = Files();
        final store = ProtectedMediaStore(fetch: files.call)..useAccount(userA);
        final a = readPrivateLink(link())!;
        await Future.wait([
          store.load(abs(link()), a.identity),
          store.load(abs(link()), a.identity),
        ]);
        await store.load(abs(link(e: 2000000060)), a.identity);
        expect(files.fetched, hasLength(1));
        expect(store.holds(a.identity), isTrue);
      },
    );

    test('another account never reuses the bytes', () async {
      final files = Files();
      final store = ProtectedMediaStore(fetch: files.call)..useAccount(userA);
      await store.load(abs(link()), readPrivateLink(link())!.identity);
      store.useAccount(userB);
      expect(store.length, 0, reason: 'cleared on the account change');
      final b = readPrivateLink(link(user: userB, sid: 'sb'))!;
      await store.load(abs(link(user: userB, sid: 'sb')), b.identity);
      expect(files.fetched, hasLength(2));
    });

    test(
      'sign-out clears; the same account (profile refresh) does not',
      () async {
        final store = ProtectedMediaStore(fetch: Files().call)
          ..useAccount(userA);
        await store.load(abs(link()), 'k');
        store.useAccount(userA);
        expect(store.length, 1);
        final epoch = store.epoch;
        store.useAccount(null);
        expect(store.length, 0);
        expect(store.epoch, greaterThan(epoch));
      },
    );

    test(
      'a download finishing after sign-out is discarded, not kept',
      () async {
        final gate = Completer<Uint8List>();
        final store = ProtectedMediaStore(fetch: (_) => gate.future)
          ..useAccount(userA);
        final pending = store.load(abs(link()), 'k');
        store.useAccount(null);
        gate.complete(Uint8List.fromList(png));
        await expectLater(pending, throwsA(isA<ProtectedMediaDiscarded>()));
        expect(store.length, 0);
      },
    );

    test(
      'bounded: entries, bytes, oversized files; memory pressure trims',
      () async {
        final store = ProtectedMediaStore(
          fetch: (url) async => Uint8List(url.endsWith('big') ? 50 : 10),
          maxEntries: 3,
          maxBytes: 25,
          maxEntryBytes: 40,
        );
        for (final k in ['1', '2', '3']) {
          await store.load(k, k);
        }
        expect(store.length, 2, reason: '30 bytes > 25: the oldest goes');
        expect(store.holds('1'), isFalse);
        await store.load('x-big', 'big');
        expect(store.holds('big'), isFalse, reason: 'shown once, not kept');
        expect(store.totalBytes, lessThanOrEqualTo(25));
        store.trim();
        expect(store.length, 0);
      },
    );

    test('the user\'s own access-ending actions', () {
      expect(endsMediaAccess('DELETE', 'clans/abc/leave'), isTrue);
      expect(endsMediaAccess('POST', 'users/me/blocked-users'), isTrue);
      expect(endsMediaAccess('POST', 'users/me/delete-request'), isTrue);
      expect(endsMediaAccess('POST', 'posts/abc/like'), isFalse);
      expect(
        endsMediaAccess('DELETE', 'users/me/blocked-users/x'),
        isFalse,
        reason: 'unblocking grants, never ends',
      );
      expect(endsMediaAccess('GET', 'clans/abc/leave'), isFalse);
    });
  });

  group('session lifecycle in the repository (F1)', () {
    late _Store store;
    late DioRepository api;
    final requests = <String>[];
    setUp(() {
      store = _Store();
      requests.clear();
      api = DioRepository(
        baseUrl: 'https://api.test/api/v1',
        store: store,
        client: Dio(BaseOptions(baseUrl: 'https://api.test/api/v1/'))
          ..httpClientAdapter = _Adapter((o) async {
            requests.add('${o.method} ${o.path}');
            return _ok({'ok': true});
          }),
      );
    });

    Future<void> hold() => protectedMedia.load('u', 'held');

    test(
      'signing in as another account clears; a token refresh does not',
      () async {
        protectedMedia.fetcher = Files().call;
        await api.saveSession({
          'accessToken': 't1',
          'user': {'_id': userA},
        });
        await hold();
        await api.saveSession({
          'accessToken': 't2',
          'user': {'_id': userA},
        });
        expect(
          protectedMedia.length,
          1,
          reason: 'same account, refreshed token',
        );
        await api.saveSession({
          'accessToken': 't3',
          'user': {'_id': userB},
        });
        expect(protectedMedia.length, 0);
        expect(protectedMedia.account, userB);
      },
    );

    test('sign-out and session expiry clear', () async {
      protectedMedia.fetcher = Files().call;
      await api.saveSession({
        'accessToken': 't1',
        'user': {'_id': userA},
      });
      await hold();
      await api.clearSession();
      expect(protectedMedia.length, 0);
      expect(protectedMedia.account, isNull);
    });

    test(
      'restoring a stored session scopes the store to that account',
      () async {
        store.value = {
          'accessToken': 't1',
          'user': {'_id': userA},
        };
        await api.restore();
        expect(protectedMedia.account, userA);
      },
    );

    test('leaving a clan clears; liking does not', () async {
      protectedMedia.fetcher = Files().call;
      await api.saveSession({
        'accessToken': 't1',
        'user': {'_id': userA},
      });
      await hold();
      await api.request('posts/p1/like', method: 'POST');
      expect(protectedMedia.length, 1);
      await api.request('clans/c1/leave', method: 'DELETE');
      expect(protectedMedia.length, 0);
      await hold();
      await api.request(
        'users/me/blocked-users',
        method: 'POST',
        body: {'userId': userB},
      );
      expect(protectedMedia.length, 0);
    });
  });

  group('renewal through the post (F6)', () {
    late ProtectedMediaStore store;
    late List<String> reads;
    late Object? Function(String path) server;
    late DateTime now;
    ProtectedLinkRefresher refresher() => ProtectedLinkRefresher(
      (path) async {
        reads.add(path);
        final out = server(path);
        if (out is Exception) throw out;
        return out;
      },
      store,
      origin: 'https://api.test/api/v1',
      clock: () => now,
    );
    setUp(() {
      store = ProtectedMediaStore(fetch: Files().call)..useAccount(userA);
      reads = [];
      now = DateTime(2026, 12, 3, 12);
    });
    final old = readPrivateLink(link(e: 1))!;

    test(
      'a new link to the same file, for this account; one read per post',
      () async {
        server = (_) => {
          '_id': 'p1',
          'media': [link(e: 3), link(ref: ref2, e: 3)],
        };
        final r = refresher();
        final both = await Future.wait([
          r.renew(const ProtectedMediaSource.post('p1'), old),
          r.renew(
            const ProtectedMediaSource.post('p1'),
            readPrivateLink(link(ref: ref2, e: 1))!,
          ),
        ]);
        expect(both, [abs(link(e: 3)), abs(link(ref: ref2, e: 3))]);
        expect(reads, ['posts/p1']);
        now = now.add(const Duration(seconds: 25));
        await r.renew(const ProtectedMediaSource.post('p1'), old);
        expect(
          reads,
          hasLength(2),
          reason: 'after the reuse window, read again',
        );
      },
    );

    test('comments are read from the comments route', () async {
      server = (_) => [
        {'_id': 'c1', 'attachmentUrl': link(e: 3)},
      ];
      expect(
        await refresher().renew(const ProtectedMediaSource.comments('p1'), old),
        abs(link(e: 3)),
      );
      expect(reads, ['posts/p1/comments']);
    });

    test(
      'access ended: post gone or refused, file removed, comment removed',
      () async {
        for (final response in <Object?>[
          const AppFailure('gone', status: 404),
          const AppFailure('no', status: 403),
          {'_id': 'p1', 'media': <String>[]},
          {
            '_id': 'p1',
            'media': ['https://cdn.test/images/x.webp'],
          },
        ]) {
          server = (_) => response;
          expect(
            await refresher().renew(const ProtectedMediaSource.post('p1'), old),
            isNull,
            reason: '$response',
          );
        }
      },
    );

    test('a link minted for another account is never used', () async {
      server = (_) => {
        'media': [link(user: userB, e: 3)],
      };
      expect(
        await refresher().renew(const ProtectedMediaSource.post('p1'), old),
        isNull,
      );
      server = (_) => {
        'media': [link(e: 3, grant: 'grant:x')],
      };
      expect(
        await refresher().renew(const ProtectedMediaSource.post('p1'), old),
        isNull,
      );
    });

    test('an account switch during the read discards its answer', () async {
      final gate = Completer<Object?>();
      final r = ProtectedLinkRefresher((_) => gate.future, store);
      final pending = r.renew(const ProtectedMediaSource.post('p1'), old);
      store.useAccount(userB);
      gate.complete({
        'media': [link(e: 3)],
      });
      expect(await pending, isNull);
    });

    test('staff case links are never renewed through member reads', () async {
      server = (_) => fail('no read');
      expect(
        await refresher().renew(
          const ProtectedMediaSource.post('p1'),
          readPrivateLink(link(grant: 'grant:1'))!,
        ),
        isNull,
      );
      expect(reads, isEmpty);
    });

    test('offline: reported as unreachable, and not reused', () async {
      server = (_) => const AppFailure('offline');
      final r = refresher();
      await expectLater(
        r.renew(const ProtectedMediaSource.post('p1'), old),
        throwsA(isA<ProtectedMediaUnreachable>()),
      );
      server = (_) => {
        'media': [link(e: 3)],
      };
      expect(
        await r.renew(const ProtectedMediaSource.post('p1'), old),
        abs(link(e: 3)),
      );
      expect(reads, hasLength(2));
    });
  });

  group('private image widget', () {
    late Files files;
    late ProtectedMediaStore store;
    late List<String> reads;
    late Object? Function(String) server;
    setUp(() {
      files = Files();
      store = ProtectedMediaStore(fetch: files.call)..useAccount(userA);
      reads = [];
      server = (_) => const AppFailure('gone', status: 404);
    });

    Future<void> pump(
      WidgetTester tester,
      String url, {
      bool scoped = true,
      DateTime Function()? clock,
      int? cacheWidth,
      Key? key,
    }) async {
      final refresher = ProtectedLinkRefresher(
        (path) async {
          reads.add(path);
          final out = server(path);
          if (out is Exception) throw out;
          return out;
        },
        store,
        origin: 'https://api.test/api/v1',
      );
      Widget image = ProtectedPostImage(
        url,
        key: key,
        height: 100,
        store: store,
        refresher: refresher,
        clock: clock ?? () => DateTime(2026, 12, 3),
        cacheWidth: cacheWidth,
      );
      if (scoped) {
        image = ProtectedMediaScope(
          source: const ProtectedMediaSource.post('p1'),
          child: image,
        );
      }
      await tester.pumpWidget(MaterialApp(home: Scaffold(body: image)));
      await settle(tester);
    }

    testWidgets('shown from memory', (tester) async {
      await pump(tester, abs(link()));
      expect(files.fetched, [abs(link())]);
      expect(find.byType(RawImage), findsOneWidget);
      expect(tester.widget<RawImage>(find.byType(RawImage)).image, isNotNull);
      expect(store.length, 1);
    });

    testWidgets(
      'link expires while the screen is open: renewed once, then shown',
      (tester) async {
        files.refused.add(abs(link(e: 1)));
        server = (_) => {
          'media': [link(e: 2000000000)],
        };
        await pump(tester, abs(link(e: 1)), clock: () => DateTime.utc(1970));
        expect(reads, ['posts/p1']);
        expect(files.fetched, [abs(link(e: 1)), abs(link())]);
        expect(tester.widget<RawImage>(find.byType(RawImage)).image, isNotNull);
      },
    );

    testWidgets(
      'a link already past its expiry is renewed before any download',
      (tester) async {
        server = (_) => {
          'media': [link(e: 2000000000)],
        };
        await pump(tester, abs(link(e: 1)), clock: () => DateTime.utc(2030));
        expect(reads, ['posts/p1']);
        expect(files.fetched, [
          abs(link()),
        ], reason: 'the dead link is never requested');
      },
    );

    testWidgets('access revoked: unavailable, and no further requests', (
      tester,
    ) async {
      files.refused.add(abs(link()));
      await pump(tester, abs(link()));
      expect(find.bySemanticsLabel('Image unavailable'), findsOneWidget);
      final counts = (reads.length, files.fetched.length);
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(seconds: 30));
        await settle(tester);
      }
      expect((reads.length, files.fetched.length), counts);
      expect(reads, hasLength(1));
    });

    testWidgets(
      'the renewed link refused too: unavailable after one renewal (no loop)',
      (tester) async {
        files.refused.addAll([abs(link()), abs(link(e: 2000000001))]);
        server = (_) => {
          'media': [link(e: 2000000001)],
        };
        await pump(tester, abs(link()));
        expect(find.bySemanticsLabel('Image unavailable'), findsOneWidget);
        expect(reads, hasLength(1));
        expect(files.fetched, hasLength(2));
      },
    );

    testWidgets(
      'outside a post (no scope): refused means unavailable, no reads',
      (tester) async {
        files.refused.add(abs(link()));
        await pump(tester, abs(link()), scoped: false);
        expect(find.bySemanticsLabel('Image unavailable'), findsOneWidget);
        expect(reads, isEmpty);
      },
    );

    testWidgets('offline: no renewal; a tap retries', (tester) async {
      files.offline = true;
      await pump(tester, abs(link()));
      expect(
        find.bySemanticsLabel('Image could not be loaded. Tap to retry.'),
        findsOneWidget,
      );
      expect(reads, isEmpty);
      files.offline = false;
      await tester.tap(find.byType(InkWell));
      await settle(tester);
      expect(tester.widget<RawImage>(find.byType(RawImage)).image, isNotNull);
      expect(files.fetched, hasLength(2));
    });

    testWidgets(
      'sign-out while shown: the image is dropped from memory and screen',
      (tester) async {
        await pump(tester, abs(link()));
        store.useAccount(null);
        await settle(tester);
        expect(find.bySemanticsLabel('Image unavailable'), findsOneWidget);
        expect(store.length, 0);
        expect(
          files.fetched,
          hasLength(1),
          reason: 'nothing downloaded for nobody',
        );
      },
    );

    testWidgets(
      'account A viewed it, then B signs in: B never sees A\'s copy',
      (tester) async {
        await pump(tester, abs(link()), key: const ValueKey('a'));
        store.useAccount(userB);
        await settle(tester);
        expect(find.bySemanticsLabel('Image unavailable'), findsOneWidget);
        // B's own screen gets B's own link: a new, separate download.
        await pump(
          tester,
          abs(link(user: userB, sid: 'sb')),
          key: const ValueKey('b'),
        );
        expect(files.fetched, [abs(link()), abs(link(user: userB, sid: 'sb'))]);
      },
    );

    testWidgets(
      'left the clan while shown: reloaded, refused, renewal refused, unavailable',
      (tester) async {
        await pump(tester, abs(link()));
        files.refused.add(abs(link())); // the server now refuses this viewer
        store.purge(); // what leaving a clan does
        await settle(tester);
        expect(find.bySemanticsLabel('Image unavailable'), findsOneWidget);
        expect(
          files.fetched,
          hasLength(2),
          reason: 'reopened, so the server re-checked',
        );
        expect(reads, ['posts/p1']);
      },
    );

    testWidgets('thumbnail and full image share one download', (tester) async {
      await pump(
        tester,
        abs(link()),
        cacheWidth: 64,
        key: const ValueKey('thumb'),
      );
      await pump(
        tester,
        abs(link()),
        cacheWidth: 1024,
        key: const ValueKey('full'),
      );
      expect(files.fetched, hasLength(1));
    });
  });

  group('where private links are shown', () {
    testWidgets(
      'BrandImage: private memory-only; public keeps the disk cache',
      (tester) async {
        protectedMedia.fetcher = (_) async =>
            throw const ProtectedMediaUnreachable();
        await tester.pumpWidget(
          MaterialApp(home: Scaffold(body: BrandImage(link()))),
        );
        expect(find.byType(ProtectedPostImage), findsOneWidget);
        expect(find.byType(CachedNetworkImage), findsNothing);
        await tester.pumpWidget(
          const MaterialApp(
            home: Scaffold(body: BrandImage('https://cdn.test/images/a.webp')),
          ),
        );
        expect(find.byType(CachedNetworkImage), findsOneWidget);
        expect(find.byType(ProtectedPostImage), findsNothing);
      },
    );

    testWidgets(
      'a private video whose access ended is not handed to the browser',
      (tester) async {
        final api = _Repo(
          (path) async => throw const AppFailure('gone', status: 404),
        );
        await tester.pumpWidget(
          RepositoryProvider<AppRepository>.value(
            value: api,
            child: MaterialApp(
              home: Scaffold(
                body: ProtectedMediaScope(
                  source: const ProtectedMediaSource.post('p1'),
                  child: BrandImage(link(e: 1).replaceAll('m.webp', 'm.mp4')),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.bySemanticsLabel('Play video'));
        await tester.pumpAndSettle();
        expect(api.reads, ['posts/p1']);
        // POST-4D: played in the app now; the same single renewal, then unavailable.
        expect(find.text('This video is unavailable.'), findsOneWidget);
      },
    );
  });

  group('cleanup of caches written by earlier builds', () {
    test(
      'deletes the image files and their index once; public images reload later',
      () async {
        SharedPreferences.setMockInitialValues({});
        final prefs = await SharedPreferences.getInstance();
        final root = await Directory.systemTemp.createTemp('post4b');
        final temp = Directory('${root.path}/tmp')..createSync();
        final support = Directory('${root.path}/support')..createSync();
        final cached = File('${temp.path}/libCachedImageData/abc.webp')
          ..createSync(recursive: true);
        final index = File('${support.path}/libCachedImageData.db')
          ..writeAsStringSync('https://api.test${link()}');
        final other = File('${support.path}/other.db')..createSync();
        expect(
          await cleanLegacyMediaCache(
            prefs,
            temporary: () async => temp,
            support: () async => support,
          ),
          isTrue,
        );
        expect(cached.existsSync(), isFalse);
        expect(
          Directory('${temp.path}/libCachedImageData').existsSync(),
          isFalse,
        );
        expect(
          index.existsSync(),
          isFalse,
          reason: 'signed links in the index go too',
        );
        expect(other.existsSync(), isTrue, reason: 'nothing else is touched');
        File(
          '${temp.path}/libCachedImageData/new.webp',
        ).createSync(recursive: true);
        expect(
          await cleanLegacyMediaCache(
            prefs,
            temporary: () async => temp,
            support: () async => support,
          ),
          isFalse,
        );
        expect(
          File('${temp.path}/libCachedImageData/new.webp').existsSync(),
          isTrue,
          reason: 'once per install',
        );
        root.deleteSync(recursive: true);
      },
    );

    test('a failure is retried on the next start', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      expect(
        await cleanLegacyMediaCache(
          prefs,
          temporary: () async => throw const FileSystemException('no'),
        ),
        isFalse,
      );
      final root = await Directory.systemTemp.createTemp('post4b');
      expect(
        await cleanLegacyMediaCache(
          prefs,
          temporary: () async => root,
          support: () async => root,
        ),
        isTrue,
      );
      root.deleteSync(recursive: true);
    });
  });
}

/// Real decoding needs real time.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
  }
}

class _Repo implements AppRepository {
  _Repo(this.respond);
  final Future<dynamic> Function(String path) respond;
  final reads = <String>[];
  @override
  Future<dynamic> request(
    String path, {
    String method = 'GET',
    Object? body,
    Json? query,
    bool authenticated = true,
    CancelToken? cancel,
  }) {
    reads.add(path);
    return respond(path);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
