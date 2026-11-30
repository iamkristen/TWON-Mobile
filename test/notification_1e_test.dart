import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:twon_mobile/core/api.dart';
import 'package:twon_mobile/core/models.dart';
import 'package:twon_mobile/core/token_store.dart';
import 'package:twon_mobile/features/auth/auth_cubit.dart';
import 'package:twon_mobile/features/account/settings_pages.dart';

/// D-N5 (N1-E): Mobile no longer shows the misleading "In-app notifications"
/// switch. The shared `inApp` preference (WebApp pop-up alerts) is neither shown
/// nor sent from Mobile, so saving other preferences never changes it.
class PrefsApi extends DioRepository {
  PrefsApi()
    : super(
        baseUrl: 'https://test.invalid/api/v1',
        store: SecureSessionStore(),
      );
  final patches = <Json>[];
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
    if (method == 'PATCH') {
      patches.add(asJson(body));
      return {};
    }
    return {
      '_id': 'me',
      'preferences': {
        'notifications': {
          'inApp': false, // switched off on the web
          'mentions': true,
          'messages': true,
          'push': true,
          'pushPreview': 'generic',
        },
        'privacy': {},
        'ranking': {'public': false},
      },
    };
  }
}

void main() {
  testWidgets(
    'no in-app switch; saving keeps the shared inApp value untouched',
    (tester) async {
      final api = PrefsApi();
      await tester.pumpWidget(
        RepositoryProvider<AppRepository>.value(
          value: api,
          child: BlocProvider(
            create: (_) => AuthCubit(api),
            child: const MaterialApp(home: Scaffold(body: PreferencesPage())),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Notifications & privacy'), findsOneWidget);
      expect(find.text('In-app notifications'), findsNothing);
      expect(
        find.text('Mentions'),
        findsOneWidget,
      ); // the other controls are unchanged
      expect(find.text('Push notifications for messages'), findsOneWidget);
      final save = find.widgetWithText(FilledButton, 'Save');
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(api.patches, hasLength(1));
      final notifications = asJson(
        asJson(api.patches.single['preferences'])['notifications'],
      );
      expect(notifications.containsKey('inApp'), isFalse);
      expect(notifications['mentions'], isTrue);
      expect(notifications['pushPreview'], 'generic');
    },
  );
}
