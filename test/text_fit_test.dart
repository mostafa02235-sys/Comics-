// Arabic text fitting with the real fonts: every inked pixel of the
// rendered lettering must lie inside the balloon's real interior.
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:comics_studio/engine/bubble_fill.dart';
import 'package:comics_studio/engine/lettering.dart';
import 'package:comics_studio/models/models.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'removal_benchmark_test.dart' show loadFixture;

Future<void> loadFonts() async {
  for (final (family, files) in [
    ('Tajawal', ['Tajawal-Regular.ttf', 'Tajawal-Bold.ttf']),
    ('Cairo', ['Cairo-Regular.ttf', 'Cairo-Bold.ttf']),
  ]) {
    final l = FontLoader(family);
    for (final f in files) {
      final file = File('assets/fonts/$f');
      if (!file.existsSync()) continue;
      final b = file.readAsBytesSync();
      l.addFont(Future.value(ByteData.view(Uint8List.fromList(b).buffer)));
    }
    await l.load();
  }
}

const short = 'انتظر!';
const medium = 'علينا أن نخرج من المدينة قبل أن يجدونا';
const long = 'علينا أن نخرج من هذه المدينة الكبيرة فوراً وبسرعة قبل أن يجدونا هنا ويعرفوا أين نختبئ الآن';

/// Renders the lettering of [r] and returns pixels with ink outside [inside].
Future<int> inkOutside(WidgetTester tester, TextRegion r, int w, int h, bool Function(int x, int y) inside) async {
  late Uint8List px;
  await tester.runAsync(() async {
    final rec = ui.PictureRecorder();
    paintLettering(Canvas(rec), r);
    final img = await rec.endRecording().toImage(w, h);
    px = (await img.toByteData(format: ui.ImageByteFormat.rawStraightRgba))!.buffer.asUint8List();
  });
  int out = 0;
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      if (px[(y * w + x) * 4 + 3] > 40 && !inside(x, y)) out++;
    }
  }
  return out;
}

void main() {
  setUpAll(loadFonts);

  for (final page in ['white_bubbles', 'small_text', 'large_text', 'multi_bubbles', 'irregular_bubbles', 'colored_bubbles']) {
    testWidgets('Arabic stays inside the real balloon: $page', (tester) async {
      final f = loadFixture(page);
      final balloons = f.regions.where((r) => r.fillColor != null && r.shape.isNotEmpty).toList();
      expect(balloons, isNotEmpty, reason: 'balloon shapes measured');
      for (final r in balloons) {
        final b = findInterior(f.page, r.textRect)!;
        bool inside(int x, int y) {
          final mx = x - b.mask.x0, my = y - b.mask.y0;
          return mx >= 0 && my >= 0 && mx < b.mask.w && my < b.mask.h && b.mask.m[my * b.mask.w + mx] != 0;
        }

        for (final text in [short, medium, long]) {
          r.translation = text;
          r.style.autoFit = true;
          final lay = layoutOf(r);
          if (text != long) expect(lay.fits, isTrue, reason: '$page "$text" should fit');
          if (!lay.fits) continue; // flagged: the editor offers shorter versions
          expect(lay.fontSize, greaterThanOrEqualTo(lay.minReadable - 0.01), reason: 'never tiny');
          final bad = await inkOutside(tester, r, f.page.width, f.page.height, inside);
          expect(bad, 0, reason: '$page "$text": $bad ink pixels outside the balloon');
        }
      }
    });
  }

  testWidgets('short text is big, long text smaller but readable', (tester) async {
    final f = loadFixture('large_text');
    final r = f.regions.firstWhere((r) => r.fillColor != null);
    r.translation = short;
    final a = layoutOf(r);
    r.translation = medium;
    final b = layoutOf(r);
    expect(a.fits && b.fits, isTrue);
    expect(a.fontSize, greaterThanOrEqualTo(b.fontSize));
    expect(b.lines.length, greaterThan(1), reason: 'medium text is organised into several lines');
  });

  testWidgets('balanced lines and no line ending on a particle', (tester) async {
    final f = loadFixture('white_bubbles');
    final r = f.regions.firstWhere((r) => r.fillColor != null);
    r.translation = 'هل تعرف من هو في الحقيقة أم أنك لا تعرف شيئاً عن هذا الرجل';
    final l = layoutOf(r);
    expect(l.fits, isTrue);
    const clingers = {'هل', 'من', 'في', 'أم', 'لا', 'عن'};
    for (final line in l.lines.take(l.lines.length - 1)) {
      expect(clingers.contains(line.split(' ').last), isFalse, reason: 'line "$line" ends on a particle');
    }
    if (l.lines.length > 1) {
      final ws = l.widths;
      final mx = ws.reduce((a, b) => a > b ? a : b), mn = ws.reduce((a, b) => a < b ? a : b);
      expect(mn / mx, greaterThan(0.3), reason: 'lines are balanced: $ws');
    }
  });

  testWidgets('Arabic is shaped and right-to-left', (tester) async {
    final st = TextStyle(fontFamily: 'Tajawal', fontSize: 40);
    double width(String t) {
      final p = TextPainter(text: TextSpan(text: t, style: st), textDirection: TextDirection.rtl)..layout();
      return p.width;
    }

    // Joined letters (initial/medial/final forms) are narrower than the
    // isolated letters.
    expect(width('سلام'), lessThan(width('س') + width('ل') + width('ا') + width('م')));
    final p = TextPainter(text: TextSpan(text: 'سلام عليكم', style: st), textDirection: TextDirection.rtl)..layout();
    final first = p.getBoxesForSelection(const TextSelection(baseOffset: 0, extentOffset: 1)).first;
    final last = p.getBoxesForSelection(const TextSelection(baseOffset: 9, extentOffset: 10)).first;
    expect(first.left, greaterThan(last.left), reason: 'first letter on the right');
  });

  testWidgets('manual size, spacing and box resizing are respected', (tester) async {
    final f = loadFixture('white_bubbles');
    final r = f.regions.firstWhere((r) => r.fillColor != null);
    r.translation = medium;
    final auto = layoutOf(r);
    r.style
      ..autoFit = false
      ..fontSize = auto.fontSize * 1.1
      ..lineHeight = 1.4;
    final big = layoutOf(r);
    expect(big.fontSize, closeTo(auto.fontSize * 1.1, 0.01));
    expect(big.lineSpacing, closeTo(1.4, 0.001));
    // A smaller text box (dragged handles) moves all lines inside it.
    r.style.autoFit = true;
    final box = Rect.fromLTWH(r.layoutRect.left, r.layoutRect.top, r.layoutRect.width, r.layoutRect.height * 0.6);
    r.layoutRect = box;
    final l = layoutOf(r);
    if (l.fits) {
      for (final s in l.spans) {
        expect(s.top, greaterThanOrEqualTo(box.top - 0.5));
        expect(s.bottom, lessThanOrEqualTo(box.bottom + 0.5));
      }
    }
  });

  test('balloon shape, versions and notes survive save / reopen', () {
    final f = loadFixture('irregular_bubbles');
    final r = f.regions.firstWhere((r) => r.shape.isNotEmpty);
    r
      ..translation = medium
      ..alternatives = [long, short]
      ..altNotes = {short: 'التفاصيل'};
    final page = ComicPage(originalFile: 'x.png', width: 10, height: 10, regions: [r]);
    final back = ComicPage.fromJson(page.toJson()).regions.single;
    expect(back.shape.length, TextRegion.shapeRows * 2);
    for (int i = 0; i < back.shape.length; i++) {
      if (r.shape[i].isNaN) {
        expect(back.shape[i].isNaN, isTrue);
      } else {
        expect(back.shape[i], closeTo(r.shape[i], 0.06));
      }
    }
    expect(back.alternatives, [long, short]);
    expect(back.altNotes[short], 'التفاصيل');
  });
}
