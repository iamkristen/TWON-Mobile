import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:twon_mobile/core/api.dart';
import 'package:twon_mobile/core/models.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:twon_mobile/core/theme.dart';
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
      ) {
    session = {
      'accessToken': 'synthetic',
      'user': {'_id': 'me'},
    };
  }
  final patches = <Json>[];
  @override
  Future<void> saveSession(Json value) async => session = value;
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
    'no in-app or messages switch; a change never sends the shared inApp value',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final api = PrefsApi();
      await tester.pumpWidget(
        RepositoryProvider<AppRepository>.value(
          value: api,
          child: MultiBlocProvider(
            providers: [
              BlocProvider(create: (_) => AuthCubit(api)),
              BlocProvider(create: (_) => ThemeCubit(prefs)),
            ],
            child: const MaterialApp(home: Scaffold(body: SettingsPage())),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('In-app notifications'), findsNothing);
      expect(find.text('In-app Alerts'), findsNothing);
      expect(find.text('Messages'), findsNothing);
      final push = find.widgetWithText(SwitchListTile, 'Push notifications');
      await tester.scrollUntilVisible(
        push,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(push);
      await tester.pumpAndSettle();
      expect(api.patches, hasLength(1));
      final notifications = asJson(
        asJson(api.patches.single['preferences'])['notifications'],
      );
      expect(notifications.keys, ['push']);
      expect(notifications['push'], isFalse);
    },
  );
}
