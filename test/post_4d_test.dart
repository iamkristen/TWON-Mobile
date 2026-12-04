import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:twon_mobile/core/api.dart';
import 'package:twon_mobile/core/models.dart';
import 'package:twon_mobile/core/post_media.dart';
import 'package:twon_mobile/core/post_video.dart';
import 'package:twon_mobile/core/protected_media.dart';
import 'package:twon_mobile/core/token_store.dart';
import 'package:twon_mobile/features/auth/auth_cubit.dart';
import 'package:twon_mobile/features/feed/feed_pages.dart';
import 'package:twon_mobile/shared/protected_image.dart';
import 'package:twon_mobile/shared/widgets.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';
import 'package:visibility_detector/visibility_detector.dart';
import 'package:twon_mobile/shared/post_video.dart';

/// POST-4D (Mobile): native video in posts. Synthetic accounts, links and files only;
/// the platform player is a fake that records every request it is asked to make.

const userA = 'aaaaaaaaaaaaaaaaaaaaaaaa';
const userB = 'bbbbbbbbbbbbbbbbbbbbbbbb';
const fileId = '11111111-2222-4333-8444-555555555555';
const ref = '/api/v1/post-media/v2/videos/$fileId.mp4';

String link({String? user = userA, int e = 2000000000, String sig = 'c2ln'}) {
  final payload = base64Url
      .encode(utf8.encode(jsonEncode({'r': ref, 'u': user, 'v': 0, 's': 's1', 'e': e})))
      .replaceAll('=', '');
  return '/api/v1/post-media/open/$payload.$sig/m.mp4';
}

class FakePlayer {
  FakePlayer(this.id, this.uri);
  final int id;
  final String? uri;
  final events = StreamController<VideoEvent>();
  final calls = <String>[];
  bool disposed = false;
}

/// The platform side of the player: records sources and calls; never touches the network.
class FakeVideoPlatform extends VideoPlayerPlatform {
  final players = <FakePlayer>[];
  Duration duration = const Duration(seconds: 42);
  bool failInit = false;
  FakePlayer get last => players.last;
  List<String?> get sources => [for (final p in players) p.uri];

  @override
  Future<void> init() async {}
  @override
  Future<int?> create(DataSource dataSource) async {
    final p = FakePlayer(players.length + 1, dataSource.uri);
    players.add(p);
    scheduleMicrotask(() {
      if (failInit) {
        p.events.addError(PlatformException(code: 'VideoError', message: 'Failed to load'));
      } else {
        p.events.add(VideoEvent(eventType: VideoEventType.initialized, duration: duration, size: const Size(1280, 720)));
      }
    });
    return p.id;
  }

  FakePlayer _p(int id) => players.firstWhere((p) => p.id == id);
  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => _p(playerId).events.stream;
  @override
  Future<void> dispose(int playerId) async {
    _p(playerId).disposed = true;
    _p(playerId).calls.add('dispose');
  }

  @override
  Future<void> play(int playerId) async {
    _p(playerId).calls.add('play');
    _p(playerId).events.add(VideoEvent(eventType: VideoEventType.isPlayingStateUpdate, isPlaying: true));
  }

  @override
  Future<void> pause(int playerId) async {
    _p(playerId).calls.add('pause');
    _p(playerId).events.add(VideoEvent(eventType: VideoEventType.isPlayingStateUpdate, isPlaying: false));
  }

  @override
  Future<void> setVolume(int playerId, double volume) async => _p(playerId).calls.add('volume:$volume');
  @override
  Future<void> seekTo(int playerId, Duration position) async => _p(playerId).calls.add('seek:${position.inSeconds}');
  @override
  Future<Duration> getPosition(int playerId) async => Duration.zero;
  @override
  Future<void> setLooping(int playerId, bool looping) async {}
  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}
  @override
  Future<void> setMixWithOthers(bool mixWithOthers) async {}
  @override
  Widget buildView(int playerId) => SizedBox.expand(key: ValueKey('fake-video-view-$playerId'));
}

/// The post read used to renew a link: the server's answer per call.
///
/// Renewal attempts are counted against an explicit budget: past it the read is
/// refused at once and [overBudget] is set, so a renewal loop ends promptly and
/// deterministically (the test fails on the count, never on a runner timeout).
class _Repo implements AppRepository {
  _Repo(this.answer);
  final Future<dynamic> Function(String path) answer;
  static const budget = 3;
  final reads = <String>[];
  bool overBudget = false;
  @override
  Future<dynamic> request(String path, {String method = 'GET', Object? body, Json? query, bool authenticated = true, CancelToken? cancel}) {
    reads.add(path);
    if (reads.length > budget) {
      overBudget = true;
      return Future.error(StateError('renewal budget exceeded'));
    }
    return answer(path);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The real refresher with every renewal counted against an explicit budget: past it
/// the renewal is refused at once and [overBudget] is set, so a renewal loop ends
/// promptly and the test fails on the count (never on a runner timeout).
class _CountingRefresher extends ProtectedLinkRefresher {
  _CountingRefresher(_Repo repo) : super((path) => repo.request(path), protectedMedia, reuseFor: Duration.zero);
  static const budget = 3;
  int renewals = 0;
  bool overBudget = false;
  @override
  Future<String?> renew(ProtectedMediaSource source, PrivateLink link) async {
    renewals++;
    if (renewals > budget) {
      overBudget = true;
      return null;
    }
    return super.renew(source, link);
  }
}

/// Records anything the app would open outside itself (browser, external player).
class _Launcher extends UrlLauncherPlatform {
  @override
  get linkDelegate => null;
  final launched = <String>[];
  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    launched.add(url);
    return true;
  }
}

/// A refresher WITHOUT its own staff-link refusal: it would renew anything. Used to show
/// the widget's own guard holds on its own.
class _PermissiveRefresher extends ProtectedLinkRefresher {
  _PermissiveRefresher() : super((_) async => {}, protectedMedia);
  int asked = 0;
  @override
  Future<String?> renew(ProtectedMediaSource source, PrivateLink link) async {
    asked++;
    return link1ForTest;
  }
}

/// The composer's repository: uploads and posts recorded; uploads can be held or fail.
class _Api extends DioRepository {
  _Api() : super(baseUrl: 'https://test.invalid/api/v1', store: SecureSessionStore());
  final uploads = <({String path, String endpoint, CancelToken? cancel})>[];
  final bodies = <Object?>[];
  Completer<Json>? hold;
  int failures = 0;
  @override
  Future<Json> upload(String path, {String? fileName, void Function(int, int)? progress, String endpoint = 'media/upload', CancelToken? cancel}) async {
    uploads.add((path: path, endpoint: endpoint, cancel: cancel));
    progress?.call(5, 10);
    if (failures > 0) {
      failures--;
      throw const AppFailure('The connection was lost. Please try again.');
    }
    final held = hold;
    if (held != null) {
      cancel?.whenCancel.then((_) {
        if (!held.isCompleted) held.completeError(const AppFailure('Request canceled.', code: 'CANCELED'));
      });
      return held.future;
    }
    return {'url': endpoint.contains('purpose=post') ? ref : 'https://cdn.example/videos/$userA/$fileId.mp4'};
  }

  @override
  Future<dynamic> request(String path, {String method = 'GET', Object? body, Json? query, bool authenticated = true, CancelToken? cancel, bool cached = false}) async {
    if (method == 'POST') bodies.add(body);
    return {'_id': 'p1'};
  }
}

void main() {
  late FakeVideoPlatform platform;
  setUp(() {
    platform = FakeVideoPlatform();
    VideoPlayerPlatform.instance = platform;
    protectedMedia.useAccount(userA);
  });
  tearDown(() => protectedMedia.useAccount(null));

  Future<void> show(WidgetTester tester, Widget child, {AppRepository? repo, ProtectedMediaSource? source = const ProtectedMediaSource.post('p1')}) async {
    final body = source == null ? child : ProtectedMediaScope(source: source, child: child);
    await tester.pumpWidget(
      RepositoryProvider<AppRepository>.value(
        value: repo ?? _Repo((_) async => {}),
        child: MaterialApp(home: Scaffold(body: SingleChildScrollView(child: body))),
      ),
    );
  }

  /// The player's release finishes outside the test's fake time (its event stream is closed for real).
  Future<void> released(WidgetTester tester) async {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(seconds: 1)); // the visibility check's last timer
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await released(tester);
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  group('video media and checks', () {
    test('videos are told apart by extension and stored category; images are not videos', () {
      expect(isVideoMedia(link()), isTrue);
      expect(isVideoMedia(ref), isTrue);
      expect(isVideoMedia('/api/v1/post-media/videos/$userA/$fileId.mov'), isTrue);
      expect(isVideoMedia('https://cdn.example/videos/$userA/$fileId.MP4'), isTrue);
      expect(isVideoMedia('/tmp/recording.webm'), isTrue);
      expect(isVideoMedia('https://cdn.example/images/$userA/$fileId.webp'), isFalse);
      expect(isVideoMedia(link().replaceAll('m.mp4', 'm.webp')), isFalse);
      expect(isVideoMedia(''), isFalse);
    });

    test('format, size and duration are checked before any upload (the server checks again)', () {
      expect(postVideoProblem(path: '/v.mp4', bytes: 1000, duration: const Duration(seconds: 30)), isNull);
      expect(postVideoProblem(path: '/v.MOV', bytes: 1000), isNull, reason: 'unknown duration: the server decides');
      expect(postVideoProblem(path: '/v.avi', bytes: 1000), contains('format'));
      expect(postVideoProblem(path: '/v.mp4', bytes: 0), contains('could not be read'));
      expect(postVideoProblem(path: '/v.mp4', bytes: postVideoMaxBytes + 1), contains('too large'));
      expect(postVideoProblem(path: '/v.mp4', bytes: postVideoMaxBytes), isNull);
      expect(postVideoProblem(path: '/v.mp4', bytes: 10, duration: postVideoMaxDuration + const Duration(seconds: 1)), contains('too long'));
      expect(postVideoProblem(path: '/v.mp4', bytes: 10, duration: postVideoMaxDuration), isNull);
    });

    test('one video plays at a time', () {
      final paused = <String>[];
      final c = VideoPlaybackCoordinator.instance;
      c.claim('a', () => paused.add('a'));
      c.claim('b', () => paused.add('b'));
      expect(paused, ['a']);
      c.claim('b', () => paused.add('b'));
      expect(paused, ['a'], reason: 'the same video claiming again pauses nothing');
      c.release('a');
      expect(c.owner, 'b');
      c.release('b');
      expect(c.owner, isNull);
    });
  });

  group('in-app playback', () {
    testWidgets('nothing is requested until play; then the link plays in the app, with pause, mute and seek', (tester) async {
      await show(tester, BrandImage(link(), height: 200));
      expect(platform.players, isEmpty, reason: 'no download while scrolling');
      expect(find.bySemanticsLabel('Play video'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('post-video-start')));
      await settle(tester);
      expect(platform.sources, [postMediaUrlForTest(link())]);
      expect(platform.last.calls, containsAllInOrder(['volume:1.0', 'play']));
      expect(find.byKey(const ValueKey('fake-video-view-1')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('post-video-mute')));
      await tester.pump();
      expect(platform.last.calls, contains('volume:0.0'));
      expect(find.byTooltip('Unmute video'), findsOneWidget);
      final slider = tester.widget<Slider>(find.byKey(const ValueKey('post-video-seek')));
      slider.onChanged!(21000);
      await tester.pump();
      expect(platform.last.calls, contains('seek:21'));
      expect(find.textContaining('/ 0:42'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('post-video-play-pause')));
      await tester.pump();
      expect(platform.last.calls.last, 'pause');
      await finish(tester);
      expect(platform.last.disposed, isTrue, reason: 'leaving the screen releases the player');
    });

    testWidgets('starting a second video pauses the first', (tester) async {
      await show(tester, Column(children: [BrandImage(link(), height: 150), BrandImage(link(sig: 'b3RoZXI'), height: 150)]));
      await tester.tap(find.byKey(const ValueKey('post-video-start')).first);
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('post-video-start')).last);
      await settle(tester);
      expect(platform.players, hasLength(2));
      expect(platform.players.first.calls.last, 'pause');
      expect(platform.players.last.calls.last, 'play');
      await finish(tester);
    });

    testWidgets('the app going to the background pauses playback', (tester) async {
      await show(tester, BrandImage(link(), height: 200));
      await tester.tap(find.byKey(const ValueKey('post-video-start')));
      await settle(tester);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(platform.last.calls.last, 'pause');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await finish(tester);
    });

    testWidgets('signing out or another account stops and drops the player at once', (tester) async {
      await show(tester, BrandImage(link(), height: 200));
      await tester.tap(find.byKey(const ValueKey('post-video-start')));
      await settle(tester);
      final first = platform.last;
      protectedMedia.useAccount(userB);
      await settle(tester);
      await released(tester);
      expect(first.disposed, isTrue);
      expect(find.byKey(const ValueKey('fake-video-view-1')), findsNothing);
      expect(find.bySemanticsLabel('Play video'), findsOneWidget);
      await finish(tester);
    });

    testWidgets('an expired link is renewed through the post before any request; the expired link is never played', (tester) async {
      final fresh = link(e: 2100000000);
      final repo = _Repo((_) async => {'_id': 'p1', 'media': [fresh]});
      await show(tester, BrandImage(link(e: 1), height: 200), repo: repo);
      await tester.tap(find.byKey(const ValueKey('post-video-start')));
      await settle(tester);
      expect(repo.reads, ['posts/p1']);
      expect(platform.sources, [postMediaUrlForTest(fresh)]);
      await finish(tester);
    });

    testWidgets('a link minted for another account is never requested: the post is read for this one', (tester) async {
      final repo = _Repo((_) async => {'_id': 'p1', 'media': [link(user: userB, e: 2100000000)]});
      await show(tester, BrandImage(link(user: userB), height: 200), repo: repo);
      await tester.tap(find.byKey(const ValueKey('post-video-start')));
      await settle(tester);
      expect(repo.reads, ['posts/p1']);
      expect(platform.players, isEmpty, reason: 'another account\'s link is never handed to the player');
      expect(find.text('This video is unavailable.'), findsOneWidget);
      await finish(tester);
    });

    testWidgets('access ended (blocked, left the clan, removed): one post read, then unavailable; no loop, no browser', (tester) async {
      platform.failInit = true;
      final repo = _Repo((_) async => throw const AppFailure('gone', status: 404));
      await show(tester, BrandImage(link(), height: 200), repo: repo);
      await tester.tap(find.byKey(const ValueKey('post-video-start')));
      await settle(tester);
      expect(platform.players, hasLength(1));
      expect(repo.reads, ['posts/p1']);
      expect(find.text('This video is unavailable.'), findsOneWidget);
      await settle(tester);
      expect(repo.reads, hasLength(1), reason: 'never retried on its own');
      await finish(tester);
    });

    testWidgets('a link refused mid-playback is renewed once and playback resumes where it was; a second refusal stops', (tester) async {
      final fresh = link(e: 2100000000);
      final repo = _Repo((_) async => {'_id': 'p1', 'media': [fresh]});
      await show(tester, BrandImage(link(), height: 200), repo: repo);
      await tester.tap(find.byKey(const ValueKey('post-video-start')));
      await settle(tester);
      platform.last.events.add(VideoEvent(eventType: VideoEventType.isPlayingStateUpdate, isPlaying: true));
      platform.last.events.addError(PlatformException(code: 'VideoError', message: 'HTTP 404'));
      await settle(tester);
      expect(repo.reads, ['posts/p1']);
      expect(platform.sources, [postMediaUrlForTest(link()), postMediaUrlForTest(fresh)]);
      await released(tester);
      expect(platform.players.first.disposed, isTrue);
      expect(platform.last.calls, contains('play'));
      platform.last.events.addError(PlatformException(code: 'VideoError', message: 'HTTP 404'));
      await settle(tester);
      expect(repo.reads, hasLength(1), reason: 'one renewal per link');
      expect(find.text('This video is unavailable.'), findsOneWidget);
      await finish(tester);
    });

    // V8: one renewal per refusal sequence (PostVideo.maxRenewals), counted explicitly.
    testWidgets('renewal budget: an expired link renewed into another expired link is renewed once, then unavailable', (tester) async {
      expect(PostVideo.maxRenewals, 1, reason: 'production limit unchanged');
      final repo = _Repo((_) async => {'_id': 'p1', 'media': [link(e: 2)]});
      final refresher = _CountingRefresher(repo);
      await show(tester, PostVideo(link(e: 1), height: 200, refresher: refresher), repo: repo);
      await tester.tap(find.byKey(const ValueKey('post-video-start')));
      await settle(tester);
      await settle(tester);
      expect(refresher.overBudget, isFalse, reason: 'renewal attempts exceeded the budget: a loop');
      expect(refresher.renewals, 1, reason: 'exactly one renewal');
      expect(repo.reads, ['posts/p1']);
      expect(platform.players, isEmpty, reason: 'an expired link is never requested');
      expect(find.text('This video is unavailable.'), findsOneWidget);
      await finish(tester);
    });

    testWidgets('renewal budget: a link refused on every request (revoked) is renewed once per sequence, then stops; no public fallback', (tester) async {
      platform.failInit = true;
      var minted = 0;
      final repo = _Repo((_) async => {'_id': 'p1', 'media': [link(e: 2100000000 + ++minted)]});
      final refresher = _CountingRefresher(repo);
      await show(tester, PostVideo(link(), height: 200, refresher: refresher), repo: repo);
      await tester.tap(find.byKey(const ValueKey('post-video-start')));
      await settle(tester);
      await settle(tester);
      expect(refresher.overBudget, isFalse, reason: 'renewal attempts exceeded the budget: a loop');
      expect(refresher.renewals, 1, reason: 'exactly one renewal');
      expect(platform.players, hasLength(2), reason: 'the first link, then the one renewed link');
      expect(platform.sources.every((u) => u!.contains('/api/v1/post-media/open/')), isTrue, reason: 'never a public URL');
      expect(find.text('This video is unavailable.'), findsOneWidget);
      // A member's tap starts one new sequence (one more renewal), never a loop.
      await tester.tap(find.text('Try again'));
      await settle(tester);
      await settle(tester);
      expect(refresher.overBudget, isFalse);
      expect(refresher.renewals, 2);
      expect(platform.sources.every((u) => u!.contains('/api/v1/post-media/open/')), isTrue);
      expect(find.text('This video is unavailable.'), findsOneWidget);
      await finish(tester);
    });

    testWidgets('a link that expired while paused is renewed before playback resumes; access is checked again', (tester) async {
      var now = DateTime.fromMillisecondsSinceEpoch(1900000000 * 1000);
      final fresh = link(e: 2100000000);
      final repo = _Repo((_) async => {'_id': 'p1', 'media': [fresh]});
      await show(tester, PostVideo(link(), height: 200, clock: () => now), repo: repo);
      await tester.tap(find.byKey(const ValueKey('post-video-start')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('post-video-play-pause')));
      await tester.pump();
      expect(platform.last.calls.last, 'pause');
      now = DateTime.fromMillisecondsSinceEpoch(2050000000 * 1000);
      await tester.tap(find.byKey(const ValueKey('post-video-play-pause')));
      await settle(tester);
      expect(repo.reads, ['posts/p1']);
      expect(platform.sources, [postMediaUrlForTest(link()), postMediaUrlForTest(fresh)]);
      expect(platform.last.calls, contains('play'));
      expect(platform.players.first.calls.where((c) => c == 'play'), hasLength(1), reason: 'the expired link is not resumed');
      await finish(tester);
    });

    testWidgets('a video scrolled out of view pauses', (tester) async {
      await show(tester, BrandImage(link(), height: 200));
      await tester.tap(find.byKey(const ValueKey('post-video-start')));
      await settle(tester);
      expect(platform.last.calls.last, 'play');
      final detector = tester.widget<VisibilityDetector>(find.byType(VisibilityDetector));
      detector.onVisibilityChanged!(VisibilityInfo(key: detector.key!, size: const Size(300, 200), visibleBounds: Rect.zero));
      await tester.pump();
      expect(platform.last.calls.last, 'pause');
      await finish(tester);
    });

    testWidgets('a staff case link is never renewed here', (tester) async {
      platform.failInit = true;
      final payload = base64Url.encode(utf8.encode(jsonEncode({'r': ref, 'u': userA, 'v': 0, 's': 's1', 'e': 2000000000, 'g': 'case:x'}))).replaceAll('=', '');
      final repo = _Repo((_) async => {});
      await show(tester, BrandImage('/api/v1/post-media/open/$payload.c2ln/m.mp4', height: 200), repo: repo);
      await tester.tap(find.byKey(const ValueKey('post-video-start')));
      await settle(tester);
      expect(repo.reads, isEmpty);
      expect(find.text('This video is unavailable.'), findsOneWidget);
      await finish(tester);
    });

    testWidgets('a public video that cannot be reached offers a retry (no renewal needed)', (tester) async {
      platform.failInit = true;
      await show(tester, const BrandImage('https://cdn.example/videos/$userA/$fileId.mp4', height: 200), source: null);
      await tester.tap(find.byKey(const ValueKey('post-video-start')));
      await settle(tester);
      expect(find.text('Could not play this video.'), findsOneWidget);
      platform.failInit = false;
      await tester.tap(find.text('Try again'));
      await settle(tester);
      expect(platform.players, hasLength(2));
      expect(platform.last.calls, contains('play'));
      await finish(tester);
    });
  });

  // V9: staff case links are renewed only through their case. Three independent guards
  // (defence in depth): the player's own check, the refresher's refusal of a staff link,
  // and the refresher's refusal of a staff link handed back by an ordinary post read.
  group('staff case links (defence in depth)', () {
    testWidgets('guard 1 alone: the player never asks for a staff link to be renewed, even with a refresher that would', (tester) async {
      platform.failInit = true;
      final refresher = _PermissiveRefresher();
      await show(tester, PostVideo(staffLink(e: 1), height: 200, refresher: refresher));
      await tester.tap(find.byKey(const ValueKey('post-video-start')));
      await settle(tester);
      expect(refresher.asked, 0);
      expect(platform.players, isEmpty, reason: 'an expired staff link is not requested either');
      expect(find.text('This video is unavailable.'), findsOneWidget);
      await finish(tester);
    });

    test('guard 2 alone: the refresher refuses to renew a staff link through an ordinary post read', () async {
      final reads = <String>[];
      final refresher = ProtectedLinkRefresher((path) async {
        reads.add(path);
        return {'_id': 'p1', 'media': [link1ForTest]};
      }, protectedMedia);
      expect(await refresher.renew(const ProtectedMediaSource.post('p1'), readPrivateLink(staffLink())!), isNull);
      expect(reads, isEmpty, reason: 'no ordinary post route is read for a staff link');
    });

    test('guard 3 alone: a staff link handed back by an ordinary post read is never accepted', () async {
      final refresher = ProtectedLinkRefresher((path) async => {'_id': 'p1', 'media': [staffLink(e: 2100000000)]}, protectedMedia);
      expect(await refresher.renew(const ProtectedMediaSource.post('p1'), readPrivateLink(link())!), isNull);
    });

    testWidgets('a staff link is never logged, stored or opened outside the app', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final launcher = _Launcher();
      final saved = UrlLauncherPlatform.instance;
      UrlLauncherPlatform.instance = launcher;
      final logged = <String>[];
      final print = debugPrint;
      debugPrint = (String? m, {int? wrapWidth}) => logged.add(m ?? '');
      try {
        await show(tester, BrandImage(staffLink(), height: 200));
        await tester.tap(find.byKey(const ValueKey('post-video-start')));
        await settle(tester);
        expect(platform.sources, [postMediaUrlForTest(staffLink())], reason: 'played in the app');
        platform.last.events.addError(PlatformException(code: 'VideoError', message: 'HTTP 404'));
        await settle(tester);
        await tester.tap(find.text('Try again'));
        await settle(tester);
        expect(launcher.launched, isEmpty, reason: 'never opened in a browser or external player');
        expect(logged.where((m) => m.contains('/post-media/open/')), isEmpty);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getKeys().map(prefs.get).where((v) => '$v'.contains('/post-media/')), isEmpty);
        await finish(tester);
      } finally {
        debugPrint = print;
        UrlLauncherPlatform.instance = saved;
      }
    });
  });

  group('composer', () {
    late Directory dir;
    late File clip, avi, big;
    late Map<String, int> sizes;
    setUpAll(() {
      dir = Directory.systemTemp.createTempSync('post4d');
      clip = File('${dir.path}/clip.mp4')..writeAsBytesSync(List.filled(2048, 1));
      avi = File('${dir.path}/clip.avi')..writeAsBytesSync(List.filled(2048, 1));
      big = File('${dir.path}/big.mov');
      final raf = big.openSync(mode: FileMode.write)..setPositionSync(postVideoMaxBytes + 10)..writeByteSync(0);
      raf.closeSync();
      sizes = {for (final f in [clip, avi, big]) f.path: f.lengthSync()};
    });
    tearDownAll(() => dir.deleteSync(recursive: true));

    late _Api api;
    late List<ImageSource> asked;
    Future<void> open(WidgetTester tester, {String path = '', Duration? duration = const Duration(seconds: 30), String? clanId}) async {
      SharedPreferences.setMockInitialValues({});
      api = _Api();
      asked = [];
      PostEditorState.pickVideo = (source) async {
        asked.add(source);
        return path.isEmpty ? clip.path : path;
      };
      PostEditorState.videoDuration = (_) async => duration;
      // Real file sizes, read outside the widget test's fake time.
      PostEditorState.videoSize = (p) async => sizes[p] ?? 0;
      await tester.pumpWidget(
        RepositoryProvider<AppRepository>.value(
          value: api,
          child: BlocProvider<AuthCubit>(
            create: (_) => AuthCubit(api),
            child: MaterialApp(home: Scaffold(body: PostEditor(clanId: clanId))),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> addVideo(WidgetTester tester, {String choice = 'Choose a video'}) async {
      await tester.ensureVisible(find.byKey(const ValueKey('composer-add-video')));
      await tester.tap(find.byKey(const ValueKey('composer-add-video')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(choice));
      await settle(tester);
    }

    Future<void> incognito(WidgetTester tester) async {
      await tester.ensureVisible(find.text('Public Identity'));
      await tester.tap(find.text('Public Identity'));
      await tester.pumpAndSettle();
    }

    Future<void> audience(WidgetTester tester, String value) async {
      await tester.ensureVisible(find.byIcon(Icons.public_rounded).first);
      await tester.tap(find.byIcon(Icons.public_rounded).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text(postVisibilityLabel(value)).last);
      await tester.pumpAndSettle();
    }

    Future<Map> publish(WidgetTester tester) async {
      await tester.enterText(find.byType(TextField).first, 'A clip from the walk.');
      await tester.pump();
      await tester.ensureVisible(find.text('Share with the pack'));
      await tester.tap(find.text('Share with the pack'));
      await settle(tester);
      return api.bodies.whereType<Map>().last;
    }

    testWidgets('a recorded video is uploaded privately for an anonymous post, previewed from the device, and posted by reference', (tester) async {
      await open(tester);
      await incognito(tester);
      await addVideo(tester, choice: 'Record a video');
      expect(asked, [ImageSource.camera]);
      expect(api.uploads.single.endpoint, 'media/upload?purpose=post');
      expect(api.uploads.single.cancel, isNotNull);
      expect(find.bySemanticsLabel(RegExp('Video 1 of 1')), findsOneWidget);
      expect(find.text('Preview video'), findsOneWidget);
      await tester.tap(find.text('Preview video'));
      await settle(tester);
      expect(platform.last.uri, Uri.file(clip.path).toString(), reason: 'the preview plays the device file, not a network copy');
      expect(find.text('Video added'), findsOneWidget);
      final sent = await publish(tester);
      expect(sent['isAnonymous'], isTrue);
      expect(sent['media'], [ref]);
      expect(jsonEncode(sent), isNot(contains('https://')));
      expect(jsonEncode(sent), isNot(contains(userA)));
      await finish(tester);
    });

    testWidgets('D-P4D-1: a public post\'s video is uploaded privately too and posted by reference; one video per post', (tester) async {
      await open(tester);
      await addVideo(tester);
      expect(asked, [ImageSource.gallery]);
      expect(api.uploads.single.endpoint, 'media/upload?purpose=post', reason: 'never a public object, even for a public post');
      final tile = tester.widget<ListTile>(find.byKey(const ValueKey('composer-add-video')));
      expect(tile.onTap, isNull, reason: 'a second video cannot be added');
      // Not awaited: were a second video allowed, the picker sheet would wait for a choice.
      unawaited(tester.state<PostEditorState>(find.byType(PostEditor)).addVideo());
      await tester.pumpAndSettle();
      expect(find.text('Record a video'), findsNothing, reason: 'no picker for a second video');
      expect(find.text('A post can have one video.'), findsOneWidget);
      expect(asked, [ImageSource.gallery], reason: 'the picker is not opened for a second video');
      expect(api.uploads, hasLength(1));
      await finish(tester);
    });

    testWidgets('D-P4D-1: a signed public post is posted with the private reference; no public copy exists to leak', (tester) async {
      await open(tester);
      await addVideo(tester);
      final sent = await publish(tester);
      expect(sent['visibility'], 'public');
      expect(sent['isAnonymous'], isFalse);
      expect(sent['media'], [ref]);
      expect(api.uploads.map((u) => u.endpoint), ['media/upload?purpose=post']);
      expect(jsonEncode(sent), isNot(contains('https://')));
      await finish(tester);
    });

    for (final change in ['anonymous', 'private', 'clan']) {
      testWidgets('D-P4D-1: public → $change after the video was added: the same private upload is posted; nothing uploaded again, nothing public', (tester) async {
        await open(tester, clanId: change == 'clan' ? 'cccccccccccccccccccccccc' : null);
        await addVideo(tester);
        if (change == 'anonymous') {
          await incognito(tester);
        } else {
          await audience(tester, change);
        }
        final sent = await publish(tester);
        expect(api.uploads.map((u) => u.endpoint), ['media/upload?purpose=post'], reason: 'one private upload only');
        expect(sent['media'], [ref]);
        if (change == 'anonymous') {
          expect(sent['isAnonymous'], isTrue);
          expect(jsonEncode(sent), isNot(contains(userA)));
        } else {
          expect(sent['visibility'], change);
        }
        await finish(tester);
      });
    }

    testWidgets('a video that is too long, too large or in another format is refused before upload', (tester) async {
      await open(tester, duration: const Duration(minutes: 4));
      await addVideo(tester);
      expect(find.textContaining('too long'), findsOneWidget);
      await open(tester, path: big.path);
      await addVideo(tester);
      expect(find.textContaining('too large'), findsOneWidget);
      await open(tester, path: avi.path);
      await addVideo(tester);
      expect(find.textContaining('not supported'), findsOneWidget);
      expect(api.uploads, isEmpty);
      await finish(tester);
    });

    testWidgets('an upload can be canceled: nothing is attached and no error is shown', (tester) async {
      await open(tester);
      api.hold = Completer<Json>();
      await addVideo(tester);
      expect(find.text('Uploading your video…'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('cancel-video-upload')));
      await settle(tester);
      expect(api.uploads.single.cancel!.isCancelled, isTrue);
      expect(find.text('Uploading your video…'), findsNothing);
      expect(find.text('Video upload canceled.'), findsOneWidget);
      expect(find.byKey(const ValueKey('retry-video-upload')), findsNothing);
      expect(find.text('Record or choose one, up to 3 minutes'), findsOneWidget);
      await finish(tester);
    });

    testWidgets('a failed upload keeps nothing and can be tried again with the same file', (tester) async {
      await open(tester);
      api.failures = 1;
      await addVideo(tester);
      expect(find.textContaining('connection was lost'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const ValueKey('retry-video-upload')));
      await tester.tap(find.byKey(const ValueKey('retry-video-upload')));
      await settle(tester);
      expect(api.uploads.map((u) => u.path), [clip.path, clip.path]);
      expect(find.text('Video added'), findsOneWidget);
      await finish(tester);
    });
  });
}

/// The URL the player is given: the API origin plus the link (as `postMediaUrl` builds it).
String postMediaUrlForTest(String link) => Uri.parse(postMediaUrl(link)).toString();

/// An ordinary member's fresh link (what a permissive renewal would hand back).
final link1ForTest = link(e: 2100000000);

String staffLink({int e = 2000000000}) =>
    '/api/v1/post-media/open/${base64Url.encode(utf8.encode(jsonEncode({'r': ref, 'u': userA, 'v': 0, 's': 's1', 'e': e, 'g': 'case:c1'}))).replaceAll('=', '')}.c2ln/m.mp4';

