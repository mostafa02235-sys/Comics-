import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'cleaner.dart' show InkMask, colorDist2, maskComponents;
import 'raster.dart';

typedef Rgb = (int, int, int);

/// Precise lettering mask of one region.
///
/// Only pixels that are
///  1. inside a letter box reported by OCR (or the text box when no letter
///     boxes are known), and
///  2. in one of the lettering's own colours — colours that are much more
///     frequent inside the letter boxes than in the artwork around them —
///     or an anti-aliased blend of such a colour with the background,
/// are marked. Artwork colours that also appear around the text are never
/// marked, so lines, faces and textures crossing the text box are kept.
class TextMask {
  final InkMask mask;
  final List<Rgb> ink; // lettering colours (fill, outline…)
  final List<Rgb> bg; // colours of the surroundings (lettering colours excluded)
  final InkMask letters; // the letter boxes (search area)
  final int pixels;
  final int boxPixels;
  final String? problem; // why the mask cannot be trusted (null = fine)
  final List<Rgb> around; // every common colour around the letters
  const TextMask(this.mask, this.ink, this.bg, this.letters, this.pixels, this.boxPixels, this.problem,
      [this.around = const []]);

  /// The pixel's nearest lettering colour is not used by the artwork.
  bool distinctInk(Uint8List px, int i) {
    int best = 1 << 30;
    Rgb? c;
    for (final k in ink) {
      final d = colorDist2(px, i, k.$1, k.$2, k.$3);
      if (d < best) {
        best = d;
        c = k;
      }
    }
    return c != null && _nearestRgb(c, around) > 45 * 45;
  }

  int nearestAround(Uint8List px, int i) => _nearest(px, i, around.isEmpty ? bg : around);

  TextMask withMask(InkMask m) {
    int n = 0;
    for (final v in m.m) {
      if (v != 0) n++;
    }
    return TextMask(m, ink, bg, letters, n, boxPixels, problem, around);
  }

  double get coverage => boxPixels == 0 ? 0 : pixels / boxPixels;

  int nearestInk(Uint8List px, int i) => _nearest(px, i, ink);
  int nearestBg(Uint8List px, int i) => _nearest(px, i, bg);

  /// Pixel looks like lettering (closer to a lettering colour than to any
  /// background colour).
  bool isInk(Uint8List px, int i) {
    final di = nearestInk(px, i);
    return di < 70 * 70 && di < nearestBg(px, i);
  }
}

int _nearest(Uint8List px, int i, List<Rgb> cs) {
  int best = 1 << 30;
  for (final (r, g, b) in cs) {
    final d = colorDist2(px, i, r, g, b);
    if (d < best) best = d;
  }
  return best;
}

int _key(Uint8List px, int i) => (px[i] >> 4) << 8 | (px[i + 1] >> 4) << 4 | (px[i + 2] >> 4);

class _Bin {
  int n = 0, r = 0, g = 0, b = 0;
  void add(Uint8List px, int i) {
    n++;
    r += px[i];
    g += px[i + 1];
    b += px[i + 2];
  }

  Rgb get color => (r ~/ n, g ~/ n, b ~/ n);
}

/// Merges similar colours (weighted), most frequent first.
List<(Rgb, int)> _cluster(List<(Rgb, int)> cs, int within) {
  final sorted = [...cs]..sort((a, b) => b.$2.compareTo(a.$2));
  final out = <(List<double>, int)>[];
  for (final (c, n) in sorted) {
    bool merged = false;
    for (int k = 0; k < out.length; k++) {
      final (m, mn) = out[k];
      final dr = c.$1 - m[0], dg = c.$2 - m[1], db = c.$3 - m[2];
      if (dr * dr + dg * dg + db * db < within * within) {
        final t = mn + n;
        out[k] = ([(m[0] * mn + c.$1 * n) / t, (m[1] * mn + c.$2 * n) / t, (m[2] * mn + c.$3 * n) / t], t);
        merged = true;
        break;
      }
    }
    if (!merged) out.add(([c.$1.toDouble(), c.$2.toDouble(), c.$3.toDouble()], n));
  }
  return [for (final (m, n) in out) ((m[0].round(), m[1].round(), m[2].round()), n)];
}

/// Is [p] an anti-aliased mix of colour [a] and colour [b]?
bool _isBlend(Uint8List px, int i, Rgb a, Rgb b) {
  final vx = (a.$1 - b.$1).toDouble(), vy = (a.$2 - b.$2).toDouble(), vz = (a.$3 - b.$3).toDouble();
  final len2 = vx * vx + vy * vy + vz * vz;
  if (len2 < 40 * 40) return false;
  final wx = px[i] - b.$1, wy = px[i + 1] - b.$2, wz = px[i + 2] - b.$3;
  final t = (wx * vx + wy * vy + wz * vz) / len2;
  if (t < 0.12 || t > 1.05) return false;
  final rx = wx - t * vx, ry = wy - t * vy, rz = wz - t * vz;
  return rx * rx + ry * ry + rz * rz < 22 * 22;
}

/// Builds the lettering mask for a region.
///
/// [letterBoxes]: OCR letter (symbol) boxes, or word / line boxes when the
/// engine gave no letter boxes. [lineHeight]: typical letter height.
/// [within]: optional limit (e.g. the balloon interior) — pixels outside it
/// are never marked, so balloon outlines are kept.
TextMask? buildTextMask(Raster ras, List<Rect> letterBoxes, {double? lineHeight, InkMask? within}) {
  final W = ras.width, H = ras.height;
  final px = ras.px;
  final boxes = [
    for (final b in letterBoxes)
      if (b.width >= 1 && b.height >= 1) b.intersect(Rect.fromLTWH(0, 0, W.toDouble(), H.toDouble()))
  ].where((b) => b.width >= 1 && b.height >= 1).toList();
  if (boxes.isEmpty) return null;
  double lh = lineHeight ?? 0;
  if (lh <= 0) {
    final hs = boxes.map((b) => b.height).toList()..sort();
    lh = hs[hs.length ~/ 2];
  }
  final pad = math.max(1.5, lh * 0.10);
  final ringW = math.max(4.0, lh * 0.5);
  var area = boxes.first;
  for (final b in boxes) {
    area = area.expandToInclude(b);
  }
  area = area.inflate(pad + ringW + 2).intersect(Rect.fromLTWH(0, 0, W.toDouble(), H.toDouble()));
  final x0 = area.left.floor(), y0 = area.top.floor();
  final aw = math.min(W, area.right.ceil()) - x0, ah = math.min(H, area.bottom.ceil()) - y0;
  if (aw < 2 || ah < 2) return null;

  // Letter boxes (with a small margin) and the ring around them.
  final inBox = InkMask(x0, y0, aw, ah);
  final inRing = Uint8List(aw * ah);
  for (final b in boxes) {
    final e = b.inflate(pad);
    for (int y = math.max(0, e.top.floor() - y0); y < math.min(ah, e.bottom.ceil() - y0); y++) {
      for (int x = math.max(0, e.left.floor() - x0); x < math.min(aw, e.right.ceil() - x0); x++) {
        inBox.m[y * aw + x] = 1;
      }
    }
    final r = b.inflate(pad + ringW);
    for (int y = math.max(0, r.top.floor() - y0); y < math.min(ah, r.bottom.ceil() - y0); y++) {
      for (int x = math.max(0, r.left.floor() - x0); x < math.min(aw, r.right.ceil() - x0); x++) {
        inRing[y * aw + x] = 1;
      }
    }
  }
  // Inside a balloon the surroundings are the balloon interior only (its
  // outline is often the same black as the lettering).
  bool inWithin(int gx, int gy) {
    final w = within;
    if (w == null) return true;
    final mx = gx - w.x0, my = gy - w.y0;
    return mx >= 0 && my >= 0 && mx < w.w && my < w.h && w.m[my * w.w + mx] != 0;
  }

  final inside = <int, _Bin>{}, ring = <int, _Bin>{};
  int nIn = 0, nRing = 0;
  for (int y = 0; y < ah; y++) {
    for (int x = 0; x < aw; x++) {
      final k = y * aw + x;
      final i = ((y + y0) * W + x + x0) * 4;
      if (inBox.m[k] != 0) {
        inside.putIfAbsent(_key(px, i), _Bin.new).add(px, i);
        nIn++;
      } else if (inRing[k] != 0 && inWithin(x + x0, y + y0)) {
        ring.putIfAbsent(_key(px, i), _Bin.new).add(px, i);
        nRing++;
      }
    }
  }
  if (nIn == 0) return null;
  if (nRing < 8) {
    // No surroundings (text box covers the whole crop): use the box border.
    for (final e in inside.entries) {
      ring[e.key] = e.value;
    }
    nRing = nIn;
  }

  // Lettering colours: much more frequent inside the letter boxes than in
  // the ring around them. Frequencies are compared over similar colours
  // (not exact buckets), so a shade of the background that falls into a
  // neighbouring bucket is not mistaken for lettering.
  final ringBins = [for (final b in ring.values) (b.color, b.n)];
  double ringShareNear(Rgb c, int within) {
    int n = 0;
    for (final (rc, rn) in ringBins) {
      final dr = c.$1 - rc.$1, dg = c.$2 - rc.$2, db = c.$3 - rc.$3;
      if (dr * dr + dg * dg + db * db < within * within) n += rn;
    }
    return n / nRing;
  }

  final insideBins = [for (final b in inside.values) (b.color, b.n)];
  double insideShareNear(Rgb c, int within) {
    int n = 0;
    for (final (ic, inn) in insideBins) {
      final dr = c.$1 - ic.$1, dg = c.$2 - ic.$2, db = c.$3 - ic.$3;
      if (dr * dr + dg * dg + db * db < within * within) n += inn;
    }
    return n / nIn;
  }

  final cand = <(Rgb, int)>[];
  for (final b in inside.values) {
    if (b.n < nIn * 0.003) continue;
    final c = b.color;
    if (insideShareNear(c, 26) >= ringShareNear(c, 26) * 3) cand.add((c, b.n));
  }
  // Background colours: everything common around the letters.
  final allBg = _cluster([
    for (final b in ring.values)
      if (b.n >= nRing * 0.004) (b.color, b.n)
  ], 28)
      .where((c) => c.$2 >= nRing * 0.015)
      .map((c) => c.$1)
      .toList();
  final ink = _cluster(cand, 40)
      .where((c) => c.$2 >= nIn * 0.02)
      .map((c) => c.$1)
      // A lettering colour must be clearly different from every common
      // background colour, unless it is far more frequent inside.
      .where((c) => _nearestRgb(c, allBg) > 26 * 26 || insideShareNear(c, 20) > ringShareNear(c, 20) * 4)
      .take(3)
      .toList();
  var bg = allBg.where((c) => _nearestRgb(c, ink) > 30 * 30).take(12).toList();
  if (bg.isEmpty) bg = allBg.take(12).toList();
  if (bg.isEmpty) return null;
  if (ink.isEmpty) {
    return TextMask(InkMask(x0, y0, aw, ah), const [], bg, inBox, 0, nIn, 'no lettering colour found', allBg);
  }

  final mask = InkMask(x0, y0, aw, ah);
  bool allowed(int x, int y) {
    final w = within;
    if (w == null) return true;
    final gx = x + x0, gy = y + y0;
    final mx = gx - w.x0, my = gy - w.y0;
    return mx >= 0 && my >= 0 && mx < w.w && my < w.h && w.m[my * w.w + mx] != 0;
  }

  // 1. Core: pixels closer to a lettering colour than to the art.
  for (int y = 0; y < ah; y++) {
    for (int x = 0; x < aw; x++) {
      final k = y * aw + x;
      if (inBox.m[k] == 0 || !allowed(x, y)) continue;
      final i = ((y + y0) * W + x + x0) * 4;
      final di = _nearest(px, i, ink);
      if (di < 70 * 70 && di < _nearest(px, i, bg)) mask.m[k] = 1;
    }
  }
  // Specks of a lettering colour that happen to sit in the artwork.
  for (final c in maskComponents(mask, eight: true)) {
    if (c.members.length < 3) {
      for (final k in c.members) {
        mask.m[k] = 0;
      }
    }
  }
  // 2. Anti-aliased edges: blends of a lettering colour with a background
  // (or another lettering) colour, next to the core, two rings deep.
  final mixes = [...bg, ...ink];
  for (int pass = 0; pass < 2; pass++) {
    final add = <int>[];
    for (int y = 0; y < ah; y++) {
      for (int x = 0; x < aw; x++) {
        final k = y * aw + x;
        if (mask.m[k] != 0 || !allowed(x, y)) continue;
        bool next = false;
        for (int dy = -1; dy <= 1 && !next; dy++) {
          for (int dx = -1; dx <= 1; dx++) {
            final nx = x + dx, ny = y + dy;
            if (nx < 0 || ny < 0 || nx >= aw || ny >= ah) continue;
            if (mask.m[ny * aw + nx] != 0) {
              next = true;
              break;
            }
          }
        }
        if (!next) continue;
        final i = ((y + y0) * W + x + x0) * 4;
        if (_nearest(px, i, bg) < 14 * 14) continue; // clean background
        bool blend = false;
        for (final a in ink) {
          for (final b in mixes) {
            if (identical(a, b)) continue;
            if (_isBlend(px, i, a, b)) {
              blend = true;
              break;
            }
          }
          if (blend) break;
        }
        if (blend) add.add(k);
      }
    }
    if (add.isEmpty) break;
    for (final k in add) {
      mask.m[k] = 1;
    }
  }
  int n = 0;
  for (final v in mask.m) {
    if (v != 0) n++;
  }
  String? problem;
  if (n < nIn * 0.02) problem = 'almost no lettering pixels';
  return TextMask(mask, ink, bg, inBox, n, nIn, problem, allBg);
}

int _nearestRgb(Rgb c, List<Rgb> cs) {
  int best = 1 << 30;
  for (final (r, g, b) in cs) {
    final dr = c.$1 - r, dg = c.$2 - g, db = c.$3 - b;
    final d = dr * dr + dg * dg + db * db;
    if (d < best) best = d;
  }
  return best;
}


/// Lettering-coloured pixels in [area] that lie outside the letter boxes of
/// [tm] (and inside [within] when given). Many of them mean the OCR letter
/// boxes are off (they are on some devices): the search must be widened.
int inkOutsideLetters(Raster ras, TextMask tm, Rect area, {InkMask? within}) {
  if (tm.ink.isEmpty) return 0;
  final a = area.intersect(Rect.fromLTWH(0, 0, ras.width.toDouble(), ras.height.toDouble()));
  final l = tm.letters;
  int n = 0;
  for (int y = a.top.floor(); y < a.bottom; y++) {
    for (int x = a.left.floor(); x < a.right; x++) {
      final lx = x - l.x0, ly = y - l.y0;
      if (lx >= 0 && ly >= 0 && lx < l.w && ly < l.h && l.m[ly * l.w + lx] != 0) continue;
      final w = within;
      if (w != null) {
        final mx = x - w.x0, my = y - w.y0;
        if (mx < 0 || my < 0 || mx >= w.w || my >= w.h || w.m[my * w.w + mx] == 0) continue;
      }
      final i = (y * ras.width + x) * 4;
      if (tm.isInk(ras.px, i) && tm.distinctInk(ras.px, i)) n++;
    }
  }
  return n;
}
