// A11Y-FINAL (commit A): "Your Signals" wording and page-heading semantics.
// Automated checks only; they do not replace a TalkBack/VoiceOver pass.
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:twon_mobile/app.dart';
import 'package:twon_mobile/core/api.dart';
import 'package:twon_mobile/core/theme.dart';
import 'package:twon_mobile/core/token_store.dart';
import 'package:twon_mobile/features/account/notifications.dart';
import 'package:twon_mobile/features/auth/auth_cubit.dart';
import 'package:twon_mobile/shared/widgets.dart';

import 'notification_1d_test.dart' show NotificationsApi, pumpPage;
import 'ux5a_notification_a11y_test.dart' show pumpBell;

void main() {
  group('Your Signals wording', () {
    testWidgets('bell, no unread: "Your Signals"', (t) async {
      final handle = t.ensureSemantics();
      await pumpBell(t, 0);
      expect(find.bySemanticsLabel('Your Signals'), findsOneWidget);
      expect(find.byTooltip('Your Signals'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('Notifications')), findsNothing);
      handle.dispose();
    });

    testWidgets('bell, N unread: "Your Signals, N unread"', (t) async {
      final handle = t.ensureSemantics();
      await pumpBell(t, 4);
      expect(find.bySemanticsLabel('Your Signals, 4 unread'), findsOneWidget);
      expect(find.byTooltip('Your Signals, 4 unread'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('Notifications')), findsNothing);
      handle.dispose();
    });

    testWidgets('drawer destination is "Your Signals"', (tester) async {
      tester.view.physicalSize = const Size(380, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final api = DioRepository(
        baseUrl: 'https://test.invalid/api/v1',
        store: SecureSessionStore(),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: twonTheme(Brightness.dark),
          home: Scaffold(
            body: BlocProvider<AuthCubit>(
              create: (_) => AuthCubit(api),
              child: const TwonDrawer(path: '/feed'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Your Signals'), findsOneWidget);
      expect(find.text('Notifications'), findsNothing);
    });

    testWidgets('page: "Your Signals" heading and the pack empty state', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      final api = NotificationsApi(counts: [0]);
      final counter = NotificationCounter(api, delay: Duration.zero)
        ..setActive(true);
      addTearDown(counter.dispose);
      await pumpPage(tester, api, counter);
      await tester.pumpAndSettle();
      expect(
        find.text('All quiet. No signals from the pack yet.'),
        findsOneWidget,
      );
      final heading = tester
          .getSemantics(find.text('Your Signals'))
          .getSemanticsData();
      expect(heading.label, 'Your Signals');
      expect(heading.flagsCollection.isHeader, isTrue);
      handle.dispose();
    });

    testWidgets('"Read all" confirms with "All signals marked as read."', (
      tester,
    ) async {
      final api = NotificationsApi(counts: [3]);
      final counter = NotificationCounter(api, delay: Duration.zero)
        ..setActive(true);
      addTearDown(counter.dispose);
      await pumpPage(tester, api, counter);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Read all'));
      await tester.pumpAndSettle();
      expect(api.calls, contains('PATCH notifications/read-all'));
      expect(find.text('All signals marked as read.'), findsOneWidget);
      expect(find.textContaining('Notifications marked'), findsNothing);
    });
  });

  group('page headings', () {
    testWidgets('the title is a heading; the description is not', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: PageHeading('Saved posts', 'Only you can see.')),
        ),
      );
      final title = tester.getSemantics(find.text('Saved posts'));
      expect(title.getSemanticsData().label, 'Saved posts');
      expect(title.getSemanticsData().flagsCollection.isHeader, isTrue);
      final description = tester.getSemantics(find.text('Only you can see.'));
      expect(description.getSemanticsData().flagsCollection.isHeader, isFalse);
      handle.dispose();
    });
  });
}
