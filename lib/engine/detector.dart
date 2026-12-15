import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Rect;

import '../models/models.dart';

/// One line of text returned by the OCR engine, in original image pixels.
class OcrLine {
  final Rect box;
  final String text;

  /// Boxes of the single letters (ML Kit symbols; word boxes when the
  /// engine gives no letters). Used for precise lettering masks.
  final List<Rect> chars;
  const OcrLine(this.box, this.text, [this.chars = const []]);

  Map<String, dynamic> toJson() => {
        'b': rectToJson(box),
        't': text,
        if (chars.isNotEmpty) 'c': [for (final c in chars) rectToJson(c)],
      };
  factory OcrLine.fromJson(Map<String, dynamic> j) => OcrLine(rectFromJson(j['b']), j['t'] as String,
      [for (final c in (j['c'] as List? ?? const [])) rectFromJson(c)]);
}

/// Input for the detector (sendable to an isolate).
class DetectInput {
  final Uint8List lum; // downscaled luminance plane
  final int w, h; // size of [lum]
  final double scale; // lum size / original size
  final int origW, origH;
  final List<OcrLine> lines;
  final bool rightToLeft; // manga reading order
  const DetectInput({
    required this.lum,
    required this.w,
    required this.h,
    required this.scale,
    required this.origW,
    required this.origH,
    required this.lines,
    required this.rightToLeft,
  });
}

final _sfxWords = RegExp(
    r'^(BOOM|BAM|BANG|POW|WHAM|CRASH|KRAK|KRAKA|CRACK|SNAP|THUD|THUMP|SLAM|'
    r'SMASH|ZAP|ZOOM|WHOOSH|SWOOSH|FWOOSH|VROOM|SPLASH|SPLAT|KABOOM|BLAM|'
    r'CLICK|CLANG|CLANK|RING|RRING|BZZT?|BUZZ|HISS|GRR+|ARGH+|AAA+H*|'
    r'HA(HA)+|HEH(HEH)*|TAP|KNOCK|BEEP|SKREE+|WHUD|KRSH|THWIP|THWACK|'
    r'SHIIN+G*|DOKI|BA-?DUMP|BADUMP|THMP|WHAM)!*$');

bool looksLikeSfx(String text) {
  final t = text.trim().toUpperCase().replaceAll(RegExp(r'[\s.…]+'), '');
  if (t.isEmpty) return false;
  if (_sfxWords.hasMatch(t)) return true;
  // Very short, only letters and "!" and with a repeated letter: "KRRRK!".
  if (t.length <= 10 &&
      RegExp(r'^[A-Z!\-]+$').hasMatch(t) &&
      RegExp(r'([A-Z])\1\1').hasMatch(t)) {
    return true;
  }
  return false;
}

class LineGroup {
  final List<OcrLine> lines = [];
  Rect box;
  LineGroup(OcrLine l) : box = l.box {
    lines.add(l);
  }
  double get medianLineHeight {
    final hs = lines.map((l) => l.box.height).toList()..sort();
    return hs[hs.length ~/ 2];
  }
}

/// Merges OCR lines into text blocks (one block per balloon in most cases).
List<LineGroup> groupLines(List<OcrLine> input) {
  final lines = input.where((l) => l.text.trim().isNotEmpty).toList()
    ..sort((a, b) => a.box.top.compareTo(b.box.top));
  final n = lines.length;
  final parent = List<int>.generate(n, (i) => i);
  int find(int i) {
    while (parent[i] != i) {
      parent[i] = parent[parent[i]];
      i = parent[i];
    }
    return i;
  }

  for (int i = 0; i < n; i++) {
    for (int j = i + 1; j < n; j++) {
      final a = lines[i].box, b = lines[j].box;
      final lh = math.max(a.height, b.height);
      final ratio = math.max(a.height, b.height) /
          math.max(1.0, math.min(a.height, b.height));
      if (ratio > 2.2) continue;
      final vGap = b.top > a.bottom
          ? b.top - a.bottom
          : (a.top > b.bottom ? a.top - b.bottom : 0.0);
      if (vGap > lh * 0.9) continue;
      final overlapX =
          math.min(a.right, b.right) - math.max(a.left, b.left);
      final centerDist = (a.center.dx - b.center.dx).abs();
      final minW = math.min(a.width, b.width);
      final maxW = math.max(a.width, b.width);
      final sameRow = vGap == 0 &&
          (a.center.dy - b.center.dy).abs() < lh * 0.5 &&
          (overlapX > -lh * 1.2);
      if (overlapX > minW * 0.3 || centerDist < maxW * 0.35 || sameRow) {
        parent[find(j)] = find(i);
      }
    }
  }
  final map = <int, LineGroup>{};
  for (int i = 0; i < n; i++) {
    final r = find(i);
    final g = map[r];
    if (g == null) {
      map[r] = LineGroup(lines[i]);
    } else {
      g.lines.add(lines[i]);
      g.box = g.box.expandToInclude(lines[i].box);
    }
  }
  return map.values.toList();
}

/// Joins OCR lines into one sentence, repairing hyphenated line breaks.
String joinLines(List<OcrLine> lines) {
  final sorted = [...lines]..sort((a, b) {
      final dy = a.box.center.dy - b.box.center.dy;
      if (dy.abs() < math.min(a.box.height, b.box.height) * 0.5) {
        return a.box.left.compareTo(b.box.left);
      }
      return dy.sign.toInt();
    });
  final sb = StringBuffer();
  for (final l in sorted) {
    final t = l.text.trim();
    if (t.isEmpty) continue;
    final cur = sb.toString();
    if (cur.isEmpty) {
      sb.write(t);
    } else if (cur.endsWith('-') && !cur.endsWith('--')) {
      final s = cur.substring(0, cur.length - 1);
      sb
        ..clear()
        ..write(s)
        ..write(t);
    } else {
      sb.write(' ');
      sb.write(t);
    }
  }
  return sb.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
}

class _Fill {
  final Rect box; // in lum coords
  final int count;
  final bool bounded;
  final bool rectangular;
  final bool light;
  const _Fill(this.box, this.count, this.bounded, this.rectangular,
      [this.light = true]);
}

/// Flood-fills the balloon background around a text block.
_Fill? _floodBubble(DetectInput d, Rect textBoxLum, double lineHLum) {
  final w = d.w, h = d.h, lum = d.lum;
  final pad = math.max(2.0, lineHLum * 0.35);
  final ring = textBoxLum.inflate(pad);
  // Sample the ring around the text to know the balloon colour.
  final samples = <int>[];
  void sample(int x, int y) {
    if (x >= 0 && y >= 0 && x < w && y < h) samples.add(lum[y * w + x]);
  }

  final l = ring.left.floor(), r = ring.right.ceil();
  final t = ring.top.floor(), b = ring.bottom.ceil();
  for (int x = l; x <= r; x += 1) {
    sample(x, t);
    sample(x, b);
  }
  for (int y = t; y <= b; y += 1) {
    sample(l, y);
    sample(r, y);
  }
  if (samples.length < 8) return null;
  samples.sort();
  final median = samples[samples.length ~/ 2];
  final p25 = samples[samples.length ~/ 4];
  final bool light;
  if (median >= 165 && p25 >= 120) {
    light = true;
  } else if (median <= 80 && samples[samples.length * 3 ~/ 4] <= 120) {
    light = false;
  } else {
    return const _Fill(Rect.zero, 0, false, false);
  }
  final thr = light ? math.max(135, median - 50) : math.min(110, median + 50);
  bool isBg(int v) => light ? v >= thr : v <= thr;

  // Search window: the balloon is rarely more than ~3x the text block.
  final win = Rect.fromLTRB(
    math.max(0, textBoxLum.left - textBoxLum.width * 1.3 - lineHLum * 2),
    math.max(0, textBoxLum.top - textBoxLum.height * 1.3 - lineHLum * 2),
    math.min(w - 1.0, textBoxLum.right + textBoxLum.width * 1.3 + lineHLum * 2),
    math.min(
        h - 1.0, textBoxLum.bottom + textBoxLum.height * 1.3 + lineHLum * 2),
  );
  final wl = win.left.floor(), wt = win.top.floor();
  final wr = win.right.floor(), wb = win.bottom.floor();
  final ww = wr - wl + 1, wh = wb - wt + 1;
  final seen = Uint8List(ww * wh);
  final q = Queue<int>();
  void seed(int x, int y) {
    if (x < wl || y < wt || x > wr || y > wb) return;
    final k = (y - wt) * ww + (x - wl);
    if (seen[k] != 0) return;
    if (!isBg(lum[y * w + x])) return;
    seen[k] = 1;
    q.add(k);
  }

  for (int x = l; x <= r; x++) {
    seed(x, t);
    seed(x, b);
  }
  for (int y = t; y <= b; y++) {
    seed(l, y);
    seed(r, y);
  }
  // Also seed the inside of the text box (spaces between letters).
  final step = math.max(1, (lineHLum / 4).floor());
  for (int y = textBoxLum.top.ceil(); y < textBoxLum.bottom; y += step) {
    for (int x = textBoxLum.left.ceil(); x < textBoxLum.right; x += step) {
      seed(x, y);
    }
  }
  if (q.isEmpty) return null;
  int minX = 1 << 30, minY = 1 << 30, maxX = -1, maxY = -1, count = 0;
  bool touches = false;
  final limit = ww * wh;
  while (q.isNotEmpty) {
    final k = q.removeFirst();
    final x = k % ww, y = k ~/ ww;
    count++;
    if (x < minX) minX = x;
    if (x > maxX) maxX = x;
    if (y < minY) minY = y;
    if (y > maxY) maxY = y;
    if (x == 0 || y == 0 || x == ww - 1 || y == wh - 1) {
      // Touching the image border is fine (balloons cut by the page edge),
      // touching the search window inside the image is a leak.
      final gx = x + wl, gy = y + wt;
      if (!(gx == 0 || gy == 0 || gx == w - 1 || gy == h - 1)) {
        touches = true;
        break;
      }
    }
    if (count > limit) break;
    // 4-neighbourhood
    void visit(int nx, int ny) {
      if (nx < 0 || ny < 0 || nx >= ww || ny >= wh) return;
      final nk = ny * ww + nx;
      if (seen[nk] != 0) return;
      seen[nk] = 1;
      if (isBg(lum[(ny + wt) * w + (nx + wl)])) q.add(nk);
    }

    visit(x + 1, y);
    visit(x - 1, y);
    visit(x, y + 1);
    visit(x, y - 1);
  }
  if (touches) return const _Fill(Rect.zero, 0, false, false);
  final box = Rect.fromLTRB((minX + wl).toDouble(), (minY + wt).toDouble(),
      (maxX + wl + 1).toDouble(), (maxY + wt + 1).toDouble());
  // A balloon must contain most of the text block.
  final inter = box.intersect(textBoxLum);
  if (inter.width <= 0 ||
      inter.height <= 0 ||
      inter.width * inter.height <
          textBoxLum.width * textBoxLum.height * 0.7) {
    return const _Fill(Rect.zero, 0, false, false);
  }
  // Corners filled => rectangular caption box.
  bool filledAt(double fx, double fy) {
    final x = (box.left + box.width * fx).floor() - wl;
    final y = (box.top + box.height * fy).floor() - wt;
    if (x < 0 || y < 0 || x >= ww || y >= wh) return false;
    return seen[y * ww + x] != 0 && isBg(lum[(y + wt) * w + (x + wl)]);
  }

  final corners = [
    filledAt(0.04, 0.04),
    filledAt(0.96, 0.04),
    filledAt(0.04, 0.96),
    filledAt(0.96, 0.96)
  ].where((e) => e).length;
  return _Fill(box, count, true, corners >= 3, light);
}

/// Computes where Arabic lettering should go inside a balloon.
Rect layoutFor(Rect bubble, Rect text, RegionType type, bool rectangular) {
  if (bubble == text) return text.inflate(text.shortestSide * 0.08);
  final double fx = rectangular ? 0.90 : 0.76;
  final double fy = rectangular ? 0.88 : 0.70;
  final inner = Rect.fromCenter(
      center: bubble.center,
      width: bubble.width * fx,
      height: bubble.height * fy);
  // Keep at least the original text area, but stay inside the balloon.
  final merged = inner.expandToInclude(text).intersect(bubble.deflate(2));
  return merged.width > 4 && merged.height > 4 ? merged : inner;
}

/// Sorts regions in reading order: rows top→bottom, then left→right
/// (western comics) or right→left (manga).
List<TextRegion> sortReadingOrder(List<TextRegion> regions, bool rtl) {
  final rs = [...regions]
    ..sort((a, b) => a.bubbleRect.top.compareTo(b.bubbleRect.top));
  final rows = <List<TextRegion>>[];
  for (final r in rs) {
    List<TextRegion>? row;
    for (final candidate in rows) {
      final ref = candidate.first.bubbleRect;
      final overlap = math.min(ref.bottom, r.bubbleRect.bottom) -
          math.max(ref.top, r.bubbleRect.top);
      if (overlap > math.min(ref.height, r.bubbleRect.height) * 0.45) {
        row = candidate;
        break;
      }
    }
    if (row == null) {
      rows.add([r]);
    } else {
      row.add(r);
    }
  }
  final out = <TextRegion>[];
  for (final row in rows) {
    row.sort((a, b) => rtl
        ? b.bubbleRect.center.dx.compareTo(a.bubbleRect.center.dx)
        : a.bubbleRect.center.dx.compareTo(b.bubbleRect.center.dx));
    out.addAll(row);
  }
  return out;
}

/// Full detection: groups OCR lines, finds balloons, classifies regions.
/// Runs in a background isolate.
List<Map<String, dynamic>> detectRegions(DetectInput d) {
  final groups = groupLines(d.lines);
  final allHeights = <double>[];
  for (final g in groups) {
    for (final l in g.lines) {
      allHeights.add(l.box.height);
    }
  }
  allHeights.sort();
  final pageMedianLh =
      allHeights.isEmpty ? 20.0 : allHeights[allHeights.length ~/ 2];

  final regions = <TextRegion>[];
  for (final g in groups) {
    final text = joinLines(g.lines);
    if (!RegExp(r'[A-Za-z0-9]').hasMatch(text)) continue;
    final lh = g.medianLineHeight;
    final textLum = Rect.fromLTRB(g.box.left * d.scale, g.box.top * d.scale,
        g.box.right * d.scale, g.box.bottom * d.scale);
    final fill = _floodBubble(d, textLum, lh * d.scale);
    Rect bubble;
    RegionType type;
    bool rectangular = false;
    int? fillColor;
    if (fill != null && fill.bounded) {
      fillColor = fill.light ? 0xFFFFFFFF : 0xFF000000;
      bubble = Rect.fromLTRB(fill.box.left / d.scale, fill.box.top / d.scale,
              fill.box.right / d.scale, fill.box.bottom / d.scale)
          .intersect(Rect.fromLTWH(0, 0, d.origW.toDouble(), d.origH.toDouble()));
      rectangular = fill.rectangular;
      type = rectangular ? RegionType.caption : RegionType.speech;
      if (looksLikeSfx(text) && lh > pageMedianLh * 1.8) type = RegionType.sfx;
    } else {
      bubble = g.box.inflate(lh * 0.25);
      if (looksLikeSfx(text) || lh > pageMedianLh * 2.2) {
        type = RegionType.sfx;
      } else if (g.lines.length >= 2 || text.split(' ').length >= 3) {
        type = RegionType.caption;
      } else {
        type = RegionType.other;
      }
    }
    regions.add(TextRegion(
      letterRects: [for (final l in g.lines) ...(l.chars.isNotEmpty ? l.chars : [l.box])],
      type: type,
      bubbleRect: bubble,
      textRect: g.box.inflate(math.max(2, lh * 0.12)),
      layoutRect: layoutFor(bubble, g.box, type, rectangular),
      sourceText: text,
      translate: type != RegionType.sfx,
      clean: type != RegionType.sfx,
      fillColor: fillColor,
    ));
  }

  // Merge blocks that ended up in the same balloon.
  final merged = <TextRegion>[];
  for (final r in regions) {
    TextRegion? host;
    for (final m in merged) {
      if (m.type == RegionType.sfx || r.type == RegionType.sfx) continue;
      final same = m.bubbleRect.contains(r.textRect.center) &&
          r.bubbleRect.contains(m.textRect.center);
      if (same && m.bubbleRect.overlaps(r.bubbleRect)) {
        host = m;
        break;
      }
    }
    if (host == null) {
      merged.add(r);
    } else {
      final first = host.textRect.top <= r.textRect.top ? host : r;
      final second = identical(first, host) ? r : host;
      host.sourceText = '${first.sourceText} ${second.sourceText}'.trim();
      host.textRect = host.textRect.expandToInclude(r.textRect);
      host.letterRects = [...host.letterRects, ...r.letterRects];
      host.bubbleRect = host.bubbleRect.expandToInclude(r.bubbleRect);
      host.layoutRect = layoutFor(host.bubbleRect, host.textRect, host.type,
          host.type == RegionType.caption);
    }
  }
  return sortReadingOrder(merged, d.rightToLeft)
      .map((r) => r.toJson())
      .toList();
}
