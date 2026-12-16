import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:twon_mobile/core/ad_tracking.dart';
import 'package:twon_mobile/core/api.dart';
import 'package:twon_mobile/core/models.dart';
import 'package:twon_mobile/core/responsive_media.dart';
import 'package:twon_mobile/features/feed/feed_pages.dart';
import 'package:twon_mobile/shared/widgets.dart';
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';
import 'package:visibility_detector/visibility_detector.dart';

/// MX-1a: a sponsored ad counts an impression only once its image has been
/// decoded and it has been at least half visible, in the foreground, for one
/// continuous second; a creative that cannot be shown is hidden and can never
/// be clicked; tracking retries are bounded and reuse the same signed token.

const _owner = '65f0000000000000000000cd';
const _uuid = '123e4567-e89b-42d3-a456-426614174000';
const image = 'https://d111.cloudfront.net/images/$_owner/$_uuid.webp';
const responsive = 'https://d111.cloudfront.net/images/$_owner/${_uuid}_r.webp';
const token = 'test-delivery-token-1'; // opaque to the client
const creativeId = 'aaaaaaaaaaaaaaaaaaaaaaaa';

Json sampleAd({String imageUrl = image, String deliveryToken = token}) => {
  '_id': creativeId,
  'advertiserName': 'Acme Coffee',
  'headline': 'Fresh coffee',
  'body': 'Brewed daily',
  'cta': 'Learn more',
  'destinationUrl': 'https://acme.test/',
  'imageUrl': imageUrl,
  'deliveryToken': deliveryToken,
};

/// A scripted API: one ad from `ads/delivery`, and `ads/track` answers taken
/// from [trackScript] (a Json result, or an [AppFailure] to throw).
class AdApi implements AppRepository {
  AdApi({Json? ad, List<Object>? trackScript})
    : ad = ad ?? sampleAd(),
      trackScript = trackScript ?? [];
  Json? ad;
  final List<Object> trackScript;
  var deliveryCalls = 0;
  final tracks = <Json>[];
  final methods = <String>[];
  Completer<void>? deliveryGate;
  Completer<void>? trackGate;

  List<Json> events(String event) =>
      tracks.where((t) => t['event'] == event).toList();

  @override
  Future<dynamic> request(
    String path, {
    String method = 'GET',
    Object? body,
    Json? query,
    bool authenticated = true,
    CancelToken? cancel,
  }) async {
    if (path == 'ads/delivery') {
      deliveryCalls++;
      await deliveryGate?.future;
      return ad == null ? <Json>[] : [ad];
    }
    if (path == 'ads/track') {
      methods.add(method); // asserted by tests, not here (inside a pump)
      tracks.add(Map.of(body as Json));
      await trackGate?.future;
      final next = trackScript.isEmpty
          ? <String, dynamic>{'charged': 0.002, 'recorded': true}
          : trackScript.removeAt(0);
      if (next is AppFailure) throw next;
      return next;
    }
    throw StateError('unexpected $path');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Test creative for the slot's seam: the test decides when it has loaded.
class FakeCreative {
  final results = <ValueChanged<bool>>[];
  String? url;
  Widget build(BuildContext _, String url, ValueChanged<bool> onResult) {
    this.url = url;
    results.add(onResult);
    return const SizedBox(height: 190, width: double.infinity);
  }

  void result(bool loaded) => results.last(loaded);
}

class RecordingLauncher extends UrlLauncherPlatform {
  @override
  get linkDelegate => null;
  final launched = <String>[];
  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    launched.add(url);
    return true;
  }
}

/// An image completer the test drives: pending until [decode] or [fail].
class TestCompleter extends ImageStreamCompleter {
  Future<void> decode() async =>
      setImage(ImageInfo(image: await createTestImage(width: 4, height: 3)));
  void fail() => reportError(exception: StateError('decode failed'));
}

/// Puts [completer] in the image cache under the exact key `CachedNetworkImage`
/// (and the MX-1a listener) resolve for [url] at [cacheWidth].
TestCompleter seed(String url, {int? cacheWidth}) {
  final completer = TestCompleter();
  Object? key;
  ResizeImage.resizeIfNeeded(
    cacheWidth,
    null,
    CachedNetworkImageProvider(url),
  ).obtainKey(ImageConfiguration.empty).then((value) => key = value);
  expect(key, isNotNull, reason: 'keys of these providers are synchronous');
  imageCache.putIfAbsent(key!, () => completer);
  return completer;
}

final _listenerFinder = find.byWidgetPredicate(
  (w) => w.runtimeType.toString() == '_ImageResultListener',
);

Future<ScrollController> pumpSlot(
  WidgetTester tester,
  AdApi api, {
  FakeCreative? creative,
  double textScale = 1,
}) async {
  final scroll = ScrollController();
  await tester.pumpWidget(
    RepositoryProvider<AppRepository>.value(
      value: api,
      child: MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale)),
          child: child!,
        ),
        home: Scaffold(
          body: ListView(
            controller: scroll,
            children: [
              SponsoredSlot(creativeBuilder: creative?.build),
              const SizedBox(height: 3000),
            ],
          ),
        ),
      ),
    ),
  );
  await tester.pump(); // delivery resolves
  await tester.pump(); // ad shown and painted
  await tester.pump(); // first visibility report delivered
  return scroll;
}

/// Advances time and lets pending tracking requests complete.
Future<void> wait(WidgetTester tester, int milliseconds) async {
  await tester.pump(Duration(milliseconds: milliseconds));
  await tester.pump();
}

Finder get cta => find.widgetWithText(FilledButton, 'Learn more');
bool ctaEnabled(WidgetTester tester) =>
    tester.widget<FilledButton>(cta).onPressed != null;

void main() {
  setUp(() {
    VisibilityDetectorController.instance.updateInterval = Duration.zero;
    AdEventReporter.instance.reset();
  });
  tearDown(() {
    imageCache.clear();
    imageCache.clearLiveImages();
  });

  group('image decode (BrandImage onImageResult)', () {
    testWidgets('without a callback the widget is unchanged', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: BrandImage(image, width: 300)),
      );
      expect(_listenerFinder, findsNothing);
      final plain = tester.widget<CachedNetworkImage>(
        find.byType(CachedNetworkImage),
      );
      expect(plain.imageBuilder, isNull);
      await tester.pumpWidget(
        MaterialApp(
          home: BrandImage(image, width: 300, onImageResult: (_) {}),
        ),
      );
      final observed = tester.widget<CachedNetworkImage>(
        find.byType(CachedNetworkImage),
      );
      // Same image, size and decode width with the callback: nothing visual changes.
      expect(observed.imageUrl, plain.imageUrl);
      expect(observed.memCacheWidth, plain.memCacheWidth);
      expect(observed.height, plain.height);
      expect(observed.fit, plain.fit);
      expect(observed.imageBuilder, isNull);
    });

    testWidgets(
      'reports true only once decoded, not while the response is pending',
      (tester) async {
        final completer = seed(image);
        final results = <bool>[];
        await tester.pumpWidget(
          MaterialApp(
            home: BrandImage(
              image,
              width: double.infinity,
              onImageResult: results.add,
            ),
          ),
        );
        await tester.pump(const Duration(seconds: 5));
        expect(results, isEmpty, reason: 'loading is not displayed');
        await tester.runAsync(completer.decode);
        await tester.pump();
        expect(results, [true]);
        await tester.pump(const Duration(seconds: 1));
        expect(results, [true], reason: 'reported once');
      },
    );

    testWidgets('falls back from the variant to the main image like the widget', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.resetDevicePixelRatio);
      final width = decodeWidth(300, 2);
      final variant = responsiveImageUrl(responsive, 600);
      expect(variant, endsWith('_r_w640.webp'));
      final variantLoad = seed(variant, cacheWidth: width);
      final mainLoad = seed(responsive, cacheWidth: width);
      final results = <bool>[];
      await tester.pumpWidget(
        MaterialApp(
          home: BrandImage(responsive, width: 300, onImageResult: results.add),
        ),
      );
      variantLoad.fail();
      await tester.pump();
      expect(results, isEmpty, reason: 'the main image is still to try');
      await tester.runAsync(mainLoad.decode);
      await tester.pump();
      expect(results, [true]);
    });

    testWidgets('reports false when the variant and the main image both fail', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.resetDevicePixelRatio);
      final width = decodeWidth(300, 2);
      final variantLoad = seed(responsiveImageUrl(responsive, 600), cacheWidth: width);
      final mainLoad = seed(responsive, cacheWidth: width);
      final results = <bool>[];
      await tester.pumpWidget(
        MaterialApp(
          home: BrandImage(responsive, width: 300, onImageResult: results.add),
        ),
      );
      variantLoad.fail();
      mainLoad.fail();
      await tester.pump();
      expect(results, [false]);
    });

    for (final url in [
      '',
      'not a url',
      '/uploads/demo/ad.png',
      'ftp://media.test/a.png',
      'https://media.test/videos/a.mp4',
      'https://media.test/files/a.pdf',
      '/api/v1/post-media/images/x',
    ]) {
      testWidgets('reports false for an unsupported URL "$url" without loading it', (
        tester,
      ) async {
        final results = <bool>[];
        await tester.pumpWidget(
          MaterialApp(home: BrandImage(url, onImageResult: results.add)),
        );
        await tester.pump();
        expect(results, [false]);
        expect(find.byType(CachedNetworkImage), findsNothing);
        expect(find.text('Play video'), findsNothing);
      });
    }

    testWidgets('a replaced image cancels the old report', (tester) async {
      final first = seed(image);
      const other = 'https://d111.cloudfront.net/images/$_owner/other.webp';
      final second = seed(other);
      final results = <bool>[];
      Widget show(String url) => MaterialApp(
        home: BrandImage(
          url,
          width: double.infinity,
          onImageResult: results.add,
        ),
      );
      await tester.pumpWidget(show(image));
      await tester.pumpWidget(show(other));
      first.fail(); // stale: must not be reported
      await tester.pump();
      expect(results, isEmpty);
      await tester.runAsync(second.decode);
      await tester.pump();
      expect(results, [true]);
    });

    testWidgets('nothing is reported after disposal', (tester) async {
      final completer = seed(image);
      final results = <bool>[];
      await tester.pumpWidget(
        MaterialApp(
          home: BrandImage(
            image,
            width: double.infinity,
            onImageResult: results.add,
          ),
        ),
      );
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(completer.decode);
      await tester.pump();
      expect(results, isEmpty);
    });
  });

  group('impression lifecycle (SponsoredSlot)', () {
    testWidgets('decoded and fully visible for one second: one impression', (
      tester,
    ) async {
      final api = AdApi();
      final creative = FakeCreative();
      await pumpSlot(tester, api, creative: creative);
      creative.result(true);
      await wait(tester, 999);
      expect(api.tracks, isEmpty);
      await wait(tester, 1);
      expect(api.tracks, [
        {
          'creativeId': creativeId,
          'placement': 'feed',
          'deliveryToken': token,
          'event': 'impression',
        },
      ]);
      expect(api.methods, ['POST']);
    });

    testWidgets('a loading placeholder never qualifies', (tester) async {
      final api = AdApi();
      final creative = FakeCreative();
      await pumpSlot(tester, api, creative: creative);
      await wait(tester, 5000);
      expect(api.tracks, isEmpty);
      creative.result(true); // the second starts only now
      await wait(tester, 999);
      expect(api.tracks, isEmpty);
      await wait(tester, 1);
      expect(api.events('impression'), hasLength(1));
    });

    testWidgets('a failed image hides the ad and sends nothing', (tester) async {
      final api = AdApi();
      final creative = FakeCreative();
      await pumpSlot(tester, api, creative: creative);
      expect(find.byType(Card), findsOneWidget);
      creative.result(false);
      await tester.pump();
      expect(find.byType(Card), findsNothing);
      expect(cta, findsNothing);
      await wait(tester, 3000);
      expect(api.tracks, isEmpty);
    });

    testWidgets('a late success after a failure is ignored', (tester) async {
      final api = AdApi();
      final creative = FakeCreative();
      await pumpSlot(tester, api, creative: creative);
      final callback = creative.results.last;
      callback(false);
      await tester.pump();
      callback(true);
      await wait(tester, 3000);
      expect(find.byType(Card), findsNothing);
      expect(api.tracks, isEmpty);
    });

    for (final url in [
      '',
      'https://media.test/videos/a.mp4',
      'https://media.test/files/a.pdf',
      '/uploads/demo/ad.png',
    ]) {
      testWidgets('an unsupported creative "$url" is hidden and never tracked', (
        tester,
      ) async {
        final api = AdApi(ad: sampleAd(imageUrl: url));
        await pumpSlot(tester, api);
        expect(find.byType(Card), findsNothing);
        expect(find.text('Play video'), findsNothing);
        await wait(tester, 3000);
        expect(api.tracks, isEmpty);
      });
    }

    testWidgets('49% visible never counts; 50% does', (tester) async {
      final api = AdApi();
      final creative = FakeCreative();
      final scroll = await pumpSlot(tester, api, creative: creative);
      creative.result(true);
      await tester.pump();
      final height = tester.getSize(find.byType(Card)).height;
      scroll.jumpTo(height * 0.51 + 4); // card margin above
      await tester.pump();
      await wait(tester, 5000);
      expect(api.tracks, isEmpty);
      scroll.jumpTo(height * 0.40);
      await tester.pump();
      await wait(tester, 1000);
      expect(api.events('impression'), hasLength(1));
    });

    testWidgets('an interruption restarts the continuous second', (tester) async {
      final api = AdApi();
      final creative = FakeCreative();
      final scroll = await pumpSlot(tester, api, creative: creative);
      creative.result(true);
      await wait(tester, 900);
      scroll.jumpTo(400); // out of view, still built (cache extent)
      await tester.pump();
      await wait(tester, 200);
      scroll.jumpTo(0);
      await tester.pump();
      await wait(tester, 900);
      expect(api.tracks, isEmpty, reason: '900 ms + 900 ms is not continuous');
      await wait(tester, 100);
      expect(api.events('impression'), hasLength(1));
    });

    testWidgets('background time never counts', (tester) async {
      final api = AdApi();
      final creative = FakeCreative();
      await pumpSlot(tester, api, creative: creative);
      creative.result(true);
      await wait(tester, 500);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await wait(tester, 5000);
      expect(api.tracks, isEmpty);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await wait(tester, 999);
      expect(api.tracks, isEmpty, reason: 'the second restarts on resume');
      await wait(tester, 1);
      expect(api.events('impression'), hasLength(1));
    });

    testWidgets('disposed before the threshold: nothing sent, no timer left', (
      tester,
    ) async {
      final api = AdApi();
      final creative = FakeCreative();
      await pumpSlot(tester, api, creative: creative);
      creative.result(true);
      await wait(tester, 500);
      await tester.pumpWidget(const SizedBox());
      await wait(tester, 3000);
      expect(api.tracks, isEmpty);
      creative.result(true); // a stale callback after disposal is ignored
      await tester.pump();
      expect(tester.takeException(), isNull);
    });

    testWidgets('rebuilds and repeated visibility send one impression', (
      tester,
    ) async {
      final api = AdApi();
      final creative = FakeCreative();
      final scroll = await pumpSlot(tester, api, creative: creative);
      creative.result(true);
      await wait(tester, 1000);
      for (var i = 0; i < 5; i++) {
        scroll.jumpTo(400); // out of view, still built
        await tester.pump();
        scroll.jumpTo(0);
        await tester.pump();
        await wait(tester, 1500);
      }
      expect(api.events('impression'), hasLength(1));
      expect(api.deliveryCalls, 1);
    });

    testWidgets('a slot recreated with the same delivery token does not resend', (
      tester,
    ) async {
      final api = AdApi();
      final creative = FakeCreative();
      final scroll = await pumpSlot(tester, api, creative: creative);
      creative.result(true);
      await wait(tester, 1000);
      scroll.jumpTo(2500); // far enough for the list to dispose the slot
      await tester.pump();
      expect(find.byType(SponsoredSlot), findsNothing);
      scroll.jumpTo(0);
      await tester.pump();
      await tester.pump();
      await tester.pump();
      creative.result(true);
      await wait(tester, 3000);
      expect(api.deliveryCalls, 2);
      expect(api.events('impression'), hasLength(1));
    });

    testWidgets('a slow request is not sent twice while scrolling', (
      tester,
    ) async {
      final api = AdApi()..trackGate = Completer<void>();
      final creative = FakeCreative();
      final scroll = await pumpSlot(tester, api, creative: creative);
      creative.result(true);
      await wait(tester, 1000);
      scroll.jumpTo(400); // out of view, still built
      await tester.pump();
      scroll.jumpTo(0);
      await tester.pump();
      await wait(tester, 2000);
      expect(api.tracks, hasLength(1));
      api.trackGate!.complete();
      await wait(tester, 2000);
      expect(api.tracks, hasLength(1));
    });

    testWidgets('one delivery request even if dependencies change before it returns', (
      tester,
    ) async {
      final api = AdApi()..deliveryGate = Completer<void>();
      final creative = FakeCreative();
      await pumpSlot(tester, api, creative: creative);
      await pumpSlot(tester, api, creative: creative, textScale: 1.3);
      api.deliveryGate!.complete();
      await tester.pump();
      expect(api.deliveryCalls, 1);
    });

    testWidgets('end to end with the real image widget: decoded counts', (
      tester,
    ) async {
      final completer = seed(image);
      final api = AdApi();
      await pumpSlot(tester, api);
      await wait(tester, 3000);
      expect(api.tracks, isEmpty, reason: 'not decoded yet');
      await tester.runAsync(completer.decode);
      await tester.pump();
      await wait(tester, 1000);
      expect(api.events('impression'), hasLength(1));
    });

    testWidgets('end to end with the real image widget: failure hides the ad', (
      tester,
    ) async {
      final completer = seed(image);
      final api = AdApi();
      await pumpSlot(tester, api);
      completer.fail();
      await tester.pump();
      await tester.pump();
      expect(find.byType(Card), findsNothing);
      await wait(tester, 3000);
      expect(api.tracks, isEmpty);
    });
  });

  group('call to action', () {
    late RecordingLauncher launcher;
    setUp(() {
      final previous = UrlLauncherPlatform.instance;
      launcher = RecordingLauncher();
      UrlLauncherPlatform.instance = launcher;
      addTearDown(() => UrlLauncherPlatform.instance = previous);
    });

    testWidgets('visible but disabled while the image loads', (tester) async {
      final api = AdApi();
      final creative = FakeCreative();
      final semantics = tester.ensureSemantics();
      await pumpSlot(tester, api, creative: creative);
      expect(cta, findsOneWidget);
      expect(ctaEnabled(tester), isFalse);
      expect(
        tester.getSemantics(cta),
        matchesSemantics(
          label: 'Learn more',
          isButton: true,
          hasEnabledState: true,
          isEnabled: false,
          isFocusable: false,
        ),
      );
      await tester.tap(cta, warnIfMissed: false);
      await wait(tester, 500);
      expect(api.events('click'), isEmpty);
      expect(launcher.launched, isEmpty);
      semantics.dispose();
    });

    testWidgets('enabled after decode; one signed click, then the link opens', (
      tester,
    ) async {
      final api = AdApi();
      final creative = FakeCreative();
      await pumpSlot(tester, api, creative: creative);
      creative.result(true);
      await tester.pump();
      expect(ctaEnabled(tester), isTrue);
      await tester.tap(cta);
      await wait(tester, 100);
      expect(api.events('click'), [
        {
          'creativeId': creativeId,
          'placement': 'feed',
          'deliveryToken': token,
          'event': 'click',
        },
      ]);
      expect(launcher.launched, ['https://acme.test/']);
    });

    testWidgets('the link opens even when click tracking fails', (tester) async {
      final api = AdApi(
        trackScript: [const AppFailure('bad', status: 400)],
      );
      final creative = FakeCreative();
      await pumpSlot(tester, api, creative: creative);
      creative.result(true);
      await tester.pump();
      await tester.tap(cta);
      await wait(tester, 100);
      expect(launcher.launched, ['https://acme.test/']);
    });

    testWidgets('no click on a failed creative', (tester) async {
      final api = AdApi();
      final creative = FakeCreative();
      await pumpSlot(tester, api, creative: creative);
      creative.result(false);
      await tester.pump();
      expect(cta, findsNothing);
      expect(api.tracks, isEmpty);
    });
  });

  group('large text and semantics', () {
    testWidgets('200% text: no overflow, CTA keeps its label and state', (
      tester,
    ) async {
      final api = AdApi();
      final creative = FakeCreative();
      final semantics = tester.ensureSemantics();
      await pumpSlot(tester, api, creative: creative, textScale: 2);
      creative.result(true);
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('Sponsored · Acme Coffee'), findsOneWidget);
      expect(
        tester.getSemantics(cta),
        isSemantics(
          label: 'Learn more',
          isButton: true,
          hasEnabledState: true,
          isEnabled: true,
          hasTapAction: true,
        ),
      );
      semantics.dispose();
    });

    testWidgets('a hidden ad leaves nothing in the semantics tree', (
      tester,
    ) async {
      final api = AdApi();
      final creative = FakeCreative();
      final semantics = tester.ensureSemantics();
      await pumpSlot(tester, api, creative: creative);
      creative.result(false);
      await tester.pump();
      expect(find.bySemanticsLabel(RegExp('Sponsored|Learn more')), findsNothing);
      semantics.dispose();
    });
  });

  group('tracking retries (AdEventReporter)', () {
    late List<Duration> waits;
    late AdEventReporter reporter;
    setUp(() {
      waits = [];
      reporter = AdEventReporter(wait: (d) async => waits.add(d));
    });
    Future<bool> send(AdApi api, {String event = 'impression'}) =>
        reporter.report(
          api,
          creativeId: creativeId,
          placement: 'feed',
          deliveryToken: token,
          event: event,
        );
    const network = AppFailure('offline'); // no response: status null

    test('success: one request, then settled', () async {
      final api = AdApi();
      expect(await send(api), isTrue);
      expect(await send(api), isTrue);
      expect(api.tracks, hasLength(1));
      expect(reporter.isReported(token, 'impression'), isTrue);
      expect(reporter.isReported(token, 'click'), isFalse);
    });

    test('concurrent calls share one request', () async {
      final api = AdApi()..trackGate = Completer<void>();
      final first = send(api);
      final second = send(api);
      await Future<void>.delayed(Duration.zero);
      api.trackGate!.complete();
      expect(await Future.wait([first, second]), [true, true]);
      expect(api.tracks, hasLength(1));
    });

    test('transient failures retry with the same token and body', () async {
      final api = AdApi(
        trackScript: [network, const AppFailure('down', status: 503)],
      );
      expect(await send(api), isTrue);
      expect(api.tracks, hasLength(3));
      for (final request in api.tracks) {
        expect(request, api.tracks.first, reason: 'identical requests');
      }
      expect(api.tracks.first['deliveryToken'], token);
      expect(api.deliveryCalls, 0, reason: 'never re-fetches a token to retry');
      expect(waits, [const Duration(seconds: 1), const Duration(seconds: 2)]);
    });

    test('gives up after three attempts and never resends', () async {
      final api = AdApi(trackScript: [network, network, network, network]);
      expect(await send(api), isFalse);
      expect(api.tracks, hasLength(3));
      expect(await send(api), isFalse);
      expect(api.tracks, hasLength(3));
      expect(reporter.isReported(token, 'impression'), isTrue);
    });

    for (final status in [400, 401, 403, 404, 422]) {
      test('a permanent $status is not retried', () async {
        final api = AdApi(trackScript: [AppFailure('no', status: status)]);
        expect(await send(api), isFalse);
        expect(api.tracks, hasLength(1));
        expect(waits, isEmpty);
      });
    }

    test('an invalid or expired token (200, recorded: false) is final', () async {
      final api = AdApi(
        trackScript: [
          <String, dynamic>{'charged': 0, 'recorded': false},
        ],
      );
      expect(await send(api), isTrue);
      expect(api.tracks, hasLength(1));
    });

    test('a server duplicate (200, duplicate: true) is final', () async {
      final api = AdApi(
        trackScript: [
          <String, dynamic>{'charged': 0, 'recorded': true, 'duplicate': true},
        ],
      );
      expect(await send(api), isTrue);
      expect(api.tracks, hasLength(1));
    });

    test('429 honours a short Retry-After', () async {
      final api = AdApi(
        trackScript: [
          const AppFailure(
            'slow down',
            status: 429,
            retryAfter: Duration(seconds: 3),
          ),
        ],
      );
      expect(await send(api), isTrue);
      expect(waits, [const Duration(seconds: 3)]);
    });

    test('429 without Retry-After uses the bounded backoff', () async {
      final api = AdApi(
        trackScript: [const AppFailure('slow down', status: 429)],
      );
      expect(await send(api), isTrue);
      expect(waits, [const Duration(seconds: 1)]);
    });

    test('429 asking for a long wait is dropped, not retried', () async {
      final api = AdApi(
        trackScript: [
          const AppFailure(
            'slow down',
            status: 429,
            retryAfter: Duration(minutes: 1),
          ),
        ],
      );
      expect(await send(api), isFalse);
      expect(api.tracks, hasLength(1));
      expect(waits, isEmpty);
    });

    test('a cancelled request is not retried', () async {
      final api = AdApi(
        trackScript: [const AppFailure('Request canceled.', code: 'CANCELED')],
      );
      expect(await send(api), isFalse);
      expect(api.tracks, hasLength(1));
    });

    test('tokens are never logged', () async {
      final logs = <String?>[];
      final previous = debugPrint;
      debugPrint = (message, {wrapWidth}) => logs.add(message);
      addTearDown(() => debugPrint = previous);
      final api = AdApi(trackScript: [network, network, network]);
      await send(api);
      expect(logs.where((l) => l?.contains(token) ?? false), isEmpty);
    });

    test('remembered events are bounded', () async {
      final api = AdApi();
      for (var i = 0; i <= 500; i++) {
        await reporter.report(
          api,
          creativeId: creativeId,
          placement: 'feed',
          deliveryToken: 'token-$i',
          event: 'impression',
        );
      }
      expect(reporter.isReported('token-0', 'impression'), isFalse);
      expect(reporter.isReported('token-500', 'impression'), isTrue);
    });
  });

  testWidgets('a retry continues after the slot is disposed, without errors', (
    tester,
  ) async {
    final api = AdApi(trackScript: [const AppFailure('offline')]);
    final creative = FakeCreative();
    await pumpSlot(tester, api, creative: creative);
    creative.result(true);
    await wait(tester, 1000);
    expect(api.tracks, hasLength(1));
    await tester.pumpWidget(const SizedBox());
    await wait(tester, 1000); // the 1 s backoff
    expect(api.tracks, hasLength(2));
    expect(tester.takeException(), isNull);
  });
}
