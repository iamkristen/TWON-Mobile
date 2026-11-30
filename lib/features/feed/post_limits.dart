import 'dart:convert';
import 'dart:math';

/// POST-2: the server's post limits (D-P1, D-P2), checked before sending. The
/// server enforces them; its message is shown if a request is refused. Text is
/// never cut: an over-long post is refused with a message.
const postTextMax = 5000;
const mentionsMax = 10;

final _mention = RegExp(r'(?<![a-zA-Z0-9_])@([a-zA-Z0-9_]+)\b');

/// Distinct @handles, as the server counts them.
int countMentions(String text) => _mention
    .allMatches(text)
    .map((m) => m.group(1)!.toLowerCase())
    .toSet()
    .length;

/// Why this text cannot be sent, or null.
String? postLimitError(String text) {
  if (text.length > postTextMax) {
    return 'Posts can be up to 5,000 characters (${text.length} now).';
  }
  final mentions = countMentions(text);
  if (mentions > mentionsMax) {
    return 'You can mention up to $mentionsMax members at once ($mentions now).';
  }
  return null;
}

/// POST-2 (POST-12): one id per submission. The same content sent again (a
/// retry) reuses the id, so the server stores it once; changed content gets a
/// new id. Cleared after success.
class RequestIdSlot {
  String? _key, _id;
  static final _random = Random.secure();

  String idFor(Object? content) {
    final key = jsonEncode(content);
    if (_id == null || _key != key) {
      _key = key;
      _id = List.generate(
        24,
        (_) => 'abcdefghijklmnopqrstuvwxyz0123456789'[_random.nextInt(36)],
      ).join();
    }
    return _id!;
  }

  void clear() => _key = _id = null;
}
