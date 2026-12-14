// UX-5A (audit UX5-06, UX5-07): the bell's spoken name and unread notification rows.
// Automated semantics checks only; they do not replace a TalkBack/VoiceOver pass.
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:twon_mobile/core/models.dart';
import 'package:twon_mobile/features/account/account_pages.dart';
import 'package:twon_mobile/features/account/notifications.dart';
import 'package:twon_mobile/shared/widgets.dart';

import 'notification_1d_test.dart' show NotificationsApi, row;

Future<void> pumpBell(WidgetTester t, int count) async {
  final counter = NotificationCounter(
    NotificationsApi(counts: [count]),
    delay: Duration.zero,
  )..setActive(true);
  addTearDown(counter.dispose);
  await t.pumpWidget(
    RepositoryProvider<NotificationCounter>.value(
      value: counter,
      child: const MaterialApp(home: Scaffold(body: NotificationBell())),
    ),
  );
  await t.pumpAndSettle();
}

/// Every place "Unread" is spoken for the node: its label and its value.
int unreadMentions(SemanticsData d) =>
    RegExp('Unread').allMatches('${d.label} ${d.value}').length;

void main() {
  group('UX-5A notification bell', () {
    testWidgets('names the bell "Notifications, N unread", not the bare count', (
      t,
    ) async {
      final h = t.ensureSemantics();
      await pumpBell(t, 6);
      final node = t.getSemantics(find.byType(IconButton));
      expect(
        node,
        isSemantics(
          label: 'Notifications, 6 unread',
          isButton: true,
          hasTapAction: true,
          isEnabled: true,
          hasEnabledState: true,
          isFocusable: true,
        ),
      );
      // Spoken once: no separate tooltip announcement, no node named just "6".
      expect(node.getSemanticsData().tooltip, isEmpty);
      expect(find.bySemanticsLabel('6'), findsNothing);
      // Visual badge and long-press tooltip are unchanged.
      expect(find.text('6'), findsOneWidget);
      expect(find.byTooltip('Notifications, 6 unread'), findsOneWidget);
      h.dispose();
    });

    testWidgets('no unread: "Notifications" and no badge', (t) async {
      final h = t.ensureSemantics();
      await pumpBell(t, 0);
      expect(
        t.getSemantics(find.byType(IconButton)).label,
        'Notifications',
      );
      expect(find.byTooltip('Notifications'), findsOneWidget);
      h.dispose();
    });

    testWidgets('large counts: exact count spoken, badge capped at 99+', (
      t,
    ) async {
      final h = t.ensureSemantics();
      await pumpBell(t, 150);
      expect(
        t.getSemantics(find.byType(IconButton)).label,
        'Notifications, 150 unread',
      );
      expect(find.text('99+'), findsOneWidget);
      h.dispose();
    });

    testWidgets('negative control: the pre-fix bell is named by its digits', (
      t,
    ) async {
      final h = t.ensureSemantics();
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: IconButton(
              tooltip: 'Notifications, 6 unread',
              onPressed: () {},
              icon: const Badge(
                label: Text('6'),
                child: Icon(Icons.notifications_none_rounded),
              ),
            ),
          ),
        ),
      );
      final d = t.getSemantics(find.byType(IconButton)).getSemanticsData();
      expect(d.label, '6');
      h.dispose();
    });
  });

  group('UX-5A unread notification rows', () {
    Future<SemanticsData> tile(WidgetTester t, {required bool read}) async {
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: NotificationTile(
              Entity(
                row('n1', {
                  'actorId': {'fullName': 'Nima Demo'},
                  'content': 'commented on your post.',
                  'isRead': read,
                }),
              ),
              onOpen: () {},
            ),
          ),
        ),
      );
      return t.getSemantics(find.byType(ListTile)).getSemanticsData();
    }

    testWidgets('an unread row says "Unread" exactly once', (t) async {
      final h = t.ensureSemantics();
      final d = await tile(t, read: false);
      expect(d.label, 'Unread. Nima Demo commented on your post.');
      expect(unreadMentions(d), 1);
      expect(d.flagsCollection.isButton, isTrue);
      h.dispose();
    });

    testWidgets('a read row does not say "Unread"', (t) async {
      final h = t.ensureSemantics();
      final d = await tile(t, read: true);
      expect(d.label, 'Nima Demo commented on your post.');
      expect(unreadMentions(d), 0);
      h.dispose();
    });

    testWidgets('chat rows keep their single "Unread" from UnreadSurface', (
      t,
    ) async {
      final h = t.ensureSemantics();
      await t.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: UnreadSurface(
              unread: true,
              child: ListTile(title: Text('Tara Demo')),
            ),
          ),
        ),
      );
      final d = t.getSemantics(find.byType(ListTile)).getSemanticsData();
      expect(unreadMentions(d), 1);
      h.dispose();
    });

    testWidgets('negative control: announcing surface plus prefixed label doubles it', (
      t,
    ) async {
      final h = t.ensureSemantics();
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: UnreadSurface(
              unread: true,
              child: Semantics(
                label: 'Unread. Nima Demo commented on your post.',
                excludeSemantics: true,
                button: true,
                child: const ListTile(title: Text('x')),
              ),
            ),
          ),
        ),
      );
      final d = t.getSemantics(find.byType(ListTile)).getSemanticsData();
      expect(unreadMentions(d), 2);
      h.dispose();
    });
  });
}
