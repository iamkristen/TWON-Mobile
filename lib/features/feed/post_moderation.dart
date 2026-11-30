import 'package:flutter/material.dart';
import '../../core/models.dart';
import '../../shared/widgets.dart';
import '../../shared/forms.dart';

/// POST-2 (POST-14): words for the server's removal reasons.
const removalReasonLabel = {
  'spam': 'spam',
  'harassment': 'harassment',
  'hate': 'hate',
  'impersonation': 'impersonation',
  'nudity': 'nudity',
  'violence': 'violence',
  'scam': 'a scam',
  'other': 'breaking the community rules',
  'unspecified': 'breaking the community rules',
};

/// The author asks for a different moderator to review a removal (once).
Future<void> showAppeal(BuildContext c, String actionId, String kind) async {
  await showModalBottomSheet(
    context: c,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (sheet) => SizedBox(
      height: MediaQuery.sizeOf(c).height * .7,
      child: FeatureForm(
        title: 'Appeal this removal',
        description:
            'A different moderator will review your $kind. You can appeal once.',
        button: 'Send appeal',
        fields: const [
          FieldSpec(
            'statement',
            'Why should it be restored?',
            kind: FieldKind.multiline,
            maxLength: 2000,
          ),
        ],
        submit: (v) {
          final statement = '${v['statement'] ?? ''}'.trim();
          if (statement.length < 10) {
            throw const AppFailure(
              'Explain your appeal in at least 10 characters.',
            );
          }
          return repository(c).request(
            'post-moderation/appeals',
            method: 'POST',
            body: {'actionId': actionId, 'statement': statement},
          );
        },
        onSuccess: (_) {
          Navigator.pop(sheet);
          notice(
            c,
            'Appeal sent. You will get a notification with the outcome.',
          );
        },
      ),
    ),
  );
}

/// Shown to the author only (nobody else receives the mark): why it was removed, and Appeal.
class RemovedNotice extends StatelessWidget {
  const RemovedNotice(this.removed, {super.key, required this.kind});
  final Json removed;
  final String kind;
  @override
  Widget build(BuildContext c) {
    final scheme = Theme.of(c).colorScheme;
    final reason =
        removalReasonLabel[removed['reasonCode']?.toString()] ??
        'breaking the community rules';
    final actionId = removed['actionId']?.toString() ?? '';
    return Container(
      margin: const EdgeInsets.only(top: 6),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: scheme.errorContainer.withValues(alpha: .45),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              'Removed by moderators for $reason. Only you can see it.',
              style: TextStyle(fontSize: 12, color: scheme.onErrorContainer),
            ),
          ),
          if (actionId.isNotEmpty)
            TextButton(
              onPressed: () => showAppeal(c, actionId, kind),
              child: const Text('Appeal'),
            ),
        ],
      ),
    );
  }
}
