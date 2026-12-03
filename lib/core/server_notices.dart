import 'dart:async';

/// POST-4A: notices the API attaches to a successful write (`meta`), shown as a
/// snackbar. Only known codes are shown, with this app's own copy (never server
/// text); older API versions send none, so nothing changes for them. The same
/// notice is not repeated within [repeatAfter], so a burst of comments does not
/// stack identical warnings.
class ServerNotices {
  ServerNotices({
    this.repeatAfter = const Duration(minutes: 1),
    DateTime Function()? clock,
  }) : _now = clock ?? DateTime.now;

  static const copy = {
    'MENTION_NOTIFICATIONS_LIMITED':
        'You reached the hourly limit for mention notifications. Your post is published, but some people you mentioned may not be notified.',
  };

  final Duration repeatAfter;
  final DateTime Function() _now;
  final _messages = StreamController<String>.broadcast();
  final _lastShown = <String, DateTime>{};

  Stream<String> get messages => _messages.stream;

  /// The notice in a response's `meta`, if it is one this app knows.
  static String? codeFrom(Object? meta) {
    if (meta is! Map) return null;
    final notice = meta['mentionNotice'];
    final code = notice is Map ? notice['code'] : null;
    return code is String && copy.containsKey(code) ? code : null;
  }

  void report(Object? meta) {
    final code = codeFrom(meta);
    if (code == null) return;
    final now = _now();
    final last = _lastShown[code];
    if (last != null && now.difference(last) < repeatAfter) return;
    _lastShown[code] = now;
    _messages.add(copy[code]!);
  }

  Future<void> close() => _messages.close();
}

/// The app's notices (one per process; the app shows them).
final serverNotices = ServerNotices();
