import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import '../../core/api.dart';
import '../../core/models.dart';
import '../../core/realtime.dart';

/// NOTIFICATION-1D (Mobile): how a notification row is labelled and where it
/// leads, and the unread badge. The server is authoritative: the badge is
/// always `notifications/unread-count`, never a count kept on the device.

final _objectId = RegExp(r'^[0-9a-fA-F]{24}$');

/// "Member name", "@handle", or "Someone". Anonymous posts' authors arrive as
/// "Anonymous Wolf" and banned or deleted members as "A member" (server-masked).
String notificationActorLabel(Json n) {
  final actor = asJson(n['actorId']);
  final name = actor['fullName']?.toString().trim() ?? '';
  if (name.isNotEmpty) return name;
  final handle = actor['handle']?.toString().trim() ?? '';
  return handle.isNotEmpty ? '@$handle' : 'Someone';
}

/// The actor is an anonymous post's author (Anonymous Wolf avatar, no profile).
bool notificationActorAnonymous(Json n) =>
    n['actorHidden'] == true || asJson(n['actorId'])['isPostAuthor'] == true;

/// The member page may be opened: a real handle, not anonymous, not "A member".
String? notificationActorHandle(Json n) {
  if (notificationActorAnonymous(n) || n['actorUnavailable'] == true) {
    return null;
  }
  final handle = asJson(n['actorId'])['handle']?.toString().trim() ?? '';
  return handle.isEmpty ? null : handle;
}

/// The post, comment, clan or gathering is gone or no longer visible.
bool notificationTargetUnavailable(Json n) => n['targetAvailable'] == false;

/// Where tapping the row goes, or null (shown without a link). Clan values that
/// are not ids (older servers sent the handle) are resolved by handle first, so
/// the clan page always gets an id (NOTIF-04).
Future<String?> notificationDestination(Json n, AppRepository api) async {
  if (notificationTargetUnavailable(n)) return null;
  final post = entityId(n['postId']);
  if (post.isNotEmpty) return '/posts/$post';
  final gathering = entityId(n['gatheringId']);
  if (gathering.isNotEmpty) return '/events/$gathering';
  final clan = entityId(n['clanId']).trim();
  if (clan.isNotEmpty) {
    if (_objectId.hasMatch(clan)) return '/clans/$clan';
    try {
      final found = entityId(
        await api.request('clans/handle/${Uri.encodeComponent(clan)}'),
      );
      return _objectId.hasMatch(found) ? '/clans/$found' : null;
    } catch (_) {
      return null; // disbanded, or not available to this member
    }
  }
  final handle = notificationActorHandle(n);
  return handle == null ? null : '/members/${Uri.encodeComponent(handle)}';
}

/// Whether the row was meant to open something that is no longer there.
bool notificationExpectsTarget(Json n) =>
    notificationTargetUnavailable(n) ||
    entityId(n['postId']).isNotEmpty ||
    entityId(n['gatheringId']).isNotEmpty ||
    entityId(n['clanId']).isNotEmpty;

/// The unread badge, plus a signal for open notification lists to reload.
///
/// Refetched (coalesced) when the socket (re)connects or resyncs, when a
/// notification arrives (`notification:new`), when another session reads or
/// hides notifications (`notification:sync`), on resume and after local reads.
/// Events carry no data; only the server count is shown.
class NotificationCounter {
  NotificationCounter(
    this.api, {
    Stream<RealtimeEvent>? events,
    this.delay = const Duration(milliseconds: 300),
  }) {
    _events = events?.listen((event) {
      if (const {
        'connect',
        'notification:new',
        'notification:sync',
      }.contains(event.name)) {
        remoteChanged.value++;
        refresh();
      }
    });
  }
  final AppRepository api;
  final Duration delay;
  StreamSubscription<RealtimeEvent>? _events;
  Timer? _timer;
  bool _active = false;
  int _generation = 0;

  /// The server's unread count (0 when signed out).
  final ValueNotifier<int> unread = ValueNotifier(0);
  int get count => unread.value;

  /// Bumped when another session or the server changed notifications.
  final ValueNotifier<int> remoteChanged = ValueNotifier(0);

  /// Signed in: start counting. Signed out: forget the count.
  void setActive(bool active) {
    if (_active == active) return;
    _active = active;
    _generation++;
    _timer?.cancel();
    if (!active) {
      _set(0);
    } else {
      refresh(now: true);
    }
  }

  void refresh({bool now = false}) {
    if (!_active) return;
    _timer?.cancel();
    if (now) {
      unawaited(_load());
    } else {
      _timer = Timer(delay, () => unawaited(_load()));
    }
  }

  Future<void> _load() async {
    final generation = _generation;
    try {
      final count = asJson(
        await api.request('notifications/unread-count'),
      )['count'];
      // A sign-out or account switch meanwhile: never show the old account's count.
      if (generation != _generation || !_active) return;
      if (count is num && count >= 0) _set(count.toInt());
    } catch (_) {
      // Keep the last count; the next event, resume or visit retries.
    }
  }

  void _set(int value) => unread.value = value;

  void dispose() {
    _timer?.cancel();
    _events?.cancel();
    remoteChanged.dispose();
    unread.dispose();
  }
}

/// Badge text: 1–99, then 99+.
String unreadBadgeLabel(int count) => count > 99 ? '99+' : '$count';

/// The app bar bell with the server's unread count (N1-D, NOTIF-11).
class NotificationBell extends StatelessWidget {
  const NotificationBell({super.key});
  @override
  Widget build(BuildContext c) {
    final counter = c.read<NotificationCounter?>();
    // UX-5A: one spoken name. The badge digits are visual only (they used to
    // become the whole label, "6"); the tooltip shows the same words without
    // being announced a second time.
    Widget bell(int count) {
      final name = count > 0 ? 'Notifications, $count unread' : 'Notifications';
      return Tooltip(
        message: name,
        excludeFromSemantics: true,
        child: IconButton(
          onPressed: () => c.push('/notifications'),
          // Merges into the button's own node, as the badge digits did before.
          icon: Semantics(
            label: name,
            child: ExcludeSemantics(
              child: Badge(
                isLabelVisible: count > 0,
                label: Text(unreadBadgeLabel(count)),
                child: const Icon(Icons.notifications_none_rounded, size: 23),
              ),
            ),
          ),
        ),
      );
    }
    if (counter == null) return bell(0);
    return ValueListenableBuilder<int>(
      valueListenable: counter.unread,
      builder: (_, count, _) => bell(count),
    );
  }
}
