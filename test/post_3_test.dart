import 'package:cached_network_image/cached_network_image.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:twon_mobile/core/token_store.dart';
import 'package:twon_mobile/features/auth/auth_cubit.dart';
import 'package:twon_mobile/core/api.dart';
import 'package:twon_mobile/core/env_config.dart';
import 'package:twon_mobile/core/models.dart';
import 'package:twon_mobile/core/post_media.dart';
import 'package:twon_mobile/features/feed/feed_pages.dart';
import 'package:twon_mobile/shared/widgets.dart';
import 'package:twon_mobile/shared/protected_image.dart';
import 'package:twon_mobile/core/protected_media.dart';

/// POST-3 on Mobile: clan-only posts (offered for a clan's posts only, labelled)
/// and private post media, which arrive as short-lived API links opened from the
/// API origin. Synthetic data only.
class RecordingApi extends DioRepository {
  RecordingApi() : super(baseUrl: 'https://test.invalid/api/v1', store: SecureSessionStore());
  final bodies = <String, Object?>{};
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
    bodies['$method $path'] = body;
    return {'_id': 'p1'};
  }
}

const link = '/api/v1/post-media/open/eyJyIjoieCJ9.c2ln/m.webp';

Future<void> pumpEditor(WidgetTester tester, {String? clanId, Json? initial}) {
  SharedPreferences.setMockInitialValues({});
  final api = RecordingApi();
  return tester.pumpWidget(
    RepositoryProvider<AppRepository>.value(
      value: api,
      child: BlocProvider<AuthCubit>(
        create: (_) => AuthCubit(api),
        child: MaterialApp(home: Scaffold(body: PostEditor(clanId: clanId, initial: initial))),
      ),
    ),
  );
}

void main() {
  group('private post media', () {
    test('links are opened from the API origin; anything else is unchanged', () {
      final origin = Uri.parse(AppConfig.apiUrl).origin;
      expect(isPrivatePostMediaLink(link), isTrue);
      expect(postMediaUrl(link), '$origin$link');
      expect(postMediaUrl('https://cdn.example/a.webp'), 'https://cdn.example/a.webp');
      expect(isPrivatePostMediaLink('/api/v1/post-media/images/x.webp'), isFalse);
    });

    testWidgets('an image shows the private link from the API origin', (tester) async {
      protectedMedia.fetcher = (_) async => throw const ProtectedMediaUnreachable();
      await tester.pumpWidget(const MaterialApp(home: Scaffold(body: BrandImage(link))));
      // POST-4B (F1): memory only, never the disk cache.
      expect(find.byType(CachedNetworkImage), findsNothing);
      final image = tester.widget<ProtectedPostImage>(find.byType(ProtectedPostImage));
      expect(image.url, '${Uri.parse(AppConfig.apiUrl).origin}$link');
    });

    testWidgets('a private video link is a play tile, not an image', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: BrandImage('/api/v1/post-media/open/eyJ9.c2ln/m.mp4'))),
      );
      expect(find.byType(CachedNetworkImage), findsNothing);
      expect(find.bySemanticsLabel('Play video'), findsOneWidget);
    });
  });

  group('private-first uploads (POST-3 A)', () {
    test('restricted or unknown audiences upload privately; public as before', () {
      expect(postUploadEndpoint('public'), 'media/upload');
      expect(postUploadEndpoint('clan'), 'media/upload?purpose=post');
      expect(postUploadEndpoint('private'), 'media/upload?purpose=post');
      expect(postUploadEndpoint(null), 'media/upload?purpose=post');
    });
    test('a private upload reference is told apart from links and public URLs', () {
      expect(isPrivatePostUpload('/api/v1/post-media/images/${'a' * 24}/x.webp'), isTrue);
      expect(isPrivatePostUpload(link), isFalse);
      expect(isPrivatePostUpload('https://cdn.example/images/a.webp'), isFalse);
    });
  });

  group('clan-only posts', () {
    test('labels', () {
      expect(postVisibilityLabel('clan'), 'Clan only');
      expect(postVisibilityLabel('private'), 'Private');
      expect(postVisibilityLabel('public'), 'Public');
      expect(postVisibilityLabel(null), 'Public');
    });

    testWidgets('offered for a clan post only (new, or editing a clan\'s own post)', (tester) async {
      Future<bool> offered() async {
        await tester.tap(find.byTooltip('Visibility: Public'));
        await tester.pumpAndSettle();
        final shown = find.text('Clan only').evaluate().isNotEmpty;
        await tester.tapAt(const Offset(5, 5));
        await tester.pumpAndSettle();
        return shown;
      }

      await pumpEditor(tester);
      expect(await offered(), isFalse);
      await pumpEditor(tester, clanId: 'clan1');
      expect(await offered(), isTrue);
      await pumpEditor(tester, initial: {'_id': 'p1', 'body': 'x', 'clanId': 'clan1', 'visibility': 'public'});
      expect(await offered(), isTrue);
      await pumpEditor(tester, initial: {'_id': 'p1', 'body': 'x', 'clanId': 'clan1', 'sharedPostId': 'p0', 'visibility': 'public'});
      expect(await offered(), isFalse);
    });
  });
}
