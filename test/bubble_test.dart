import 'dart:io';
import 'dart:ui';

import 'package:comics_studio/engine/bubble_fill.dart';
import 'package:comics_studio/engine/cleaner.dart';
import 'package:comics_studio/engine/raster.dart';
import 'package:comics_studio/engine/restoration.dart';
import 'package:comics_studio/engine/smart_clean.dart';
import 'package:comics_studio/models/models.dart';
import 'package:flutter_test/flutter_test.dart';

typedef Inside = bool Function(int x, int y);

bool ellipse(int x, int y, double cx, double cy, double a, double b) {
  final dx = (x - cx) / a, dy = (y - cy) / b;
  return dx * dx + dy * dy <= 1;
}

/// Triangle tail below a balloon.
bool tail(int x, int y, double tx, double top, double len, double half) {
  if (y < top || y > top + len) return false;
  final w = half * (1 - (y - top) / len);
  return (x - tx).abs() <= w;
}

/// Busy "artwork" behind the balloons: stripes + gradient, never white.
(int, int, int) art(int x, int y) {
  final v = 70 + (y * 60 ~/ 400) + ((x ~/ 6) % 2) * 25;
  return (v, (v * 0.8).round(), 120);
}

class Scene {
  final Raster ras;
  final Inside inner;
  final Inside outer;
  final (int, int, int) fill;
  Scene(this.ras, this.inner, this.outer, this.fill);
}

/// Draws a balloon: [outer] is the shape, [inner] its interior (outline =
/// outer minus inner), filled with [fill], on the artwork.
Scene scene(int w, int h, Inside outer, Inside inner,
    {(int, int, int) fill = (255, 255, 255), (int, int, int) Function(int, int) bg = art}) {
  final r = Raster.blank(w, h);
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      final (cr, cg, cb) = inner(x, y) ? fill : (outer(x, y) ? (15, 15, 15) : bg(x, y));
      final i = (y * w + x) * 4;
      r.px[i] = cr;
      r.px[i + 1] = cg;
      r.px[i + 2] = cb;
      r.px[i + 3] = 255;
    }
  }
  return Scene(r, inner, outer, fill);
}

/// Dark letter blocks inside [box].
void letters(Raster r, Rect box) {
  for (int y = box.top.floor(); y < box.bottom; y++) {
    for (int x = box.left.floor(); x < box.right; x++) {
      final row = (y - box.top.floor()) % 16;
      if (row > 10 || (x ~/ 5) % 3 == 2) continue;
      final i = (y * r.width + x) * 4;
      r.px[i] = 10;
      r.px[i + 1] = 10;
      r.px[i + 2] = 10;
    }
  }
}

(int, int, int) px(Raster r, int x, int y) {
  final i = (y * r.width + x) * 4;
  return (r.px[i], r.px[i + 1], r.px[i + 2]);
}

/// Every interior pixel has [fill]; every other pixel is unchanged.
void expectFilled(Raster out, Raster before, Inside inner, (int, int, int) fill) {
  int wrongInside = 0, changedOutside = 0;
  for (int y = 0; y < out.height; y++) {
    for (int x = 0; x < out.width; x++) {
      if (inner(x, y)) {
        if (px(out, x, y) != fill) wrongInside++;
      } else if (px(out, x, y) != px(before, x, y)) {
        changedOutside++;
      }
    }
  }
  expect(wrongInside, 0, reason: 'interior pixels not filled');
  expect(changedOutside, 0, reason: 'pixels outside the balloon interior changed');
}

RegionResult run(Raster ras, Rect text, Rect bubble, {CleanMethod method = CleanMethod.auto, Offset? seed}) {
  final orig = ras.clone();
  final r = cleanTargetSmart(
      ras, orig, CleanTarget(text, bubble, true, method: method, seed: seed, id: 'r'), RestoreStats());
  return r;
}

void main() {
  test('oval white balloon with tail: white fill, outline and tail kept', () {
    bool outer(int x, int y) => ellipse(x, y, 200, 140, 120, 70) || tail(x, y, 170, 200, 50, 18);
    bool inner(int x, int y) => ellipse(x, y, 200, 140, 115, 65) || tail(x, y, 170, 196, 44, 13);
    final s = scene(400, 300, outer, inner);
    const text = Rect.fromLTWH(130, 112, 140, 56);
    letters(s.ras, text);
    final before = scene(400, 300, outer, inner).ras;
    final res = run(s.ras, text, const Rect.fromLTWH(80, 70, 240, 180));
    expect(res.status, CleanStatus.ok);
    expect(res.kind, RegionKind.whiteBubble);
    expectFilled(s.ras, before, inner, (255, 255, 255));
  });

  test('irregular cloud (thought) balloon', () {
    bool blob(int x, int y, double g) =>
        ellipse(x, y, 160, 130, 70 - g, 50 - g) ||
        ellipse(x, y, 230, 120, 60 - g, 45 - g) ||
        ellipse(x, y, 200, 165, 75 - g, 40 - g);
    bool outer(int x, int y) => blob(x, y, 0);
    bool inner(int x, int y) => blob(x, y, 5);
    final s = scene(400, 300, outer, inner);
    const text = Rect.fromLTWH(150, 118, 110, 40);
    letters(s.ras, text);
    final before = scene(400, 300, outer, inner).ras;
    final res = run(s.ras, text, const Rect.fromLTWH(90, 75, 210, 130));
    expect(res.status, CleanStatus.ok);
    expectFilled(s.ras, before, inner, (255, 255, 255));
  });

  test('rectangular cream caption keeps its own colour in auto mode', () {
    bool outer(int x, int y) => x >= 60 && x < 340 && y >= 40 && y < 120;
    bool inner(int x, int y) => x >= 64 && x < 336 && y >= 44 && y < 116;
    const cream = (250, 240, 200);
    final s = scene(400, 300, outer, inner, fill: cream);
    const text = Rect.fromLTWH(90, 60, 220, 40);
    letters(s.ras, text);
    final before = scene(400, 300, outer, inner, fill: cream).ras;
    final res = run(s.ras, text, const Rect.fromLTWH(60, 40, 280, 80));
    expect(res.status, CleanStatus.ok);
    expectFilled(s.ras, before, inner, cream);
  });

  test('explicit White Fill uses #FFFFFF on a coloured balloon, outline kept', () {
    bool outer(int x, int y) => ellipse(x, y, 200, 150, 110, 60);
    bool inner(int x, int y) => ellipse(x, y, 200, 150, 105, 55);
    const blue = (190, 225, 250);
    final s = scene(400, 300, outer, inner, fill: blue);
    const text = Rect.fromLTWH(140, 128, 120, 44);
    letters(s.ras, text);
    final before = scene(400, 300, outer, inner, fill: blue).ras;
    final res = run(s.ras, text, const Rect.fromLTWH(90, 90, 220, 120), method: CleanMethod.whiteFill);
    expect(res.status, CleanStatus.ok);
    expectFilled(s.ras, before, inner, (255, 255, 255));
  });

  test('connected balloons: only the selected text is removed', () {
    bool outer(int x, int y) => ellipse(x, y, 140, 150, 100, 60) || ellipse(x, y, 300, 150, 90, 55);
    bool inner(int x, int y) => ellipse(x, y, 140, 150, 95, 55) || ellipse(x, y, 300, 150, 85, 50);
    final s = scene(420, 300, outer, inner);
    const a = Rect.fromLTWH(80, 130, 110, 40);
    const b = Rect.fromLTWH(260, 130, 80, 40);
    letters(s.ras, a);
    letters(s.ras, b);
    final res = run(s.ras, a, const Rect.fromLTWH(40, 90, 200, 120));
    expect(res.status, CleanStatus.ok);
    // Text A gone.
    for (int y = a.top.floor(); y < a.bottom; y++) {
      for (int x = a.left.floor(); x < a.right; x++) {
        expect(px(s.ras, x, y), (255, 255, 255));
      }
    }
    // Text B untouched.
    int dark = 0;
    for (int y = b.top.floor(); y < b.bottom; y++) {
      for (int x = b.left.floor(); x < b.right; x++) {
        if (px(s.ras, x, y).$1 < 50) dark++;
      }
    }
    expect(dark, greaterThan(500));
  });

  test('close balloons: the neighbour is not touched', () {
    bool outer(int x, int y) => ellipse(x, y, 120, 150, 90, 60) || ellipse(x, y, 310, 150, 90, 60);
    bool inner(int x, int y) => ellipse(x, y, 120, 150, 85, 55) || ellipse(x, y, 310, 150, 85, 55);
    final s = scene(420, 300, outer, inner);
    const a = Rect.fromLTWH(70, 130, 100, 40);
    const b = Rect.fromLTWH(260, 130, 100, 40);
    letters(s.ras, a);
    letters(s.ras, b);
    final before = s.ras.clone();
    run(s.ras, a, const Rect.fromLTWH(30, 90, 180, 120));
    for (int y = 0; y < 300; y++) {
      for (int x = 215; x < 420; x++) {
        expect(px(s.ras, x, y), px(before, x, y));
      }
    }
  });

  test('small balloon is filled precisely', () {
    bool outer(int x, int y) => ellipse(x, y, 60, 50, 32, 20);
    bool inner(int x, int y) => ellipse(x, y, 60, 50, 29, 17);
    final s = scene(120, 100, outer, inner);
    const text = Rect.fromLTWH(44, 42, 32, 16);
    letters(s.ras, text);
    final before = scene(120, 100, outer, inner).ras;
    final res = run(s.ras, text, const Rect.fromLTWH(28, 30, 64, 40));
    expect(res.status, CleanStatus.ok);
    expectFilled(s.ras, before, inner, (255, 255, 255));
  });

  test('open outline: White Fill refuses and changes nothing', () {
    // Balloon with a gap in its outline on a white page: the interior
    // cannot be separated from the page.
    bool outer(int x, int y) => ellipse(x, y, 200, 150, 110, 60) && !(x > 290 && (y - 150).abs() < 12);
    bool inner(int x, int y) => ellipse(x, y, 200, 150, 105, 55);
    final s = scene(400, 300, outer, inner, bg: (_, _) => (255, 255, 255));
    const text = Rect.fromLTWH(140, 128, 120, 44);
    letters(s.ras, text);
    final before = s.ras.clone();
    final b = findInterior(s.ras, text);
    expect(b, isNotNull);
    expect(b!.reliable, isFalse);
    final res = run(s.ras, text, const Rect.fromLTWH(90, 90, 220, 120), method: CleanMethod.whiteFill);
    expect(res.status, CleanStatus.needsBubble);
    expect(mae(s.ras, before), 0);
  });

  test('drawing inside the balloon next to the text is kept', () {
    bool outer(int x, int y) => ellipse(x, y, 200, 150, 140, 90);
    bool inner(int x, int y) => ellipse(x, y, 200, 150, 135, 85);
    final s = scene(400, 300, outer, inner);
    const text = Rect.fromLTWH(140, 120, 120, 40);
    letters(s.ras, text);
    // A heart drawn inside the balloon, crossing the text box edge.
    for (int y = 150; y < 190; y++) {
      for (int x = 240; x < 280; x++) {
        final i = (y * 400 + x) * 4;
        s.ras.px[i] = 220;
        s.ras.px[i + 1] = 30;
        s.ras.px[i + 2] = 40;
      }
    }
    run(s.ras, text, const Rect.fromLTWH(60, 60, 280, 180));
    expect(px(s.ras, 270, 180), (220, 30, 40));
    expect(px(s.ras, 245, 155), (220, 30, 40));
  });

  test('keep original leaves the pixels untouched', () {
    bool outer(int x, int y) => ellipse(x, y, 200, 150, 110, 60);
    bool inner(int x, int y) => ellipse(x, y, 200, 150, 105, 55);
    final s = scene(400, 300, outer, inner);
    const text = Rect.fromLTWH(140, 128, 120, 44);
    letters(s.ras, text);
    final before = s.ras.clone();
    final res = run(s.ras, text, const Rect.fromLTWH(90, 90, 220, 120), method: CleanMethod.keep);
    expect(res.status, CleanStatus.kept);
    expect(mae(s.ras, before), 0);
  });

  test('text over artwork (no balloon): restored, surroundings unchanged', () {
    final s = scene(400, 300, (_, _) => false, (_, _) => false);
    const text = Rect.fromLTWH(120, 100, 150, 40);
    final clean = s.ras.clone();
    letters(s.ras, text);
    final orig = s.ras.clone();
    final res = cleanTargetSmart(s.ras, orig, const CleanTarget(text, text, false, id: 'r'), RestoreStats());
    expect(res.used, CleanMethod.restore);
    // Nothing outside the (padded) text box changed.
    final pad = text.inflate(10);
    for (int y = 0; y < 300; y++) {
      for (int x = 0; x < 400; x++) {
        if (pad.contains(Offset(x + 0.5, y + 0.5))) continue;
        expect(px(s.ras, x, y), px(clean, x, y));
      }
    }
    if (res.status == CleanStatus.ok) {
      // No dark lettering left.
      int dark = 0;
      for (int y = text.top.floor(); y < text.bottom; y++) {
        for (int x = text.left.floor(); x < text.right; x++) {
          if (px(s.ras, x, y).$1 < 40) dark++;
        }
      }
      expect(dark, lessThan(40));
    } else {
      expect(mae(s.ras, orig), 0, reason: 'unreliable result must leave the original');
    }
  });

  test('re-cleaning starts from the original pixels', () {
    bool outer(int x, int y) => ellipse(x, y, 200, 150, 110, 60);
    bool inner(int x, int y) => ellipse(x, y, 200, 150, 105, 55);
    final s = scene(400, 300, outer, inner);
    const text = Rect.fromLTWH(140, 128, 120, 44);
    letters(s.ras, text);
    final orig = s.ras.clone();
    final cur = s.ras.clone();
    // Damage the current image inside the area first.
    for (int y = 130; y < 140; y++) {
      for (int x = 150; x < 160; x++) {
        cur.px[(y * 400 + x) * 4 + 1] = 0;
      }
    }
    cleanTargetSmart(cur, orig, const CleanTarget(text, Rect.fromLTWH(90, 90, 220, 120), true, method: CleanMethod.keep), RestoreStats());
    expect(mae(cur, orig), 0);
  });

  test('runAutoClean writes the image, the mask layer and per-region results', () async {
    bool outer(int x, int y) => ellipse(x, y, 200, 150, 110, 60);
    bool inner(int x, int y) => ellipse(x, y, 200, 150, 105, 55);
    final s = scene(400, 300, outer, inner);
    const text = Rect.fromLTWH(140, 128, 120, 44);
    letters(s.ras, text);
    final dir = await Directory.systemTemp.createTemp('bubble');
    final base = '${dir.path}/base.png', out = '${dir.path}/out.png', mask = '${dir.path}/mask.png';
    File(base).writeAsBytesSync(s.ras.encodePng());
    final rep = runAutoClean(AutoCleanArgs(base, out, const [CleanTarget(text, Rect.fromLTWH(90, 90, 220, 120), true, id: 'a')],
        maskPath: mask));
    expect(rep.regions.single.id, 'a');
    expect(rep.regions.single.accepted, isTrue);
    final m = Raster.decodeFile(mask);
    expect(m.lumAt(150, 135), anyOf(0, 255));
    expect(m.lumAt(10, 10), 0);
    final alts = runCleanAlternatives(AltArgs(base, base, const CleanTarget(text, Rect.fromLTWH(90, 90, 220, 120), true), dir.path));
    expect(alts.map((a) => a.method), [CleanMethod.keep, CleanMethod.restore, CleanMethod.whiteFill]);
    expect(alts.every((a) => a.path.isEmpty || File(a.path).existsSync()), isTrue);
    await dir.delete(recursive: true);
  });

  test('region clean settings survive save / load', () {
    final r = TextRegion(
        id: 'x', type: RegionType.speech, textRect: const Rect.fromLTWH(1, 2, 3, 4), bubbleRect: const Rect.fromLTWH(0, 0, 9, 9))
      ..cleanMethod = CleanMethod.whiteFill
      ..cleanStatus = CleanStatus.offered
      ..cleanConfidence = 0.4
      ..bubbleSeed = const Offset(5, 6);
    final back = TextRegion.fromJson(r.toJson());
    expect(back.cleanMethod, CleanMethod.whiteFill);
    expect(back.cleanStatus, CleanStatus.offered);
    expect(back.cleanConfidence, 0.4);
    expect(back.bubbleSeed, const Offset(5, 6));
    // Old projects without these fields still load.
    final old = r.toJson()
      ..remove('cm')
      ..remove('cs')
      ..remove('cc')
      ..remove('seed');
    expect(TextRegion.fromJson(old).cleanMethod, CleanMethod.auto);
  });
}

double mae(Raster p, Raster q) {
  double s = 0;
  for (int i = 0; i < p.px.length; i++) {
    s += (p.px[i] - q.px[i]).abs();
  }
  return s / p.px.length;
}
