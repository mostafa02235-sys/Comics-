import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Offset, Rect;

import '../models/models.dart' show RegionType, TextRegion;
import 'cleaner.dart' show InkMask, colorDist2;
import 'detector.dart' show layoutFor;
import 'raster.dart';

/// The inside of a speech balloon, found by flooding its light interior
/// from the text and stopping at the outline. It follows the real shape —
/// oval, round, rectangular, irregular, thought clouds, tails and joined
/// balloons — and never includes the outline itself.
class BubbleInterior {
  /// Interior pixels (light area + the letters enclosed in it).
  final InkMask mask;
  final int r, g, b; // interior colour
  final Rect bounds;

  /// False when the outline is open (the flood escaped) or the interior
  /// does not enclose the text: the balloon cannot be trusted.
  final bool reliable;

  /// Interior is one even colour (a clean balloon).
  final bool flat;

  /// Share of the text's ink enclosed by the interior.
  final double coverage;
  final String reason;

  const BubbleInterior(this.mask, this.r, this.g, this.b, this.bounds, this.reliable, this.flat,
      this.coverage, this.reason);

  bool get whiteish => (r * 299 + g * 587 + b * 114) ~/ 1000 >= 200;
}

int _lum(Uint8List px, int i) => (px[i] * 299 + px[i + 1] * 587 + px[i + 2] * 114) ~/ 1000;

/// Finds the balloon interior around [text] (or around [seed], a point the
/// user tapped inside the balloon). Returns null when the text is not on a
/// light, balloon-like background.
BubbleInterior? findInterior(Raster ras, Rect text, {Offset? seed}) {
  final w = ras.width, h = ras.height;
  final px = ras.px;
  Rect clampR(Rect r) => r.intersect(Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()));
  final tb = clampR(text.inflate(2));
  if (tb.width < 2 || tb.height < 2) return null;

  // 1. Interior colour.
  int cr, cg, cb;
  final seeds = <int>[];
  if (seed != null) {
    // Nearest light pixel to the tap (the user may tap a letter).
    int best = -1;
    double bd = double.infinity;
    final sx = seed.dx.round(), sy = seed.dy.round();
    for (int dy = -8; dy <= 8; dy++) {
      for (int dx = -8; dx <= 8; dx++) {
        final x = sx + dx, y = sy + dy;
        if (x < 0 || y < 0 || x >= w || y >= h) continue;
        if (_lum(px, (y * w + x) * 4) < 150) continue;
        final d = (dx * dx + dy * dy).toDouble();
        if (d < bd) {
          bd = d;
          best = y * w + x;
        }
      }
    }
    if (best < 0) return null;
    cr = px[best * 4];
    cg = px[best * 4 + 1];
    cb = px[best * 4 + 2];
    seeds.add(best);
  } else {
    final rs = <int>[], gs = <int>[], bs = <int>[];
    int total = 0;
    for (int y = tb.top.floor(); y < tb.bottom; y++) {
      for (int x = tb.left.floor(); x < tb.right; x++) {
        total++;
        final i = (y * w + x) * 4;
        if (_lum(px, i) < 160) continue;
        rs.add(px[i]);
        gs.add(px[i + 1]);
        bs.add(px[i + 2]);
      }
    }
    if (rs.length < total * 0.15 || rs.length < 8) return null;
    rs.sort();
    gs.sort();
    bs.sort();
    cr = rs[rs.length ~/ 2];
    cg = gs[gs.length ~/ 2];
    cb = bs[bs.length ~/ 2];
  }
  const thr = 60 * 60;
  if (seed == null) {
    for (int y = tb.top.floor(); y < tb.bottom; y++) {
      for (int x = tb.left.floor(); x < tb.right; x++) {
        if (colorDist2(px, (y * w + x) * 4, cr, cg, cb) < thr) seeds.add(y * w + x);
      }
    }
  }
  if (seeds.isEmpty) return null;

  // 2. Flood the light interior, limited to a search area around the text.
  final reach = math.max(text.longestSide * 3, 200.0);
  final s = clampR(text.inflate(reach));
  final sx0 = s.left.floor(), sy0 = s.top.floor();
  final sw = s.right.ceil() - sx0, sh = s.bottom.ceil() - sy0;
  final inR = Uint8List(sw * sh);
  final stack = <int>[];
  for (final p in seeds) {
    final lx = p % w - sx0, ly = p ~/ w - sy0;
    if (lx < 0 || ly < 0 || lx >= sw || ly >= sh) continue;
    final k = ly * sw + lx;
    if (inR[k] == 0) {
      inR[k] = 1;
      stack.add(k);
    }
  }
  bool leaked = false;
  int count = 0;
  int minX = sw, minY = sh, maxX = -1, maxY = -1;
  double sum = 0, sum2 = 0;
  while (stack.isNotEmpty) {
    final k = stack.removeLast();
    count++;
    final lx = k % sw, ly = k ~/ sw;
    if (lx < minX) minX = lx;
    if (lx > maxX) maxX = lx;
    if (ly < minY) minY = ly;
    if (ly > maxY) maxY = ly;
    final l = _lum(px, ((ly + sy0) * w + lx + sx0) * 4).toDouble();
    sum += l;
    sum2 += l * l;
    // Reaching the edge of the search area or of the page: the outline is
    // not closed (or this is not a balloon at all).
    if (lx == 0 || ly == 0 || lx == sw - 1 || ly == sh - 1) leaked = true;
    for (final (dx, dy) in const [(1, 0), (-1, 0), (0, 1), (0, -1)]) {
      final nx = lx + dx, ny = ly + dy;
      if (nx < 0 || ny < 0 || nx >= sw || ny >= sh) continue;
      final nk = ny * sw + nx;
      if (inR[nk] != 0) continue;
      final ni = ((ny + sy0) * w + nx + sx0) * 4;
      final d = colorDist2(px, ni, cr, cg, cb);
      if (d >= thr) {
        // Shaded balloons: follow a smooth gradient (small steps between
        // neighbours), never across an edge such as the outline or text.
        if (d >= 120 * 120) continue;
        final ci = ((ly + sy0) * w + lx + sx0) * 4;
        if (colorDist2(px, ni, px[ci], px[ci + 1], px[ci + 2]) >= 10 * 10) continue;
      }
      inR[nk] = 1;
      stack.add(nk);
    }
  }
  if (count == 0) return null;
  final mean = sum / count;
  final std = math.sqrt(math.max(0, sum2 / count - mean * mean));

  // 3. Holes inside the interior that overlap the text = the letters.
  final bw = maxX - minX + 1, bh = maxY - minY + 1;
  final mask = InkMask(sx0 + minX, sy0 + minY, bw, bh);
  final seen = Uint8List(bw * bh);
  // A hole is a letter only when it lies entirely inside the text box
  // (with a small margin). A drawing that merely touches the text is kept.
  final near = text.inflate(math.max(4.0, text.shortestSide * 0.12));
  for (int y = 0; y < bh; y++) {
    for (int x = 0; x < bw; x++) {
      if (inR[(y + minY) * sw + x + minX] != 0) mask.m[y * bw + x] = 1;
    }
  }
  for (int start = 0; start < bw * bh; start++) {
    if (mask.m[start] != 0 || seen[start] != 0) continue;
    final comp = <int>[];
    bool edge = false, outside = false;
    seen[start] = 1;
    stack
      ..clear()
      ..add(start);
    while (stack.isNotEmpty) {
      final k = stack.removeLast();
      comp.add(k);
      final x = k % bw, y = k ~/ bw;
      if (x == 0 || y == 0 || x == bw - 1 || y == bh - 1) edge = true;
      if (!outside && !near.contains(Offset(x + mask.x0 + 0.5, y + mask.y0 + 0.5))) outside = true;
      for (final (dx, dy) in const [(1, 0), (-1, 0), (0, 1), (0, -1)]) {
        final nx = x + dx, ny = y + dy;
        if (nx < 0 || ny < 0 || nx >= bw || ny >= bh) continue;
        final nk = ny * bw + nx;
        if (mask.m[nk] != 0 || seen[nk] != 0) continue;
        seen[nk] = 1;
        stack.add(nk);
      }
    }
    // Enclosed by the interior and inside the text box → a letter to remove.
    // Anything reaching outside the text box → a drawing: kept.
    if (!edge && !outside) {
      for (final k in comp) {
        mask.m[k] = 1;
      }
    }
  }

  // 4. Does the interior enclose the text's ink?
  int ink = 0, covered = 0;
  for (int y = tb.top.floor(); y < tb.bottom; y++) {
    for (int x = tb.left.floor(); x < tb.right; x++) {
      if (colorDist2(px, (y * w + x) * 4, cr, cg, cb) < thr) continue;
      ink++;
      final mx = x - mask.x0, my = y - mask.y0;
      if (mx >= 0 && my >= 0 && mx < bw && my < bh && mask.m[my * bw + mx] != 0) covered++;
    }
  }
  final coverage = ink == 0 ? 1.0 : covered / ink;
  final bounds = Rect.fromLTWH(mask.x0.toDouble(), mask.y0.toDouble(), bw.toDouble(), bh.toDouble());
  String reason = '';
  if (leaked) reason = 'open outline';
  final tooSmall = count < text.width * text.height * 0.25;
  if (tooSmall) reason = 'interior too small';
  if (coverage < 0.85) reason = 'text not enclosed';
  final reliable = !leaked && !tooSmall && coverage >= 0.85;
  return BubbleInterior(mask, cr, cg, cb, bounds, reliable, std < 6, coverage, reason);
}

/// Empties a balloon: every interior pixel (light area and enclosed letters)
/// becomes [color] — clean white for white balloons, the balloon's own
/// colour otherwise. The outline, its anti-aliasing, the tail and anything
/// outside the interior are not touched. Returns the number of pixels set.
int fillInterior(Raster ras, BubbleInterior b, {(int, int, int)? color}) {
  final (r, g, bl) = color ?? (b.whiteish ? (255, 255, 255) : (b.r, b.g, b.b));
  int n = 0;
  final m = b.mask;
  for (int k = 0; k < m.m.length; k++) {
    if (m.m[k] == 0) continue;
    final x = k % m.w + m.x0, y = k ~/ m.w + m.y0;
    if (x < 0 || y < 0 || x >= ras.width || y >= ras.height) continue;
    final i = (y * ras.width + x) * 4;
    ras.px[i] = r;
    ras.px[i + 1] = g;
    ras.px[i + 2] = bl;
    ras.px[i + 3] = 255;
    n++;
  }
  return n;
}

/// Second, full-resolution balloon check after detection: the coarse
/// detector works on a reduced grey image and misses shaded or coloured
/// balloons. A closed, light interior that encloses the text and is not
/// much larger than a balloon would be marks the region as "in a balloon".
void refineBalloons(Raster ras, List<TextRegion> regions) {
  for (final r in regions) {
    if (r.type == RegionType.sfx) continue;
    if (r.fillColor != null) {
      // Known balloon: record its real inner shape for the lettering.
      measureShape(ras, r);
      continue;
    }
    final b = findInterior(ras, r.textRect);
    if (b == null || !b.reliable) continue;
    final ta = r.textRect.width * r.textRect.height;
    final ba = b.bounds.width * b.bounds.height;
    if (ba > ta * 12 || !b.bounds.inflate(2).contains(r.textRect.center)) continue;
    if ((b.r * 299 + b.g * 587 + b.b * 114) ~/ 1000 < 150) continue;
    r.fillColor = 0xFF000000 | (b.r << 16) | (b.g << 8) | b.b;
    r.bubbleRect = b.bounds;
    if (r.type == RegionType.other) r.type = RegionType.speech;
    r.layoutRect = layoutFor(r.bubbleRect, r.textRect, r.type, false);
    r.shape = shapeOf(b);
    if (r.shape.isNotEmpty) r.layoutRect = r.bubbleRect;
  }
}

/// Row spans of a balloon interior (see [TextRegion.shape]): for each of
/// [TextRegion.shapeRows] rows the longest interior run (letters, being
/// holes inside the interior, count as interior).
List<double> shapeOf(BubbleInterior b) {
  final m = b.mask;
  const n = TextRegion.shapeRows;
  final out = <double>[];
  for (int i = 0; i < n; i++) {
    final y = ((i + 0.5) * m.h / n).floor().clamp(0, m.h - 1);
    int bestL = -1, bestR = -1, runL = -1;
    for (int x = 0; x <= m.w; x++) {
      final on = x < m.w && m.m[y * m.w + x] != 0;
      if (on && runL < 0) runL = x;
      if (!on && runL >= 0) {
        if (x - runL > bestR - bestL) {
          bestL = runL;
          bestR = x;
        }
        runL = -1;
      }
    }
    if (bestL < 0) {
      out
        ..add(double.nan)
        ..add(double.nan);
    } else {
      out
        ..add(m.x0 + bestL.toDouble())
        ..add(m.x0 + bestR.toDouble());
    }
  }
  return out;
}

/// Measures the real interior of the balloon of [r] (if it is a closed
/// balloon) and lets the lettering use all of it. Returns true on success.
bool measureShape(Raster ras, TextRegion r) {
  final b = findInterior(ras, r.textRect);
  if (b == null || !b.reliable) return false;
  final ta = r.textRect.width * r.textRect.height;
  if (b.bounds.width * b.bounds.height > ta * 25) return false; // not a balloon
  r.bubbleRect = b.bounds;
  r.shape = shapeOf(b);
  r.layoutRect = b.bounds;
  return true;
}
