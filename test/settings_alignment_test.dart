import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:twon_mobile/core/api.dart';
import 'package:twon_mobile/core/device_time_zone.dart';
import 'package:twon_mobile/core/models.dart';
import 'package:twon_mobile/core/theme.dart';
import 'package:twon_mobile/core/token_store.dart';
import 'package:twon_mobile/features/account/settings_pages.dart';
import 'package:twon_mobile/features/auth/auth_cubit.dart';

/// Settings aligned with the WebApp: its sections and names, instant saves to
/// the shared `users/me` preferences, and the moderation decisions entry only
/// when there are decisions (as on the web).
class SettingsApi extends DioRepository {
  SettingsApi({this.decisions = const [], this.blocked = const []})
    : super(
        baseUrl: 'https://test.invalid/api/v1',
        store: SecureSessionStore(),
      ) {
    session = {'accessToken': 'synthetic', 'user': user};
  }
  final List<Json> decisions, blocked;
  final calls = <(String, String, Object?)>[];
  Json user = {
    '_id': 'me',
    'email': 'explorer@demo.twon.test',
    'isIdentityVerified': false,
    'twoFactorEnabled': true,
    'blockedUserIds': ['b1', 'b2'],
    'preferences': {
      'notifications': {
        'inApp': false,
        'mentions': true,
        'messages': false,
        'push': true,
        'pushPreview': 'generic',
        'quietHours': null,
      },
      'privacy': {
        'showLocation': true,
        'whoCanMessage': 'everyone',
        'showOnline': 'nobody',
        'showTyping': false,
      },
      'ranking': {'public': false},
    },
  };

  @override
  Future<void> saveSession(Json value) async => session = value;

  @override
  Future<ApiPage> page(
    String path, {
    Json? query,
    CancelToken? cancel,
    bool cached = false,
  }) async {
    calls.add(('GET', path, null));
    return ApiPage.fromEnvelope(asJson(await request(path)));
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
    calls.add((method, path, body));
    if (path == 'users/me' && method == 'PATCH') {
      // As the server: each preference key is set on its own.
      final prefs = asJson(user['preferences']);
      asJson(asJson(body)['preferences']).forEach((group, values) {
        prefs[group] = {...asJson(prefs[group]), ...asJson(values)};
      });
      user = {...user, 'preferences': prefs};
      return user;
    }
    if (path == 'users/me') return user;
    if (path == 'moderation/mine') return decisions;
    if (path == 'users/me/blocked-users' && method == 'GET') {
      return {
        'success': true,
        'data': blocked,
        'meta': {'total': blocked.length, 'nextCursor': null},
      };
    }
    return {};
  }
}

Future<GoRouter> mount(
  WidgetTester t,
  SettingsApi api, {
  Size physical = const Size(1080, 2400),
  double textScale = 1,
  Brightness brightness = Brightness.light,
}) async {
  // A phone-sized screen (393 x 873 logical pixels by default).
  t.view.physicalSize = physical;
  t.view.devicePixelRatio = 2.75;
  t.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(t.view.reset);
  addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
  SharedPreferences.setMockInitialValues({'theme': 'dark'});
  final prefs = await SharedPreferences.getInstance();
  final router = GoRouter(
    initialLocation: '/settings',
    routes: [
      GoRoute(path: '/settings', builder: (_, _) => const SettingsPage()),
      GoRoute(
        path: '/settings/security',
        builder: (_, _) => const SecurityPage(),
      ),
      GoRoute(
        path: '/settings/blocked',
        builder: (_, _) => const BlockedAccountsPage(),
      ),
      for (final p in const [
        '/profile/edit',
        '/verification',
        '/settings/moderation',
        '/settings/password',
        '/settings/2fa',
        '/settings/sessions',
        '/settings/deletion',
        '/support',
      ])
        GoRoute(
          path: p,
          builder: (_, _) => Scaffold(body: Text('route $p')),
        ),
    ],
  );
  await t.pumpWidget(
    RepositoryProvider<AppRepository>.value(
      value: api,
      child: MultiBlocProvider(
        providers: [
          BlocProvider(create: (_) => ThemeCubit(prefs)),
          BlocProvider(create: (_) => AuthCubit(api)),
        ],
        child: MaterialApp.router(
          theme: twonTheme(brightness),
          routerConfig: router,
          builder: (_, child) => Scaffold(body: child),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  return router;
}

Future<void> reveal(WidgetTester t, Finder f) async {
  await t.scrollUntilVisible(f, 200, scrollable: find.byType(Scrollable).first);
  await t.pumpAndSettle();
}

/// The platform lookup, restored after a test replaces it.
final deviceZoneDefault = DeviceTimeZone.lookup;

void main() {
  testWidgets('sections and names follow the WebApp, in its order', (t) async {
    final api = SettingsApi();
    await mount(t, api);
    // Fresh values from the server when Settings opens (other devices).
    expect(api.calls.where((c) => c.$2 == 'users/me'), isNotEmpty);
    final scroll = find.byType(Scrollable).first;
    final order = [
      'Account',
      'Appearance',
      'Notifications',
      'Messages & privacy',
      'Privacy',
      'Help',
      'Danger zone',
    ];
    var last = -1e9;
    for (final title in order) {
      await reveal(t, find.text(title));
      final at =
          t.getTopLeft(find.text(title)).dy +
          t.state<ScrollableState>(scroll).position.pixels;
      expect(at, greaterThan(last), reason: title);
      last = at;
    }
    await t.drag(scroll, const Offset(0, 5000));
    await t.pumpAndSettle();
    for (final row in [
      'Edit profile',
      'Email',
      'Security',
      'Identity verification',
      'Light',
      'Mentions',
      'Push notifications',
      'Notification preview',
      'Quiet hours',
      'Online status',
      'Typing indicator',
      'Show location',
      'Who can message me',
      'Show on leaderboards',
      'Blocked accounts',
      'Help & support',
      'Sign out',
      'Request account deletion',
    ]) {
      await reveal(t, find.text(row));
      expect(find.text(row), findsOneWidget, reason: row);
    }
    // Web-only pop-up preferences are neither shown nor duplicated here.
    expect(find.text('In-app Alerts'), findsNothing);
    expect(find.text('Messages'), findsNothing);
    expect(find.text('Notifications & privacy'), findsNothing);
    expect(find.text('Chat moderation decisions'), findsNothing);
  });

  testWidgets('the overview is minimal: status values, no descriptions', (
    t,
  ) async {
    final handle = t.ensureSemantics();
    final api = SettingsApi();
    await mount(t, api);
    for (final text in [
      'Update your name, bio, avatar and cover image',
      'Password, two-factor authentication, login activity',
      'Verify your identity with a government document',
      'Receive notifications when someone mentions you',
      'Theme on this device',
      'Message notifications and privacy',
    ]) {
      expect(find.text(text), findsNothing, reason: text);
    }
    // Essential values stay: the email and a verification status.
    expect(find.text('explorer@demo.twon.test'), findsOneWidget);
    expect(find.text('Not verified'), findsOneWidget);
    // The theme selector keeps its spoken name.
    expect(find.bySemanticsLabel('Theme on this device'), findsOneWidget);
    // Rows keep a 48 dp target.
    for (final row in ['Edit profile', 'Security', 'Mentions']) {
      final tile = find.ancestor(
        of: find.text(row),
        matching: find.byType(ListTile),
      );
      expect(t.getSize(tile.first).height, greaterThanOrEqualTo(48));
    }
    // Short values sit at the end of the row on a normal phone.
    await reveal(t, find.text('Who can message me'));
    expect(find.text('Everyone'), findsOneWidget);
    handle.dispose();
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'fits 320 dp at 2x text in ${brightness.name} theme, nothing clipped',
      (t) async {
        final api = SettingsApi();
        // 320 x 700 logical pixels.
        await mount(
          t,
          api,
          physical: const Size(880, 1925),
          textScale: 2,
          brightness: brightness,
        );
        // Values move under their titles instead of squeezing them.
        await reveal(t, find.text('Who can message me'));
        final title = t.getRect(find.text('Who can message me'));
        final value = t.getRect(find.text('Everyone'));
        expect(value.top, greaterThanOrEqualTo(title.bottom - 1));
        // Scrolling the whole page lays out every row: an overflow would fail.
        await reveal(t, find.text('Request account deletion'));
        expect(t.takeException(), isNull);
      },
    );
  }

  testWidgets('a switch saves just its own key and keeps web-only values', (
    t,
  ) async {
    final api = SettingsApi();
    await mount(t, api);
    await reveal(t, find.text('Mentions'));
    await t.tap(find.widgetWithText(SwitchListTile, 'Mentions'));
    await t.pumpAndSettle();
    final patch = api.calls.lastWhere((c) => c.$1 == 'PATCH').$3;
    expect(patch, {
      'preferences': {
        'notifications': {'mentions': false},
      },
    });
    expect(find.text('Settings saved.'), findsOneWidget); // snackbar
    final n = asJson(asJson(api.user['preferences'])['notifications']);
    expect(n['inApp'], isFalse); // untouched
    expect(n['messages'], isFalse); // untouched
    final tile = t.widget<SwitchListTile>(
      find.widgetWithText(SwitchListTile, 'Mentions'),
    );
    expect(tile.value, isFalse);
  });

  testWidgets('a choice opens a sheet and saves the picked value', (t) async {
    final api = SettingsApi();
    await mount(t, api);
    await reveal(t, find.text('Who can message me'));
    await t.tap(find.text('Who can message me'));
    await t.pumpAndSettle();
    await t.tap(find.text('Nobody new'));
    await t.pumpAndSettle();
    expect(api.calls.lastWhere((c) => c.$1 == 'PATCH').$3, {
      'preferences': {
        'privacy': {'whoCanMessage': 'nobody'},
      },
    });
    expect(find.textContaining('Nobody new'), findsOneWidget);
  });

  testWidgets('quiet hours send a complete, valid schedule', (t) async {
    // Nothing saved yet: the device's time zone is the starting zone.
    DeviceTimeZone.lookup = () async => 'Asia/Kathmandu';
    addTearDown(() => DeviceTimeZone.lookup = deviceZoneDefault);
    final api = SettingsApi();
    await mount(t, api);
    await reveal(t, find.text('Quiet hours'));
    await t.tap(find.widgetWithText(SwitchListTile, 'Quiet hours'));
    await t.pumpAndSettle();
    expect(api.calls.lastWhere((c) => c.$1 == 'PATCH').$3, {
      'preferences': {
        'notifications': {
          'quietHours': {
            'enabled': true,
            'start': '22:00',
            'end': '07:00',
            'timezone': 'Asia/Kathmandu',
          },
        },
      },
    });
    expect(find.text('From'), findsOneWidget);
    expect(find.text('Until'), findsOneWidget);
    expect(find.text('Time zone'), findsOneWidget);
  });

  testWidgets('moderation decisions appear only when there are some', (
    t,
  ) async {
    final api = SettingsApi(
      decisions: [
        {'id': 'a1', 'action': 'remove_message', 'by': 'clan'},
      ],
    );
    final router = await mount(t, api);
    await reveal(t, find.text('Chat moderation decisions'));
    expect(find.text('1 decision about your messages'), findsOneWidget);
    await t.tap(find.text('1 decision about your messages'));
    await t.pumpAndSettle();
    expect(router.state.uri.path, '/settings/moderation');
  });

  testWidgets('every visible link opens its screen', (t) async {
    final links = {
      'Edit profile': '/profile/edit',
      'Security': '/settings/security',
      'Identity verification': '/verification',
      'Blocked accounts': '/settings/blocked',
      'Help & support': '/support',
      'Request account deletion': '/settings/deletion',
    };
    for (final MapEntry(key: label, value: path) in links.entries) {
      final api = SettingsApi();
      final router = await mount(t, api);
      await reveal(t, find.text(label));
      await t.tap(find.text(label));
      await t.pumpAndSettle();
      expect(router.state.uri.path, path, reason: label);
    }
  });

  testWidgets('security hub opens password, two-factor and login activity', (
    t,
  ) async {
    for (final (label, path) in const [
      ('Change password', '/settings/password'),
      ('Two-factor authentication', '/settings/2fa'),
      ('Login activity', '/settings/sessions'),
    ]) {
      final router = await mount(t, SettingsApi());
      router.go('/settings/security');
      await t.pumpAndSettle();
      expect(find.text('On'), findsOneWidget); // two-factor status
      await t.tap(find.text(label));
      await t.pumpAndSettle();
      expect(router.state.uri.path, path, reason: label);
    }
  });

  testWidgets('blocked accounts lists people and unblocks after confirming', (
    t,
  ) async {
    final api = SettingsApi(
      blocked: [
        {
          'id': 'b1',
          'fullName': 'Synthetic Wolf',
          'handle': 'synthetic_wolf',
          'avatar': '',
          'unavailable': false,
        },
      ],
    );
    final router = await mount(t, api);
    router.go('/settings/blocked');
    await t.pumpAndSettle();
    expect(find.text('Synthetic Wolf'), findsOneWidget);
    expect(find.text('@synthetic_wolf'), findsOneWidget);
    await t.tap(find.text('Unblock'));
    await t.pumpAndSettle();
    expect(find.textContaining('They won’t be notified'), findsOneWidget);
    await t.tap(find.widgetWithText(FilledButton, 'Confirm').last);
    await t.pumpAndSettle();
    expect(
      api.calls.where(
        (c) => c.$1 == 'DELETE' && c.$2 == 'users/me/blocked-users/b1',
      ),
      hasLength(1),
    );
  });
}
