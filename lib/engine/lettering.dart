import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

import '../models/models.dart';

/// Arabic fonts bundled with the app (all SIL Open Font License).
class FontInfo {
  final String family;
  final String label;
  final bool variable;
  final bool hasItalic;
  const FontInfo(this.family, this.label,
      {this.variable = false, this.hasItalic = false});
}

const fontCatalog = <FontInfo>[
  FontInfo('Tajawal', 'Tajawal – تجوال'),
  FontInfo('Cairo', 'Cairo – القاهرة', variable: true),
  FontInfo('Almarai', 'Almarai – المراعي'),
  FontInfo('Changa', 'Changa – تشانغا', variable: true),
  FontInfo('Lalezar', 'Lalezar – لاله‌زار (عريض)'),
  FontInfo('Marhey', 'Marhey – مرحي (كوميكس)', variable: true),
  FontInfo('Lemonada', 'Lemonada – ليمونادة', variable: true),
  FontInfo('Harmattan', 'Harmattan – هرمتان'),
  FontInfo('Amiri', 'Amiri – أميري (نسخ)', hasItalic: true),
];

FontInfo fontInfo(String family) => fontCatalog.firstWhere(
    (f) => f.family == family,
    orElse: () => fontCatalog.first);

TextStyle letterTextStyle(LetterStyle s, double size, {Paint? foreground}) {
  final f = fontInfo(s.fontFamily);
  final weight = s.bold ? 700.0 : 400.0;
  return TextStyle(
    fontFamily: f.family,
    fontSize: size,
    height: s.lineHeight,
    fontWeight: s.bold ? FontWeight.w700 : FontWeight.w400,
    fontVariations: f.variable ? [ui.FontVariation('wght', weight)] : null,
    fontStyle: s.italic && f.hasItalic ? FontStyle.italic : FontStyle.normal,
    color: foreground == null ? s.textColor : null,
    foreground: foreground,
  );
}

TextAlign _align(TextAlignment a) {
  switch (a) {
    case TextAlignment.right:
      return TextAlign.right;
    case TextAlignment.left:
      return TextAlign.left;
    case TextAlignment.justify:
      return TextAlign.justify;
    case TextAlignment.center:
      return TextAlign.center;
  }
}

TextPainter _painter(String text, LetterStyle s, double size, double width,
    {Paint? foreground}) {
  final p = TextPainter(
    text: TextSpan(text: text, style: letterTextStyle(s, size, foreground: foreground)),
    textDirection: TextDirection.rtl,
    textAlign: _align(s.align),
  );
  p.layout(minWidth: width, maxWidth: width);
  return p;
}

final _fitCache = <String, double>{};

/// Largest font size (image pixels) such that [text] fits in [box] without
/// breaking words. Uses binary search with Flutter's text shaper (HarfBuzz),
/// so Arabic letters are joined and laid out right-to-left correctly.
double fitFontSize(String text, LetterStyle s, Size box) {
  if (text.trim().isEmpty || box.width < 2 || box.height < 2) return s.fontSize;
  final key =
      '$text|${s.fontFamily}|${s.bold}|${s.italic}|${s.lineHeight}|${s.align.name}|${box.width.toStringAsFixed(1)}|${box.height.toStringAsFixed(1)}';
  final cached = _fitCache[key];
  if (cached != null) return cached;
  double lo = 4, hi = box.height.clamp(6, 600).toDouble();
  for (int i = 0; i < 18; i++) {
    final mid = (lo + hi) / 2;
    final p = _painter(text, s, mid, box.width);
    final fits = p.height <= box.height && p.minIntrinsicWidth <= box.width + 0.5;
    p.dispose();
    if (fits) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  final result = (lo * 10).floorToDouble() / 10;
  _fitCache[key] = result;
  if (_fitCache.length > 600) _fitCache.remove(_fitCache.keys.first);
  return result;
}

// ---------------------------------------------------------------------------
// Bubble-aware Arabic text layout
//
// Speech balloons are round, so a rectangle of text placed in one pokes out
// at its corners. The layout below gives every line the width that is
// really available at its height inside the balloon (a padded super-ellipse
// that always stays inside the balloon outline), breaks the words into
// balanced lines, and fits the text in this order:
//   1. organise the words into natural lines,
//   2. tighten the line spacing,
//   3. reduce the font size gradually — never below a readable minimum.
// The result says whether everything fits; if not, the bubble is flagged
// (highlighted in the editor, blocked from silent export) instead of being
// shrunk to an unreadable size.

/// Approximate size (image px) of the original English lettering of [r].
double sourceFontPx(TextRegion r) {
  final n = r.sourceText.replaceAll(RegExp(r'\s+'), '').length;
  if (n < 2) return (r.layoutRect.height / 3).clamp(10.0, 200.0);
  final area = r.textRect.width * r.textRect.height;
  return math.sqrt(area / (math.max(4, n) * 0.72)).clamp(8.0, 400.0);
}

class LetterLayout {
  final double fontSize;
  final double lineSpacing;
  final List<String> lines;

  /// Available horizontal span of each line (image coordinates); the line's
  /// top is [Rect.top] and its height the line height.
  final List<Rect> spans;
  final List<double> widths;

  /// True when every line fits its span and the block fits the area.
  final bool fits;

  /// Smallest size the fitter is allowed to use for this bubble.
  final double minReadable;

  const LetterLayout(this.fontSize, this.lineSpacing, this.lines, this.spans, this.widths,
      this.fits, this.minReadable);

  static const empty = LetterLayout(0, 1, [], [], [], true, 0);

  double get lineHeight => fontSize * lineSpacing;
  Rect get block => spans.isEmpty
      ? Rect.zero
      : spans.reduce((a, b) => a.expandToInclude(b));
}

/// The area text may occupy: the layout box, further limited by the
/// balloon — its real measured interior when known, otherwise a rounded
/// approximation for speech balloons.
class _Area {
  final Rect box;
  final Rect? oval; // padded balloon, super-ellipse
  final _Shape? shape; // measured balloon interior
  _Area(this.box, this.oval, [this.shape]);

  static const _p = 2.3; // super-ellipse exponent, stays inside the real ellipse when scaled

  /// Horizontal range available for a line occupying [y0]..[y1].
  (double, double)? span(double y0, double y1) {
    if (y0 < box.top - 0.5 || y1 > box.bottom + 0.5) return null;
    double l = box.left, r = box.right;
    final sh = shape;
    if (sh != null) {
      final s = sh.span(y0, y1);
      if (s == null) return null;
      l = math.max(l, s.$1);
      r = math.min(r, s.$2);
    }
    final o = oval;
    if (o != null) {
      final cy = o.center.dy, ry = o.height / 2, rx = o.width / 2;
      final d = math.max((y0 - cy).abs(), (y1 - cy).abs());
      if (d >= ry) return null;
      final v = d / ry;
      final half = rx * math.pow(1 - math.pow(v, _p), 1 / _p);
      l = math.max(l, o.center.dx - half);
      r = math.min(r, o.center.dx + half);
    }
    if (r - l < 2) return null;
    return (l, r);
  }

  double get top => math.max(box.top, shape?.top ?? oval?.top ?? box.top);
  double get bottom => math.min(box.bottom, shape?.bottom ?? oval?.bottom ?? box.bottom);
  double get centerY => (top + bottom) / 2;
  double get width => shape?.width ?? (oval ?? box).width;
}

/// Measured balloon interior with an inner margin, so letters never touch
/// the outline.
class _Shape {
  final Rect rect;
  final List<double> rows; // left,right per row
  final double padX, padY;
  _Shape(this.rect, this.rows, this.padX, this.padY);

  int get n => rows.length ~/ 2;

  (double, double)? _edgesAt(double y) {
    final f = (y - rect.top) / rect.height * n - 0.5;
    if (f < -0.5 || f > n - 0.5) return null;
    final i0 = f.floor().clamp(0, n - 1), i1 = f.ceil().clamp(0, n - 1);
    final t = (f - i0).clamp(0.0, 1.0);
    final l0 = rows[i0 * 2], r0 = rows[i0 * 2 + 1], l1 = rows[i1 * 2], r1 = rows[i1 * 2 + 1];
    if (l0.isNaN || l1.isNaN) return null;
    return (l0 + (l1 - l0) * t, r0 + (r1 - r0) * t);
  }

  /// Horizontal range free for a line from [y0] to [y1] (all rows it
  /// touches, plus the vertical margin).
  (double, double)? span(double y0, double y1) {
    // Arabic marks (madda, hamza, dots, shadda) reach above and below the
    // line box: keep room for them too.
    final extra = (y1 - y0) * 0.15;
    final a = y0 - padY - extra, b = y1 + padY + extra;
    final step = math.max(1.0, rect.height / n / 2);
    double l = -double.infinity, r = double.infinity;
    for (double y = a;; y += step) {
      final yy = math.min(y, b);
      final e = _edgesAt(yy);
      if (e == null) return null;
      l = math.max(l, e.$1);
      r = math.min(r, e.$2);
      if (yy >= b) break;
    }
    l += padX;
    r -= padX;
    return r - l >= 2 ? (l, r) : null;
  }

  double get top {
    for (int i = 0; i < n; i++) {
      if (!rows[i * 2].isNaN) return rect.top + i * rect.height / n + padY;
    }
    return rect.top;
  }

  double get bottom {
    for (int i = n - 1; i >= 0; i--) {
      if (!rows[i * 2].isNaN) return rect.top + (i + 1) * rect.height / n - padY;
    }
    return rect.bottom;
  }

  double get width {
    double w = 0;
    for (int i = 0; i < n; i++) {
      if (!rows[i * 2].isNaN) w = math.max(w, rows[i * 2 + 1] - rows[i * 2]);
    }
    return w;
  }
}

_Area _areaOf(TextRegion r) {
  final box = r.layoutRect;
  final b = r.bubbleRect;
  if (r.shape.length == TextRegion.shapeRows * 2 && r.fillColor != null && b.width > 4 && b.height > 4) {
    // Real balloon interior: margin of ~6 % (at least 3 px) to the outline.
    final pad = math.max(3.0, math.min(b.width, b.height) * 0.06);
    return _Area(box, null, _Shape(b, r.shape, pad, pad * 0.6));
  }
  final balloon = r.type == RegionType.speech &&
      r.fillColor != null &&
      !r.manual &&
      b.width > r.textRect.width * 1.08 &&
      b.height > r.textRect.height * 1.08;
  if (!balloon) {
    // Rectangular boxes (captions, manual boxes): small inner padding.
    final pad = math.min(box.width, box.height) * 0.04;
    return _Area(box.deflate(pad), null);
  }
  final c = b.center;
  final oval = Rect.fromCenter(
      center: c, width: b.width * 0.92 - 4, height: b.height * 0.90 - 4);
  return _Area(box, oval);
}

/// Short Arabic words that should not end a line (they belong to the
/// next word): conjunctions, prepositions, particles.
const _clingers = {
  'و', 'في', 'من', 'على', 'إلى', 'الى', 'عن', 'لا', 'ما', 'أن', 'ان', 'إن', 'يا', 'لم', 'لن', 'قد',
  'ثم', 'أو', 'او', 'بل', 'كي', 'مع', 'هل', 'لكن', 'حتى', 'منذ', 'إذا', 'اذا', 'كل', 'بعد', 'قبل',
};

/// Extra "fullness" charged for a line break after word [i] (0-based):
/// ending a line on a particle, or leaving a lonely last word.
double _breakPenalty(List<String> words, int i, bool last) {
  final w = words[i].replaceAll(RegExp(r'[،؟!.…,:؛"«»]'), '');
  if (!last && _clingers.contains(w)) return 0.25;
  return 0;
}

final _wordCache = <String, double>{};

/// Width of [word] at font size 100 (widths scale linearly with size).
double _wordWidth(String word, LetterStyle s) {
  final key = '${s.fontFamily}|${s.bold}|${s.italic}|$word';
  final hit = _wordCache[key];
  if (hit != null) return hit;
  final p = TextPainter(
    text: TextSpan(text: word, style: letterTextStyle(s, 100)),
    textDirection: TextDirection.rtl,
  )..layout();
  final w = p.width;
  p.dispose();
  _wordCache[key] = w;
  if (_wordCache.length > 4000) _wordCache.remove(_wordCache.keys.first);
  return w;
}

double _lineWidthPx(String text, LetterStyle s, double size, double spacing) {
  final p = TextPainter(
    text: TextSpan(text: text, style: letterTextStyle(s, size).copyWith(height: spacing)),
    textDirection: TextDirection.rtl,
  )..layout();
  final w = p.width;
  p.dispose();
  return w;
}

/// Splits words[0..] into [n] lines with the given widths, minimising the
/// fullest line (balanced lines). Returns (break indices, max fill ratio).
(List<int>, double)? _balance(List<double> w, double space, List<double> avail, [List<String>? words]) {
  final n = avail.length, m = w.length;
  if (m < n) return null;
  final pre = List<double>.filled(m + 1, 0);
  for (int i = 0; i < m; i++) {
    pre[i + 1] = pre[i] + w[i];
  }
  double lineW(int a, int b) => pre[b] - pre[a] + space * (b - a - 1);
  const inf = double.infinity;
  final best = List.generate(n + 1, (_) => List<double>.filled(m + 1, inf));
  final from = List.generate(n + 1, (_) => List<int>.filled(m + 1, -1));
  best[0][0] = 0;
  for (int k = 1; k <= n; k++) {
    for (int i = k; i <= m - (n - k); i++) {
      for (int j = k - 1; j < i; j++) {
        if (best[k - 1][j] == inf) continue;
        final ratio = lineW(j, i) / avail[k - 1];
        if (ratio > 1) continue; // never wider than the line's room
        var pen = words == null ? 0.0 : _breakPenalty(words, i - 1, i == m);
        // A single word alone on the last line of a longer text looks odd.
        if (words != null && i == m && n > 1 && m >= 4 && i - j == 1) pen += 0.08;
        final c = math.max(best[k - 1][j], ratio + pen);
        if (c < best[k][i]) {
          best[k][i] = c;
          from[k][i] = j;
        }
      }
    }
  }
  if (best[n][m] == inf) return null;
  final breaks = <int>[];
  int i = m;
  for (int k = n; k > 0; k--) {
    breaks.add(i);
    i = from[k][i];
  }
  return (breaks.reversed.toList(), best[n][m]);
}

class _Candidate {
  final List<String> lines;
  final List<Rect> spans;
  final double maxRatio;
  final double score;
  _Candidate(this.lines, this.spans, this.maxRatio, this.score);
}

/// Best arrangement of [words] at one size and spacing (null = impossible).
_Candidate? _arrange(List<String> words, LetterStyle s, double size, double spacing, _Area area,
    double aspect, {bool natural = false}) {
  final lh = size * spacing;
  final avail = area.bottom - area.top;
  final maxN = math.min(words.length, (avail / lh).floor());
  if (maxN < 1) return null;
  final w = [for (final x in words) _wordWidth(x, s) * size / 100];
  final space = _wordWidth('ا ا', s) * size / 100 - 2 * _wordWidth('ا', s) * size / 100;
  _Candidate? best;
  for (int n = 1; n <= maxN; n++) {
    final top = area.centerY - n * lh / 2;
    final spans = <Rect>[];
    bool ok = true;
    for (int i = 0; i < n; i++) {
      final y0 = top + i * lh, y1 = y0 + lh;
      final sp = area.span(y0, y1);
      if (sp == null) {
        ok = false;
        break;
      }
      spans.add(Rect.fromLTRB(sp.$1, y0, sp.$2, y1));
    }
    if (!ok) continue;
    final bal = _balance(w, space, [for (final r in spans) r.width], words) ??
        _balance(w, space, [for (final r in spans) r.width]);
    // natural: only arrangements without awkward breaks (penalties count).
    if (bal == null || bal.$2 > (natural ? 1.0 : 1.2)) continue;
    final lines = <String>[];
    int a = 0;
    for (final b in bal.$1) {
      lines.add(words.sublist(a, b).join(' '));
      a = b;
    }
    // Prefer a text block shaped like the balloon, without crammed lines.
    final widest = [for (int i = 0; i < n; i++) bal.$2 * spans[i].width].reduce(math.max);
    final blockAspect = widest / (n * lh);
    var score = (math.log(blockAspect / aspect)).abs();
    if (bal.$2 > 0.92) score += 1.5 * (bal.$2 - 0.92) * 10;
    if (best == null || score < best.score) best = _Candidate(lines, spans, bal.$2, score);
  }
  return best;
}

/// Verifies the real shaped width of every line.
bool _verify(_Candidate c, LetterStyle s, double size, double spacing, List<double> out) {
  out.clear();
  for (int i = 0; i < c.lines.length; i++) {
    final w = _lineWidthPx(c.lines[i], s, size, spacing);
    out.add(w);
    if (w > c.spans[i].width + 0.5) return false;
  }
  return true;
}

final _layoutCache = <String, LetterLayout>{};

/// Lays out the Arabic text of [r] inside its balloon.
LetterLayout layoutOf(TextRegion r) {
  final text = r.translation.trim().replaceAll(RegExp(r'\s+'), ' ');
  if (text.isEmpty || r.layoutRect.width < 4 || r.layoutRect.height < 4) {
    return LetterLayout.empty;
  }
  final s = r.style;
  final key =
      '$text|${jsonEncode(s.toJson())}|${r.layoutRect}|${r.bubbleRect}|${r.textRect}|${r.type.name}|${r.fillColor}|${r.manual}|${r.sourceText.length}|${Object.hashAll(r.shape)}';
  final hit = _layoutCache[key];
  if (hit != null) return hit;
  final res = _compute(r, text);
  _layoutCache[key] = res;
  if (_layoutCache.length > 400) _layoutCache.remove(_layoutCache.keys.first);
  return res;
}

LetterLayout _compute(TextRegion r, String text) {
  final s = r.style;
  final area = _areaOf(r);
  final words = text.split(' ');
  final areaW = area.width;
  final areaH = area.bottom - area.top;
  final aspect = (areaW / math.max(1, areaH)).clamp(0.4, 6.0);
  final src = sourceFontPx(r);
  // Readable minimum: 60 % of the original lettering, but never so large
  // that three lines could not fit the balloon (guards bad size estimates).
  final minReadable = math.max(8.0, math.min(src * 0.6, areaH * 0.3));
  final widths = <double>[];

  LetterLayout done(_Candidate c, double size, double spacing, bool fits) =>
      LetterLayout(size, spacing, c.lines, c.spans, List.of(widths), fits, minReadable);

  if (!s.autoFit) {
    final size = s.fontSize, spacing = s.lineHeight;
    final c = _arrange(words, s, size, spacing, area, aspect);
    if (c != null && _verify(c, s, size, spacing, widths)) return done(c, size, spacing, true);
    return _bestEffort(words, s, size, spacing, area, minReadable);
  }

  // Natural size: about the size of the original lettering, so all balloons
  // of a page look consistent; never bigger than the area allows.
  final target = math.min(src * 1.05, areaH * 0.9);
  final hiSpacing = math.max(s.lineHeight, 1.2);
  final spacings = [hiSpacing, (hiSpacing + 1.08) / 2, 1.08];
  // Priorities: natural lines → line breaks → spacing → gradually smaller
  // size. A line ending on a particle is accepted only if nothing natural
  // fits down to 85 % of the natural size.
  final naturalFloor = math.max(minReadable, target * 0.85);
  for (double size = math.max(target, minReadable); size >= minReadable - 0.01; size *= 0.95) {
    // At every size natural lines are tried first; below 85 % of the
    // natural size a break on a particle is accepted rather than shrinking
    // the text further.
    for (final natural in size <= naturalFloor ? [true, false] : [true]) {
      for (final spacing in spacings) {
        final c = _arrange(words, s, size, spacing, area, aspect, natural: natural);
        if (c != null && _verify(c, s, size, spacing, widths)) {
          return done(c, size, spacing, true);
        }
      }
    }
    if (size <= minReadable) break;
    if (size * 0.95 < minReadable) size = minReadable / 0.95;
  }
  return _bestEffort(words, s, minReadable, 1.08, area, minReadable);
}

/// Text that cannot fit: lay it out anyway (flagged as not fitting) so the
/// user sees it and can shorten it or enlarge the box.
LetterLayout _bestEffort(
    List<String> words, LetterStyle s, double size, double spacing, _Area area, double minReadable) {
  final lh = size * spacing;
  final box = area.oval == null ? area.box : area.box.intersect(area.oval!);
  final width = math.max(8.0, box.width);
  // Greedy wrap at the full width.
  final lines = <String>[];
  var cur = '';
  for (final w in words) {
    final t = cur.isEmpty ? w : '$cur $w';
    if (cur.isNotEmpty && _lineWidthPx(t, s, size, spacing) > width) {
      lines.add(cur);
      cur = w;
    } else {
      cur = t;
    }
  }
  if (cur.isNotEmpty) lines.add(cur);
  final top = area.centerY - lines.length * lh / 2;
  final spans = [
    for (int i = 0; i < lines.length; i++)
      Rect.fromLTRB(box.left, top + i * lh, box.left + width, top + (i + 1) * lh),
  ];
  final widths = [for (final l in lines) _lineWidthPx(l, s, size, spacing)];
  return LetterLayout(size, spacing, lines, spans, widths, false, minReadable);
}

/// True when the lettering of [r] fits completely inside its balloon.
bool letteringFits(TextRegion r) => layoutOf(r).fits;

double effectiveFontSize(TextRegion r) {
  final l = layoutOf(r);
  return l.fontSize > 0 ? l.fontSize : r.style.fontSize;
}

/// Paints the Arabic lettering of [r] in image coordinates.
void paintLettering(Canvas canvas, TextRegion r) {
  if (!r.translate || r.translation.trim().isEmpty) return;
  final l = layoutOf(r);
  if (l.lines.isEmpty) return;
  final s = r.style;
  final f = fontInfo(s.fontFamily);
  canvas.save();
  if (s.italic && !f.hasItalic) {
    // Synthetic oblique for fonts without an italic face.
    final c = l.block.center;
    canvas.translate(c.dx, c.dy);
    canvas.skew(-0.2, 0);
    canvas.translate(-c.dx, -c.dy);
  }
  final strokePaint = s.strokeWidth > 0
      ? (Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = s.strokeWidth * 2
        ..strokeJoin = StrokeJoin.round
        ..color = s.outlineColor)
      : null;
  for (int i = 0; i < l.lines.length; i++) {
    final span = l.spans[i];
    final base = letterTextStyle(s, l.fontSize).copyWith(height: l.lineSpacing);
    final fill = TextPainter(
      text: TextSpan(text: l.lines[i], style: base),
      textDirection: TextDirection.rtl,
    )..layout();
    final x = switch (s.align) {
      TextAlignment.right => span.right - fill.width,
      TextAlignment.left => span.left,
      _ => span.center.dx - fill.width / 2,
    };
    final y = span.top + (span.height - fill.height) / 2;
    if (strokePaint != null) {
      final stroke = TextPainter(
        text: TextSpan(
            text: l.lines[i],
            style: letterTextStyle(s, l.fontSize, foreground: strokePaint).copyWith(height: l.lineSpacing)),
        textDirection: TextDirection.rtl,
      )..layout();
      stroke.paint(canvas, Offset(x, y));
      stroke.dispose();
    }
    fill.paint(canvas, Offset(x, y));
    fill.dispose();
  }
  canvas.restore();
}

/// Paints all lettering of a page.
void paintPageLettering(Canvas canvas, List<TextRegion> regions) {
  for (final r in regions) {
    paintLettering(canvas, r);
  }
}

/// Measures the lettering of [r]: block height, widest line, font size.
(double, double, double) measureLettering(TextRegion r) {
  final l = layoutOf(r);
  if (l.lines.isEmpty) return (0, 0, effectiveFontSize(r));
  final widest = l.widths.isEmpty ? 0.0 : l.widths.reduce(math.max);
  return (l.lines.length * l.lineHeight, widest, l.fontSize);
}
