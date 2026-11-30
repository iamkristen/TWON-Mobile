import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:twon_mobile/core/api.dart';
import 'package:twon_mobile/core/models.dart';
import 'package:twon_mobile/features/account/account_pages.dart';
import 'package:twon_mobile/features/feed/post_limits.dart';
import 'package:twon_mobile/features/feed/post_moderation.dart';

/// POST-2 on Mobile: the post limits checked before sending (never cut), one
/// request id per submission, comment reports, and the author's removal notice
/// with an appeal. Synthetic data only.
class RecordingApi implements AppRepository {
  final bodies = <String, Object?>{};
  Object? failWith;
  @override
  Future<dynamic> request(
    String path, {
    String method = 'GET',
    Object? body,
    Json? query,
    bool authenticated = true,
    CancelToken? cancel,
  }) async {
    bodies['$method $path'] = body;
    if (failWith != null) throw failWith!;
    return {'id': 'x'};
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<void> pumpWith(
  WidgetTester tester,
  RecordingApi api,
  Widget Function(BuildContext) child,
) => tester.pumpWidget(
  RepositoryProvider<AppRepository>.value(
    value: api,
    child: MaterialApp(
      home: Scaffold(body: Builder(builder: child)),
    ),
  ),
);

void main() {
  group('limits (pure)', () {
    test(
      '5,000 characters and 10 distinct mentions, as the server counts them',
      () {
        expect(postLimitError('a' * postTextMax), isNull);
        expect(
          postLimitError('a' * (postTextMax + 1)),
          contains('5,000 characters'),
        );
        expect(countMentions('@a @A @b email@x.com @c_d'), 3);
        final eleven = List.generate(11, (i) => '@m$i').join(' ');
        expect(postLimitError(eleven), contains('up to 10 members'));
        expect(postLimitError(eleven.replaceAll(' @m10', '')), isNull);
      },
    );

    test(
      'request ids: the same content keeps its id, changed content gets a new one, cleared after success',
      () {
        final slot = RequestIdSlot();
        final a = slot.idFor({'body': 'hi'});
        expect(slot.idFor({'body': 'hi'}), a);
        final b = slot.idFor({'body': 'hi!'});
        expect(b, isNot(a));
        slot.clear();
        expect(slot.idFor({'body': 'hi!'}), isNot(b));
        expect(a, matches(RegExp(r'^[A-Za-z0-9_-]{8,64}$')));
      },
    );
  });

  testWidgets('a comment report names the post and the comment', (
    tester,
  ) async {
    final api = RecordingApi();
    await pumpWith(
      tester,
      api,
      (c) => TextButton(
        onPressed: () => showReport(c, 'comment', 'c1', postId: 'p1'),
        child: const Text('open'),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Report comment'), findsOneWidget);
    await tester.tap(find.text('Submit report'));
    await tester.pumpAndSettle();
    expect(api.bodies['POST reports'], {
      'reason': 'spam',
      'details': '',
      'kind': 'comment',
      'commentId': 'c1',
      'postId': 'p1',
    });
  });

  testWidgets(
    'the author sees why it was removed and appeals with a statement',
    (tester) async {
      final api = RecordingApi();
      await pumpWith(
        tester,
        api,
        (_) => const RemovedNotice({
          'reasonCode': 'spam',
          'actionId': 'a1',
        }, kind: 'post'),
      );
      expect(
        find.text('Removed by moderators for spam. Only you can see it.'),
        findsOneWidget,
      );
      await tester.tap(find.text('Appeal'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'too short');
      await tester.tap(find.text('Send appeal'));
      await tester.pumpAndSettle();
      expect(api.bodies, isEmpty); // under 10 characters: not sent
      await tester.enterText(
        find.byType(TextField).last,
        'It was a genuine offer.',
      );
      await tester.tap(find.text('Send appeal'));
      await tester.pumpAndSettle();
      expect(api.bodies['POST post-moderation/appeals'], {
        'actionId': 'a1',
        'statement': 'It was a genuine offer.',
      });
    },
  );

  testWidgets('a second appeal shows the server\'s refusal', (tester) async {
    final api = RecordingApi()
      ..failWith = const AppFailure('You already appealed this decision');
    await pumpWith(
      tester,
      api,
      (_) => const RemovedNotice({
        'reasonCode': 'hate',
        'actionId': 'a2',
      }, kind: 'comment'),
    );
    await tester.tap(find.text('Appeal'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Please review again.');
    await tester.tap(find.text('Send appeal'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('You already appealed this decision'),
      findsWidgets,
    );
  });
}
