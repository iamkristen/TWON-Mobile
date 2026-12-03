import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:twon_mobile/core/api.dart';
import 'package:twon_mobile/core/models.dart';
import 'package:twon_mobile/core/server_notices.dart';
import 'package:twon_mobile/core/token_store.dart';

/// POST-4A (Mobile): when the API says mention notifications were limited by the
/// hourly budget (`meta.mentionNotice`), the author gets one clear, non-identifying
/// message (this app's copy, never server text), not repeated within a minute;
/// unknown or absent meta changes nothing (older APIs), and the data is unchanged.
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
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => respond(options);
  @override
  void close({bool force = false}) {}
}

ResponseBody _json(int status, Json body) => ResponseBody.fromString(
  jsonEncode(body),
  status,
  headers: {
    Headers.contentTypeHeader: ['application/json'],
  },
);

const _limited = {
  'mentionNotice': {
    'code': 'MENTION_NOTIFICATIONS_LIMITED',
    'message': 'server text',
  },
};

void main() {
  test('only the known code maps to this app\'s copy', () {
    expect(ServerNotices.codeFrom(_limited), 'MENTION_NOTIFICATIONS_LIMITED');
    for (final meta in <Object?>[
      null,
      {},
      {'nextCursor': 'x'},
      {
        'mentionNotice': {'code': 'OTHER'},
      },
      {'mentionNotice': 'x'},
      'x',
    ]) {
      expect(ServerNotices.codeFrom(meta), isNull);
    }
    expect(
      ServerNotices.copy['MENTION_NOTIFICATIONS_LIMITED'],
      isNot(contains('server text')),
    );
  });

  test('one message, not repeated within a minute', () async {
    var now = DateTime(2026, 12, 3, 12);
    final notices = ServerNotices(clock: () => now);
    final seen = <String>[];
    final sub = notices.messages.listen(seen.add);
    notices.report(_limited);
    notices.report(_limited);
    now = now.add(const Duration(seconds: 30));
    notices.report(_limited);
    await Future<void>.delayed(Duration.zero);
    expect(seen, hasLength(1));
    expect(seen.single, contains('may not be notified'));
    now = now.add(const Duration(seconds: 31));
    notices.report(_limited);
    notices.report({'nextCursor': null});
    await Future<void>.delayed(Duration.zero);
    expect(seen, hasLength(2));
    await sub.cancel();
    await notices.close();
  });

  test(
    'a write with the notice still returns its data; reads and plain writes raise nothing',
    () async {
      final api = DioRepository(
        baseUrl: 'https://test.invalid/api/v1',
        store: _Store(),
      );
      api.dio.httpClientAdapter = _Adapter(
        (r) async => r.method == 'POST' && r.path == 'posts'
            ? _json(201, {
                'success': true,
                'data': {'_id': 'p1'},
                'meta': _limited,
              })
            : r.method == 'GET'
            ? _json(200, {
                'success': true,
                'data': {'_id': 'p1'},
                'meta': _limited,
              })
            : _json(200, {
                'success': true,
                'data': {'_id': 'p2'},
              }),
      );
      final seen = <String>[];
      final sub = serverNotices.messages.listen(seen.add);
      expect(await api.request('posts/p1'), {
        '_id': 'p1',
      }); // a GET never raises it
      await Future<void>.delayed(Duration.zero);
      expect(seen, isEmpty);
      expect(
        await api.request('posts/p2', method: 'PATCH', body: {'body': 'x'}),
        {'_id': 'p2'},
      );
      await Future<void>.delayed(Duration.zero);
      expect(seen, isEmpty);
      expect(await api.request('posts', method: 'POST', body: {'body': '@a'}), {
        '_id': 'p1',
      });
      await Future<void>.delayed(Duration.zero);
      expect(seen, hasLength(1));
      await sub.cancel();
      api.dio.close();
      await api.expired.close();
      await api.tokensChanged.close();
    },
  );
}
