import 'dart:io';
import 'dart:ui' as ui;

import 'package:comics_studio/engine/bubble_fill.dart';
import 'package:comics_studio/engine/detector.dart';
import 'package:comics_studio/engine/raster.dart';
import 'package:comics_studio/models/models.dart';
import 'package:comics_studio/services/page_doctor.dart';
import 'package:comics_studio/services/page_processor.dart';
import 'package:comics_studio/services/project_store.dart';
import 'package:comics_studio/services/settings.dart';
import 'package:comics_studio/services/translation_service.dart' show TranslationMemory;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'text_fit_test.dart' show loadFonts;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final mode in ['letters', 'lines', 'shifted', 'missing']) {
  test('device flow page: OCR boxes = $mode', () async {
    await loadFonts();
    final tmp = Directory.systemTemp.createTempSync('flow');
    const w = 1000.0, h = 1400.0;
    final lines = <OcrLine>[];
    late ui.Image img;
    await (() async {
      final rec = ui.PictureRecorder();
      final c = Canvas(rec);
      c.drawRect(const Rect.fromLTWH(0, 0, w, h), Paint()..color = const Color(0xFF8A8F99));
      final hatch = Paint()..color = const Color(0xFF6B707A)..strokeWidth = 6;
      for (double x = -h; x < w; x += 24) { c.drawLine(Offset(x, 0), Offset(x + h, h), hatch); }
      const cap = Rect.fromLTWH(60, 60, 600, 140);
      c.drawRect(cap, Paint()..color = const Color(0xFFFFF4C2));
      c.drawRect(cap, Paint()..style = PaintingStyle.stroke..strokeWidth = 5..color = Colors.black);
      const balloon = Rect.fromLTWH(180, 520, 640, 420);
      c.drawOval(balloon, Paint()..color = Colors.white);
      c.drawOval(balloon, Paint()..style = PaintingStyle.stroke..strokeWidth = 7..color = Colors.black);
      void text(String s, Rect box, double size) {
        final tp = TextPainter(text: TextSpan(text: s, style: TextStyle(fontFamily: 'Tajawal', color: Colors.black, fontSize: size, fontWeight: FontWeight.w800, height: 1.2)), textAlign: TextAlign.center, textDirection: TextDirection.ltr)..layout(maxWidth: box.width);
        final o = Offset(box.left + (box.width - tp.width) / 2, box.top + (box.height - tp.height) / 2);
        tp.paint(c, o);
        int start = 0;
        for (final ln in s.split('\n')) {
          final chars = <Rect>[];
          for (int i = 0; i < ln.length; i++) {
            if (ln[i] == ' ') continue;
            final bs = tp.getBoxesForSelection(TextSelection(baseOffset: start + i, extentOffset: start + i + 1));
            if (bs.isNotEmpty) chars.add(bs.first.toRect().shift(o));
          }
          var r = chars.first; for (final x in chars) { r = r.expandToInclude(x); }
          final cs = switch (mode) {
            'lines' => const <Rect>[],
            // Bad device boxes: shifted right / down and 30 % too small.
            'shifted' => [for (final c in chars) Rect.fromCenter(center: c.center + const Offset(6, 4), width: c.width * 0.7, height: c.height * 0.7)],
            // One letter box missing (seen on the Android emulator).
            'missing' => [for (int k = 0; k < chars.length; k++) if (k != chars.length - 5) chars[k]],
            _ => chars,
          };
          lines.add(OcrLine(r, ln, cs));
          start += ln.length + 1;
        }
      }
      text('MEANWHILE, IN THE CITY...', cap.deflate(20), 40);
      text('HELLO THERE!\nHOW ARE YOU\nTODAY, MY FRIEND?', balloon.deflate(90), 50);
      img = await rec.endRecording().toImage(w.toInt(), h.toInt());
    })();
    late List<int> png;
    png = (await img.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
    final store = await ProjectStore.open(rootOverride: Directory('${tmp.path}/root'));
    final s = AppSettings.at(File('${tmp.path}/s.json'));
    final mem = TranslationMemory.at(File('${tmp.path}/tm.json'));
    final proc = PageProcessor(store, s, mem);
    final p = await store.create('t');
    final page = ComicPage(originalFile: 'pages/a/original.png', width: 1000, height: 1400);
    File(store.abs(p, page.originalFile))..createSync(recursive: true)..writeAsBytesSync(png);
    p.chapters.add(Chapter(name: 'c', pages: [page]));
    final ras = Raster.decodeFile(store.abs(p, page.originalFile));
    final (lum, lw, lh, scale) = ras.luminance();
    page.regions = detectRegions(DetectInput(lum: lum, w: lw, h: lh, scale: scale, origW: 1000, origH: 1400, lines: lines, rightToLeft: false)).map(TextRegion.fromJson).toList();
    refineBalloons(ras, page.regions);
    for (final r in page.regions) { r.translation = 'مرحبا'; }
    final darkBefore = darkIn(ras, page.regions.firstWhere((r) => r.type == RegionType.speech).textRect);
    await proc.autoClean(p, page);
    for (final r in page.regions) {
      expect(r.cleanStatus, CleanStatus.ok, reason: '${r.sourceText}: ${r.cleanKind} ${r.cleanIssues}');
    }
    final cleaned = Raster.decodeFile(proc.displayPath(p, page));
    final speech = page.regions.firstWhere((r) => r.type == RegionType.speech);
    expect(darkBefore, greaterThan(1000));
    expect(darkIn(cleaned, speech.textRect.deflate(2)), lessThan(darkBefore * 0.02), reason: 'text left in the balloon');
    final issues = await PageDoctor(proc).inspect(p, page);
    expect(issues.where((i) => i.kind == IssueKind.textRemnant || i.kind == IssueKind.notCleaned), isEmpty,
        reason: issues.map((i) => '${i.kind.name} ${i.area}').join(', '));
    tmp.deleteSync(recursive: true);
  });
  }
}

int darkIn(Raster r, Rect a) {
  int n = 0;
  for (int y = a.top.floor(); y < a.bottom; y++) {
    for (int x = a.left.floor(); x < a.right; x++) {
      if (r.lumAt(x, y) < 100) n++;
    }
  }
  return n;
}
