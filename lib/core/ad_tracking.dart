import 'dart:async';

import 'package:flutter/foundation.dart';

import 'api.dart';
import 'models.dart';

/// MX-1a: sends sponsored-ad impression and click events.
///
/// - One logical event per delivery token and event type: concurrent calls
///   share one request, and a completed event is never sent again.
/// - At most [maxAttempts] attempts. Retries only for transient failures (no
///   response, 5xx, or 429 with a short wait), always with the same signed
///   delivery token. The server deduplicates retries by exposure and event,
///   so a retry after a lost response is never charged twice.
/// - Any other 4xx, and every 2xx (including `recorded: false`), is final.
/// - A settled event (accepted, or given up after its attempts) is never sent
///   again, so one logical event costs at most [maxAttempts] requests.
/// - Kept in memory only: nothing is written to disk, and tokens are never
///   logged.
class AdEventReporter {
  AdEventReporter({Future<void> Function(Duration)? wait})
    : _wait = wait ?? Future<void>.delayed;

  /// Shared by every ad slot so that a recreated slot cannot resend an event.
  static final AdEventReporter instance = AdEventReporter();

  static const maxAttempts = 3;

  /// Longest server-requested wait (429 `Retry-After`) that is honoured.
  static const maxRetryAfter = Duration(seconds: 10);

  static const _rememberedEvents = 500;

  final Future<void> Function(Duration) _wait;
  final _inFlight = <String, Future<bool>>{};
  final _settled = <String, bool>{}; // insertion-ordered (oldest first)

  /// Whether this event is settled or being sent (it will not be sent again).
  bool isReported(String deliveryToken, String event) {
    final key = _key(deliveryToken, event);
    return _settled.containsKey(key) || _inFlight.containsKey(key);
  }

  /// Sends the event. True when the server accepted it (charged or not).
  Future<bool> report(
    AppRepository repo, {
    required String creativeId,
    required String placement,
    required String deliveryToken,
    required String event,
  }) {
    final key = _key(deliveryToken, event);
    final settled = _settled[key];
    if (settled != null) return Future.value(settled);
    final pending = _inFlight[key];
    if (pending != null) return pending;
    final body = {
      'creativeId': creativeId,
      'placement': placement,
      'deliveryToken': deliveryToken,
      'event': event,
    };
    final run = _send(repo, body)
        .then((accepted) {
          _settle(key, accepted);
          return accepted;
        })
        // A block body: returning the removed future would wait on itself.
        .whenComplete(() {
          _inFlight.remove(key);
        });
    _inFlight[key] = run;
    return run;
  }

  Future<bool> _send(AppRepository repo, Json body) async {
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      try {
        await repo.request('ads/track', method: 'POST', body: body);
        return true;
      } on AppFailure catch (failure) {
        final delay = _retryDelay(failure, attempt);
        if (delay == null || attempt == maxAttempts) return false;
        await _wait(delay);
      } catch (_) {
        return false; // Unknown failure: not known to be transient.
      }
    }
    return false;
  }

  /// The wait before the next attempt, or null when the failure is final.
  static Duration? _retryDelay(AppFailure failure, int attempt) {
    final status = failure.status;
    final backoff = Duration(seconds: 1 << (attempt - 1)); // 1 s, then 2 s
    if (failure.code == 'CANCELED') return null;
    if (status == null || status >= 500) return backoff;
    if (status == 429) {
      final asked = failure.retryAfter;
      if (asked == null) return backoff;
      return asked > maxRetryAfter ? null : asked;
    }
    return null;
  }

  void _settle(String key, bool accepted) {
    _settled[key] = accepted;
    while (_settled.length > _rememberedEvents) {
      _settled.remove(_settled.keys.first);
    }
  }

  static String _key(String deliveryToken, String event) =>
      '$event:$deliveryToken';

  @visibleForTesting
  void reset() {
    _inFlight.clear();
    _settled.clear();
  }
}
