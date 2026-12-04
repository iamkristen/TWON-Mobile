import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:twon_mobile/features/feed/feed_pages.dart' show CommentsPane;
import 'social_experience_test.dart' show Harness;

void main() {
  testWidgets(
    'minimal comments supports likes, replies and own-comment actions on a narrow screen',
    (tester) async {
      final h = Harness(
        fixtures: {
          'posts/post-0/comments': [
            {
              'id': 'c1',
              'authorId': {'id': 'viewer', 'fullName': 'Demo Explorer'},
              'text': 'See you there!',
              'likes': [],
              'likeCount': 2,
            },
            {
              'id': 'c2',
              'authorId': {'id': 'maya', 'fullName': 'Maya'},
              'text': 'Looking forward to it.',
              'parentCommentId': 'c1',
              'likes': [],
              'likeCount': 0,
            },
          ],
        },
      );
      await h.mount(tester, width: 320);
      await tester.ensureVisible(find.byIcon(Icons.chat_bubble_outline_rounded).first);
      await tester.tap(find.byIcon(Icons.chat_bubble_outline_rounded).first);
      await tester.pumpAndSettle();
      // Redesigned sheet: a drag handle and the comment list, no "Comments" heading.
      expect(find.byType(CommentsPane), findsOneWidget);
      expect(find.text('See you there!'), findsOneWidget);
      await tester.tap(find.byTooltip('Like comment').first);
      await tester.pumpAndSettle();
      expect(
        h.calls.any(
          (r) =>
              r.path == 'posts/post-0/comments/c1/like' && r.method == 'POST',
        ),
        isTrue,
      );
      await tester.tap(find.text('Reply').first);
      await tester.pumpAndSettle();
      expect(find.text('Replying to Demo Explorer'), findsOneWidget);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'Count me in');
      await tester.pump();
      await tester.tap(find.byTooltip('Send reply'));
      await tester.pumpAndSettle();
      final sent = h.calls.lastWhere(
        (r) => r.path == 'posts/post-0/comments' && r.method == 'POST',
      );
      // POST-2: the same content, plus the request id that makes a retry store it once.
      expect(Map.of(sent.data as Map)..remove('clientRequestId'), {'text': 'Count me in', 'parentCommentId': 'c1'});
      expect((sent.data as Map)['clientRequestId'], matches(RegExp(r'^[A-Za-z0-9_-]{8,64}$')));
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      // POST-4C: the sent reply now shows (the API answers with it), so the viewer has two comments.
      expect(find.text('Count me in'), findsOneWidget);
      await tester.tap(find.byTooltip('Comment options').first);
      await tester.pumpAndSettle();
      expect(find.text('Edit'), findsOneWidget);
      expect(find.text('Delete'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await h.close(tester);
    },
  );
}
