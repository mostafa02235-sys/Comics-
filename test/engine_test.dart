import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:comics_studio/engine/cleaner.dart';
import 'package:comics_studio/engine/detector.dart';
import 'package:comics_studio/engine/lettering.dart';
import 'package:comics_studio/engine/raster.dart';
import 'package:comics_studio/models/models.dart';
import 'package:comics_studio/services/import_service.dart';
import 'package:comics_studio/services/translation_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// White page with a black-outlined white ellipse balloon (on grey art)
/// containing two dark "text lines".
Raster syntheticPage() {
  const w = 600, h = 400;
  final r = Raster.blank(w, h);
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      final i = (y * w + x) * 4;
      // Grey hatched "artwork" background.
      final v = ((x ~/ 6 + y ~/ 6) % 2 == 0) ? 90 : 140;
      r.px[i] = v;
      r.px[i + 1] = v;
      r.px[i + 2] = v;
      r.px[i + 3] = 255;
      // Balloon: ellipse centred (300,200), radii 200 x 120, 4px black border.
      final dx = (x - 300) / 200.0, dy = (y - 200) / 120.0;
      final d = math.sqrt(dx * dx + dy * dy);
      if (d <= 1.0) {
        final border = d > 0.97;
        final c = border ? 0 : 255;
        r.px[i] = c;
        r.px[i + 1] = c;
        r.px[i + 2] = c;
      }
    }
  }
  // Two "lines of lettering": dark bars with gaps (letters).
  for (final top in [170, 205]) {
    for (int x = 220; x < 380; x++) {
      if ((x ~/ 7) % 3 == 2) continue; // gaps between letters
      for (int y = top; y < top + 22; y++) {
        final i = (y * w + x) * 4;
        r.px[i] = 10;
        r.px[i + 1] = 10;
        r.px[i + 2] = 10;
      }
    }
  }
  return r;
}

void main() {
  group('text helpers', () {
    test('joinLines repairs hyphenation and orders lines', () {
      final lines = [
        const OcrLine(Rect.fromLTWH(10, 40, 100, 20), 'LIEVE IT!'),
        const OcrLine(Rect.fromLTWH(10, 10, 100, 20), "I CAN'T BE-"),
      ];
      expect(joinLines(lines), "I CAN'T BELIEVE IT!");
    });

    test('groupLines merges stacked lines and separates far blocks', () {
      final groups = groupLines(const [
        OcrLine(Rect.fromLTWH(100, 100, 120, 20), 'HELLO'),
        OcrLine(Rect.fromLTWH(105, 124, 110, 20), 'THERE'),
        OcrLine(Rect.fromLTWH(500, 400, 80, 20), 'FAR AWAY'),
      ]);
      expect(groups.length, 2);
    });

    test('sound effects are recognised', () {
      expect(looksLikeSfx('KRAKOOOM!'), isTrue);
      expect(looksLikeSfx('BOOM!'), isTrue);
      expect(looksLikeSfx('Where are you going?'), isFalse);
    });

    test('sentence case for all-caps lettering', () {
      expect(toSentenceCase("I DON'T KNOW. WHERE IS HE?"), "I don't know. Where is he?");
      expect(toSentenceCase('Normal text stays'), 'Normal text stays');
    });

    test('natural sort of page file names', () {
      final names = ['page10.png', 'page2.png', 'page1.png'];
      names.sort(naturalCompare);
      expect(names, ['page1.png', 'page2.png', 'page10.png']);
    });

    test('LLM JSON parsing tolerates code fences', () {
      final out = parseLlmJson('''```json
{"items":[{"id":"a","translation":"مرحباً!","alternatives":["أهلاً!"]}]}
```''');
      expect(out['a']!.translation, 'مرحباً!');
      expect(out['a']!.alternatives, ['أهلاً!']);
    });
  });

  group('detection', () {
    test('finds the balloon around the text', () {
      final page = syntheticPage();
      final (lum, w, h, scale) = page.luminance();
      final res = detectRegions(DetectInput(
        lum: lum,
        w: w,
        h: h,
        scale: scale,
        origW: page.width,
        origH: page.height,
        lines: const [
          OcrLine(Rect.fromLTWH(220, 170, 160, 22), 'WHERE DID'),
          OcrLine(Rect.fromLTWH(220, 205, 160, 22), 'HE GO?'),
        ],
        rightToLeft: false,
      ));
      expect(res.length, 1);
      final r = TextRegion.fromJson(res.first);
      expect(r.type, RegionType.speech);
      expect(r.sourceText, 'WHERE DID HE GO?');
      // Balloon interior is roughly 388 x 232 around (300,200).
      expect(r.bubbleRect.width, inInclusiveRange(330, 400));
      expect(r.bubbleRect.height, inInclusiveRange(190, 240));
      expect(r.bubbleRect.contains(r.textRect.center), isTrue);
      expect(r.layoutRect.width, greaterThan(150));
    });

    test('reading order: rows top to bottom, left to right / manga RTL', () {
      TextRegion at(double x, double y) =>
          TextRegion(bubbleRect: Rect.fromLTWH(x, y, 50, 30), textRect: Rect.fromLTWH(x, y, 50, 30));
      final a = at(300, 10), b = at(10, 12), c = at(10, 200);
      expect(sortReadingOrder([a, b, c], false), [b, a, c]);
      expect(sortReadingOrder([a, b, c], true), [a, b, c]);
    });
  });

  group('cleaning', () {
    test('auto clean removes lettering but keeps the balloon border', () {
      final page = syntheticPage();
      final dirty = page.clone();
      cleanRegion(
          page,
          const CleanTarget(
              Rect.fromLTWH(216, 166, 168, 65), Rect.fromLTWH(102, 82, 396, 236), true));
      int dark = 0;
      for (int y = 170; y < 227; y++) {
        for (int x = 220; x < 380; x++) {
          if (page.lumAt(x, y) < 128) dark++;
        }
      }
      expect(dark, 0, reason: 'all letters should be gone');
      // The balloon border (left edge at x≈100..106, y=200) is untouched.
      expect(page.lumAt(101, 200), dirty.lumAt(101, 200));
      // Outside artwork untouched.
      expect(page.lumAt(20, 20), dirty.lumAt(20, 20));
    });

    test('restore brush brings back original pixels', () {
      final orig = syntheticPage();
      final work = orig.clone();
      for (int i = 0; i < work.px.length; i += 4) {
        work.px[i] = 255;
        work.px[i + 1] = 255;
        work.px[i + 2] = 255;
      }
      applyStroke(work, orig,
          const BrushStroke([Offset(300, 180), Offset(320, 180)], 10, BrushMode.restore, 0));
      expect(work.lumAt(300, 180), orig.lumAt(300, 180));
      expect(work.lumAt(20, 20), 255);
    });

    test('heal brush fills from surroundings', () {
      final r = Raster(20, 20, Uint8List(20 * 20 * 4));
      for (int i = 0; i < r.px.length; i += 4) {
        r.px[i] = 200;
        r.px[i + 1] = 100;
        r.px[i + 2] = 50;
        r.px[i + 3] = 255;
      }
      final i = (10 * 20 + 10) * 4;
      r.px[i] = 0;
      r.px[i + 1] = 0;
      r.px[i + 2] = 0;
      applyStroke(r, null, const BrushStroke([Offset(10.5, 10.5)], 2, BrushMode.heal, 0));
      expect(r.px[i], closeTo(200, 2));
      expect(r.px[i + 1], closeTo(100, 2));
    });

    test('PNG round trip keeps size', () {
      final p = syntheticPage();
      final back = Raster.decode(p.encodePng());
      expect(back.width, p.width);
      expect(back.height, p.height);
      expect(back.lumAt(300, 100), p.lumAt(300, 100));
    });
  });

  group('models', () {
    test('project JSON round trip', () {
      final p = Project(name: 'Test');
      final ch = Chapter(name: 'Ch 1');
      final page = ComicPage(originalFile: 'pages/x/original.png', width: 100, height: 200);
      page.regions.add(TextRegion(
        bubbleRect: const Rect.fromLTWH(1, 2, 30, 40),
        textRect: const Rect.fromLTWH(5, 6, 10, 10),
        sourceText: 'HI',
        translation: 'مرحباً',
        style: LetterStyle(fontFamily: 'Cairo', bold: false, color: 0xFF112233),
      ));
      page.stage = PageStage.translated;
      ch.pages.add(page);
      p.chapters.add(ch);
      final back = Project.fromJson(p.toJson());
      final r = back.chapters.first.pages.first.regions.first;
      expect(back.name, 'Test');
      expect(r.translation, 'مرحباً');
      expect(r.style.fontFamily, 'Cairo');
      expect(r.style.color, 0xFF112233);
      expect(back.chapters.first.pages.first.stage, PageStage.translated);
    });
  });

  group('lettering', () {
    testWidgets('auto-fit keeps Arabic text inside its box', (tester) async {
      final style = LetterStyle(fontFamily: 'Tajawal');
      const box = Size(200, 120);
      final size = fitFontSize('مرحباً يا صديقي! أين كنت طوال هذا الوقت؟', style, box);
      expect(size, greaterThan(4));
      expect(size, lessThanOrEqualTo(120));
    });
  });
}
