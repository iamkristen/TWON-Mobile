import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:twon_mobile/core/theme.dart';
import 'package:twon_mobile/features/feed/feed_pages.dart';

/// POST-SPACE: a post's photos are sized by their content only. The screen's
/// safe-area insets (status bar, gesture bar, Den's floating dock under
/// `extendBody`) must never become blank space inside a card.
void main() {
  Future<Size> gallerySize(
    WidgetTester t,
    int photos, {
    EdgeInsets insets = EdgeInsets.zero,
    double width = 393,
    double textScale = 1,
    Brightness brightness = Brightness.light,
  }) async {
    t.view.physicalSize = Size(width * 3, 873 * 3);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    final urls = [for (var i = 0; i < photos; i++) 'https://example.test/$i.jpg'];
    await t.pumpWidget(
      MaterialApp(
        theme: twonTheme(brightness),
        home: MediaQuery(
          data: MediaQueryData(
            size: Size(width, 873),
            padding: insets,
            viewPadding: insets,
            textScaler: TextScaler.linear(textScale),
          ),
          child: Scaffold(
            body: ListView(
              // The feed passes its own padding, so it leaves the insets in place.
              padding: EdgeInsets.zero,
              children: [
                SizedBox(
                  width: width,
                  child: Column(
                    key: const Key('card'),
                    children: [
                      PostMediaGallery(urls: urls),
                      const SizedBox(key: Key('actions'), height: 48),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await t.pump();
    return t.getSize(find.byType(PostMediaGallery));
  }

  // Den: status bar on top, gesture bar plus floating dock below.
  const den = EdgeInsets.only(top: 48, bottom: 120);

  for (final photos in [2, 3, 4, 6]) {
    testWidgets('$photos photos: the grid is as tall as its tiles, not the insets',
        (t) async {
      final plain = await gallerySize(t, photos);
      final inDen = await gallerySize(t, photos, insets: den);
      expect(inDen.height, plain.height);
      // Two columns of 1.15 tiles with a 4 dp gap: rows x tile + gaps.
      final rows = (photos.clamp(0, 4) / 2).ceil();
      final tile = (393 - 4) / 2 / 1.15;
      expect(inDen.height, closeTo(rows * tile + (rows - 1) * 4, .5));
      // The actions follow the photos directly.
      final media = t.getRect(find.byType(PostMediaGallery));
      expect(t.getTopLeft(find.byKey(const Key('actions'))).dy, media.bottom);
    });
  }

  testWidgets('one photo keeps its 4:3 frame in Den', (t) async {
    final size = await gallerySize(t, 1, insets: den);
    expect(size.height, closeTo(393 * 3 / 4, .5));
  });

  for (final brightness in Brightness.values) {
    testWidgets('narrow phone, 2x text, ${brightness.name}: no overflow', (
      t,
    ) async {
      final size = await gallerySize(
        t,
        2,
        insets: den,
        width: 320,
        textScale: 2,
        brightness: brightness,
      );
      expect(size.height, closeTo((320 - 4) / 2 / 1.15, .5));
      expect(t.takeException(), isNull);
    });
  }
}
