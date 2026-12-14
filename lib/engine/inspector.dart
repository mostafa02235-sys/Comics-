import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Offset, Rect;

import 'cleaner.dart';
import 'raster.dart';

/// Pixel-level problems the inspector can find on an edited page.
enum ImageFindingKind {
  /// Original lettering that is still visible after cleaning.
  textRemnant,

  /// Small isolated marks left inside a cleaned balloon.
  strayMark,

  /// Balloon border pixels lost by editing.
  borderDamage,

  /// Artwork outside the text areas changed by editing.
  artworkDamage,

  /// Blotchy / uneven reconstruction inside a flat balloon.
  unevenFill,
}

/// Plain geometry of a text region, sendable to an isolate.
class RegionGeom {
  final String id;
  final Rect textRect;
  final Rect bubbleRect;
  final bool inBubble;
  final bool clean;
  const RegionGeom(this.id, this.textRect, this.bubbleRect, this.inBubble, this.clean);
}

class ImageFinding {
  final ImageFindingKind kind;
  final String? regionId;
  final Rect rect;
  final int pixels;
  const ImageFinding(this.kind, this.regionId, this.rect, this.pixels);
}

class ImageInspectArgs {
  final String originalPath;
  final String currentPath;
  final List<RegionGeom> regions;
  const ImageInspectArgs(this.originalPath, this.currentPath, this.regions);
}

Rect _clampRect(Rect r, Raster ras) =>
    r.intersect(Rect.fromLTWH(0, 0, ras.width.toDouble(), ras.height.toDouble()));

/// Background colour around a text box (inside the balloon when there is one).
(int, int, int, bool) _background(Raster ras, Rect text, Rect bubble, bool inBubble) {
  final pad = math.max(4.0, text.shortestSide * 0.12);
  var ring = text.inflate(pad);
  if (inBubble) ring = ring.intersect(bubble.deflate(1));
  final (r, g, b, spread) = ringStats(ras, ring, text);
  return (r, g, b, spread < 14);
}

/// Original lettering pixels that are still unchanged in [cur]. Uses the
/// same rules as the cleaner (borders and artwork are excluded), so a
/// re-check after repair agrees with the repair itself.
InkMask? remnantMask(Raster cur, Raster orig, Rect textRect, Rect bubble, bool inBubble) {
  final text = _clampRect(textRect, orig);
  if (text.width < 3 || text.height < 3) return null;
  final (br, bg, bb, flat) = _background(orig, text, bubble, inBubble);
  final thr = flat ? 55 * 55 : 70 * 70;
  final x0 = text.left.floor(), y0 = text.top.floor();
  final x1 = text.right.ceil().clamp(0, orig.width - 1);
  final y1 = text.bottom.ceil().clamp(0, orig.height - 1);
  final mask = InkMask(x0, y0, x1 - x0 + 1, y1 - y0 + 1);
  int n = 0;
  for (int y = y0; y <= y1; y++) {
    for (int x = x0; x <= x1; x++) {
      final i = (y * orig.width + x) * 4;
      final ink = colorDist2(orig.px, i, br, bg, bb) > thr;
      if (!ink) continue;
      final unchanged = colorDist2(cur.px, i, orig.px[i], orig.px[i + 1], orig.px[i + 2]) < 18 * 18;
      if (unchanged) {
        mask.m[(y - y0) * mask.w + (x - x0)] = 1;
        n++;
      }
    }
  }
  if (n == 0) return null;
  removeBorderComponents(mask);
  dropArtworkComponents(mask);
  // Ignore single-pixel noise (JPEG artefacts).
  for (final c in maskComponents(mask, eight: true)) {
    if (c.members.length < 4) {
      for (final k in c.members) {
        mask.m[k] = 0;
      }
    }
  }
  return mask;
}

Rect? _maskBounds(InkMask m) {
  int minX = m.w, minY = m.h, maxX = -1, maxY = -1;
  for (int k = 0; k < m.m.length; k++) {
    if (m.m[k] == 0) continue;
    final x = k % m.w, y = k ~/ m.w;
    if (x < minX) minX = x;
    if (x > maxX) maxX = x;
    if (y < minY) minY = y;
    if (y > maxY) maxY = y;
  }
  if (maxX < 0) return null;
  return Rect.fromLTRB((m.x0 + minX).toDouble(), (m.y0 + minY).toDouble(),
      (m.x0 + maxX + 1).toDouble(), (m.y0 + maxY + 1).toDouble());
}

int _count(InkMask m) {
  int n = 0;
  for (final v in m.m) {
    if (v != 0) n++;
  }
  return n;
}

/// Small marks fully surrounded by balloon colour inside the balloon
/// interior (outside the text box, which the remnant check covers).
List<Rect> strayMarks(Raster cur, RegionGeom r) {
  if (!r.inBubble) return const [];
  final b = _clampRect(r.bubbleRect, cur);
  if (b.width < 20 || b.height < 20) return const [];
  final scan = Rect.fromLTRB(b.left + b.width * 0.06, b.top + b.height * 0.06,
      b.right - b.width * 0.06, b.bottom - b.height * 0.06);
  final (fr, fg, fb, flat) = _background(cur, _clampRect(r.textRect, cur), b, true);
  if (!flat) return const [];
  final x0 = scan.left.floor(), y0 = scan.top.floor();
  final mask = InkMask(x0, y0, scan.width.floor(), scan.height.floor());
  final skip = r.textRect.inflate(2);
  for (int y = 0; y < mask.h; y++) {
    for (int x = 0; x < mask.w; x++) {
      final px = x + x0, py = y + y0;
      if (skip.contains(Offset(px + 0.5, py + 0.5))) continue;
      final i = (py * cur.width + px) * 4;
      if (colorDist2(cur.px, i, fr, fg, fb) > 60 * 60) mask.m[y * mask.w + x] = 1;
    }
  }
  final maxArea = math.max(400, (b.width * b.height * 0.01).round());
  final out = <Rect>[];
  for (final c in maskComponents(mask, eight: true)) {
    if (c.touchesEdge || c.members.length < 3 || c.members.length > maxArea) continue;
    final rect = Rect.fromLTRB((x0 + c.minX).toDouble(), (y0 + c.minY).toDouble(),
        (x0 + c.maxX + 1).toDouble(), (y0 + c.maxY + 1).toDouble());
    // The ring around the mark must be (almost) pure balloon colour;
    // otherwise it is part of a drawing, not a stray mark.
    final ring = rect.inflate(3);
    int total = 0, same = 0;
    for (int y = ring.top.floor(); y < ring.bottom; y++) {
      for (int x = ring.left.floor(); x < ring.right; x++) {
        if (x < 0 || y < 0 || x >= cur.width || y >= cur.height) continue;
        if (rect.contains(Offset(x + 0.5, y + 0.5))) continue;
        total++;
        if (colorDist2(cur.px, (y * cur.width + x) * 4, fr, fg, fb) < 30 * 30) same++;
      }
    }
    if (total > 0 && same >= total * 0.92) out.add(rect);
    if (out.length >= 12) break;
  }
  return out;
}

/// Mean deviation from the balloon colour of the non-ink pixels inside the
/// cleaned text box (high = blotchy reconstruction).
double fillUnevenness(Raster cur, RegionGeom r) {
  if (!r.inBubble) return 0;
  final text = _clampRect(r.textRect, cur).deflate(1);
  if (text.width < 4 || text.height < 4) return 0;
  final (br, bg, bb, flat) = _background(cur, text, r.bubbleRect, true);
  if (!flat) return 0;
  double dev = 0;
  int n = 0;
  for (int y = text.top.floor(); y < text.bottom; y++) {
    for (int x = text.left.floor(); x < text.right; x++) {
      final i = (y * cur.width + x) * 4;
      final d = colorDist2(cur.px, i, br, bg, bb);
      if (d > 55 * 55) continue; // ink is handled by the remnant check
      dev += math.sqrt(d.toDouble());
      n++;
    }
  }
  return n == 0 ? 0 : dev / n;
}

/// Ink of the original artwork (outside every text box) that editing
/// removed. Returns clustered bounding boxes.
List<Rect> lostInk(Raster cur, Raster orig, List<Rect> textRects) {
  final w = orig.width, h = orig.height;
  final mask = InkMask(0, 0, w, h);
  final ex = textRects.map((r) => r.inflate(1)).toList();
  int n = 0;
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      final i = (y * w + x) * 4;
      final lo = (orig.px[i] * 299 + orig.px[i + 1] * 587 + orig.px[i + 2] * 114) ~/ 1000;
      if (lo > 120) continue;
      final lc = (cur.px[i] * 299 + cur.px[i + 1] * 587 + cur.px[i + 2] * 114) ~/ 1000;
      if (lc - lo < 70) continue;
      bool inText = false;
      for (final t in ex) {
        if (x >= t.left && x < t.right && y >= t.top && y < t.bottom) {
          inText = true;
          break;
        }
      }
      if (inText) continue;
      mask.m[y * w + x] = 1;
      n++;
    }
  }
  if (n == 0) return const [];
  final boxes = <Rect>[
    for (final c in maskComponents(mask, eight: true))
      if (c.members.length >= 6)
        Rect.fromLTRB(c.minX.toDouble(), c.minY.toDouble(), c.maxX + 1.0, c.maxY + 1.0),
  ];
  return _cluster(boxes, 8).take(30).toList();
}

List<Rect> _cluster(List<Rect> boxes, double gap) {
  final out = [...boxes];
  bool merged = true;
  while (merged) {
    merged = false;
    for (int i = 0; i < out.length && !merged; i++) {
      for (int j = i + 1; j < out.length; j++) {
        if (out[i].inflate(gap).overlaps(out[j])) {
          out[i] = out[i].expandToInclude(out[j]);
          out.removeAt(j);
          merged = true;
          break;
        }
      }
    }
  }
  out.sort((a, b) => (b.width * b.height).compareTo(a.width * a.height));
  return out;
}

/// Runs all pixel checks (in a background isolate).
List<ImageFinding> runImageInspection(ImageInspectArgs a) {
  if (a.currentPath == a.originalPath) return const [];
  final orig = Raster.decodeFile(a.originalPath);
  final cur = Raster.decodeFile(a.currentPath);
  if (orig.width != cur.width || orig.height != cur.height) return const [];
  final out = <ImageFinding>[];
  for (final r in a.regions) {
    if (!r.clean) continue;
    final m = remnantMask(cur, orig, r.textRect, r.bubbleRect, r.inBubble);
    if (m != null) {
      final n = _count(m);
      final area = r.textRect.width * r.textRect.height;
      if (n > math.max(12, area * 0.002)) {
        out.add(ImageFinding(ImageFindingKind.textRemnant, r.id, _maskBounds(m)!, n));
      }
    }
    for (final s in strayMarks(cur, r)) {
      out.add(ImageFinding(ImageFindingKind.strayMark, r.id, s, (s.width * s.height).round()));
    }
    final dev = fillUnevenness(cur, r);
    if (dev > 7) {
      out.add(ImageFinding(ImageFindingKind.unevenFill, r.id, r.textRect, dev.round()));
    }
  }
  for (final box in lostInk(cur, orig, a.regions.map((r) => r.textRect).toList())) {
    String? owner;
    for (final r in a.regions) {
      if (r.inBubble && r.bubbleRect.inflate(6).contains(box.center)) {
        owner = r.id;
        break;
      }
    }
    out.add(ImageFinding(owner != null ? ImageFindingKind.borderDamage : ImageFindingKind.artworkDamage,
        owner, box, (box.width * box.height).round()));
  }
  return out;
}

/// Second pass after automatic cleaning: finds lettering the first pass
/// missed (faint anti-aliasing, letters touching the box edge) and removes
/// it. Returns the number of areas repaired.
int verifyAndRepair(Raster cur, Raster orig, List<CleanTarget> targets) {
  int repaired = 0;
  for (final t in targets) {
    final m = remnantMask(cur, orig, t.textRect, t.bubbleRect, t.inBubble);
    if (m == null) continue;
    final n = _count(m);
    if (n <= math.max(12, t.textRect.width * t.textRect.height * 0.002)) continue;
    dilateMask(m, 2);
    final (br, bg, bb, flat) = _background(cur, _clampRect(t.textRect, cur), t.bubbleRect, t.inBubble);
    if (flat) {
      fillMask(cur, m, br, bg, bb);
    } else {
      inpaintMask(cur, m);
    }
    repaired++;
  }
  return repaired;
}

// ---------------------------------------------------------------------------
// Repairs

enum RepairKind { reclean, removeMarks, restore, flatten }

class RepairOp {
  final RepairKind kind;
  final Rect rect;
  final Rect bubbleRect;
  final bool inBubble;
  const RepairOp(this.kind, this.rect, this.bubbleRect, this.inBubble);
}

class RepairArgs {
  final String currentPath;
  final String originalPath;
  final String outPath;
  final List<RepairOp> ops;
  final List<Rect> textRects;
  const RepairArgs(this.currentPath, this.originalPath, this.outPath, this.ops, this.textRects);
}

/// Applies [RepairArgs.ops] to the current image and writes a new version.
/// The original file is only read (for restoring), never written.
int runRepairs(RepairArgs a) {
  final orig = Raster.decodeFile(a.originalPath);
  final cur = Raster.decodeFile(a.currentPath);
  if (orig.width != cur.width || orig.height != cur.height) {
    throw StateError('Image size changed; cannot repair.');
  }
  int applied = 0;
  for (final op in a.ops) {
    switch (op.kind) {
      case RepairKind.reclean:
        final m = remnantMask(cur, orig, op.rect, op.bubbleRect, op.inBubble);
        if (m == null) break;
        dilateMask(m, 2);
        final (br, bg, bb, flat) = _background(orig, _clampRect(op.rect, orig), op.bubbleRect, op.inBubble);
        if (flat) {
          // Use the colour of the cleaned balloon so the patch matches.
          final (cr, cg, cb, _) = _background(cur, _clampRect(op.rect, cur), op.bubbleRect, op.inBubble);
          fillMask(cur, m, op.inBubble ? cr : br, op.inBubble ? cg : bg, op.inBubble ? cb : bb);
        } else {
          inpaintMask(cur, m);
        }
        applied++;
      case RepairKind.removeMarks:
        final rect = _clampRect(op.rect.inflate(2), cur);
        final (fr, fg, fb, _) = _background(cur, rect, op.bubbleRect, true);
        final m = InkMask(rect.left.floor(), rect.top.floor(), rect.width.ceil(), rect.height.ceil());
        for (int y = 0; y < m.h; y++) {
          for (int x = 0; x < m.w; x++) {
            final px = x + m.x0, py = y + m.y0;
            if (px >= cur.width || py >= cur.height) continue;
            if (colorDist2(cur.px, (py * cur.width + px) * 4, fr, fg, fb) > 40 * 40) {
              m.m[y * m.w + x] = 1;
            }
          }
        }
        dilateMask(m, 1);
        fillMask(cur, m, fr, fg, fb);
        applied++;
      case RepairKind.restore:
        final rect = _clampRect(op.rect.inflate(2), cur);
        final ex = a.textRects.map((t) => t.inflate(1)).toList();
        for (int y = rect.top.floor(); y < rect.bottom; y++) {
          for (int x = rect.left.floor(); x < rect.right; x++) {
            bool inText = false;
            for (final t in ex) {
              if (x >= t.left && x < t.right && y >= t.top && y < t.bottom) {
                inText = true;
                break;
              }
            }
            if (inText) continue;
            final i = (y * cur.width + x) * 4;
            cur.px[i] = orig.px[i];
            cur.px[i + 1] = orig.px[i + 1];
            cur.px[i + 2] = orig.px[i + 2];
            cur.px[i + 3] = orig.px[i + 3];
          }
        }
        applied++;
      case RepairKind.flatten:
        final text = _clampRect(op.rect, cur).deflate(1);
        if (text.width < 2 || text.height < 2) break;
        final (br, bg, bb, flat) = _background(cur, text, op.bubbleRect, true);
        if (!flat) break;
        for (int y = text.top.floor(); y < text.bottom; y++) {
          for (int x = text.left.floor(); x < text.right; x++) {
            final i = (y * cur.width + x) * 4;
            if (colorDist2(cur.px, i, br, bg, bb) < 55 * 55) {
              cur.px[i] = br;
              cur.px[i + 1] = bg;
              cur.px[i + 2] = bb;
            }
          }
        }
        applied++;
    }
  }
  File(a.outPath).writeAsBytesSync(cur.encodePng());
  return applied;
}

/// Restores original pixels inside [rect] (used by "Restore area").
class RestoreArgs {
  final String currentPath;
  final String originalPath;
  final String outPath;
  final Rect rect;
  const RestoreArgs(this.currentPath, this.originalPath, this.outPath, this.rect);
}

void runRestoreArea(RestoreArgs a) {
  final orig = Raster.decodeFile(a.originalPath);
  final cur = Raster.decodeFile(a.currentPath);
  final r = _clampRect(a.rect, orig);
  final int x0 = r.left.floor().clamp(0, orig.width);
  final int x1 = r.right.ceil().clamp(0, orig.width);
  final int y0 = r.top.floor().clamp(0, orig.height);
  final int y1 = r.bottom.ceil().clamp(0, orig.height);
  if (x1 > x0) {
    for (int y = y0; y < y1; y++) {
      final int s = (y * orig.width + x0) * 4;
      final int e = (y * orig.width + x1) * 4;
      cur.px.setRange(s, e, Uint8List.sublistView(orig.px, s, e));
    }
  }
  File(a.outPath).writeAsBytesSync(cur.encodePng());
}
