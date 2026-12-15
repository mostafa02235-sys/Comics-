import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:comics_studio/engine/covers.dart';
import 'package:comics_studio/engine/raster.dart';
import 'package:comics_studio/models/models.dart';
import 'package:comics_studio/ui/editor/page_canvas.dart' show CoversPainter;
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

/// A busy test picture (no white pixels anywhere).
Raster picture(int w, int h) {
  final r = Raster.blank(w, h);
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      final i = (y * w + x) * 4;
      r.px[i] = (x * 7 + y * 3) % 200;
      r.px[i + 1] = (x * 2 + y * 5) % 180 + 20;
      r.px[i + 2] = 120;
      r.px[i + 3] = 255;
    }
  }
  return r;
}

bool white(Raster r, int x, int y) {
  final i = (y * r.width + x) * 4;
  return r.px[i] == 255 && r.px[i + 1] == 255 && r.px[i + 2] == 255;
}

bool same(Raster a, Raster b, int x, int y) {
  final i = (y * a.width + x) * 4;
  return a.px[i] == b.px[i] && a.px[i + 1] == b.px[i + 1] && a.px[i + 2] == b.px[i + 2];
}

/// Every pixel farther than [margin] from the covered area is bit-identical.
void expectUntouchedOutside(Raster out, Raster orig, bool Function(double x, double y) near) {
  int changed = 0;
  for (int y = 0; y < out.height; y++) {
    for (int x = 0; x < out.width; x++) {
      if (near(x + 0.5, y + 0.5)) continue;
      if (!same(out, orig, x, y)) changed++;
    }
  }
  expect(changed, 0, reason: 'pixels outside the cover changed');
}

void main() {
  test('brush cover: white exactly where drawn, nothing else changes', () {
    final orig = picture(200, 120);
    final out = orig.clone();
    final c = CoverOp(shape: CoverShape.brush, points: const [Offset(40, 60), Offset(160, 60)], radius: 10);
    applyCovers(out, [c]);
    for (int x = 40; x <= 160; x++) {
      for (int y = 52; y <= 68; y++) {
        expect(white(out, x, y), isTrue, reason: '($x,$y) inside the stroke');
      }
    }
    expectUntouchedOutside(out, orig, (x, y) {
      final dx = math.max(0.0, math.max(40 - x, x - 160));
      return math.sqrt(dx * dx + (y - 60) * (y - 60)) <= 11;
    });
  });

  test('rectangle, ellipse and polygon covers follow their shapes', () {
    final orig = picture(300, 200);
    final out = orig.clone();
    applyCovers(out, [
      CoverOp(shape: CoverShape.rect, points: const [Offset(10, 10), Offset(60, 40)]),
      CoverOp(shape: CoverShape.ellipse, points: const [Offset(100, 20), Offset(180, 80)]),
      CoverOp(shape: CoverShape.polygon, points: const [Offset(200, 150), Offset(280, 150), Offset(240, 190)]),
    ]);
    expect(white(out, 11, 11) && white(out, 59, 39), isTrue);
    expect(white(out, 140, 50), isTrue); // ellipse centre
    expect(same(out, orig, 101, 21), isTrue); // ellipse "corner" stays
    expect(white(out, 240, 160), isTrue); // inside triangle
    expect(same(out, orig, 205, 185), isTrue); // outside triangle
    // Anti-aliased ellipse edge: partly white.
    final i = (50 * 300 + 100) * 4;
    expect(out.px[i + 2], inInclusiveRange(120, 255));
    expectUntouchedOutside(out, orig, (x, y) {
      final inRect = x >= 9 && x <= 61 && y >= 9 && y <= 41;
      final ex = (x - 140) / 41, ey = (y - 50) / 31;
      final inEll = ex * ex + ey * ey <= 1;
      final inTri = y >= 149 && y <= 191 && x >= 199 && x <= 281;
      return inRect || inEll || inTri;
    });
  });

  test('eraser removes part of a cover and brings the image back', () {
    final orig = picture(200, 100);
    final out = orig.clone();
    applyCovers(out, [
      CoverOp(shape: CoverShape.rect, points: const [Offset(20, 20), Offset(180, 80)]),
      CoverOp(shape: CoverShape.brush, erase: true, points: const [Offset(100, 10), Offset(100, 90)], radius: 15),
      // A cover after the eraser is not erased.
      CoverOp(shape: CoverShape.rect, points: const [Offset(95, 70), Offset(105, 78)]),
    ]);
    expect(white(out, 40, 50), isTrue);
    expect(same(out, orig, 100, 50), isTrue, reason: 'erased: original pixel back');
    expect(white(out, 100, 74), isTrue, reason: 'later cover stays');
  });

  test('opacity mixes the cover with the image', () {
    final orig = picture(50, 50);
    final out = orig.clone();
    applyCovers(out, [CoverOp(shape: CoverShape.rect, points: const [Offset(0, 0), Offset(50, 50)], opacity: 0.5)]);
    final i = (25 * 50 + 25) * 4;
    expect(out.px[i], closeTo((orig.px[i] + 255) / 2, 1));
  });

  test('move, resize and hit testing of covers', () {
    final c = CoverOp(shape: CoverShape.ellipse, points: const [Offset(10, 10), Offset(50, 30)]);
    c.move(const Offset(5, 5));
    expect(c.bounds, const Rect.fromLTRB(15, 15, 55, 35));
    c.reshape(c.bounds, const Rect.fromLTRB(15, 15, 95, 75));
    expect(c.bounds.width, closeTo(80, 1e-9));
    expect(c.bounds.height, closeTo(60, 1e-9));
    final b = CoverOp(shape: CoverShape.brush, points: const [Offset(0, 0), Offset(100, 0)], radius: 6);
    b.reshape(b.bounds, b.bounds.inflate(10));
    expect(b.radius, greaterThan(6));
    expect(coverAt([c], const Offset(55, 45))?.id, c.id);
    expect(coverAt([c], const Offset(2, 2)), isNull);
  });

  test('covers are saved with the page and old pages still load', () {
    final page = ComicPage(originalFile: 'a.png', width: 100, height: 100, covers: [
      CoverOp(shape: CoverShape.brush, points: const [Offset(1, 2), Offset(3, 4)], radius: 7, opacity: 0.6),
      CoverOp(shape: CoverShape.polygon, erase: true, points: const [Offset(0, 0), Offset(9, 0), Offset(0, 9)]),
    ]);
    final back = ComicPage.fromJson(page.toJson());
    expect(back.covers, hasLength(2));
    expect(back.covers[0].radius, 7);
    expect(back.covers[0].opacity, 0.6);
    expect(back.covers[0].points, const [Offset(1, 2), Offset(3, 4)]);
    expect(back.covers[1].erase, isTrue);
    final old = page.toJson()..remove('covers');
    expect(ComicPage.fromJson(old).covers, isEmpty);
  });

  testWidgets('what the editor shows matches the exported image', (tester) async {
    const w = 160, h = 100;
    final covers = [
      CoverOp(shape: CoverShape.rect, points: const [Offset(10, 10), Offset(70, 50)]),
      CoverOp(shape: CoverShape.ellipse, points: const [Offset(80, 20), Offset(150, 90)], opacity: 0.7),
      CoverOp(shape: CoverShape.brush, points: const [Offset(20, 80), Offset(140, 30)], radius: 6),
      CoverOp(shape: CoverShape.brush, erase: true, points: const [Offset(40, 0), Offset(40, 100)], radius: 5),
    ];
    // Export path.
    final ras = Raster.blank(w, h);
    for (int i = 0; i < ras.px.length; i += 4) {
      ras.px[i] = 0;
      ras.px[i + 1] = 0;
      ras.px[i + 2] = 0;
      ras.px[i + 3] = 255;
    }
    applyCovers(ras, covers);
    // Editor path: the same painter the canvas uses, over black.
    late Uint8List px;
    await tester.runAsync(() async {
      final rec = ui.PictureRecorder();
      final canvas = Canvas(rec);
      canvas.drawRect(const Rect.fromLTWH(0, 0, w + 0.0, h + 0.0), Paint()..color = const Color(0xFF000000));
      CoversPainter(covers).paint(canvas, const Size(w + 0.0, h + 0.0));
      final img = await rec.endRecording().toImage(w, h);
      px = (await img.toByteData(format: ui.ImageByteFormat.rawStraightRgba))!.buffer.asUint8List();
    });
    int differ = 0;
    for (int i = 0; i < px.length; i += 4) {
      if ((px[i] - ras.px[i]).abs() > 40) differ++;
    }
    // Only anti-aliased edge pixels may differ a little.
    expect(differ / (w * h), lessThan(0.01), reason: '$differ pixels differ');
  });
}
