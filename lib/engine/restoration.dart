import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Offset, Rect;

import 'cleaner.dart' show InkMask, maskComponents;
import 'raster.dart';

/// How a removed-text area was rebuilt.
enum RestoreMethod { flat, gradient, texture }

/// Running totals of one restoration job (sent back from the isolate).
class RestoreStats {
  int flat = 0, gradient = 0, texture = 0, retries = 0;

  /// Pixels rebuilt by copying patches of the artwork (less certain than
  /// a flat or smooth continuation).
  int texturePixels = 0;

  /// Areas whose result still failed the quality check after the retry.
  final List<Rect> defects = [];
  int get areas => flat + gradient + texture;
}

/// Quality of a rebuilt area compared with its surroundings.
class RestoreQuality {
  final bool colorShift, blurry, brokenOutline;
  const RestoreQuality(this.colorShift, this.blurry, this.brokenOutline);
  double get score => 1 - (colorShift ? 0.35 : 0) - (blurry ? 0.35 : 0) - (brokenOutline ? 0.3 : 0);
  bool get ok => !colorShift && !blurry && !brokenOutline;
}

int _lum(Uint8List px, int i) => (px[i] * 299 + px[i + 1] * 587 + px[i + 2] * 114) ~/ 1000;

/// Rebuilds every pixel of [mask] in [ras] (in place).
///
/// The mask is split into its connected parts (letters / words). For each
/// part the surroundings decide the method:
///  * flat colour  (speech balloons)  → exact balloon colour;
///  * smooth gradient (skies, light)  → the fitted colour gradient;
///  * drawing / texture               → exemplar-based inpainting: real
///    patches of the surrounding artwork are copied in, strongest edges
///    first, so lines and textures continue through the removed text.
/// Every part is then checked (colour shift, blur, broken outlines) and
/// rebuilt once more with a larger context if a defect remains.
RestoreStats restoreMasked(Raster ras, InkMask mask, {RestoreStats? stats, AvoidMap? avoid}) {
  final st = stats ?? RestoreStats();
  final w = ras.width, h = ras.height;
  // Global "still unknown" map in image coordinates (only the mask box).
  final unknown = _Unknown(mask, w, h, avoid);
  final comps = maskComponents(mask, eight: true);
  for (final c in comps) {
    final pix = <int>[]; // image pixel indices (y*w+x)
    for (final k in c.members) {
      final x = k % mask.w + mask.x0, y = k ~/ mask.w + mask.y0;
      if (x < 0 || y < 0 || x >= w || y >= h) continue;
      pix.add(y * w + x);
    }
    if (pix.isEmpty) continue;
    final box = Rect.fromLTRB((mask.x0 + c.minX).toDouble(), (mask.y0 + c.minY).toDouble(),
        (mask.x0 + c.maxX + 1).toDouble(), (mask.y0 + c.maxY + 1).toDouble());
    final backup = Uint8List(pix.length * 4);
    for (int j = 0; j < pix.length; j++) {
      backup.setRange(j * 4, j * 4 + 4, ras.px, pix[j] * 4);
    }
    final ring = _Ring.collect(ras, unknown, box);
    // Mostly one calm colour with a few lines nearby (skin with an eyebrow,
    // sky with a cable) is still smooth: continue it seamlessly instead of
    // copying patches, which would pull the nearby lines into the hole.
    // A line crossing the hole (character outline) shows up as a few very
    // different edge pixels: then patches are needed to continue it.
    final smoothEdge = _edgeSmooth(ras, unknown, pix) >= 0.93;
    // What touches the hole decides first: a calm edge is continued
    // seamlessly (exact for flat colours and gradients alike).
    var method = smoothEdge
        ? RestoreMethod.gradient
        : ring.flat
            ? RestoreMethod.flat
            : ring.planeOk
                ? RestoreMethod.gradient
                : RestoreMethod.texture;
    _apply(ras, unknown, pix, box, ring, method, 4, 1.0);
    var q = _assess(ras, unknown, pix, box, ring);
    // A hole bordered by one calm colour is rebuilt smoothly; detail further
    // away (lines, hair) is not a reason to copy patches into it.
    if (!q.ok && !smoothEdge) {
      // Second pass: rebuild from the surrounding artwork with more context.
      st.retries++;
      final first = Uint8List(pix.length * 4);
      for (int j = 0; j < pix.length; j++) {
        first.setRange(j * 4, j * 4 + 4, ras.px, pix[j] * 4);
        ras.px.setRange(pix[j] * 4, pix[j] * 4 + 4, backup, j * 4);
        unknown.set(pix[j]);
      }
      _apply(ras, unknown, pix, box, ring, RestoreMethod.texture, 6, 1.7);
      final q2 = _assess(ras, unknown, pix, box, ring);
      if (q2.score >= q.score) {
        q = q2;
        method = RestoreMethod.texture;
      } else {
        for (int j = 0; j < pix.length; j++) {
          ras.px.setRange(pix[j] * 4, pix[j] * 4 + 4, first, j * 4);
        }
      }
    }
    for (final p in pix) {
      unknown.clear(p);
    }
    switch (method) {
      case RestoreMethod.flat:
        st.flat++;
      case RestoreMethod.gradient:
        st.gradient++;
      case RestoreMethod.texture:
        st.texture++;
        st.texturePixels += pix.length;
    }
    if (!q.ok && pix.length >= 12) st.defects.add(box);
  }
  return st;
}

/// Share of the known pixels touching the hole (1–2 px away) that are close
/// to their median colour: what the hole actually borders on.
double _edgeSmooth(Raster ras, _Unknown u, List<int> pix) {
  final W = ras.width, H = ras.height;
  final seen = <int>{};
  for (final p in pix) {
    final x = p % W, y = p ~/ W;
    for (int dy = -2; dy <= 2; dy++) {
      for (int dx = -2; dx <= 2; dx++) {
        final nx = x + dx, ny = y + dy;
        if (nx < 0 || ny < 0 || nx >= W || ny >= H || u.isUnknown(nx, ny)) continue;
        seen.add(ny * W + nx);
      }
    }
  }
  if (seen.length < 8) return 0;
  final rs = <int>[], gs = <int>[], bs = <int>[];
  for (final q in seen) {
    rs.add(ras.px[q * 4]);
    gs.add(ras.px[q * 4 + 1]);
    bs.add(ras.px[q * 4 + 2]);
  }
  rs.sort();
  gs.sort();
  bs.sort();
  final m = rs.length ~/ 2;
  final r = rs[m], g = gs[m], b = bs[m];
  int near = 0;
  for (final q in seen) {
    final i = q * 4;
    final dr = ras.px[i] - r, dg = ras.px[i + 1] - g, db = ras.px[i + 2] - b;
    if (dr * dr + dg * dg + db * db < 18 * 18) near++;
  }
  return near / seen.length;
}

/// Pixels that must never be used as a source for rebuilding: every
/// lettering area of the page (remaining letters must not be copied into
/// the hole). Page-sized, 1 = avoid.
class AvoidMap {
  final int w, h;
  final Uint8List m;
  AvoidMap(this.w, this.h) : m = Uint8List(w * h);
  void addRect(Rect r) {
    final x0 = math.max(0, r.left.floor()), y0 = math.max(0, r.top.floor());
    final x1 = math.min(w, r.right.ceil()), y1 = math.min(h, r.bottom.ceil());
    for (int y = y0; y < y1; y++) {
      m.fillRange(y * w + x0, math.max(y * w + x0, y * w + x1), 1);
    }
  }

  bool at(int x, int y) => x >= 0 && y >= 0 && x < w && y < h && m[y * w + x] != 0;
}

/// Which pixels of the image still have to be rebuilt.
class _Unknown {
  final int w, h, x0, y0, mw, mh;
  final Uint8List m;
  final AvoidMap? avoid;
  _Unknown(InkMask mask, this.w, this.h, [this.avoid])
      : x0 = mask.x0,
        y0 = mask.y0,
        mw = mask.w,
        mh = mask.h,
        m = Uint8List.fromList(mask.m);
  /// Known pixel that must not be copied from (lettering area).
  bool isAvoided(int x, int y) => avoid != null && avoid!.at(x, y) && !isUnknown(x, y);

  bool isUnknown(int x, int y) {
    final mx = x - x0, my = y - y0;
    if (mx < 0 || my < 0 || mx >= mw || my >= mh) return false;
    return m[my * mw + mx] != 0;
  }

  void set(int p) => _put(p, 1);
  void clear(int p) => _put(p, 0);
  void _put(int p, int v) {
    final mx = p % w - x0, my = p ~/ w - y0;
    if (mx < 0 || my < 0 || mx >= mw || my >= mh) return;
    m[my * mw + mx] = v;
  }
}

/// Known pixels around an area and what they look like.
class _Ring {
  final List<int> idx; // image pixel indices
  final int r, g, b; // median colour
  final double spread; // mean colour deviation
  final double lumStd;
  final bool flat;
  final List<double>? plane; // 3 channels × (a, bx, by) around the box centre
  final double cx, cy;
  final bool planeOk;
  final double smoothShare; // ring pixels close to the median colour
  _Ring(this.idx, this.r, this.g, this.b, this.spread, this.lumStd, this.flat, this.plane, this.cx,
      this.cy, this.planeOk, [this.smoothShare = 0]);

  static _Ring collect(Raster ras, _Unknown u, Rect box) {
    final w = ras.width, h = ras.height;
    final pad = (math.max(box.width, box.height) * 0.5).clamp(4.0, 16.0);
    final a = box.inflate(pad);
    final idx = <int>[];
    final x0 = math.max(0, a.left.floor()), x1 = math.min(w - 1, a.right.ceil());
    final y0 = math.max(0, a.top.floor()), y1 = math.min(h - 1, a.bottom.ceil());
    final avoided = <int>[];
    for (int y = y0; y <= y1; y++) {
      for (int x = x0; x <= x1; x++) {
        if (u.isUnknown(x, y)) continue;
        if (u.isAvoided(x, y)) {
          avoided.add(y * w + x);
        } else {
          idx.add(y * w + x);
        }
      }
    }
    if (idx.length < 24) idx.addAll(avoided);
    final cx = box.center.dx, cy = box.center.dy;
    if (idx.length < 6) {
      return _Ring(idx, 255, 255, 255, 0, 0, true, null, cx, cy, false);
    }
    int med(int ch) {
      final v = [for (final p in idx) ras.px[p * 4 + ch]]..sort();
      return v[v.length ~/ 2];
    }

    final r = med(0), g = med(1), b = med(2);
    double dev = 0, lm = 0, l2 = 0;
    for (final p in idx) {
      final i = p * 4;
      dev += ((ras.px[i] - r).abs() + (ras.px[i + 1] - g).abs() + (ras.px[i + 2] - b).abs()) / 3;
      final l = _lum(ras.px, i).toDouble();
      lm += l;
      l2 += l * l;
    }
    dev /= idx.length;
    lm /= idx.length;
    final lumStd = math.sqrt(math.max(0, l2 / idx.length - lm * lm));
    // Least-squares colour plane c = a + bx·dx + by·dy (gradients).
    List<double>? plane;
    bool planeOk = false;
    double planeRms = double.infinity;
    {
      double sxx = 0, syy = 0, sxy = 0;
      final n = idx.length.toDouble();
      double mx = 0, my = 0;
      for (final p in idx) {
        mx += p % w - cx;
        my += p ~/ w - cy;
      }
      mx /= n;
      my /= n;
      for (final p in idx) {
        final dx = p % w - cx - mx, dy = p ~/ w - cy - my;
        sxx += dx * dx;
        syy += dy * dy;
        sxy += dx * dy;
      }
      final det = sxx * syy - sxy * sxy;
      if (det.abs() > 1e-6) {
        plane = List.filled(9, 0);
        double rss = 0;
        for (int ch = 0; ch < 3; ch++) {
          double mc = 0, sxc = 0, syc = 0;
          for (final p in idx) {
            mc += ras.px[p * 4 + ch];
          }
          mc /= n;
          for (final p in idx) {
            final dx = p % w - cx - mx, dy = p ~/ w - cy - my;
            final c = ras.px[p * 4 + ch] - mc;
            sxc += dx * c;
            syc += dy * c;
          }
          final bx = (sxc * syy - syc * sxy) / det;
          final by = (syc * sxx - sxc * sxy) / det;
          plane[ch * 3] = mc - bx * mx - by * my;
          plane[ch * 3 + 1] = bx;
          plane[ch * 3 + 2] = by;
          for (final p in idx) {
            final dx = p % w - cx, dy = p ~/ w - cy;
            final e = ras.px[p * 4 + ch] - (plane[ch * 3] + bx * dx + by * dy);
            rss += e * e;
          }
        }
        planeRms = math.sqrt(rss / (3 * n));
        planeOk = planeRms < 7;
      }
    }
    // A gradient that explains the surroundings much better than a single
    // colour is rebuilt as a gradient; otherwise a calm area is flat.
    final gradientBetter = planeOk && planeRms < dev * 0.6 && dev > 2;
    final flat = dev < 8 && !gradientBetter;
    int near = 0;
    for (final p in idx) {
      final i = p * 4;
      final dr = ras.px[i] - r, dg = ras.px[i + 1] - g, db = ras.px[i + 2] - b;
      if (dr * dr + dg * dg + db * db < 16 * 16) near++;
    }
    return _Ring(idx, r, g, b, dev, lumStd, flat, plane, cx, cy, planeOk, near / idx.length);
  }
}

void _apply(Raster ras, _Unknown u, List<int> pix, Rect box, _Ring ring, RestoreMethod m, int half,
    double radiusScale) {
  final w = ras.width;
  switch (m) {
    case RestoreMethod.flat:
      for (final p in pix) {
        final i = p * 4;
        ras.px[i] = ring.r;
        ras.px[i + 1] = ring.g;
        ras.px[i + 2] = ring.b;
        ras.px[i + 3] = 255;
      }
    case RestoreMethod.gradient:
      final pl = ring.plane;
      for (final p in pix) {
        final dx = p % w - ring.cx, dy = p ~/ w - ring.cy;
        final i = p * 4;
        for (int ch = 0; ch < 3; ch++) {
          ras.px[i + ch] = pl == null || !ring.planeOk
              ? [ring.r, ring.g, ring.b][ch]
              : (pl[ch * 3] + pl[ch * 3 + 1] * dx + pl[ch * 3 + 2] * dy).round().clamp(0, 255);
        }
        ras.px[i + 3] = 255;
      }
      // Seamless continuation from the pixels touching the hole.
      _harmonic(ras, u, pix);
    case RestoreMethod.texture:
      _exemplar(ras, u, pix, box, half, radiusScale);
  }
}

/// Harmonic (membrane) fill: every pixel becomes the average of its four
/// neighbours, with the known pixels around the hole fixed. The result
/// continues the surroundings without a visible edge (gradients, soft
/// shading, flat colours). Starts from the current values.
void _harmonic(Raster ras, _Unknown u, List<int> pix) {
  if (pix.isEmpty) return;
  final W = ras.width, H = ras.height;
  final pos = <int, int>{for (int j = 0; j < pix.length; j++) pix[j]: j};
  final n = pix.length;
  final v = Float32List(n * 3);
  for (int j = 0; j < n; j++) {
    for (int ch = 0; ch < 3; ch++) {
      v[j * 3 + ch] = ras.px[pix[j] * 4 + ch].toDouble();
    }
  }
  // Neighbour table: index into v (>= 0), fixed image pixel (-(p+1)), or
  // none (other, not yet rebuilt hole pixels / outside the image).
  final nb = Int32List(n * 4);
  const none = 1 << 30;
  for (int j = 0; j < n; j++) {
    final p = pix[j], x = p % W, y = p ~/ W;
    final cand = [
      if (x > 0) p - 1 else -1,
      if (x < W - 1) p + 1 else -1,
      if (y > 0) p - W else -1,
      if (y < H - 1) p + W else -1,
    ];
    for (int k = 0; k < 4; k++) {
      final q = cand[k];
      if (q < 0) {
        nb[j * 4 + k] = none;
      } else if (pos.containsKey(q)) {
        nb[j * 4 + k] = pos[q]!;
      } else if (u.isUnknown(q % W, q ~/ W)) {
        nb[j * 4 + k] = none;
      } else {
        nb[j * 4 + k] = -(q + 1);
      }
    }
  }
  const omega = 1.85;
  for (int it = 0; it < 800; it++) {
    double maxD = 0;
    for (int j = 0; j < n; j++) {
      double sr = 0, sg = 0, sb = 0;
      int c = 0;
      for (int k = 0; k < 4; k++) {
        final q = nb[j * 4 + k];
        if (q == none) continue;
        if (q >= 0) {
          sr += v[q * 3];
          sg += v[q * 3 + 1];
          sb += v[q * 3 + 2];
        } else {
          final i = (-q - 1) * 4;
          sr += ras.px[i];
          sg += ras.px[i + 1];
          sb += ras.px[i + 2];
        }
        c++;
      }
      if (c == 0) continue;
      final o = j * 3;
      final dr = sr / c - v[o], dg = sg / c - v[o + 1], db = sb / c - v[o + 2];
      v[o] += omega * dr;
      v[o + 1] += omega * dg;
      v[o + 2] += omega * db;
      final d = dr.abs() + dg.abs() + db.abs();
      if (d > maxD) maxD = d;
    }
    if (maxD < 0.3) break;
  }
  for (int j = 0; j < n; j++) {
    final i = pix[j] * 4;
    for (int ch = 0; ch < 3; ch++) {
      ras.px[i + ch] = v[j * 3 + ch].round().clamp(0, 255);
    }
    ras.px[i + 3] = 255;
  }
}

/// Exemplar-based inpainting (after Criminisi et al.): fills the area patch
/// by patch from the best-matching known patch nearby, filling pixels on
/// strong edges first so outlines are continued into the hole.
void _exemplar(Raster ras, _Unknown u, List<int> pix, Rect box, int half, double radiusScale) {
  final W = ras.width, H = ras.height;
  final px = ras.px;
  final radius = (math.max(box.width, box.height) * 2.5 * radiusScale).clamp(20.0, 120.0);
  final win = box.inflate(radius);
  final wx0 = math.max(0, win.left.floor()), wy0 = math.max(0, win.top.floor());
  final wx1 = math.min(W - 1, win.right.ceil()), wy1 = math.min(H - 1, win.bottom.ceil());
  final ww = wx1 - wx0 + 1, wh = wy1 - wy0 + 1;
  if (ww <= 2 * half + 1 || wh <= 2 * half + 1) {
    _diffuse(ras, u, pix);
    return;
  }
  // known / confidence inside the window
  final known = Uint8List(ww * wh);
  final conf = Float32List(ww * wh);
  for (int y = 0; y < wh; y++) {
    for (int x = 0; x < ww; x++) {
      if (!u.isUnknown(x + wx0, y + wy0)) {
        known[y * ww + x] = 1;
        conf[y * ww + x] = 1;
      }
    }
  }
  // Integral image of unknown pixels: a source patch must be fully known
  // in the ORIGINAL state (never copy from the hole).
  final integ = Int32List((ww + 1) * (wh + 1));
  for (int y = 0; y < wh; y++) {
    int row = 0;
    for (int x = 0; x < ww; x++) {
      row += known[y * ww + x] == 0 || u.isAvoided(x + wx0, y + wy0) ? 1 : 0;
      integ[(y + 1) * (ww + 1) + x + 1] = integ[y * (ww + 1) + x + 1] + row;
    }
  }
  bool validSource(int cx, int cy) {
    final x0 = cx - half, y0 = cy - half, x1 = cx + half + 1, y1 = cy + half + 1;
    if (x0 < 0 || y0 < 0 || x1 > ww || y1 > wh) return false;
    final s = integ[y1 * (ww + 1) + x1] - integ[y0 * (ww + 1) + x1] - integ[y1 * (ww + 1) + x0] + integ[y0 * (ww + 1) + x0];
    return s == 0;
  }

  // Local coordinates of the pixels to fill.
  final todo = <int>{};
  for (final p in pix) {
    final x = p % W - wx0, y = p ~/ W - wy0;
    if (x >= 0 && y >= 0 && x < ww && y < wh && known[y * ww + x] == 0) todo.add(y * ww + x);
  }
  int lumL(int lx, int ly) => _lum(px, ((ly + wy0) * W + lx + wx0) * 4);
  // Fill-front priorities, kept up to date only around each new patch
  // (rescanning the whole hole every step is quadratic on big lettering).
  bool isFront(int t) {
    final tx = t % ww, ty = t ~/ ww;
    return (tx > 0 && known[t - 1] != 0) ||
        (tx < ww - 1 && known[t + 1] != 0) ||
        (ty > 0 && known[t - ww] != 0) ||
        (ty < wh - 1 && known[t + ww] != 0);
  }

  double priority(int t) {
    final tx = t % ww, ty = t ~/ ww;
    double c = 0, grad = 0;
    int area = 0;
    for (int dy = -half; dy <= half; dy++) {
      final yy = ty + dy;
      if (yy < 0 || yy >= wh) continue;
      for (int dx = -half; dx <= half; dx++) {
        final xx = tx + dx;
        if (xx < 0 || xx >= ww) continue;
        area++;
        final k = yy * ww + xx;
        if (known[k] == 0) continue;
        c += conf[k];
        if (xx > 0 && xx < ww - 1 && known[k - 1] != 0 && known[k + 1] != 0 && yy > 0 && yy < wh - 1 &&
            known[k - ww] != 0 && known[k + ww] != 0) {
          final gx = (lumL(xx + 1, yy) - lumL(xx - 1, yy)).abs();
          final gy = (lumL(xx, yy + 1) - lumL(xx, yy - 1)).abs();
          final g = (gx + gy).toDouble();
          if (g > grad) grad = g;
        }
      }
    }
    return (c / math.max(1, area)) * (0.05 + grad / 510);
  }

  final rnd = math.Random(7);
  final offsets = <(int, int)>[];
  final front = <int, double>{};
  for (final t in todo) {
    if (isFront(t)) front[t] = priority(t);
  }
  int guard = 0;
  while (todo.isNotEmpty && guard++ < 20000) {
    // 1. Highest-priority pixel of the fill front.
    int best = -1;
    double bestP = -1;
    front.forEach((t, pr) {
      if (pr > bestP) {
        bestP = pr;
        best = t;
      }
    });
    if (best < 0) {
      // Isolated holes (no known neighbour inside the window).
      final rest = [for (final t in todo) (t ~/ ww + wy0) * W + t % ww + wx0];
      _diffuse(ras, u, rest);
      return;
    }
    final tx = best % ww, ty = best ~/ ww;
    // 2. Best matching fully-known patch (SSD on the known target pixels).
    double bestD = double.infinity;
    int sx = -1, sy = -1;
    // Match on the target's known pixels outside lettering areas (left-over
    // anti-aliasing or neighbouring letters would pull in wrong patches);
    // only when too few of those exist, use every known pixel.
    int clean = 0, all = 0;
    for (int dy = -half; dy <= half; dy++) {
      final ty2 = ty + dy;
      if (ty2 < 0 || ty2 >= wh) continue;
      for (int dx = -half; dx <= half; dx++) {
        final tx2 = tx + dx;
        if (tx2 < 0 || tx2 >= ww || known[ty2 * ww + tx2] == 0) continue;
        all++;
        if (!u.isAvoided(tx2 + wx0, ty2 + wy0)) clean++;
      }
    }
    final onlyClean = clean >= math.max(6, all ~/ 3);
    double ssd(int cx, int cy, double limit) {
      double d = 0;
      for (int dy = -half; dy <= half; dy++) {
        final ty2 = ty + dy;
        if (ty2 < 0 || ty2 >= wh) continue;
        for (int dx = -half; dx <= half; dx++) {
          final tx2 = tx + dx;
          if (tx2 < 0 || tx2 >= ww) continue;
          if (known[ty2 * ww + tx2] == 0) continue;
          if (onlyClean && u.isAvoided(tx2 + wx0, ty2 + wy0)) continue;
          final a = ((ty2 + wy0) * W + tx2 + wx0) * 4;
          final b = ((cy + dy + wy0) * W + cx + dx + wx0) * 4;
          final dr = px[a] - px[b], dg = px[a + 1] - px[b + 1], db = px[a + 2] - px[b + 2];
          d += dr * dr + dg * dg + db * db;
          if (d >= limit) return d;
        }
      }
      // Slight preference for nearby patches (spatial coherence).
      final ddx = cx - tx, ddy = cy - ty;
      return d + (ddx * ddx + ddy * ddy) * 2.0;
    }

    // Candidates: offsets that worked for recent patches (coherent
    // continuation of lines and textures), random positions in the window,
    // then a local refinement around the best one (PatchMatch-style).
    void tryAt(int cx, int cy) {
      if (!validSource(cx, cy)) return;
      final d = ssd(cx, cy, bestD);
      if (d < bestD) {
        bestD = d;
        sx = cx;
        sy = cy;
      }
    }

    for (final (ox, oy) in offsets) {
      tryAt(tx + ox, ty + oy);
    }
    final nCand = math.min(900, (ww - 2 * half) * (wh - 2 * half) ~/ 9 + 1);
    for (int c = 0; c < nCand; c++) {
      tryAt(half + rnd.nextInt(math.max(1, ww - 2 * half)), half + rnd.nextInt(math.max(1, wh - 2 * half)));
    }
    if (sx >= 0) {
      for (int rad = 4; rad >= 1; rad ~/= 2) {
        final rx = sx, ry = sy;
        for (int dy = -rad; dy <= rad; dy += rad) {
          for (int dx = -rad; dx <= rad; dx += rad) {
            tryAt(rx + dx, ry + dy);
          }
        }
      }
      offsets.insert(0, (sx - tx, sy - ty));
      if (offsets.length > 12) offsets.removeLast();
    }
    if (sx < 0) {
      final rest = [for (final t in todo) (t ~/ ww + wy0) * W + t % ww + wx0];
      _diffuse(ras, u, rest);
      return;
    }
    // 3. Copy the unknown pixels of the target patch from the source patch.
    double c = 0;
    int area = 0;
    for (int dy = -half; dy <= half; dy++) {
      for (int dx = -half; dx <= half; dx++) {
        final xx = tx + dx, yy = ty + dy;
        if (xx < 0 || yy < 0 || xx >= ww || yy >= wh) continue;
        area++;
        if (known[yy * ww + xx] != 0) c += conf[yy * ww + xx];
      }
    }
    final newConf = c / math.max(1, area);
    for (int dy = -half; dy <= half; dy++) {
      for (int dx = -half; dx <= half; dx++) {
        final xx = tx + dx, yy = ty + dy;
        if (xx < 0 || yy < 0 || xx >= ww || yy >= wh) continue;
        final k = yy * ww + xx;
        if (known[k] != 0) continue;
        final a = ((yy + wy0) * W + xx + wx0) * 4;
        final b = ((sy + dy + wy0) * W + sx + dx + wx0) * 4;
        px[a] = px[b];
        px[a + 1] = px[b + 1];
        px[a + 2] = px[b + 2];
        px[a + 3] = 255;
        known[k] = 1;
        conf[k] = newConf;
        todo.remove(k);
        front.remove(k);
      }
    }
    // Update the front around the new patch.
    final r2 = 2 * half + 1;
    for (int yy = math.max(0, ty - r2); yy <= math.min(wh - 1, ty + r2); yy++) {
      for (int xx = math.max(0, tx - r2); xx <= math.min(ww - 1, tx + r2); xx++) {
        final k = yy * ww + xx;
        if (known[k] != 0 || !todo.contains(k)) continue;
        if (isFront(k)) {
          front[k] = priority(k);
        } else {
          front.remove(k);
        }
      }
    }
  }
}

/// Fallback for tiny or isolated holes: weighted average of known neighbours.
void _diffuse(Raster ras, _Unknown u, List<int> pix) {
  final W = ras.width, H = ras.height;
  final todo = pix.toSet();
  final job = pix.toSet();
  int guard = 0;
  while (todo.isNotEmpty && guard++ < 400) {
    final done = <int, (int, int, int)>{};
    for (final p in todo) {
      final x = p % W, y = p ~/ W;
      double sr = 0, sg = 0, sb = 0, sw = 0;
      for (int dy = -2; dy <= 2; dy++) {
        for (int dx = -2; dx <= 2; dx++) {
          if (dx == 0 && dy == 0) continue;
          final nx = x + dx, ny = y + dy;
          if (nx < 0 || ny < 0 || nx >= W || ny >= H) continue;
          final q = ny * W + nx;
          if (todo.contains(q) || (u.isUnknown(nx, ny) && !job.contains(q))) continue;
          final wt = 1.0 / (dx * dx + dy * dy);
          final i = q * 4;
          sr += ras.px[i] * wt;
          sg += ras.px[i + 1] * wt;
          sb += ras.px[i + 2] * wt;
          sw += wt;
        }
      }
      if (sw > 0) done[p] = ((sr / sw).round(), (sg / sw).round(), (sb / sw).round());
    }
    if (done.isEmpty) break;
    done.forEach((p, c) {
      final i = p * 4;
      ras.px[i] = c.$1;
      ras.px[i + 1] = c.$2;
      ras.px[i + 2] = c.$3;
      ras.px[i + 3] = 255;
      todo.remove(p);
    });
  }
}

/// Checks a rebuilt area against its surroundings: unnatural colour, blur
/// (lost texture) and outlines that stop at the edge of the area.
RestoreQuality _assess(Raster ras, _Unknown u, List<int> pix, Rect box, _Ring ring) {
  if (pix.length < 12 || ring.idx.length < 12) return const RestoreQuality(false, false, false);
  final W = ras.width, H = ras.height;
  double mr = 0, mg = 0, mb = 0, l1 = 0, l2 = 0;
  for (final p in pix) {
    final i = p * 4;
    mr += ras.px[i];
    mg += ras.px[i + 1];
    mb += ras.px[i + 2];
    final l = _lum(ras.px, i).toDouble();
    l1 += l;
    l2 += l * l;
  }
  final n = pix.length;
  mr /= n;
  mg /= n;
  mb /= n;
  final inStd = math.sqrt(math.max(0, l2 / n - (l1 / n) * (l1 / n)));
  // Mean of the surroundings.
  double rr = 0, rg = 0, rb = 0;
  for (final p in ring.idx) {
    rr += ras.px[p * 4];
    rg += ras.px[p * 4 + 1];
    rb += ras.px[p * 4 + 2];
  }
  rr /= ring.idx.length;
  rg /= ring.idx.length;
  rb /= ring.idx.length;
  final shift = ((mr - rr).abs() + (mg - rg).abs() + (mb - rb).abs()) / 3;
  final colorShift = shift > math.max(20, ring.spread * 1.6);
  final blurry = n >= 30 && ring.lumStd > 14 && inStd < ring.lumStd * 0.35;
  // Outlines: dark pixels just outside the area whose line does not continue
  // into it.
  final inside = pix.toSet();
  int entering = 0, continued = 0;
  for (final p in pix) {
    final x = p % W, y = p ~/ W;
    for (final (dx, dy) in const [(1, 0), (-1, 0), (0, 1), (0, -1)]) {
      final ox = x + dx, oy = y + dy;
      if (ox < 0 || oy < 0 || ox >= W || oy >= H) continue;
      final o = oy * W + ox;
      if (inside.contains(o) || u.isUnknown(ox, oy)) continue;
      if (_lum(ras.px, o * 4) > 80) continue;
      // dark pixel on the boundary: is the line drawn on inside?
      entering++;
      final ix = x - dx, iy = y - dy;
      final darkIn = _lum(ras.px, p * 4) < 120 ||
          (ix >= 0 && iy >= 0 && ix < W && iy < H && _lum(ras.px, (iy * W + ix) * 4) < 120);
      if (darkIn) continued++;
    }
  }
  final broken = entering >= 8 && continued < entering * 0.4;
  return RestoreQuality(colorShift, blurry, broken);
}

// ---------------------------------------------------------------------------
// Online restoration service: crops in, restored pixels out.

/// One area sent to an online restoration service.
class RestoreCrop {
  final Rect crop; // image coordinates of the crop
  final Rect hole; // area to rebuild, image coordinates
  final String imagePath; // PNG of the ORIGINAL crop (text still there)
  final String maskPath; // PNG mask, white = rebuild
  const RestoreCrop(this.crop, this.hole, this.imagePath, this.maskPath);
}

class CropArgs {
  final String originalPath;
  final List<Rect> holes;
  final String dir;
  const CropArgs(this.originalPath, this.holes, this.dir);
}

/// Cuts small context crops around [CropArgs.holes] (merged when they
/// overlap) from the untouched original page. Only these crops ever leave
/// the device — never the whole page.
List<RestoreCrop> makeRestoreCrops(CropArgs a) {
  final orig = Raster.decodeFile(a.originalPath);
  final merged = <Rect>[];
  for (final r in a.holes) {
    var cur = r.inflate(3);
    for (int i = merged.length - 1; i >= 0; i--) {
      if (merged[i].inflate(24).overlaps(cur)) {
        cur = cur.expandToInclude(merged.removeAt(i));
      }
    }
    merged.add(cur);
  }
  final out = <RestoreCrop>[];
  int n = 0;
  for (final hole in merged.take(12)) {
    final margin = math.max(48.0, hole.longestSide * 0.8);
    var c = hole.inflate(margin).intersect(Rect.fromLTWH(0, 0, orig.width.toDouble(), orig.height.toDouble()));
    // The service needs at least 64×64 pixels.
    if (c.width < 64) c = Rect.fromLTWH(math.max(0, c.center.dx - 32), c.top, 64, c.height);
    if (c.height < 64) c = Rect.fromLTWH(c.left, math.max(0, c.center.dy - 32), c.width, 64);
    final x = c.left.floor(), y = c.top.floor();
    final w = math.min(orig.width - x, c.width.ceil()), h = math.min(orig.height - y, c.height.ceil());
    if (w < 64 || h < 64 || w > 2048 || h > 2048) continue;
    final crop = orig.crop(x, y, w, h);
    final mask = Raster.blank(w, h);
    for (int yy = 0; yy < h; yy++) {
      for (int xx = 0; xx < w; xx++) {
        final inHole = hole.contains(Offset(x + xx + 0.5, y + yy + 0.5));
        final i = (yy * w + xx) * 4;
        final v = inHole ? 255 : 0;
        mask.px[i] = v;
        mask.px[i + 1] = v;
        mask.px[i + 2] = v;
        mask.px[i + 3] = 255;
      }
    }
    final ip = '${a.dir}/crop_${n}_img.png', mp = '${a.dir}/crop_${n}_mask.png';
    n++;
    File(ip).writeAsBytesSync(crop.encodePng());
    File(mp).writeAsBytesSync(mask.encodePng());
    out.add(RestoreCrop(Rect.fromLTWH(x.toDouble(), y.toDouble(), w.toDouble(), h.toDouble()), hole, ip, mp));
  }
  return out;
}

class PasteArgs {
  final String targetPath; // current cleaned version (overwritten in place)
  final List<RestoreCrop> crops;
  final List<String?> results; // restored crop files, null = failed
  const PasteArgs(this.targetPath, this.crops, this.results);
}

/// Blends the restored crops back into the page: only the hole (with a soft
/// 3-pixel edge) is replaced, everything else stays exactly as it was.
int pasteRestoredCrops(PasteArgs a) {
  final page = Raster.decodeFile(a.targetPath);
  int done = 0;
  for (int k = 0; k < a.crops.length; k++) {
    final path = a.results[k];
    if (path == null) continue;
    final c = a.crops[k];
    var res = Raster.decodeFile(path);
    final w = c.crop.width.round(), h = c.crop.height.round();
    if (res.width != w || res.height != h) res = res.resized(w, h);
    final x0 = c.crop.left.round(), y0 = c.crop.top.round();
    const feather = 3.0;
    for (int y = 0; y < h; y++) {
      for (int x = 0; x < w; x++) {
        final ix = x + x0, iy = y + y0;
        if (ix >= page.width || iy >= page.height) continue;
        // Distance inside the hole → blend weight.
        final hx = ix + 0.5, hy = iy + 0.5;
        final dIn = math.min(math.min(hx - c.hole.left, c.hole.right - hx), math.min(hy - c.hole.top, c.hole.bottom - hy));
        if (dIn <= -feather) continue;
        final t = ((dIn + feather) / (2 * feather)).clamp(0.0, 1.0);
        final si = (y * w + x) * 4, di = (iy * page.width + ix) * 4;
        for (int ch = 0; ch < 3; ch++) {
          page.px[di + ch] = (res.px[si + ch] * t + page.px[di + ch] * (1 - t)).round();
        }
      }
    }
    done++;
  }
  File(a.targetPath).writeAsBytesSync(page.encodePng());
  return done;
}
