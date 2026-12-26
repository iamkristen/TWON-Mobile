import 'package:flutter/material.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:twon_mobile/app.dart';
import 'package:twon_mobile/core/api.dart';
import 'package:twon_mobile/core/models.dart';
import 'api_session_test.dart' show MemoryStore, ApiAdapter, response;

/// Settings audit (live-verified against the Backend):
/// * A wrong password on a signed-in form (2FA setup/enable/disable) is a 401
///   with `INVALID_PASSWORD`. It is the user's answer, not an expired session:
///   no token refresh and no second password attempt.
/// * A pending deletion blocks sign-in (`ACCOUNT_DELETION_PENDING`); as on the
///   web, the user can cancel it from the sign-in screen.
void main() {
  Future<DioRepository> signedIn(
    List<String> calls,
    ResponseBody Function(RequestOptions) respond,
  ) async {
    final api = DioRepository(
      baseUrl: 'https://test.invalid/api/v1',
      store: MemoryStore(),
    );
    api.dio.httpClientAdapter = ApiAdapter((r) async {
      calls.add(r.path);
      if (r.path == 'auth/refresh') {
        return response(200, {
          'success': true,
          'data': {'accessToken': 'new', 'refreshToken': 'new-refresh'},
        });
      }
      return respond(r);
    });
    await api.saveSession({
      'accessToken': 'old',
      'refreshToken': 'old-refresh',
      'user': {'id': 'member'},
    });
    return api;
  }

  test('a wrong password is answered once: no refresh, no retry', () async {
    final calls = <String>[];
    final api = await signedIn(
      calls,
      (_) => response(401, {
        'success': false,
        'error': {'code': 'INVALID_PASSWORD', 'message': 'Invalid password'},
      }),
    );
    await expectLater(
      api.request(
        'auth/2fa/setup',
        method: 'POST',
        body: {'currentPassword': 'wrong'},
      ),
      throwsA(
        isA<AppFailure>()
            .having((f) => f.code, 'code', 'INVALID_PASSWORD')
            .having((f) => f.message, 'message', 'Invalid password'),
      ),
    );
    expect(calls, ['auth/2fa/setup']);
    expect(api.session?['accessToken'], 'old');
  });

  test('an expired session still refreshes once and retries', () async {
    final calls = <String>[];
    final api = await signedIn(
      calls,
      (r) => r.headers['Authorization'] == 'Bearer old'
          ? response(401, {
              'success': false,
              'error': {'code': 'UNAUTHORIZED', 'message': 'Token expired'},
            })
          : response(200, {
              'success': true,
              'data': {'enabled': false},
            }),
    );
    expect(await api.request('auth/2fa/status'), {'enabled': false});
    expect(calls, ['auth/2fa/status', 'auth/refresh', 'auth/2fa/status']);
  });

  testWidgets('a pending deletion can be cancelled from sign-in', (t) async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final api = DioRepository(
      baseUrl: 'https://test.invalid/api/v1',
      store: MemoryStore(),
    );
    final bodies = <String, Object?>{};
    api.dio.httpClientAdapter = ApiAdapter((r) async {
      bodies[r.path] = r.data;
      if (r.path == 'auth/login') {
        return response(400, {
          'success': false,
          'error': {
            'code': 'ACCOUNT_DELETION_PENDING',
            'message':
                'Account deletion is scheduled. Cancel the request to continue signing in.',
          },
        });
      }
      if (r.path == 'auth/cancel-deletion') {
        return response(200, {
          'success': true,
          'data': {'message': 'Account deletion canceled. You can sign in now.'},
        });
      }
      return response(404, {'success': false, 'error': {'message': 'none'}});
    });
    await t.pumpWidget(TwonApp(api: api, preferences: preferences));
    await t.pumpAndSettle();
    final fields = find.byType(TextFormField);
    await t.enterText(fields.at(0), 'member@example.com');
    await t.enterText(fields.at(1), 'synthetic-pass');
    await t.ensureVisible(find.text('Sign in'));
    await t.tap(find.text('Sign in'));
    await t.pumpAndSettle();
    expect(find.textContaining('Account deletion is scheduled'), findsOneWidget);
    await t.ensureVisible(find.text('Cancel deletion request'));
    await t.tap(find.widgetWithText(OutlinedButton, 'Cancel deletion request'));
    await t.pumpAndSettle();
    // The existing cancel screen, with the email already filled in.
    expect(find.text('Verify your credentials to cancel the pending request.'), findsOneWidget);
    expect(find.widgetWithText(TextFormField, 'member@example.com'), findsOneWidget);
    await t.enterText(find.byType(TextFormField).at(1), 'synthetic-pass');
    await t.ensureVisible(find.text('Continue'));
    await t.tap(find.text('Continue'));
    await t.pumpAndSettle();
    expect(bodies['auth/cancel-deletion'], {
      'email': 'member@example.com',
      'password': 'synthetic-pass',
    });
    expect(find.text('Account deletion canceled. You can sign in now.'), findsOneWidget);
    expect(find.text('Welcome back to the pack.'), findsOneWidget);
    // The refused sign-in no longer applies once the request is cancelled.
    expect(find.textContaining('Account deletion is scheduled'), findsNothing);
    expect(find.widgetWithText(OutlinedButton, 'Cancel deletion request'), findsNothing);
  });
}
