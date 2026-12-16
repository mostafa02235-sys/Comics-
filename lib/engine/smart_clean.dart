import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show Offset, Rect;

import '../models/models.dart' show CleanMethod, CleanStatus, RegionType;
import 'bubble_fill.dart';
import 'cleaner.dart';
import 'raster.dart';
import 'restoration.dart';
import 'text_mask.dart';

/// What kind of lettering a region is (decides the safest method).
enum RegionKind { whiteBubble, colorBubble, shadedBubble, overArt, sfx }

/// Outcome of cleaning one region.
class RegionResult {
  final String id;

  /// Method actually applied (restore / whiteFill / keep).
  final CleanMethod used;
  final CleanStatus status;
  final double confidence;
  final List<String> issues;

  /// Balloon interior found for the region (null = none / not reliable).
  final Rect? bubble;
  final RegionKind? kind;

  /// Measurements of the verification (for reports and tests).
  final RegionCheck? check;
  const RegionResult(this.id, this.used, this.status, this.confidence, this.issues, this.bubble,
      [this.kind, this.check]);

  /// Applied and verified (no user decision needed).
  bool get accepted => status == CleanStatus.ok;

  /// The image was changed for this region (ok or waiting for approval).
  bool get applied => status == CleanStatus.ok || status == CleanStatus.review;
}

/// Verification measurements of one cleaned region.
class RegionCheck {
  final int maskPixels;
  final int changedOutside; // pixels changed outside the mask (must be 0)
  final double inkLeft; // share of lettering pixels still looking like ink
  final double oddColors; // rebuilt pixels unlike any surrounding colour
  final double sharpness; // rebuilt detail / surrounding detail (1 = same)
  final double maskShare; // mask / letter-box area
  final double seam; // contrast across the mask edge / contrast in the surroundings
  const RegionCheck(this.maskPixels, this.changedOutside, this.inkLeft, this.oddColors, this.sharpness,
      this.maskShare, [this.seam = 1]);
}

/// Above: applied and accepted. Between [reviewConfidence] and this:
/// applied, but waiting for the user's approval. Below: rejected — the
/// original is kept and other methods are offered.
const double acceptConfidence = 0.85;
const double reviewConfidence = 0.6;

Rect _clamp(Rect r, Raster ras) =>
    r.intersect(Rect.fromLTWH(0, 0, ras.width.toDouble(), ras.height.toDouble()));

/// Copies the original pixels of [area] back (every clean of a region starts
/// from the untouched original, so re-cleaning never stacks damage).
void copyArea(Raster from, Raster to, Rect area) {
  final a = _clamp(area, to);
  if (a.isEmpty) return;
  final x0 = a.left.floor(), y0 = a.top.floor();
  final x1 = math.min(a.right.ceil(), to.width), y1 = math.min(a.bottom.ceil(), to.height);
  for (int y = y0; y < y1; y++) {
    final s = (y * to.width + x0) * 4, e = (y * to.width + x1) * 4;
    to.px.setRange(s, e, from.px, s);
  }
}

/// Copies back only the pixels of [m].
void copyMask(Raster from, Raster to, InkMask m) {
  for (int k = 0; k < m.m.length; k++) {
    if (m.m[k] == 0) continue;
    final x = k % m.w + m.x0, y = k ~/ m.w + m.y0;
    if (x < 0 || y < 0 || x >= to.width || y >= to.height) continue;
    final i = (y * to.width + x) * 4;
    to.px.setRange(i, i + 4, from.px, i);
  }
}

List<Rect> lettersOf(CleanTarget t) => t.letters.isNotEmpty ? t.letters : [t.textRect];

/// The area a clean of [t] can change.
Rect workArea(CleanTarget t, BubbleInterior? b) {
  var a = t.textRect;
  for (final l in lettersOf(t)) {
    a = a.expandToInclude(l);
  }
  a = a.inflate(math.max(6.0, a.shortestSide * 0.15));
  if (b != null) a = a.expandToInclude(b.bounds.inflate(1));
  return a;
}

/// Balloon around the region, only when the detector saw one and its
/// interior is closed and actually encloses the text.
BubbleInterior? balloonOf(Raster orig, CleanTarget t) {
  if (!t.inBubble && t.seed == null) return null;
  final b = findInterior(orig, t.textRect, seed: t.seed);
  if (b == null) return null;
  // The interior must stay near the balloon the detector found (or the
  // user tapped): a closed light area of the drawing is not a balloon.
  if (t.seed == null && t.bubbleRect.width > 0) {
    final inter = b.bounds.intersect(t.bubbleRect.inflate(8));
    final ba = b.bounds.width * b.bounds.height;
    final da = t.bubbleRect.width * t.bubbleRect.height;
    // Joined balloons share one interior: accept up to a few times the
    // detected balloon, as long as they overlap well.
    if (inter.isEmpty || inter.width * inter.height < math.min(ba, da) * 0.6 || ba > da * 4) {
      return BubbleInterior(b.mask, b.r, b.g, b.b, b.bounds, false, b.flat, b.coverage, 'not the balloon');
    }
  }
  return b;
}

RegionKind classify(CleanTarget t, BubbleInterior? b) {
  if (t.type == RegionType.sfx) return RegionKind.sfx;
  if (b != null && b.reliable) {
    if (!b.flat) return RegionKind.shadedBubble;
    return b.r >= 235 && b.g >= 235 && b.b >= 235 ? RegionKind.whiteBubble : RegionKind.colorBubble;
  }
  return RegionKind.overArt;
}

double _lap(Raster r, int x, int y) {
  if (x < 1 || y < 1 || x >= r.width - 1 || y >= r.height - 1) return 0;
  final w = r.width;
  int lum(int xx, int yy) {
    final i = (yy * w + xx) * 4;
    return (r.px[i] * 299 + r.px[i + 1] * 587 + r.px[i + 2] * 114) ~/ 1000;
  }

  return (4 * lum(x, y) - lum(x - 1, y) - lum(x + 1, y) - lum(x, y - 1) - lum(x, y + 1)).abs().toDouble();
}

/// Checks a cleaned region against the original.
RegionCheck verifyRegion(Raster orig, Raster out, TextMask tm, Rect area) {
  final m = tm.mask;
  final px = out.px;
  int maskN = 0, inkBefore = 0, inkAfter = 0, odd = 0;
  double lapIn = 0, lapRing = 0;
  int ringN = 0;
  for (int k = 0; k < m.m.length; k++) {
    if (m.m[k] == 0) continue;
    final x = k % m.w + m.x0, y = k ~/ m.w + m.y0;
    final i = (y * out.width + x) * 4;
    maskN++;
    // Lettering colours that the artwork also uses (black outlines over
    // line art) cannot tell remaining text from rebuilt art: skip them.
    if (tm.isInk(orig.px, i) && tm.distinctInk(orig.px, i)) {
      inkBefore++;
      // Still the lettering: still ink-like and (almost) unchanged.
      if (tm.isInk(px, i) && colorDist2(px, i, orig.px[i], orig.px[i + 1], orig.px[i + 2]) < 30 * 30) inkAfter++;
    }
    if (tm.nearestAround(px, i) > 60 * 60) odd++;
    lapIn += _lap(out, x, y);
  }
  // Detail of what the rebuilt pixels border on (1–3 px outside the mask):
  // a hole in a calm area should be calm, a hole in a drawing detailed.
  final a = _clamp(area, out);
  for (int y = math.max(0, m.y0 - 3); y < math.min(out.height, m.y0 + m.h + 3); y++) {
    for (int x = math.max(0, m.x0 - 3); x < math.min(out.width, m.x0 + m.w + 3); x++) {
      final mx = x - m.x0, my = y - m.y0;
      if (mx >= 0 && my >= 0 && mx < m.w && my < m.h && m.m[my * m.w + mx] != 0) continue;
      bool near = false;
      for (int dy = -3; dy <= 3 && !near; dy++) {
        for (int dx = -3; dx <= 3; dx++) {
          final qx = mx + dx, qy = my + dy;
          if (qx >= 0 && qy >= 0 && qx < m.w && qy < m.h && m.m[qy * m.w + qx] != 0) {
            near = true;
            break;
          }
        }
      }
      if (!near) continue;
      lapRing += _lap(out, x, y);
      ringN++;
    }
  }
  // Nothing outside the mask may change.
  int outside = 0;
  for (int y = a.top.floor(); y < a.bottom; y++) {
    for (int x = a.left.floor(); x < a.right; x++) {
      final mx = x - m.x0, my = y - m.y0;
      if (mx >= 0 && my >= 0 && mx < m.w && my < m.h && m.m[my * m.w + mx] != 0) continue;
      final i = (y * out.width + x) * 4;
      if (px[i] != orig.px[i] || px[i + 1] != orig.px[i + 1] || px[i + 2] != orig.px[i + 2]) outside++;
    }
  }
  // Visible edge around the rebuilt pixels (a "ghost" of the letters):
  // differences across the mask border vs. between neighbouring pixels of
  // the untouched surroundings.
  int lum(Raster r, int i) => (r.px[i] * 299 + r.px[i + 1] * 587 + r.px[i + 2] * 114) ~/ 1000;
  double edge = 0, base = 0;
  int edgeN = 0, baseN = 0;
  for (int k = 0; k < m.m.length; k++) {
    if (m.m[k] == 0) continue;
    final x = k % m.w, y = k ~/ m.w;
    for (final (dx, dy) in const [(1, 0), (-1, 0), (0, 1), (0, -1)]) {
      final nx = x + dx, ny = y + dy;
      final inside = nx >= 0 && ny >= 0 && nx < m.w && ny < m.h && m.m[ny * m.w + nx] != 0;
      if (inside) continue;
      final gx = nx + m.x0, gy = ny + m.y0;
      if (gx < 0 || gy < 0 || gx >= out.width || gy >= out.height) continue;
      final a = ((y + m.y0) * out.width + x + m.x0) * 4, b = (gy * out.width + gx) * 4;
      edge += (lum(out, a) - lum(out, b)).abs();
      edgeN++;
      // Same step one pixel further out (both untouched).
      final fx = gx + dx, fy = gy + dy;
      if (fx < 0 || fy < 0 || fx >= out.width || fy >= out.height) continue;
      final mx = fx - m.x0, my = fy - m.y0;
      if (mx >= 0 && my >= 0 && mx < m.w && my < m.h && m.m[my * m.w + mx] != 0) continue;
      base += (lum(out, b) - lum(out, (fy * out.width + fx) * 4)).abs();
      baseN++;
    }
  }
  final edgeMean = edgeN == 0 ? 0.0 : edge / edgeN;
  final baseMean = baseN == 0 ? 0.0 : base / baseN;
  final seam = edgeMean < 3 ? 1.0 : edgeMean / math.max(2.0, baseMean);
  final ringDetail = ringN == 0 ? 0.0 : lapRing / ringN;
  final inDetail = maskN == 0 ? 0.0 : lapIn / maskN;
  return RegionCheck(
    maskN,
    outside,
    inkBefore == 0 ? 0 : inkAfter / inkBefore,
    maskN == 0 ? 0 : odd / maskN,
    ringDetail < 6 ? 1 : (inDetail / ringDetail).clamp(0, 2),
    tm.coverage,
    seam,
  );
}

(double, List<String>) score(RegionCheck c, RegionKind kind) {
  double conf = 1;
  final issues = <String>[];
  if (c.changedOutside > 0) {
    issues.add('artwork changed');
    conf = 0;
  }
  if (c.inkLeft > 0.03) {
    issues.add('text left');
    conf -= math.min(0.6, c.inkLeft * 3);
  }
  if (c.oddColors > 0.08) {
    issues.add('unnatural colours');
    conf -= math.min(0.5, c.oddColors * 1.5);
  }
  if (c.seam > 2.2) {
    issues.add('visible patch');
    conf -= math.min(0.45, (c.seam - 2.2) * 0.25 + 0.2);
  }
  final bubble = kind == RegionKind.whiteBubble || kind == RegionKind.colorBubble;
  if (!bubble && c.sharpness < 0.35) {
    issues.add('blurry');
    conf -= 0.3;
  }
  if (kind == RegionKind.overArt || kind == RegionKind.sfx) {
    // Large rebuilt areas over a drawing are never auto-accepted.
    if (c.maskShare > 0.75) {
      issues.add('large area');
      conf -= 0.2;
    }
  }
  return (conf.clamp(0, 1).toDouble(), issues);
}

CleanStatus statusFor(double conf) => conf >= acceptConfidence
    ? CleanStatus.ok
    : conf >= reviewConfidence
        ? CleanStatus.review
        : CleanStatus.offered;

/// Cleans one region of [ras] (in place) with its chosen method.
///
/// Safe cleaning (auto, the default):
///  1. classify the region (white / coloured / shaded balloon, text over
///     art, sound effect);
///  2. build the precise lettering mask (letter boxes × lettering colours;
///     inside a balloon also limited to its interior, so outlines stay);
///  3. flat balloon → the masked pixels get the balloon colour; anything
///     else → rebuilt from the surrounding artwork (patches from outside
///     every lettering area);
///  4. verify; accepted ≥ [acceptConfidence], waiting for approval ≥
///     [reviewConfidence], otherwise rejected and the original kept.
RegionResult cleanTargetSmart(Raster ras, Raster orig, CleanTarget t, RestoreStats stats, {AvoidMap? avoid}) {
  final b = t.method == CleanMethod.keep ? null : balloonOf(orig, t);
  final kind = classify(t, b);
  final area = workArea(t, b);
  copyArea(orig, ras, area);
  final bubble = b != null && b.reliable ? b.bounds : null;
  RegionResult res(CleanMethod used, CleanStatus st, double conf, List<String> issues, [RegionCheck? c]) =>
      RegionResult(t.id, used, st, conf, issues, bubble, kind, c);

  if (t.method == CleanMethod.keep) return res(CleanMethod.keep, CleanStatus.kept, 1, const []);

  if (t.method == CleanMethod.whiteFill) {
    if (b == null || !b.reliable) {
      return res(CleanMethod.whiteFill, CleanStatus.needsBubble, 0, [b == null ? 'no balloon' : b.reason]);
    }
    fillInterior(ras, b, color: (255, 255, 255));
    final tm = buildTextMask(orig, lettersOf(t), within: b.mask);
    double conf = b.flat ? 1.0 : 0.75; // shaded balloon turned flat white
    final issues = <String>[if (!b.flat) 'shading removed'];
    if (tm != null && tm.ink.isNotEmpty) {
      int left = 0, before = 0;
      for (int k = 0; k < tm.mask.m.length; k++) {
        if (tm.mask.m[k] == 0) continue;
        final i = ((k ~/ tm.mask.w + tm.mask.y0) * ras.width + k % tm.mask.w + tm.mask.x0) * 4;
        before++;
        if (tm.isInk(ras.px, i)) left++;
      }
      if (before > 0 && left / before > 0.03) {
        issues.add('text left');
        conf -= math.min(0.6, left / before * 3);
      }
    }
    final st = statusFor(conf);
    if (st == CleanStatus.offered) copyArea(orig, ras, area);
    return res(CleanMethod.whiteFill, st, conf, issues);
  }

  // Safe cleaning / AI restoration: precise lettering mask.
  final within = b != null && b.reliable ? b.mask : null;
  var tm = buildTextMask(orig, lettersOf(t), within: within);
  if (t.letters.isNotEmpty && (tm == null || tm.problem != null || tm.pixels == 0)) {
    // Letter boxes that miss the letters: try the whole text box.
    final wide = buildTextMask(orig, [...t.letters, t.textRect], within: within);
    if (wide != null && wide.problem == null && wide.pixels > 0) tm = wide;
  }
  // OCR letter boxes can be off on some devices: lettering colour found in
  // the text box but outside the letter boxes → search the whole text box
  // (still only lettering-coloured pixels, still inside the balloon).
  if (tm != null && tm.pixels > 0 && t.letters.isNotEmpty) {
    final missed = inkOutsideLetters(orig, tm, t.textRect, within: within);
    // Even one missed character (a "!" can be ~50 px) counts.
    if (missed > math.max(15, tm.pixels * 0.002)) {
      final wide = buildTextMask(orig, [...t.letters, t.textRect], within: within);
      if (wide != null && wide.pixels > 0 && wide.problem == null) tm = wide;
    }
  }
  if (tm == null || tm.problem != null || tm.pixels == 0) {
    final st = t.inBubble && (b == null || !b.reliable) ? CleanStatus.needsBubble : CleanStatus.offered;
    return res(CleanMethod.restore, st, 0, [tm?.problem ?? 'no lettering found']);
  }
  var m = tm.mask;
  int copied = 0;
  if ((kind == RegionKind.whiteBubble || kind == RegionKind.colorBubble) && b != null) {
    // Flat balloon: inside the letter boxes and the balloon interior,
    // every pixel that is not the balloon colour is lettering (incl. the
    // faintest anti-aliasing). They get the balloon colour, exactly.
    // Outline, tail and everything else stay untouched.
    m = flatBalloonMask(orig, tm, b);
    fillMask(ras, m, b.r, b.g, b.b);
  } else if (kind == RegionKind.shadedBubble && b != null) {
    // Shaded balloon: inside the letter boxes and the interior there is
    // only shading and lettering, so all of it is rebuilt as one smooth
    // continuation of the shading around it (no faint letter ghosts).
    m = shadedBalloonMask(tm, b);
    restoreMasked(ras, m, stats: stats, avoid: avoid);
  } else {
    // Over artwork: also take the faint fringe around the letters (dark
    // anti-aliasing of outlined lettering), inside the letter boxes only.
    m = withFringe(orig, tm);
    final before = stats.texturePixels;
    restoreMasked(ras, m, stats: stats, avoid: avoid);
    copied = stats.texturePixels - before;
  }
  final check = verifyRegion(orig, ras, identical(m, tm.mask) ? tm : tm.withMask(m), area);
  var (conf, issues) = score(check, kind);
  // Lettering left anywhere in the text box (not only in the letter boxes).
  final leftOver = inkOutsideLetters(ras, tm, t.textRect, within: within);
  if (leftOver > math.max(15, check.maskPixels * 0.005)) {
    issues = [...issues, if (!issues.contains('text left')) 'text left'];
    conf = math.min(conf, reviewConfidence + 0.1);
  }
  // Artwork rebuilt from copied patches is a guess about what was under
  // the letters: shown for approval, never accepted automatically.
  if (copied > check.maskPixels * 0.2 && conf >= acceptConfidence) {
    conf = 0.8;
    issues = [...issues, 'rebuilt artwork'];
  }
  final st = statusFor(conf);
  if (st == CleanStatus.offered) copyMask(orig, ras, m);
  return res(CleanMethod.restore, st, conf, issues, check);
}

/// The lettering mask grown by up to 2 px into pixels that are not plain
/// surrounding colour, never outside the letter boxes.
InkMask withFringe(Raster orig, TextMask tm) {
  final src = tm.mask, l = tm.letters;
  var cur = InkMask(src.x0, src.y0, src.w, src.h)..m.setAll(0, src.m);
  for (int pass = 0; pass < 3; pass++) {
    final next = InkMask(cur.x0, cur.y0, cur.w, cur.h)..m.setAll(0, cur.m);
    for (int y = 0; y < cur.h; y++) {
      for (int x = 0; x < cur.w; x++) {
        final k = y * cur.w + x;
        if (cur.m[k] != 0 || l.m[k] == 0) continue;
        final near = (x > 0 && cur.m[k - 1] != 0) ||
            (x < cur.w - 1 && cur.m[k + 1] != 0) ||
            (y > 0 && cur.m[k - cur.w] != 0) ||
            (y < cur.h - 1 && cur.m[k + cur.w] != 0);
        if (!near) continue;
        final i = ((y + cur.y0) * orig.width + x + cur.x0) * 4;
        // Plain background stops the growth; anything else next to a letter
        // (anti-aliasing, the light halo of sharpened / JPEG lettering)
        // belongs to the lettering.
        if (tm.nearestAround(orig.px, i) < 7 * 7) continue;
        next.m[k] = 1;
      }
    }
    cur = next;
  }
  return cur;
}

InkMask shadedBalloonMask(TextMask tm, BubbleInterior b) {
  final l = tm.letters;
  final out = InkMask(l.x0, l.y0, l.w, l.h);
  final bi = b.mask;
  for (int k = 0; k < l.m.length; k++) {
    if (l.m[k] == 0 && tm.mask.m[k] == 0) continue;
    final x = k % l.w + l.x0, y = k ~/ l.w + l.y0;
    final mx = x - bi.x0, my = y - bi.y0;
    if (mx < 0 || my < 0 || mx >= bi.w || my >= bi.h || bi.m[my * bi.w + mx] == 0) continue;
    out.m[k] = 1;
  }
  return out;
}

InkMask flatBalloonMask(Raster orig, TextMask tm, BubbleInterior b) {
  final l = tm.letters;
  final out = InkMask(l.x0, l.y0, l.w, l.h);
  final bi = b.mask;
  for (int k = 0; k < l.m.length; k++) {
    if (l.m[k] == 0 && tm.mask.m[k] == 0) continue;
    final x = k % l.w + l.x0, y = k ~/ l.w + l.y0;
    final mx = x - bi.x0, my = y - bi.y0;
    if (mx < 0 || my < 0 || mx >= bi.w || my >= bi.h || bi.m[my * bi.w + mx] == 0) continue;
    final i = (y * orig.width + x) * 4;
    if (colorDist2(orig.px, i, b.r, b.g, b.b) > 10 * 10) out.m[k] = 1;
  }
  return out;
}

/// Page-wide map of every lettering area (letter boxes with a margin).
AvoidMap avoidMapFor(int w, int h, List<CleanTarget> targets) {
  final a = AvoidMap(w, h);
  for (final t in targets) {
    final ls = lettersOf(t);
    final hs = ls.map((r) => r.height).toList()..sort();
    final pad = math.max(2.0, hs[hs.length ~/ 2] * 0.15);
    for (final r in ls) {
      a.addRect(r.inflate(pad));
    }
  }
  return a;
}

/// Smart clean of a list of targets. [ras] already holds the base image.
/// [allTargets]: every lettering area of the page (never used as source).
List<RegionResult> smartClean(Raster ras, Raster orig, List<CleanTarget> targets, RestoreStats stats,
    {List<CleanTarget>? allTargets}) {
  final avoid = avoidMapFor(orig.width, orig.height, allTargets ?? targets);
  return [for (final t in targets) cleanTargetSmart(ras, orig, t, stats, avoid: avoid)];
}

/// Mask of every pixel changed from the original (white = removed text),
/// saved as a layer so the user can see exactly what was touched.
Raster changeMask(Raster cur, Raster orig) {
  final out = Raster.blank(cur.width, cur.height);
  for (int i = 0; i < cur.px.length; i += 4) {
    final d = (cur.px[i] - orig.px[i]).abs() + (cur.px[i + 1] - orig.px[i + 1]).abs() +
        (cur.px[i + 2] - orig.px[i + 2]).abs();
    final v = d > 24 ? 255 : 0;
    out.px[i] = v;
    out.px[i + 1] = v;
    out.px[i + 2] = v;
    out.px[i + 3] = 255;
  }
  return out;
}

// ---------------------------------------------------------------------------
// Alternatives preview

class AltArgs {
  final String originalPath;
  final String currentPath;
  final CleanTarget target;
  final String outDir;
  final List<CleanTarget> allTargets;
  const AltArgs(this.originalPath, this.currentPath, this.target, this.outDir, [this.allTargets = const []]);
}

class CleanAlternative {
  final CleanMethod method; // keep = the original
  final String path; // crop PNG
  final double confidence;
  final CleanStatus status;
  final List<String> issues;
  const CleanAlternative(this.method, this.path, this.confidence, this.status, this.issues);
}

/// Before / after crops for one region: original, restoration and white
/// fill, each with its own check, so the user can pick per balloon.
List<CleanAlternative> runCleanAlternatives(AltArgs a) {
  final orig = Raster.decodeFile(a.originalPath);
  final cur = Raster.decodeFile(a.currentPath);
  final t = a.target;
  final b = balloonOf(orig, t);
  final crop = _clamp(workArea(t, b).inflate(16), orig);
  final cx = crop.left.floor(), cy = crop.top.floor();
  final cw = math.max(1, crop.width.floor()), ch = math.max(1, crop.height.floor());
  final avoid = avoidMapFor(orig.width, orig.height, a.allTargets.isEmpty ? [t] : a.allTargets);
  final out = <CleanAlternative>[];
  void save(String name, Raster r, CleanMethod m, double conf, CleanStatus st, List<String> issues) {
    final p = '${a.outDir}/$name.png';
    File(p).writeAsBytesSync(r.crop(cx, cy, cw, ch).encodePng());
    out.add(CleanAlternative(m, p, conf, st, issues));
  }

  save('original', orig, CleanMethod.keep, 1, CleanStatus.kept, const []);
  for (final m in [CleanMethod.restore, CleanMethod.whiteFill]) {
    final r = cur.clone();
    final res = cleanTargetSmart(r, orig, t.withMethod(m), RestoreStats(), avoid: avoid);
    if (res.status == CleanStatus.needsBubble) {
      out.add(CleanAlternative(m, '', 0, res.status, res.issues));
      continue;
    }
    if (res.status == CleanStatus.offered) {
      // Show the rejected result anyway, so the user can judge it.
      if (m == CleanMethod.whiteFill && b != null && b.reliable) {
        fillInterior(r, b, color: (255, 255, 255));
      } else {
        final tm = buildTextMask(orig, lettersOf(t), within: b != null && b.reliable ? b.mask : null);
        if (tm != null && tm.pixels > 0) restoreMasked(r, tm.mask, avoid: avoid);
      }
    }
    save(m.name, r, m, res.confidence, res.status, res.issues);
  }
  return out;
}

/// Is there a reliable balloon at [p]? Used by tap-to-select.
Rect? bubbleAt(String path, Rect text, Offset p) {
  final ras = Raster.decodeFile(path);
  final b = findInterior(ras, text, seed: p);
  return b != null && b.reliable ? b.bounds : null;
}
