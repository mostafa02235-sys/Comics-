import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show Rect;

import '../models/models.dart' show CleanMethod, CleanStatus;
import 'cleaner.dart';
import 'raster.dart';
import 'smart_clean.dart';
import 'text_mask.dart';

/// A region prepared for an inpainting model: a crop of the ORIGINAL page
/// around the lettering (with context) and the precise lettering mask
/// (white = rebuild). Only small crops leave the device, never the page.
class AiCrop {
  final String id;
  final Rect crop;
  final String imagePath, maskPath;
  const AiCrop(this.id, this.crop, this.imagePath, this.maskPath);
}

class AiCropArgs {
  final String originalPath;
  final List<CleanTarget> targets;
  final String outDir;
  const AiCropArgs(this.originalPath, this.targets, this.outDir);
}

/// The mask sent to the model: the lettering (with its anti-aliased fringe)
/// grown by 2 px — inpainting models leave a faint outline otherwise.
InkMask aiMask(Raster orig, TextMask tm) {
  final m = withFringe(orig, tm);
  dilateMask(m, 2);
  // Never beyond the letter boxes (+1 px): the model must not repaint art.
  final l = tm.letters;
  for (int k = 0; k < m.m.length; k++) {
    if (m.m[k] == 0) continue;
    final x = k % m.w, y = k ~/ m.w;
    bool inBox = false;
    for (int dy = -1; dy <= 1 && !inBox; dy++) {
      for (int dx = -1; dx <= 1; dx++) {
        final nx = x + dx, ny = y + dy;
        if (nx >= 0 && ny >= 0 && nx < l.w && ny < l.h && l.m[ny * l.w + nx] != 0) {
          inBox = true;
          break;
        }
      }
    }
    if (!inBox) m.m[k] = 0;
  }
  return m;
}

List<AiCrop> makeAiCrops(AiCropArgs a) {
  final orig = Raster.decodeFile(a.originalPath);
  final out = <AiCrop>[];
  for (final t in a.targets) {
    final tm = buildTextMask(orig, lettersOf(t));
    if (tm == null || tm.pixels == 0) continue;
    final m = aiMask(orig, tm);
    var box = Rect.fromLTWH(m.x0.toDouble(), m.y0.toDouble(), m.w.toDouble(), m.h.toDouble());
    // Context: the model needs to see the artwork around the hole.
    final ctx = (box.shortestSide * 1.2).clamp(48.0, 128.0);
    box = box.inflate(ctx).intersect(Rect.fromLTWH(0, 0, orig.width.toDouble(), orig.height.toDouble()));
    var x0 = box.left.floor(), y0 = box.top.floor();
    var w = math.min(orig.width - x0, box.width.ceil()), h = math.min(orig.height - y0, box.height.ceil());
    // Models work in multiples of 8.
    w = math.max(8, w - w % 8);
    h = math.max(8, h - h % 8);
    final img = orig.crop(x0, y0, w, h);
    final mk = Raster.blank(w, h);
    for (int k = 0; k < m.m.length; k++) {
      if (m.m[k] == 0) continue;
      final x = k % m.w + m.x0 - x0, y = k ~/ m.w + m.y0 - y0;
      if (x < 0 || y < 0 || x >= w || y >= h) continue;
      final i = (y * w + x) * 4;
      mk.px[i] = 255;
      mk.px[i + 1] = 255;
      mk.px[i + 2] = 255;
    }
    for (int i = 3; i < mk.px.length; i += 4) {
      mk.px[i] = 255;
    }
    final ip = '${a.outDir}/ai_${t.id}_img.png', mp = '${a.outDir}/ai_${t.id}_mask.png';
    File(ip).writeAsBytesSync(img.encodePng());
    File(mp).writeAsBytesSync(mk.encodePng());
    out.add(AiCrop(t.id, Rect.fromLTWH(x0.toDouble(), y0.toDouble(), w.toDouble(), h.toDouble()), ip, mp));
  }
  return out;
}

class AiPasteArgs {
  final String basePath, originalPath, outPath;
  final List<CleanTarget> targets;
  final List<AiCrop> crops;
  final List<String?> results; // model output per crop (null = failed)
  const AiPasteArgs(this.basePath, this.originalPath, this.outPath, this.targets, this.crops, this.results);
}

/// Puts each model result back — only on the masked lettering pixels — and
/// checks it like any other restoration. A result that fails the check is
/// not used (the region keeps what it had). Returns the per-region outcome
/// of the regions whose result was used.
List<RegionResult> pasteAiResults(AiPasteArgs a) {
  final orig = Raster.decodeFile(a.originalPath);
  final cur = Raster.decodeFile(a.basePath);
  final out = <RegionResult>[];
  for (int c = 0; c < a.crops.length; c++) {
    final rp = a.results[c];
    if (rp == null) continue;
    final crop = a.crops[c];
    final t = a.targets.firstWhere((t) => t.id == crop.id);
    final tm = buildTextMask(orig, lettersOf(t));
    if (tm == null) continue;
    final m = aiMask(orig, tm);
    var res = Raster.decodeFile(rp);
    final w = crop.crop.width.toInt(), h = crop.crop.height.toInt();
    if (res.width != w || res.height != h) res = res.resized(w, h);
    final trial = cur.clone();
    copyArea(orig, trial, workArea(t, null));
    final x0 = crop.crop.left.toInt(), y0 = crop.crop.top.toInt();
    for (int k = 0; k < m.m.length; k++) {
      if (m.m[k] == 0) continue;
      final x = k % m.w + m.x0, y = k ~/ m.w + m.y0;
      final cx = x - x0, cy = y - y0;
      if (cx < 0 || cy < 0 || cx >= w || cy >= h) continue;
      final i = (y * trial.width + x) * 4, j = (cy * w + cx) * 4;
      trial.px[i] = res.px[j];
      trial.px[i + 1] = res.px[j + 1];
      trial.px[i + 2] = res.px[j + 2];
      trial.px[i + 3] = 255;
    }
    final check = verifyRegion(orig, trial, tm.withMask(m), workArea(t, null));
    var (conf, issues) = score(check, classify(t, null));
    // A model's guess at hidden artwork is shown for approval.
    if (conf >= acceptConfidence) conf = 0.8;
    final st = statusFor(conf);
    if (st == CleanStatus.offered) continue;
    cur.px.setAll(0, trial.px);
    out.add(RegionResult(t.id, CleanMethod.restore, st, conf, [...issues, 'AI model'], null, null, check));
  }
  File(a.outPath).writeAsBytesSync(cur.encodePng());
  return out;
}
