import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Offset, Rect;

import '../models/models.dart' show CoverOp, CoverShape;
import 'raster.dart';

/// Coverage (0..1) of one cover over its bounds, anti-aliased.
class CoverMask {
  final int x0, y0, w, h;
  final Float32List a;
  CoverMask(this.x0, this.y0, this.w, this.h) : a = Float32List(math.max(0, w * h));
  double at(int x, int y) {
    final lx = x - x0, ly = y - y0;
    if (lx < 0 || ly < 0 || lx >= w || ly >= h) return 0;
    return a[ly * w + lx];
  }
}

CoverMask _empty() => CoverMask(0, 0, 0, 0);

/// Pixel-exact coverage of [c] on an image of [imgW] × [imgH].
CoverMask coverMask(CoverOp c, int imgW, int imgH) {
  if (c.points.isEmpty) return _empty();
  final b = c.bounds.inflate(1).intersect(Rect.fromLTWH(0, 0, imgW.toDouble(), imgH.toDouble()));
  if (b.isEmpty || b.width < 0 || b.height < 0) return _empty();
  final x0 = b.left.floor(), y0 = b.top.floor();
  final w = math.min(imgW, b.right.ceil()) - x0, h = math.min(imgH, b.bottom.ceil()) - y0;
  if (w <= 0 || h <= 0) return _empty();
  final m = CoverMask(x0, y0, w, h);
  switch (c.shape) {
    case CoverShape.brush:
      _brush(m, c.points, c.radius);
    case CoverShape.rect:
      _rect(m, Rect.fromPoints(c.points.first, c.points.length > 1 ? c.points[1] : c.points.first));
    case CoverShape.ellipse:
      _ellipse(m, Rect.fromPoints(c.points.first, c.points.length > 1 ? c.points[1] : c.points.first));
    case CoverShape.polygon:
      _polygon(m, c.points);
  }
  return m;
}

/// Round brush: distance of each pixel centre to the stroke, 1 px soft edge.
void _brush(CoverMask m, List<Offset> pts, double r) {
  for (int ly = 0; ly < m.h; ly++) {
    final py = m.y0 + ly + 0.5;
    for (int lx = 0; lx < m.w; lx++) {
      final px = m.x0 + lx + 0.5;
      double best = double.infinity;
      for (int i = 0; i < pts.length; i++) {
        final a = pts[i], b = i + 1 < pts.length ? pts[i + 1] : pts[i];
        final vx = b.dx - a.dx, vy = b.dy - a.dy;
        final len2 = vx * vx + vy * vy;
        var t = len2 == 0 ? 0.0 : ((px - a.dx) * vx + (py - a.dy) * vy) / len2;
        t = t.clamp(0.0, 1.0);
        final dx = px - (a.dx + t * vx), dy = py - (a.dy + t * vy);
        final d = dx * dx + dy * dy;
        if (d < best) best = d;
      }
      final cov = (r + 0.5 - math.sqrt(best)).clamp(0.0, 1.0);
      if (cov > 0) m.a[ly * m.w + lx] = cov;
    }
  }
}

/// Rectangle: exact area of each pixel inside the box.
void _rect(CoverMask m, Rect r) {
  for (int ly = 0; ly < m.h; ly++) {
    final y = m.y0 + ly.toDouble();
    final cy = (math.min(y + 1, r.bottom) - math.max(y, r.top)).clamp(0.0, 1.0);
    if (cy <= 0) continue;
    for (int lx = 0; lx < m.w; lx++) {
      final x = m.x0 + lx.toDouble();
      final cx = (math.min(x + 1, r.right) - math.max(x, r.left)).clamp(0.0, 1.0);
      if (cx > 0) m.a[ly * m.w + lx] = cx * cy;
    }
  }
}

/// Ellipse: 4×4 samples per pixel on the edge, exact inside / outside.
void _ellipse(CoverMask m, Rect r) {
  final cx = r.center.dx, cy = r.center.dy, rx = r.width / 2, ry = r.height / 2;
  if (rx <= 0 || ry <= 0) return;
  bool inside(double x, double y) {
    final dx = (x - cx) / rx, dy = (y - cy) / ry;
    return dx * dx + dy * dy <= 1;
  }

  for (int ly = 0; ly < m.h; ly++) {
    final y = m.y0 + ly.toDouble();
    for (int lx = 0; lx < m.w; lx++) {
      final x = m.x0 + lx.toDouble();
      final c00 = inside(x, y), c11 = inside(x + 1, y + 1), c10 = inside(x + 1, y), c01 = inside(x, y + 1);
      if (c00 && c11 && c10 && c01) {
        m.a[ly * m.w + lx] = 1;
        continue;
      }
      int n = 0;
      for (int sy = 0; sy < 4; sy++) {
        for (int sx = 0; sx < 4; sx++) {
          if (inside(x + (sx + 0.5) / 4, y + (sy + 0.5) / 4)) n++;
        }
      }
      if (n > 0) m.a[ly * m.w + lx] = n / 16;
    }
  }
}

/// Polygon (even-odd): 4 sub-rows per pixel row, exact horizontal coverage.
void _polygon(CoverMask m, List<Offset> pts) {
  if (pts.length < 3) return;
  const sub = 4;
  final row = Float32List(m.w);
  for (int ly = 0; ly < m.h; ly++) {
    row.fillRange(0, m.w, 0);
    for (int s = 0; s < sub; s++) {
      final yy = m.y0 + ly + (s + 0.5) / sub;
      final xs = <double>[];
      for (int i = 0; i < pts.length; i++) {
        final a = pts[i], b = pts[(i + 1) % pts.length];
        if ((a.dy <= yy && b.dy > yy) || (b.dy <= yy && a.dy > yy)) {
          xs.add(a.dx + (yy - a.dy) / (b.dy - a.dy) * (b.dx - a.dx));
        }
      }
      xs.sort();
      for (int k = 0; k + 1 < xs.length; k += 2) {
        final l = xs[k] - m.x0, r = xs[k + 1] - m.x0;
        for (int lx = math.max(0, l.floor()); lx < math.min(m.w, r.ceil()); lx++) {
          final c = (math.min(lx + 1.0, r) - math.max(lx.toDouble(), l)).clamp(0.0, 1.0);
          row[lx] += c / sub;
        }
      }
    }
    for (int lx = 0; lx < m.w; lx++) {
      if (row[lx] > 0) m.a[ly * m.w + lx] = math.min(1.0, row[lx]);
    }
  }
}

/// Union of the bounds of [covers] on the image (where anything can change).
Rect? coversBounds(List<CoverOp> covers, int w, int h) {
  Rect? u;
  for (final c in covers) {
    if (c.erase || c.points.isEmpty) continue;
    final b = c.bounds.inflate(1).intersect(Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()));
    if (b.isEmpty) continue;
    u = u == null ? b : u.expandToInclude(b);
  }
  return u;
}

/// Draws the cover layer onto [ras] in place, exactly like the editor: the
/// covers are combined in order in their own layer (cover = paint over,
/// eraser = remove what is below it in the layer), then the layer is laid
/// over the image. Pixels outside every cover are not touched.
void applyCovers(Raster ras, List<CoverOp> covers) {
  final u = coversBounds(covers, ras.width, ras.height);
  if (u == null) return;
  final x0 = u.left.floor(), y0 = u.top.floor();
  final w = math.min(ras.width, u.right.ceil()) - x0, h = math.min(ras.height, u.bottom.ceil()) - y0;
  if (w <= 0 || h <= 0) return;
  // Premultiplied RGBA layer over the union bounds.
  final layer = Float32List(w * h * 4);
  for (final c in covers) {
    final m = coverMask(c, ras.width, ras.height);
    if (m.w == 0) continue;
    final o = c.opacity.clamp(0.0, 1.0);
    final cr = ((c.color >> 16) & 0xFF) / 255, cg = ((c.color >> 8) & 0xFF) / 255, cb = (c.color & 0xFF) / 255;
    for (int ly = 0; ly < m.h; ly++) {
      final gy = m.y0 + ly - y0;
      if (gy < 0 || gy >= h) continue;
      for (int lx = 0; lx < m.w; lx++) {
        final cov = m.a[ly * m.w + lx];
        if (cov <= 0) continue;
        final gx = m.x0 + lx - x0;
        if (gx < 0 || gx >= w) continue;
        final k = (gy * w + gx) * 4;
        if (c.erase) {
          final f = 1 - cov;
          layer[k] *= f;
          layer[k + 1] *= f;
          layer[k + 2] *= f;
          layer[k + 3] *= f;
        } else {
          final sa = cov * o, f = 1 - sa;
          layer[k] = cr * sa + layer[k] * f;
          layer[k + 1] = cg * sa + layer[k + 1] * f;
          layer[k + 2] = cb * sa + layer[k + 2] * f;
          layer[k + 3] = sa + layer[k + 3] * f;
        }
      }
    }
  }
  for (int gy = 0; gy < h; gy++) {
    for (int gx = 0; gx < w; gx++) {
      final k = (gy * w + gx) * 4;
      final la = layer[k + 3];
      if (la <= 0) continue;
      final i = ((gy + y0) * ras.width + gx + x0) * 4;
      final f = 1 - la;
      ras.px[i] = (ras.px[i] * f + layer[k] * 255).round().clamp(0, 255);
      ras.px[i + 1] = (ras.px[i + 1] * f + layer[k + 1] * 255).round().clamp(0, 255);
      ras.px[i + 2] = (ras.px[i + 2] * f + layer[k + 2] * 255).round().clamp(0, 255);
    }
  }
}

/// Topmost cover (not an eraser) whose shape contains [p] (for selection).
CoverOp? coverAt(List<CoverOp> covers, Offset p) {
  for (final c in covers.reversed) {
    if (c.erase) continue;
    final m = coverMask(c, (c.bounds.right + 2).ceil(), (c.bounds.bottom + 2).ceil());
    if (m.at(p.dx.floor(), p.dy.floor()) > 0.3) return c;
    if (c.shape == CoverShape.brush && c.bounds.contains(p)) {
      // Thin strokes: accept a tap within a finger's width.
      for (final q in c.points) {
        if ((q - p).distance <= c.radius + 12) return c;
      }
    }
  }
  return null;
}
