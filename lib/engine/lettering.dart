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

double effectiveFontSize(TextRegion r) {
  final s = r.style;
  if (!s.autoFit) return s.fontSize;
  return fitFontSize(r.translation, s, r.layoutRect.size);
}

/// Paints the Arabic lettering of [r] in image coordinates.
void paintLettering(Canvas canvas, TextRegion r) {
  final text = r.translation.trim();
  if (!r.translate || text.isEmpty) return;
  final s = r.style;
  final box = r.layoutRect;
  final size = effectiveFontSize(r);
  final fill = _painter(text, s, size, box.width);
  final dy = box.top + (box.height - fill.height) / 2;
  final f = fontInfo(s.fontFamily);
  canvas.save();
  if (s.italic && !f.hasItalic) {
    // Synthetic oblique for fonts without an italic face.
    final c = box.center;
    canvas.translate(c.dx, c.dy);
    canvas.skew(-0.2, 0);
    canvas.translate(-c.dx, -c.dy);
  }
  if (s.strokeWidth > 0) {
    final strokePaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = s.strokeWidth * 2
      ..strokeJoin = StrokeJoin.round
      ..color = s.outlineColor;
    final stroke = _painter(text, s, size, box.width, foreground: strokePaint);
    stroke.paint(canvas, Offset(box.left, dy));
    stroke.dispose();
  }
  fill.paint(canvas, Offset(box.left, dy));
  fill.dispose();
  canvas.restore();
}

/// Paints all lettering of a page.
void paintPageLettering(Canvas canvas, List<TextRegion> regions) {
  for (final r in regions) {
    paintLettering(canvas, r);
  }
}

/// Measures the lettering of [r] at its effective size: laid-out height,
/// widest unbreakable word and the font size used.
(double, double, double) measureLettering(TextRegion r) {
  final size = effectiveFontSize(r);
  final text = r.translation.trim();
  if (text.isEmpty || r.layoutRect.width < 1) return (0, 0, size);
  final p = _painter(text, r.style, size, r.layoutRect.width);
  final res = (p.height, p.minIntrinsicWidth, size);
  p.dispose();
  return res;
}
