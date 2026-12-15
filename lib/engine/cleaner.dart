import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Rect, Offset;

import '../models/models.dart' show CleanMethod, RegionType;
import 'raster.dart';
import 'restoration.dart';
import 'smart_clean.dart';
import 'text_mask.dart' show buildTextMask;

/// Region to clean, in original image pixels.
class CleanTarget {
  final Rect textRect;
  final Rect bubbleRect;
  final bool inBubble;

  /// How to remove the text (see [CleanMethod]).
  final CleanMethod method;

  /// Point inside the balloon picked by the user.
  final Offset? seed;
  final String id;

  /// OCR letter boxes: the lettering mask is built only inside these.
  final List<Rect> letters;
  final RegionType type;
  const CleanTarget(this.textRect, this.bubbleRect, this.inBubble,
      {this.method = CleanMethod.auto,
      this.seed,
      this.id = '',
      this.letters = const [],
      this.type = RegionType.speech});

  CleanTarget withMethod(CleanMethod m) =>
      CleanTarget(textRect, bubbleRect, inBubble, method: m, seed: seed, id: id, letters: letters, type: type);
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

  /// Areas where leftover lettering was found and removed by the re-check.
  final int repaired;

  /// Parts rebuilt from the surrounding artwork (texture reconstruction).
  final int reconstructed;

  /// Parts rebuilt a second time because the quality check found a defect.
  final int retries;

  /// Areas that still failed the quality check (candidates for the AI
  /// restoration service or manual correction).
  final List<Rect> defects;

  /// Areas rebuilt by the online restoration service, and its error if any.
  final int aiRestored;
  final String? aiError;

  /// Per-region outcome (method used, status, confidence).
  final List<RegionResult> regions;

  const CleanReport(this.cleaned, this.inpainted,
      [this.repaired = 0,
      this.reconstructed = 0,
      this.retries = 0,
      this.defects = const [],
      this.aiRestored = 0,
      this.aiError,
      this.regions = const []]);

  int get whiteFilled => regions.where((r) => r.accepted && r.used == CleanMethod.whiteFill).length;
  int get offered => regions.where((r) => r.status.name == 'offered').length;
  int get review => regions.where((r) => r.status.name == 'review').length;
  int get needsBubble => regions.where((r) => r.status.name == 'needsBubble').length;

  CleanReport copyWith({int? repaired, int? aiRestored, String? aiError}) => CleanReport(
      cleaned, inpainted, repaired ?? this.repaired, reconstructed, retries, defects,
      aiRestored ?? this.aiRestored, aiError ?? this.aiError, regions);
}


class InkMask {
  final int x0, y0, w, h;
  final Uint8List m;
  InkMask(this.x0, this.y0, this.w, this.h) : m = Uint8List(w * h);
  bool get(int x, int y) => m[(y - y0) * w + (x - x0)] != 0;
}

int colorDist2(Uint8List px, int i, int r, int g, int b) {
  final dr = px[i] - r, dg = px[i + 1] - g, db = px[i + 2] - b;
  return dr * dr + dg * dg + db * db;
}

/// Median colour and spread of pixels in [area] but outside [exclude].
(int, int, int, double) ringStats(Raster ras, Rect area, Rect exclude) {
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
void inpaintMask(Raster ras, InkMask mask) {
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

void dilateMask(InkMask mask, int radius) {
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

/// What the background around a text box looks like: one colour (balloons)
/// or the main colours of a pattern / drawing (screentones, scenery). A
/// pixel is lettering when it is far from every background colour.
class BgModel {
  final List<(int, int, int)> colors;
  final bool flat;
  const BgModel(this.colors, this.flat);

  int dist2(Uint8List px, int i) {
    int best = 1 << 30;
    for (final (r, g, b) in colors) {
      final d = colorDist2(px, i, r, g, b);
      if (d < best) best = d;
    }
    return best;
  }
}

BgModel backgroundModel(Raster ras, Rect ringArea, Rect text) {
  final (r, g, b, spread) = ringStats(ras, ringArea, text);
  if (spread < 14) return BgModel([(r, g, b)], true);
  // Frequent colours of the surroundings (quantised histogram).
  final counts = <int, List<int>>{};
  int total = 0;
  final x0 = ringArea.left.floor().clamp(0, ras.width - 1), x1 = ringArea.right.ceil().clamp(0, ras.width);
  final y0 = ringArea.top.floor().clamp(0, ras.height - 1), y1 = ringArea.bottom.ceil().clamp(0, ras.height);
  for (int y = y0; y < y1; y++) {
    for (int x = x0; x < x1; x++) {
      if (x >= text.left && x < text.right && y >= text.top && y < text.bottom) continue;
      final i = (y * ras.width + x) * 4;
      final k = (ras.px[i] >> 5) << 6 | (ras.px[i + 1] >> 5) << 3 | (ras.px[i + 2] >> 5);
      final c = counts.putIfAbsent(k, () => [0, 0, 0, 0]);
      c[0]++;
      c[1] += ras.px[i];
      c[2] += ras.px[i + 1];
      c[3] += ras.px[i + 2];
      total++;
    }
  }
  // Ink colour: the most common colour inside the box that is far from the
  // surroundings' median — never treated as background.
  final inkCounts = <int, List<int>>{};
  for (int y = text.top.floor().clamp(0, ras.height - 1); y < text.bottom.ceil().clamp(0, ras.height); y++) {
    for (int x = text.left.floor().clamp(0, ras.width - 1); x < text.right.ceil().clamp(0, ras.width); x++) {
      final i = (y * ras.width + x) * 4;
      if (colorDist2(ras.px, i, r, g, b) < 70 * 70) continue;
      final k = (ras.px[i] >> 5) << 6 | (ras.px[i + 1] >> 5) << 3 | (ras.px[i + 2] >> 5);
      final c = inkCounts.putIfAbsent(k, () => [0, 0, 0, 0]);
      c[0]++;
      c[1] += ras.px[i];
      c[2] += ras.px[i + 1];
      c[3] += ras.px[i + 2];
    }
  }
  (int, int, int)? ink;
  if (inkCounts.isNotEmpty) {
    final top = inkCounts.values.reduce((a, b) => a[0] >= b[0] ? a : b);
    ink = (top[1] ~/ top[0], top[2] ~/ top[0], top[3] ~/ top[0]);
  }
  final colors = <(int, int, int)>[];
  final sorted = counts.values.toList()..sort((a, b) => b[0].compareTo(a[0]));
  for (final c in sorted) {
    if (c[0] < total * 0.03 || colors.length >= 8) break;
    final col = (c[1] ~/ c[0], c[2] ~/ c[0], c[3] ~/ c[0]);
    if (ink != null) {
      final dr = col.$1 - ink.$1, dg = col.$2 - ink.$2, db = col.$3 - ink.$3;
      if (dr * dr + dg * dg + db * db < 60 * 60) continue;
    }
    colors.add(col);
  }
  if (colors.isEmpty) colors.add((r, g, b));
  return BgModel(colors, false);
}

/// Removes the lettering of one region from [ras] in place.
/// Returns true when diffusion inpainting was needed (non-flat background).
///
/// Only pixels that contrast with the local background AND look like
/// lettering are removed: balloon borders / panel lines crossing the box and
/// large artwork blobs reaching into it are kept (see [dropArtworkComponents]).
bool cleanRegion(Raster ras, CleanTarget t, {int extraDilate = 0, RestoreStats? stats}) {
  final text = t.textRect.intersect(
      Rect.fromLTWH(0, 0, ras.width.toDouble(), ras.height.toDouble()));
  if (text.width < 2 || text.height < 2) return false;
  final pad = math.max(4.0, text.shortestSide * 0.12);
  var ringArea = text.inflate(pad);
  if (t.inBubble) ringArea = ringArea.intersect(t.bubbleRect.deflate(1));
  final model = backgroundModel(ras, ringArea, text);
  final flat = model.flat;

  final x0 = text.left.floor(), y0 = text.top.floor();
  final x1 = text.right.ceil().clamp(0, ras.width - 1);
  final y1 = text.bottom.ceil().clamp(0, ras.height - 1);
  final mask = InkMask(x0, y0, x1 - x0 + 1, y1 - y0 + 1);
  // Contrast threshold relative to the background colour.
  final thr = flat ? 55 * 55 : 70 * 70;
  for (int y = y0; y <= y1; y++) {
    for (int x = x0; x <= x1; x++) {
      final i = (y * ras.width + x) * 4;
      if (model.dist2(ras.px, i) > thr) {
        mask.m[(y - y0) * mask.w + (x - x0)] = 1;
      }
    }
  }
  removeBorderComponents(mask);
  dropArtworkComponents(mask);
  // Grow the mask to swallow anti-aliased letter edges.
  final lineGuess = math.min(text.height, 60.0);
  dilateMask(mask, math.max(2, (lineGuess * 0.07).round()) + extraDilate);
  // Rebuild the removed lettering from its surroundings (flat balloon
  // colour, gradient or real texture), with a quality check per part.
  restoreMasked(ras, mask, stats: stats);
  return !flat;
}

void fillMask(Raster ras, InkMask mask, int r, int g, int b) {
  for (int k = 0; k < mask.m.length; k++) {
    if (mask.m[k] == 0) continue;
    final x = k % mask.w + mask.x0, y = k ~/ mask.w + mask.y0;
    if (x < 0 || y < 0 || x >= ras.width || y >= ras.height) continue;
    final i = (y * ras.width + x) * 4;
    ras.px[i] = r;
    ras.px[i + 1] = g;
    ras.px[i + 2] = b;
    ras.px[i + 3] = 255;
  }
}

/// A connected group of mask pixels.
class MaskComponent {
  final List<int> members; // indices into the mask
  final int minX, minY, maxX, maxY; // mask coordinates
  final bool touchesEdge;
  MaskComponent(this.members, this.minX, this.minY, this.maxX, this.maxY, this.touchesEdge);
  int get width => maxX - minX + 1;
  int get height => maxY - minY + 1;
}

/// Connected components of [mask] (4- or 8-connected).
List<MaskComponent> maskComponents(InkMask mask, {bool eight = false}) {
  final w = mask.w, h = mask.h;
  final seen = Uint8List(w * h);
  final out = <MaskComponent>[];
  final stack = <int>[];
  for (int start = 0; start < w * h; start++) {
    if (mask.m[start] == 0 || seen[start] != 0) continue;
    seen[start] = 1;
    stack.add(start);
    final members = <int>[];
    bool edge = false;
    int minX = w, maxX = 0, minY = h, maxY = 0;
    while (stack.isNotEmpty) {
      final k = stack.removeLast();
      members.add(k);
      final x = k % w, y = k ~/ w;
      if (x == 0 || y == 0 || x == w - 1 || y == h - 1) edge = true;
      if (x < minX) minX = x;
      if (x > maxX) maxX = x;
      if (y < minY) minY = y;
      if (y > maxY) maxY = y;
      for (int dy = -1; dy <= 1; dy++) {
        final ny = y + dy;
        if (ny < 0 || ny >= h) continue;
        for (int dx = -1; dx <= 1; dx++) {
          if (dx == 0 && dy == 0) continue;
          if (!eight && dx != 0 && dy != 0) continue;
          final nx = x + dx;
          if (nx < 0 || nx >= w) continue;
          final n = ny * w + nx;
          if (mask.m[n] != 0 && seen[n] == 0) {
            seen[n] = 1;
            stack.add(n);
          }
        }
      }
    }
    out.add(MaskComponent(members, minX, minY, maxX, maxY, edge));
  }
  return out;
}

/// Lettering is made of many small glyphs of similar height. A component
/// that is much taller AND wider than a typical glyph, or covers a large
/// part of the box, is artwork (a hand, hair, an object) reaching into the
/// text area: it is removed from the mask so the cleaner leaves it alone.
void dropArtworkComponents(InkMask mask) {
  final comps = maskComponents(mask);
  if (comps.length < 2) return;
  final heights = comps.where((c) => c.members.length >= 6).map((c) => c.height).toList()..sort();
  if (heights.isEmpty) return;
  // Upper quartile: robust against many small dots / punctuation marks.
  final glyph = heights[(heights.length * 3) ~/ 4];
  final boxArea = mask.w * mask.h;
  for (final c in comps) {
    final big = c.height > glyph * 3 && c.width > glyph * 3 && c.members.length > glyph * glyph * 2;
    final huge = c.members.length > boxArea * 0.35;
    // Solid shape taller than a text line: letters are thin strokes, a
    // filled area (hair, clothing, a hand) is not.
    final fill = c.members.length / (c.width * c.height);
    final solid = c.height > glyph * 1.6 && fill > 0.6 && c.members.length > glyph * glyph * 2;
    if (big || huge || solid) {
      for (final k in c.members) {
        mask.m[k] = 0;
      }
    }
  }
}

/// Drops ink components that touch the mask edge and are long and thin:
/// those are balloon borders or panel lines, not letters.
void removeBorderComponents(InkMask mask) {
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

InkMask strokeMask(Raster ras, BrushStroke s) {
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
  final mask = InkMask(x0, y0, x1 - x0 + 1, y1 - y0 + 1);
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
  final mask = strokeMask(ras, s);
  switch (s.mode) {
    case BrushMode.heal:
      restoreMasked(ras, mask);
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

  /// The untouched original. Every region is cleaned from these pixels and
  /// checked against them. Defaults to [basePath].
  final String? verifyAgainst;

  /// When set, a mask of every changed pixel is written here (layer).
  final String? maskPath;

  /// Every lettering area of the page (never used as a rebuilding source).
  final List<CleanTarget> allTargets;
  const AutoCleanArgs(this.basePath, this.outPath, this.targets,
      {this.verifyAgainst, this.maskPath, this.allTargets = const []});
}

/// Cleans every target with its own method (see [cleanTargetSmart]) and
/// writes the result to [AutoCleanArgs.outPath]. Regions whose result is not
/// reliable are left untouched and reported (status offered / needsBubble).
CleanReport runAutoClean(AutoCleanArgs a) {
  final ras = Raster.decodeFile(a.basePath);
  final vp = a.verifyAgainst;
  final orig = vp == null || vp == a.basePath ? ras.clone() : Raster.decodeFile(vp);
  final stats = RestoreStats();
  final results = smartClean(ras, orig, a.targets, stats,
      allTargets: a.allTargets.isEmpty ? a.targets : [...a.allTargets, ...a.targets]);
  File(a.outPath).writeAsBytesSync(ras.encodePng());
  final mp = a.maskPath;
  if (mp != null) File(mp).writeAsBytesSync(changeMask(ras, orig).encodePng());
  final inpainted = results.where((r) => r.applied && r.used == CleanMethod.restore).length;
  return CleanReport(a.targets.length, inpainted, 0, stats.texture, stats.retries,
      List.of(stats.defects), 0, null, results);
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

// ---------------------------------------------------------------------------
// Manual polygon selection

enum PolyAction { removeText, rebuild, whiteFill, restoreOriginal }

class PolygonArgs {
  final String basePath, originalPath, outPath;
  final List<Offset> points;
  final PolyAction action;
  const PolygonArgs(this.basePath, this.originalPath, this.outPath, this.points, this.action);
}

/// Pixels inside a polygon (even-odd rule), as a mask over its bounds.
InkMask polygonMask(List<Offset> pts, int w, int h) {
  var minX = double.infinity, minY = double.infinity, maxX = -double.infinity, maxY = -double.infinity;
  for (final p in pts) {
    minX = math.min(minX, p.dx);
    minY = math.min(minY, p.dy);
    maxX = math.max(maxX, p.dx);
    maxY = math.max(maxY, p.dy);
  }
  final x0 = math.max(0, minX.floor()), y0 = math.max(0, minY.floor());
  final x1 = math.min(w, maxX.ceil() + 1), y1 = math.min(h, maxY.ceil() + 1);
  final m = InkMask(x0, y0, math.max(1, x1 - x0), math.max(1, y1 - y0));
  for (int y = y0; y < y1; y++) {
    final cy = y + 0.5;
    final xs = <double>[];
    for (int i = 0; i < pts.length; i++) {
      final a = pts[i], b = pts[(i + 1) % pts.length];
      if ((a.dy <= cy && b.dy > cy) || (b.dy <= cy && a.dy > cy)) {
        xs.add(a.dx + (cy - a.dy) / (b.dy - a.dy) * (b.dx - a.dx));
      }
    }
    xs.sort();
    for (int k = 0; k + 1 < xs.length; k += 2) {
      for (int x = math.max(x0, (xs[k] - 0.5).ceil()); x < math.min(x1, (xs[k + 1] - 0.5).ceil() + 1); x++) {
        if (x + 0.5 >= xs[k] && x + 0.5 <= xs[k + 1]) m.m[(y - y0) * m.w + x - x0] = 1;
      }
    }
  }
  return m;
}

/// Applies a polygon action as a new image. Returns the changed pixels.
int runPolygon(PolygonArgs a) {
  final ras = Raster.decodeFile(a.basePath);
  final orig = Raster.decodeFile(a.originalPath);
  if (a.points.length < 3) {
    File(a.outPath).writeAsBytesSync(ras.encodePng());
    return 0;
  }
  final poly = polygonMask(a.points, ras.width, ras.height);
  var m = poly;
  switch (a.action) {
    case PolyAction.restoreOriginal:
      for (int k = 0; k < m.m.length; k++) {
        if (m.m[k] == 0) continue;
        final i = ((k ~/ m.w + m.y0) * ras.width + k % m.w + m.x0) * 4;
        ras.px.setRange(i, i + 4, orig.px, i);
      }
    case PolyAction.whiteFill:
      fillMask(ras, m, 255, 255, 255);
    case PolyAction.rebuild:
      restoreMasked(ras, m);
    case PolyAction.removeText:
      // Only the lettering inside the selection (precise mask), rebuilt
      // from the surroundings; the rest of the selection is untouched.
      final box = Rect.fromLTWH(m.x0.toDouble(), m.y0.toDouble(), m.w.toDouble(), m.h.toDouble());
      final tm = buildTextMask(orig, [box], within: poly);
      if (tm == null || tm.pixels == 0) {
        m = InkMask(0, 0, 1, 1);
        break;
      }
      final restore = withFringe(orig, tm);
      for (int k = 0; k < restore.m.length; k++) {
        if (restore.m[k] == 0) continue;
        final gx = k % restore.w + restore.x0 - poly.x0, gy = k ~/ restore.w + restore.y0 - poly.y0;
        if (gx < 0 || gy < 0 || gx >= poly.w || gy >= poly.h || poly.m[gy * poly.w + gx] == 0) restore.m[k] = 0;
      }
      m = restore;
      restoreMasked(ras, m);
  }
  File(a.outPath).writeAsBytesSync(ras.encodePng());
  int n = 0;
  for (final v in m.m) {
    if (v != 0) n++;
  }
  return n;
}
