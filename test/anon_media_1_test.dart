import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:twon_mobile/core/api.dart';
import 'package:twon_mobile/core/models.dart';
import 'package:twon_mobile/core/post_media.dart';
import 'package:twon_mobile/core/protected_media.dart';
import 'package:twon_mobile/core/token_store.dart';
import 'package:twon_mobile/features/auth/auth_cubit.dart';
import 'package:twon_mobile/features/feed/feed_pages.dart';
import 'social_experience_test.dart' show Harness, samplePost;

/// ANON-MEDIA-1 (Mobile): an anonymous post's files are uploaded privately (a public
/// file URL names its uploader), and a link renewed in the opaque form matches the
/// file named in the older form (POST-4B memory reuse and renewal unchanged).
/// Synthetic accounts, files and links only.

const author = 'aaaaaaaaaaaaaaaaaaaaaaaa';
const viewer = 'bbbbbbbbbbbbbbbbbbbbbbbb';
const fileId = '11111111-2222-4333-8444-555555555555';
const older =
    '/api/v1/post-media/images/$author/$fileId.webp'; // names the uploader
const opaque = '/api/v1/post-media/v2/images/$fileId.webp';

String link(String r, {String? user = viewer, int e = 2000000000}) {
  final payload = base64Url
      .encode(
        utf8.encode(jsonEncode({'r': r, 'u': user, 'v': 0, 's': 's1', 'e': e})),
      )
      .replaceAll('=', '');
  return '/api/v1/post-media/open/$payload.c2ln/m.webp';
}

class _Picker extends ImagePickerPlatform {
  _Picker(this.path);
  final String path;
  @override
  Future<List<XFile>> getMultiImageWithOptions({
    MultiImagePickerOptions options = const MultiImagePickerOptions(),
  }) async => [XFile(path)];
}

class _Api extends DioRepository {
  _Api()
    : super(
        baseUrl: 'https://test.invalid/api/v1',
        store: SecureSessionStore(),
      );
  final endpoints = <String>[];
  final bodies = <Object?>[];
  @override
  Future<Json> upload(
    String path, {
    String? fileName,
    void Function(int, int)? progress,
    String endpoint = 'media/upload',
    CancelToken? cancel,
  }) async {
    endpoints.add(endpoint);
    return {
      'url': endpoint.contains('purpose=post')
          ? opaque
          : 'https://cdn.example/images/a.webp',
    };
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
  }) async {
    if (method == 'POST') bodies.add(body);
    return {'_id': 'p1'};
  }
}

void main() {
  // Real files are made outside the widget tests' fake time.
  late Directory dir;
  late File photo;
  setUpAll(() {
    dir = Directory.systemTemp.createTempSync('anon1');
    photo = File('${dir.path}/a.png')..writeAsBytesSync([1, 2, 3]);
  });
  tearDownAll(() => dir.deleteSync(recursive: true));

  group('upload endpoints', () {
    test(
      'an anonymous post uploads privately, whatever its audience; a signed public post as before',
      () {
        expect(
          postUploadEndpoint('public', anonymous: true),
          'media/upload?purpose=post',
        );
        expect(postUploadEndpoint('public'), 'media/upload');
        expect(postUploadEndpoint('public', anonymous: false), 'media/upload');
        expect(
          postUploadEndpoint('clan', anonymous: true),
          'media/upload?purpose=post',
        );
        expect(postUploadEndpoint(null), 'media/upload?purpose=post');
      },
    );

    testWidgets(
      'the composer in Incognito Mode sends its photos privately and posts the opaque reference',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        ImagePickerPlatform.instance = _Picker(photo.path);
        final api = _Api();
        await tester.pumpWidget(
          RepositoryProvider<AppRepository>.value(
            value: api,
            child: BlocProvider<AuthCubit>(
              create: (_) => AuthCubit(api),
              child: const MaterialApp(home: Scaffold(body: PostEditor())),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('Public Identity'));
        await tester.tap(find.text('Public Identity'));
        await tester.pumpAndSettle();
        expect(find.text('Incognito Mode'), findsOneWidget);
        await tester.ensureVisible(find.text('Add photos').last);
        await tester.tap(find.text('Add photos').last);
        // The preview of a private upload animates while it loads: bounded pumps, not settle.
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(api.endpoints, ['media/upload?purpose=post']);
        await tester.enterText(
          find.byType(TextField).first,
          'A question without my name.',
        );
        await tester.pump();
        await tester.ensureVisible(find.text('Share with the pack'));
        await tester.tap(find.text('Share with the pack'));
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        final sent = api.bodies.whereType<Map>().last;
        expect(sent['isAnonymous'], isTrue);
        expect(sent['media'], [opaque]);
        expect(jsonEncode(sent), isNot(contains('https://')));
      },
    );
  });

  group('comment pictures', () {
    test(
      'on an anonymous post: private; on a signed public post: as before; unknown audience: private',
      () {
        expect(
          const CommentsPane(
            'p',
            visibility: 'public',
            anonymous: true,
          ).pictureEndpoint,
          'media/upload?purpose=post',
        );
        expect(
          const CommentsPane('p', visibility: 'public').pictureEndpoint,
          'media/upload',
        );
        expect(
          const CommentsPane('p').pictureEndpoint,
          'media/upload?purpose=post',
        );
      },
    );

    testWidgets(
      'a post card opens its comments knowing the post is anonymous',
      (tester) async {
        final h = Harness(
          fixtures: {
            'posts': [
              {
                ...samplePost(0),
                'isAnonymous': true,
                'authorId': {
                  'id': '000000000000000000000000',
                  'fullName': 'Anonymous Wolf',
                  'handle': '',
                },
              },
            ],
            'posts/post-0/comments': [],
          },
        );
        await h.mount(tester);
        await tester.ensureVisible(
          find.byIcon(Icons.chat_bubble_outline_rounded).first,
        );
        await tester.tap(find.byIcon(Icons.chat_bubble_outline_rounded).first);
        await tester.pumpAndSettle();
        final pane = tester.widget<CommentsPane>(find.byType(CommentsPane));
        expect(pane.anonymous, isTrue);
        expect(pane.pictureEndpoint, 'media/upload?purpose=post');
      },
    );
  });

  group('renewal across reference forms (POST-4B unchanged)', () {
    setUp(() {
      protectedMedia.useAccount(null);
      protectedMedia.useAccount(viewer);
    });

    test(
      'the same file whichever form names it; memory identity stays per viewer and sign-in',
      () {
        final a = readPrivateLink(link(older))!;
        final b = readPrivateLink(link(opaque))!;
        expect(a.file, 'images/$fileId.webp');
        expect(b.file, a.file);
        expect(
          b.identity,
          a.identity,
          reason: 'a renewed link reuses the bytes already held',
        );
        expect(
          readPrivateLink(link(opaque, user: author))!.identity,
          isNot(a.identity),
        );
        expect(b.ref, opaque);
      },
    );

    test(
      'a link in the older form is renewed by one in the opaque form; another file or account is not accepted',
      () async {
        Object? answer;
        final r = ProtectedLinkRefresher(
          (_) async => answer,
          protectedMedia,
          origin: 'https://api.test/api/v1',
        );
        answer = {
          'media': [link(opaque, e: 2000000100)],
        };
        expect(
          await r.renew(
            const ProtectedMediaSource.post('p1'),
            readPrivateLink(link(older, e: 1))!,
          ),
          'https://api.test${link(opaque, e: 2000000100)}',
        );
        final r2 = ProtectedLinkRefresher((_) async => answer, protectedMedia);
        answer = {
          'media': [
            link(
              '/api/v1/post-media/v2/images/99999999-2222-4333-8444-555555555555.webp',
            ),
          ],
        };
        expect(
          await r2.renew(
            const ProtectedMediaSource.post('p2'),
            readPrivateLink(link(older, e: 1))!,
          ),
          isNull,
        );
        answer = {
          'media': [link(opaque, user: author)],
        };
        expect(
          await r2.renew(
            const ProtectedMediaSource.post('p3'),
            readPrivateLink(link(older, e: 1))!,
          ),
          isNull,
        );
      },
    );
  });
}
