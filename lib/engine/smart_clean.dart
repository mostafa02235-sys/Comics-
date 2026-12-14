import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show Offset, Rect;

import '../models/models.dart' show CleanMethod, CleanStatus;
import 'bubble_fill.dart';
import 'cleaner.dart';
import 'inspector.dart' show remnantMask;
import 'raster.dart';
import 'restoration.dart';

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
  const RegionResult(this.id, this.used, this.status, this.confidence, this.issues, this.bubble);

  bool get accepted => status == CleanStatus.ok;
}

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

/// The area a clean of [t] can change.
Rect workArea(CleanTarget t, BubbleInterior? b) {
  final pad = math.max(4.0, t.textRect.shortestSide * 0.12);
  var a = t.textRect.inflate(pad + 10);
  if (b != null) a = a.expandToInclude(b.bounds.inflate(1));
  return a;
}

int _changed(Raster a, Raster b, Rect area) {
  final r = _clamp(area, a);
  int n = 0;
  for (int y = r.top.floor(); y < r.bottom; y++) {
    for (int x = r.left.floor(); x < r.right; x++) {
      final i = (y * a.width + x) * 4;
      if ((a.px[i] - b.px[i]).abs() + (a.px[i + 1] - b.px[i + 1]).abs() + (a.px[i + 2] - b.px[i + 2]).abs() > 24) n++;
    }
  }
  return n;
}

int _maskCount(InkMask m) {
  int n = 0;
  for (final v in m.m) {
    if (v != 0) n++;
  }
  return n;
}

/// Removes lettering still left after a clean (letters touching the outline,
/// imprecise text box). Returns the leftover pixels found before repair.
int _repairRemnants(Raster ras, Raster orig, CleanTarget t, RestoreStats stats, {bool inBubble = false}) {
  final m = remnantMask(ras, orig, t.textRect, t.bubbleRect, inBubble || t.inBubble);
  if (m == null) return 0;
  final n = _maskCount(m);
  if (n <= math.max(12, t.textRect.width * t.textRect.height * 0.002)) return 0;
  dilateMask(m, 2);
  restoreMasked(ras, m, stats: stats);
  return n;
}

/// White Bubble Fill on [ras]. Null when the balloon is not reliable.
RegionResult? _whiteFill(Raster ras, Raster orig, CleanTarget t, BubbleInterior? b, RestoreStats stats,
    {required bool pureWhite}) {
  if (b == null || !b.reliable) return null;
  final issues = <String>[];
  fillInterior(ras, b, color: pureWhite ? (255, 255, 255) : (b.r, b.g, b.b));
  double conf = 0.95;
  final left = _repairRemnants(ras, orig, t, stats, inBubble: true);
  if (left > 0) {
    issues.add('remnants');
    conf -= 0.1;
  }
  // Still lettering after the repair → not acceptable.
  final m = remnantMask(ras, orig, t.textRect, t.bubbleRect, true);
  if (m != null && _maskCount(m) > math.max(30, t.textRect.width * t.textRect.height * 0.01)) {
    issues.add('remnants');
    conf -= 0.4;
  }
  if (!b.flat) {
    // Shaded / textured balloon: a flat fill changes its look.
    issues.add('wrong fill');
    conf -= 0.3;
  }
  return RegionResult('', CleanMethod.whiteFill, CleanStatus.ok, conf.clamp(0, 1), issues, b.bounds);
}

/// AI Restore (on-device reconstruction) of the masked lettering only.
RegionResult _restore(Raster ras, Raster orig, CleanTarget t, RestoreStats stats) {
  final issues = <String>[];
  final defectsBefore = stats.defects.length;
  cleanRegion(ras, t, stats: stats);
  _repairRemnants(ras, orig, t, stats);
  double conf = 1;
  final defects = stats.defects.length - defectsBefore;
  if (defects > 0) {
    issues.add('blur / outline');
    conf -= math.min(0.5, defects * 0.2);
  }
  final m = remnantMask(ras, orig, t.textRect, t.bubbleRect, t.inBubble);
  if (m != null && _maskCount(m) > math.max(30, t.textRect.width * t.textRect.height * 0.01)) {
    issues.add('remnants');
    conf -= 0.35;
  }
  // Almost the whole box rewritten on artwork = artwork was erased.
  final text = _clamp(t.textRect, ras);
  final area = math.max(1.0, text.width * text.height);
  if (!t.inBubble && _changed(ras, orig, text) > area * 0.85) {
    issues.add('large erase');
    conf -= 0.5;
  }
  return RegionResult('', CleanMethod.restore, CleanStatus.ok, conf.clamp(0, 1), issues, null);
}

const double acceptConfidence = 0.6;

/// Cleans one region of [ras] (in place) with its chosen method.
///
/// auto: a clean, even balloon → White Bubble Fill in the balloon's own
/// colour; anything else → restoration. A result below
/// [acceptConfidence] is never kept: the region goes back to the original
/// and is marked "offered" (alternatives are shown) or "needsBubble" (the
/// balloon outline must be selected) — artwork is never destroyed when the
/// engine is unsure.
RegionResult cleanTargetSmart(Raster ras, Raster orig, CleanTarget t, RestoreStats stats) {
  final b = t.method == CleanMethod.keep || t.method == CleanMethod.restore
      ? null
      : findInterior(orig, t.textRect, seed: t.seed);
  final area = workArea(t, b);
  copyArea(orig, ras, area);
  RegionResult done(RegionResult r) =>
      RegionResult(t.id, r.used, r.status, r.confidence, r.issues, r.bubble ?? (b != null && b.reliable ? b.bounds : null));

  switch (t.method) {
    case CleanMethod.keep:
      return done(const RegionResult('', CleanMethod.keep, CleanStatus.kept, 1, [], null));
    case CleanMethod.whiteFill:
      final r = _whiteFill(ras, orig, t, b, stats, pureWhite: true);
      if (r == null) {
        copyArea(orig, ras, area);
        return done(RegionResult('', CleanMethod.whiteFill, CleanStatus.needsBubble, 0,
            [b == null ? 'no balloon' : b.reason], null));
      }
      if (r.confidence < acceptConfidence) {
        copyArea(orig, ras, area);
        return done(RegionResult('', CleanMethod.whiteFill, CleanStatus.offered, r.confidence, r.issues, r.bubble));
      }
      return done(r);
    case CleanMethod.restore:
      final r = _restore(ras, orig, t, stats);
      if (r.confidence < acceptConfidence) {
        copyArea(orig, ras, area);
        return done(RegionResult('', CleanMethod.restore, CleanStatus.offered, r.confidence, r.issues, null));
      }
      return done(r);
    case CleanMethod.auto:
      if (b != null && b.reliable && b.flat) {
        final nearWhite = b.r >= 245 && b.g >= 245 && b.b >= 245;
        final r = _whiteFill(ras, orig, t, b, stats, pureWhite: nearWhite);
        if (r != null && r.confidence >= acceptConfidence) return done(r);
        copyArea(orig, ras, area);
      }
      final r = _restore(ras, orig, t, stats);
      if (r.confidence >= acceptConfidence) return done(r);
      copyArea(orig, ras, area);
      final balloonUnsure = t.inBubble && (b == null || !b.reliable);
      return done(RegionResult('', CleanMethod.restore,
          balloonUnsure ? CleanStatus.needsBubble : CleanStatus.offered, r.confidence, r.issues, null));
  }
}

/// Smart clean of a list of targets. [ras] already holds the base image.
List<RegionResult> smartClean(Raster ras, Raster orig, List<CleanTarget> targets, RestoreStats stats) =>
    [for (final t in targets) cleanTargetSmart(ras, orig, t, stats)];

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
  const AltArgs(this.originalPath, this.currentPath, this.target, this.outDir);
}

class CleanAlternative {
  final CleanMethod method; // keep = the original
  final String path; // crop PNG
  final double confidence;
  final CleanStatus status;
  final List<String> issues;
  const CleanAlternative(this.method, this.path, this.confidence, this.status, this.issues);
}

/// Before / after crops for one region: original, AI restore and white
/// fill, each with its own check, so the user can pick per balloon.
List<CleanAlternative> runCleanAlternatives(AltArgs a) {
  final orig = Raster.decodeFile(a.originalPath);
  final cur = Raster.decodeFile(a.currentPath);
  final t = a.target;
  final b = findInterior(orig, t.textRect, seed: t.seed);
  final crop = _clamp(workArea(t, b).inflate(16), orig);
  final cx = crop.left.floor(), cy = crop.top.floor();
  final cw = math.max(1, crop.width.floor()), ch = math.max(1, crop.height.floor());
  final out = <CleanAlternative>[];
  void save(String name, Raster r, CleanMethod m, double conf, CleanStatus st, List<String> issues) {
    final p = '${a.outDir}/$name.png';
    File(p).writeAsBytesSync(r.crop(cx, cy, cw, ch).encodePng());
    out.add(CleanAlternative(m, p, conf, st, issues));
  }

  save('original', orig, CleanMethod.keep, 1, CleanStatus.kept, const []);
  for (final m in [CleanMethod.restore, CleanMethod.whiteFill]) {
    final r = cur.clone();
    final st = RestoreStats();
    final res = cleanTargetSmart(
        r, orig, CleanTarget(t.textRect, t.bubbleRect, t.inBubble, method: m, seed: t.seed, id: t.id), st);
    if (res.status == CleanStatus.needsBubble) {
      out.add(CleanAlternative(m, '', 0, res.status, res.issues));
      continue;
    }
    // Show the result even when it failed the check, so the user can judge.
    if (res.status == CleanStatus.offered) {
      if (m == CleanMethod.restore) {
        cleanRegion(r, t, stats: st);
      } else if (b != null && b.reliable) {
        fillInterior(r, b, color: (255, 255, 255));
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
