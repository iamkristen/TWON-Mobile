import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:twon_mobile/core/device_time_zone.dart';
import 'package:twon_mobile/core/models.dart';

import 'settings_alignment_test.dart' show SettingsApi, mount;

/// Quiet hours start from the device's IANA time zone when none is saved, as
/// the WebApp starts from the browser's; a saved zone is never replaced, and
/// opening Settings never saves anything.
Json schedule({String? timezone, bool enabled = true}) => {
  'enabled': enabled,
  'start': '22:00',
  'end': '07:00',
  'timezone': ?timezone,
};

SettingsApi withQuiet(Json? quiet) {
  final api = SettingsApi();
  final prefs = asJson(api.user['preferences']);
  api.user = {
    ...api.user,
    'preferences': {
      ...prefs,
      'notifications': {...asJson(prefs['notifications']), 'quietHours': quiet},
    },
  };
  api.session = {'accessToken': 'synthetic', 'user': api.user};
  return api;
}

Iterable<Object?> patches(SettingsApi api) =>
    api.calls.where((c) => c.$1 == 'PATCH').map((c) => c.$3);

Json quietSent(SettingsApi api) => asJson(
  asJson(
    asJson(asJson(patches(api).last)['preferences'])['notifications'],
  )['quietHours'],
);

/// Scrolls the Settings list itself (not a nested scrollable) to [f].
Future<void> reveal(WidgetTester t, Finder f) async {
  final list = find.descendant(
    of: find.byType(ListView).first,
    matching: find.byType(Scrollable),
  );
  await t.scrollUntilVisible(f, 150, scrollable: list.first);
  await t.pumpAndSettle();
}

void main() {
  final platformLookup = DeviceTimeZone.lookup;
  void device(FutureOr<String?> Function() lookup) {
    DeviceTimeZone.lookup = () async => lookup();
  }

  tearDown(() => DeviceTimeZone.lookup = platformLookup);

  group('DeviceTimeZone.read', () {
    test('returns IANA identifiers', () async {
      for (final id in [
        'Asia/Kathmandu',
        'America/Argentina/Buenos_Aires',
        'Etc/GMT+5',
        'UTC',
      ]) {
        device(() => id);
        expect(await DeviceTimeZone.read(), id);
      }
    });

    test('treats unusable answers as unavailable', () async {
      for (final id in [
        '',
        'GMT+05:45',
        '+05:45',
        'Asia/ Kathmandu',
        'A/${'x' * 70}',
        null,
      ]) {
        device(() => id);
        expect(await DeviceTimeZone.read(), isNull, reason: '$id');
      }
      DeviceTimeZone.lookup = () => Future.error(StateError('no plugin'));
      expect(await DeviceTimeZone.read(), isNull);
    });
  });

  testWidgets(
    'no saved zone: the device zone is used, and opening saves nothing',
    (t) async {
      device(() => 'Europe/London');
      final api = withQuiet(null);
      await mount(t, api);
      expect(patches(api), isEmpty);

      await reveal(t, find.text('Quiet hours'));
      await t.tap(find.widgetWithText(SwitchListTile, 'Quiet hours'));
      await t.pumpAndSettle();
      expect(quietSent(api), schedule(timezone: 'Europe/London'));
      expect(find.text('Europe/London'), findsOneWidget);
    },
  );

  testWidgets('a saved zone is kept, whatever the device uses', (t) async {
    device(() => 'America/New_York');
    final api = withQuiet(schedule(timezone: 'Asia/Kathmandu'));
    await mount(t, api);
    expect(patches(api), isEmpty);

    await reveal(t, find.text('Time zone'));
    expect(
      find.text('Asia/Kathmandu\nThis device is set to America/New_York'),
      findsOneWidget,
    );
    await reveal(t, find.text('Quiet hours'));
    await t.tap(find.widgetWithText(SwitchListTile, 'Quiet hours'));
    await t.pumpAndSettle();
    expect(
      quietSent(api),
      schedule(timezone: 'Asia/Kathmandu', enabled: false),
    );
  });

  testWidgets(
    'a device zone change is shown on return but never saved by itself',
    (t) async {
      var zone = 'Asia/Kathmandu';
      device(() => zone);
      final api = withQuiet(schedule(timezone: 'Asia/Kathmandu'));
      await mount(t, api);
      await reveal(t, find.text('Time zone'));
      expect(find.text('Asia/Kathmandu'), findsOneWidget); // same zone: no note

      zone = 'Europe/Berlin'; // travelled while the app was in the background
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpAndSettle();
      expect(
        find.text('Asia/Kathmandu\nThis device is set to Europe/Berlin'),
        findsOneWidget,
      );
      expect(patches(api), isEmpty);
    },
  );

  testWidgets(
    'an unavailable or invalid device zone falls back to UTC, said plainly',
    (t) async {
      device(() => 'GMT+05:45');
      // A schedule stored without a zone (older data): the row stays usable.
      final api = withQuiet(schedule());
      await mount(t, api);
      await reveal(t, find.text('Time zone'));
      expect(
        find.text('UTC\nThis device’s time zone is unavailable; using UTC'),
        findsOneWidget,
      );
      expect(patches(api), isEmpty);

      await reveal(t, find.text('Quiet hours'));
      await t.tap(find.widgetWithText(SwitchListTile, 'Quiet hours'));
      await t.pumpAndSettle();
      expect(quietSent(api), schedule(timezone: 'UTC', enabled: false));
    },
  );

  testWidgets('without the platform plugin the fallback is UTC too', (t) async {
    // Widget tests have no platform channel: the real lookup fails.
    final api = withQuiet(null);
    await mount(t, api);
    await reveal(t, find.text('Quiet hours'));
    await t.tap(find.widgetWithText(SwitchListTile, 'Quiet hours'));
    await t.pumpAndSettle();
    expect(quietSent(api)['timezone'], 'UTC');
  });

  testWidgets('a schedule across midnight is shown and kept as saved', (
    t,
  ) async {
    device(() => 'Asia/Kathmandu');
    final api = withQuiet({
      'enabled': true,
      'start': '23:30',
      'end': '06:15',
      'timezone': 'Asia/Kathmandu',
    });
    await mount(t, api);
    await reveal(t, find.text('Time zone'));
    expect(find.text('23:30'), findsOneWidget);
    expect(find.text('06:15'), findsOneWidget);
    await reveal(t, find.text('Quiet hours'));
    await t.tap(find.widgetWithText(SwitchListTile, 'Quiet hours'));
    await t.pumpAndSettle();
    expect(quietSent(api), {
      'enabled': false,
      'start': '23:30',
      'end': '06:15',
      'timezone': 'Asia/Kathmandu',
    });
  });

  testWidgets('after a restart the saved zone still wins', (t) async {
    device(() => 'Europe/London');
    final api = withQuiet(null);
    await mount(t, api);
    await reveal(t, find.text('Quiet hours'));
    await t.tap(find.widgetWithText(SwitchListTile, 'Quiet hours'));
    await t.pumpAndSettle();
    expect(quietSent(api)['timezone'], 'Europe/London');

    // The app starts again later, in another zone, with the same account.
    device(() => 'Asia/Tokyo');
    await t.pumpWidget(const SizedBox());
    final saved = api.calls.length;
    await mount(t, api);
    await reveal(t, find.text('Time zone'));
    expect(
      find.text('Europe/London\nThis device is set to Asia/Tokyo'),
      findsOneWidget,
    );
    expect(api.calls.skip(saved).where((c) => c.$1 == 'PATCH'), isEmpty);
  });

  for (final brightness in Brightness.values) {
    testWidgets('the zone note fits at 320 dp and 2x text ($brightness)', (
      t,
    ) async {
      device(() => 'America/Argentina/Buenos_Aires');
      final api = withQuiet(schedule(timezone: 'Asia/Kathmandu'));
      await mount(
        t,
        api,
        physical: const Size(880, 1800),
        textScale: 2,
        brightness: brightness,
      );
      await reveal(t, find.text('Time zone'));
      expect(
        find.text(
          'Asia/Kathmandu\nThis device is set to America/Argentina/Buenos_Aires',
        ),
        findsOneWidget,
      );
      expect(t.takeException(), isNull);
    });
  }
}
