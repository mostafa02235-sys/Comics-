import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Rect, Offset;

import 'raster.dart';

/// Region to clean, in original image pixels.
class CleanTarget {
  final Rect textRect;
  final Rect bubbleRect;
  final bool inBubble;
  const CleanTarget(this.textRect, this.bubbleRect, this.inBubble);
}

enum BrushMode { heal, paint, restore }

class BrushStroke {
  final List<Offset> points;
  final double radius;
  final BrushMode mode;
  final int color; // ARGB, for paint mode
  const BrushStroke(this.points, this.radius, this.mode, this.color);
}

/// Result info from an automatic clean.
class CleanReport {
  final int cleaned;
  final int inpainted;
  const CleanReport(this.cleaned, this.inpainted);
}

class _Mask {
  final int x0, y0, w, h;
  final Uint8List m;
  _Mask(this.x0, this.y0, this.w, this.h) : m = Uint8List(w * h);
  bool get(int x, int y) => m[(y - y0) * w + (x - x0)] != 0;
}

int _dist2(Uint8List px, int i, int r, int g, int b) {
  final dr = px[i] - r, dg = px[i + 1] - g, db = px[i + 2] - b;
  return dr * dr + dg * dg + db * db;
}

/// Median colour and spread of pixels in [area] but outside [exclude].
(int, int, int, double) _ringStats(Raster ras, Rect area, Rect exclude) {
  final rs = <int>[], gs = <int>[], bs = <int>[];
  final l = area.left.floor().clamp(0, ras.width - 1);
  final r = area.right.ceil().clamp(0, ras.width - 1);
  final t = area.top.floor().clamp(0, ras.height - 1);
  final b = area.bottom.ceil().clamp(0, ras.height - 1);
  final step = math.max(1, ((r - l) + (b - t)) ~/ 400);
  for (int y = t; y <= b; y += step) {
    for (int x = l; x <= r; x += step) {
      if (exclude.contains(Offset(x + 0.5, y + 0.5))) continue;
      final i = (y * ras.width + x) * 4;
      rs.add(ras.px[i]);
      gs.add(ras.px[i + 1]);
      bs.add(ras.px[i + 2]);
    }
  }
  if (rs.isEmpty) return (255, 255, 255, 0);
  rs.sort();
  gs.sort();
  bs.sort();
  final m = rs.length ~/ 2;
  final mr = rs[m], mg = gs[m], mb = bs[m];
  // Spread: mean absolute deviation of luminance-ish distance.
  double dev = 0;
  for (int k = 0; k < rs.length; k++) {
    dev += ((rs[k] - mr).abs() + (gs[k] - mg).abs() + (bs[k] - mb).abs()) / 3;
  }
  return (mr, mg, mb, dev / rs.length);
}

/// Fills masked pixels by diffusing colour from the surrounding known pixels
/// ("onion peel" inpainting). Good for flat colours and soft gradients.
void _inpaintMask(Raster ras, _Mask mask) {
  final w = ras.width, h = ras.height;
  final unknown = Uint8List.fromList(mask.m);
  var remaining = <int>[];
  for (int k = 0; k < unknown.length; k++) {
    if (unknown[k] != 0) remaining.add(k);
  }
  int guard = 0;
  while (remaining.isNotEmpty && guard++ < 4000) {
    final next = <int>[];
    final updates = <int, (int, int, int)>{};
    for (final k in remaining) {
      final x = k % mask.w + mask.x0, y = k ~/ mask.w + mask.y0;
      double sr = 0, sg = 0, sb = 0, sw = 0;
      for (int dy = -2; dy <= 2; dy++) {
        final ny = y + dy;
        if (ny < 0 || ny >= h) continue;
        for (int dx = -2; dx <= 2; dx++) {
          if (dx == 0 && dy == 0) continue;
          final nx = x + dx;
          if (nx < 0 || nx >= w) continue;
          final mx = nx - mask.x0, my = ny - mask.y0;
          if (mx >= 0 && my >= 0 && mx < mask.w && my < mask.h) {
            if (unknown[my * mask.w + mx] != 0) continue;
          }
          final wgt = 1.0 / (dx * dx + dy * dy);
          final i = (ny * w + nx) * 4;
          sr += ras.px[i] * wgt;
          sg += ras.px[i + 1] * wgt;
          sb += ras.px[i + 2] * wgt;
          sw += wgt;
        }
      }
      if (sw == 0) {
        next.add(k);
      } else {
        updates[k] = ((sr / sw).round(), (sg / sw).round(), (sb / sw).round());
      }
    }
    if (updates.isEmpty) break;
    updates.forEach((k, c) {
      final x = k % mask.w + mask.x0, y = k ~/ mask.w + mask.y0;
      final i = (y * w + x) * 4;
      ras.px[i] = c.$1;
      ras.px[i + 1] = c.$2;
      ras.px[i + 2] = c.$3;
      ras.px[i + 3] = 255;
      unknown[k] = 0;
    });
    remaining = next;
  }
  // Light smoothing pass over the filled area to hide peel rings.
  for (int pass = 0; pass < 2; pass++) {
    for (int my = 0; my < mask.h; my++) {
      for (int mx = 0; mx < mask.w; mx++) {
        if (mask.m[my * mask.w + mx] == 0) continue;
        final x = mx + mask.x0, y = my + mask.y0;
        int sr = 0, sg = 0, sb = 0, n = 0;
        for (int dy = -1; dy <= 1; dy++) {
          for (int dx = -1; dx <= 1; dx++) {
            final nx = x + dx, ny = y + dy;
            if (nx < 0 || ny < 0 || nx >= w || ny >= h) continue;
            final i = (ny * w + nx) * 4;
            sr += ras.px[i];
            sg += ras.px[i + 1];
            sb += ras.px[i + 2];
            n++;
          }
        }
        final i = (y * w + x) * 4;
        ras.px[i] = sr ~/ n;
        ras.px[i + 1] = sg ~/ n;
        ras.px[i + 2] = sb ~/ n;
      }
    }
  }
}

void _dilate(_Mask mask, int radius) {
  if (radius <= 0) return;
  final src = Uint8List.fromList(mask.m);
  final r2 = radius * radius;
  for (int y = 0; y < mask.h; y++) {
    for (int x = 0; x < mask.w; x++) {
      if (src[y * mask.w + x] == 0) continue;
      for (int dy = -radius; dy <= radius; dy++) {
        final ny = y + dy;
        if (ny < 0 || ny >= mask.h) continue;
        for (int dx = -radius; dx <= radius; dx++) {
          if (dx * dx + dy * dy > r2) continue;
          final nx = x + dx;
          if (nx < 0 || nx >= mask.w) continue;
          mask.m[ny * mask.w + nx] = 1;
        }
      }
    }
  }
}

/// Removes the lettering of one region from [ras] in place.
/// Returns true when diffusion inpainting was needed (non-flat background).
bool cleanRegion(Raster ras, CleanTarget t) {
  final text = t.textRect.intersect(
      Rect.fromLTWH(0, 0, ras.width.toDouble(), ras.height.toDouble()));
  if (text.width < 2 || text.height < 2) return false;
  final pad = math.max(4.0, text.shortestSide * 0.12);
  var ringArea = text.inflate(pad);
  if (t.inBubble) ringArea = ringArea.intersect(t.bubbleRect.deflate(1));
  final (br, bg, bb, spread) = _ringStats(ras, ringArea, text);
  final flat = spread < 14;

  final x0 = text.left.floor(), y0 = text.top.floor();
  final x1 = text.right.ceil().clamp(0, ras.width - 1);
  final y1 = text.bottom.ceil().clamp(0, ras.height - 1);
  final mask = _Mask(x0, y0, x1 - x0 + 1, y1 - y0 + 1);
  // Contrast threshold relative to the background colour.
  final thr = flat ? 55 * 55 : 70 * 70;
  for (int y = y0; y <= y1; y++) {
    for (int x = x0; x <= x1; x++) {
      final i = (y * ras.width + x) * 4;
      if (_dist2(ras.px, i, br, bg, bb) > thr) {
        mask.m[(y - y0) * mask.w + (x - x0)] = 1;
      }
    }
  }
  _removeBorderComponents(mask);
  // Grow the mask to swallow anti-aliased letter edges.
  final lineGuess = math.min(text.height, 60.0);
  _dilate(mask, math.max(2, (lineGuess * 0.07).round()));
  // Keep inside text box (+ small margin) and inside the balloon.
  if (flat) {
    for (int k = 0; k < mask.m.length; k++) {
      if (mask.m[k] == 0) continue;
      final x = k % mask.w + x0, y = k ~/ mask.w + y0;
      final i = (y * ras.width + x) * 4;
      ras.px[i] = br;
      ras.px[i + 1] = bg;
      ras.px[i + 2] = bb;
      ras.px[i + 3] = 255;
    }
    return false;
  }
  _inpaintMask(ras, mask);
  return true;
}

/// Drops ink components that touch the mask edge and are long and thin:
/// those are balloon borders or panel lines, not letters.
void _removeBorderComponents(_Mask mask) {
  final w = mask.w, h = mask.h;
  final label = Int32List(w * h);
  int next = 1;
  final stack = <int>[];
  for (int start = 0; start < w * h; start++) {
    if (mask.m[start] == 0 || label[start] != 0) continue;
    final id = next++;
    label[start] = id;
    stack.add(start);
    final members = <int>[];
    bool touchesEdge = false;
    int minX = w, maxX = 0, minY = h, maxY = 0;
    while (stack.isNotEmpty) {
      final k = stack.removeLast();
      members.add(k);
      final x = k % w, y = k ~/ w;
      if (x == 0 || y == 0 || x == w - 1 || y == h - 1) touchesEdge = true;
      minX = math.min(minX, x);
      maxX = math.max(maxX, x);
      minY = math.min(minY, y);
      maxY = math.max(maxY, y);
      for (final n in [k - 1, k + 1, k - w, k + w]) {
        if (n < 0 || n >= w * h) continue;
        if ((n == k - 1 && x == 0) || (n == k + 1 && x == w - 1)) continue;
        if (mask.m[n] != 0 && label[n] == 0) {
          label[n] = id;
          stack.add(n);
        }
      }
    }
    final spanX = maxX - minX + 1, spanY = maxY - minY + 1;
    final long = spanX > w * 0.85 || spanY > h * 0.85;
    final thin = members.length < 0.25 * spanX * spanY;
    if (touchesEdge && long && thin) {
      for (final k in members) {
        mask.m[k] = 0;
      }
    }
  }
}

_Mask _strokeMask(Raster ras, BrushStroke s) {
  double l = double.infinity, t = double.infinity;
  double r = -double.infinity, b = -double.infinity;
  for (final p in s.points) {
    l = math.min(l, p.dx);
    t = math.min(t, p.dy);
    r = math.max(r, p.dx);
    b = math.max(b, p.dy);
  }
  final x0 = (l - s.radius - 1).floor().clamp(0, ras.width - 1);
  final y0 = (t - s.radius - 1).floor().clamp(0, ras.height - 1);
  final x1 = (r + s.radius + 1).ceil().clamp(0, ras.width - 1);
  final y1 = (b + s.radius + 1).ceil().clamp(0, ras.height - 1);
  final mask = _Mask(x0, y0, x1 - x0 + 1, y1 - y0 + 1);
  final rr = s.radius * s.radius;
  void stamp(Offset c) {
    final sx0 = (c.dx - s.radius).floor(), sx1 = (c.dx + s.radius).ceil();
    final sy0 = (c.dy - s.radius).floor(), sy1 = (c.dy + s.radius).ceil();
    for (int y = math.max(sy0, y0); y <= math.min(sy1, y1); y++) {
      for (int x = math.max(sx0, x0); x <= math.min(sx1, x1); x++) {
        final dx = x + 0.5 - c.dx, dy = y + 0.5 - c.dy;
        if (dx * dx + dy * dy <= rr) mask.m[(y - y0) * mask.w + (x - x0)] = 1;
      }
    }
  }

  for (int i = 0; i < s.points.length; i++) {
    final p = s.points[i];
    stamp(p);
    if (i > 0) {
      final q = s.points[i - 1];
      final d = (p - q).distance;
      final steps = (d / math.max(1, s.radius * 0.4)).ceil();
      for (int k = 1; k < steps; k++) {
        stamp(Offset.lerp(q, p, k / steps)!);
      }
    }
  }
  return mask;
}

/// Applies a manual brush stroke to [ras]; [original] is needed for restore.
void applyStroke(Raster ras, Raster? original, BrushStroke s) {
  if (s.points.isEmpty) return;
  final mask = _strokeMask(ras, s);
  switch (s.mode) {
    case BrushMode.heal:
      _inpaintMask(ras, mask);
    case BrushMode.paint:
      final a = (s.color >> 24) & 0xFF;
      final cr = (s.color >> 16) & 0xFF;
      final cg = (s.color >> 8) & 0xFF;
      final cb = s.color & 0xFF;
      for (int k = 0; k < mask.m.length; k++) {
        if (mask.m[k] == 0) continue;
        final i = ((k ~/ mask.w + mask.y0) * ras.width + (k % mask.w + mask.x0)) * 4;
        ras.px[i] = (cr * a + ras.px[i] * (255 - a)) ~/ 255;
        ras.px[i + 1] = (cg * a + ras.px[i + 1] * (255 - a)) ~/ 255;
        ras.px[i + 2] = (cb * a + ras.px[i + 2] * (255 - a)) ~/ 255;
        ras.px[i + 3] = 255;
      }
    case BrushMode.restore:
      if (original == null) return;
      for (int k = 0; k < mask.m.length; k++) {
        if (mask.m[k] == 0) continue;
        final i = ((k ~/ mask.w + mask.y0) * ras.width + (k % mask.w + mask.x0)) * 4;
        ras.px[i] = original.px[i];
        ras.px[i + 1] = original.px[i + 1];
        ras.px[i + 2] = original.px[i + 2];
        ras.px[i + 3] = original.px[i + 3];
      }
  }
}

// ---------------------------------------------------------------------------
// Isolate entry points (plain data in, file paths out).

class AutoCleanArgs {
  final String basePath;
  final String outPath;
  final List<CleanTarget> targets;
  const AutoCleanArgs(this.basePath, this.outPath, this.targets);
}

CleanReport runAutoClean(AutoCleanArgs a) {
  final ras = Raster.decodeFile(a.basePath);
  int inpainted = 0;
  for (final t in a.targets) {
    if (cleanRegion(ras, t)) inpainted++;
  }
  File(a.outPath).writeAsBytesSync(ras.encodePng());
  return CleanReport(a.targets.length, inpainted);
}

class StrokeArgs {
  final String basePath;
  final String originalPath;
  final String outPath;
  final List<BrushStroke> strokes;
  const StrokeArgs(this.basePath, this.originalPath, this.outPath, this.strokes);
}

void runStrokes(StrokeArgs a) {
  final ras = Raster.decodeFile(a.basePath);
  Raster? orig;
  if (a.strokes.any((s) => s.mode == BrushMode.restore)) {
    orig = Raster.decodeFile(a.originalPath);
    if (orig.width != ras.width || orig.height != ras.height) orig = null;
  }
  for (final s in a.strokes) {
    applyStroke(ras, orig, s);
  }
  File(a.outPath).writeAsBytesSync(ras.encodePng());
}

/// Samples the colour under a point (eyedropper), ARGB.
int sampleColor(String path, Offset p) {
  final ras = Raster.decodeFile(path);
  final x = p.dx.floor().clamp(0, ras.width - 1);
  final y = p.dy.floor().clamp(0, ras.height - 1);
  final i = (y * ras.width + x) * 4;
  return 0xFF000000 | (ras.px[i] << 16) | (ras.px[i + 1] << 8) | ras.px[i + 2];
}
