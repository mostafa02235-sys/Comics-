import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:comics_studio/ai/llm_client.dart' show AiException;
import 'package:comics_studio/ai/restoration_provider.dart';
import 'package:comics_studio/engine/cleaner.dart';
import 'package:comics_studio/engine/raster.dart';
import 'package:comics_studio/engine/restoration.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

typedef Fill = (int, int, int) Function(int x, int y);

/// Background only (the ground truth the restoration should reproduce).
Raster background(int w, int h, Fill f) {
  final r = Raster.blank(w, h);
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      final (cr, cg, cb) = f(x, y);
      final i = (y * w + x) * 4;
      r.px[i] = cr;
      r.px[i + 1] = cg;
      r.px[i + 2] = cb;
      r.px[i + 3] = 255;
    }
  }
  return r;
}

const textBox = Rect.fromLTWH(100, 80, 160, 50);

/// Dark "lettering" bars drawn over the background (like test_page).
Raster withText(Raster bg) {
  final r = bg.clone();
  for (final top in [86, 106]) {
    for (int x = 104; x < 256; x++) {
      if ((x ~/ 7) % 3 == 2) continue;
      for (int y = top; y < top + 18; y++) {
        final i = (y * r.width + x) * 4;
        r.px[i] = 12;
        r.px[i + 1] = 12;
        r.px[i + 2] = 12;
      }
    }
  }
  return r;
}

/// Mean absolute error between two rasters inside [a].
double mae(Raster p, Raster q, Rect a) {
  double s = 0;
  int n = 0;
  for (int y = a.top.floor(); y < a.bottom; y++) {
    for (int x = a.left.floor(); x < a.right; x++) {
      final i = (y * p.width + x) * 4;
      s += ((p.px[i] - q.px[i]).abs() + (p.px[i + 1] - q.px[i + 1]).abs() + (p.px[i + 2] - q.px[i + 2]).abs()) / 3;
      n++;
    }
  }
  return s / n;
}

double lumStd(Raster r, Rect a) {
  double s = 0, s2 = 0;
  int n = 0;
  for (int y = a.top.floor(); y < a.bottom; y++) {
    for (int x = a.left.floor(); x < a.right; x++) {
      final l = r.lumAt(x, y).toDouble();
      s += l;
      s2 += l * l;
      n++;
    }
  }
  return math.sqrt(math.max(0, s2 / n - (s / n) * (s / n)));
}

void main() {
  test('white speech balloon keeps its exact white', () {
    final bg = background(360, 220, (x, y) => (255, 255, 255));
    final page = withText(bg);
    final stats = RestoreStats();
    cleanRegion(page, const CleanTarget(textBox, Rect.fromLTWH(20, 20, 320, 180), true), stats: stats);
    expect(mae(page, bg, textBox), lessThan(0.5));
    expect(stats.flat + stats.gradient, greaterThan(0));
    expect(stats.texture, 0);
    expect(stats.defects, isEmpty);
  });

  test('coloured balloon keeps its colour (no grey patches)', () {
    final bg = background(360, 220, (x, y) => (255, 238, 170));
    final page = withText(bg);
    cleanRegion(page, const CleanTarget(textBox, Rect.fromLTWH(20, 20, 320, 180), true));
    expect(mae(page, bg, textBox), lessThan(1));
  });

  test('smooth gradient background is rebuilt as a gradient, not a flat patch', () {
    final bg = background(360, 220, (x, y) => ((60 + x * 0.5).round(), (90 + y * 0.6).round(), 200));
    final page = withText(bg);
    final stats = RestoreStats();
    cleanRegion(page, const CleanTarget(textBox, Rect.fromLTWH(0, 0, 360, 220), false), stats: stats);
    expect(mae(page, bg, textBox), lessThan(4));
    expect(stats.gradient + stats.texture, greaterThan(0));
  });

  test('textured artwork is reconstructed with texture, not blurred', () {
    // Hatched pattern like screen-tone shading.
    final bg = background(360, 220, (x, y) {
      final v = ((x ~/ 6 + y ~/ 6) % 2 == 0) ? 90 : 150;
      return (v, v, v);
    });
    final page = withText(bg);
    final stats = RestoreStats();
    cleanRegion(page, const CleanTarget(textBox, Rect.fromLTWH(0, 0, 360, 220), false), stats: stats);
    expect(stats.texture, greaterThan(0));
    // No lettering left and the hatching continues through the area.
    int dark = 0;
    for (int y = 82; y < 128; y++) {
      for (int x = 102; x < 258; x++) {
        if (page.lumAt(x, y) < 60) dark++;
      }
    }
    expect(dark, 0);
    expect(lumStd(page, textBox), greaterThan(lumStd(bg, textBox) * 0.6), reason: 'texture kept, not a blur');
    expect(mae(page, bg, textBox), lessThan(22));
  });

  test('a character outline running under the text is continued', () {
    // Light background with a thick dark diagonal line (e.g. a character edge).
    bool onLine(int x, int y) => (y - (x * 0.5 + 20)).abs() < 4;
    final bg = background(320, 220, (x, y) => onLine(x, y) ? (20, 20, 30) : (225, 215, 200));
    final page = bg.clone();
    // Remove a block over the line (as if lettering covered it).
    const hole = Rect.fromLTWH(140, 70, 40, 40);
    final mask = InkMask(140, 70, 40, 40)..m.fillRange(0, 1600, 1);
    for (int y = 70; y < 110; y++) {
      for (int x = 140; x < 180; x++) {
        final i = (y * 320 + x) * 4;
        page.px[i] = 255;
        page.px[i + 1] = 0;
        page.px[i + 2] = 255;
      }
    }
    restoreMasked(page, mask);
    int linePx = 0, linePxDark = 0;
    for (int y = hole.top.toInt(); y < hole.bottom; y++) {
      for (int x = hole.left.toInt(); x < hole.right; x++) {
        if (onLine(x, y) && (y - (x * 0.5 + 20)).abs() < 2) {
          linePx++;
          if (page.lumAt(x, y) < 100) linePxDark++;
        }
      }
    }
    expect(linePx, greaterThan(20));
    expect(linePxDark / linePx, greaterThan(0.7), reason: 'the outline continues through the rebuilt area');
    // No magenta left.
    for (int y = 70; y < 110; y++) {
      for (int x = 140; x < 180; x++) {
        final i = (y * 320 + x) * 4;
        expect(page.px[i + 1] > 0 || page.px[i] < 250, isTrue);
      }
    }
  });

  group('online restoration helpers', () {
    late Directory tmp;
    setUp(() async => tmp = await Directory.systemTemp.createTemp('cs_rest_'));
    tearDown(() async => tmp.delete(recursive: true));

    test('crops are small, at least 64 px, and only the hole is blended back', () {
      final bg = background(800, 600, (x, y) => ((x * 0.3).round(), (y * 0.4).round(), 128));
      final orig = '${tmp.path}/o.png', cur = '${tmp.path}/c.png';
      File(orig).writeAsBytesSync(bg.encodePng());
      File(cur).writeAsBytesSync(bg.encodePng());
      const hole = Rect.fromLTWH(400, 300, 30, 20);
      final crops = makeRestoreCrops(CropArgs(orig, const [hole], tmp.path));
      expect(crops, hasLength(1));
      final c = crops.single;
      expect(c.crop.width, greaterThanOrEqualTo(64));
      expect(c.crop.height, greaterThanOrEqualTo(64));
      expect(c.crop.width * c.crop.height, lessThan(800 * 600 / 4), reason: 'never the whole page');
      final mask = Raster.decodeFile(c.maskPath);
      expect(mask.lumAt((hole.center.dx - c.crop.left).round(), (hole.center.dy - c.crop.top).round()), 255);
      expect(mask.lumAt(1, 1), 0);
      // A fake service result: solid red crop.
      final red = background(c.crop.width.round(), c.crop.height.round(), (x, y) => (255, 0, 0));
      final res = '${tmp.path}/res.png';
      File(res).writeAsBytesSync(red.encodePng());
      expect(pasteRestoredCrops(PasteArgs(cur, crops, [res])), 1);
      final out = Raster.decodeFile(cur);
      final ic = ((310 * 800) + 415) * 4;
      expect(out.px[ic], 255, reason: 'hole replaced');
      final io = ((250 * 800) + 380) * 4; // inside the crop, outside the hole
      expect(out.px[io], bg.px[io], reason: 'everything else untouched');
    });

    test('Stability erase: multipart request with key, clear errors', () async {
      final mock = MockClient((req) async {
        expect(req.url.toString(), StabilityEraseProvider.endpoint.toString());
        expect(req.headers['authorization'], 'Bearer sk-x');
        expect(req.headers['accept'], 'image/*');
        final body = String.fromCharCodes(req.bodyBytes.take(4000));
        expect(body, contains('name="image"'));
        expect(body, contains('name="mask"'));
        return http.Response.bytes(Uint8List.fromList([1, 2, 3]), 200);
      });
      final p = StabilityEraseProvider('sk-x', httpClient: mock);
      expect(await p.erase(Uint8List(4), Uint8List(4)), [1, 2, 3]);

      final broke = StabilityEraseProvider('sk-x',
          httpClient: MockClient((_) async => http.Response('{"errors":["insufficient credits"]}', 402)));
      await expectLater(broke.erase(Uint8List(4), Uint8List(4)),
          throwsA(isA<AiException>().having((e) => e.message, 'message', contains('credits'))));
      expect(() => StabilityEraseProvider('').erase(Uint8List(4), Uint8List(4)), throwsA(isA<AiException>()));
    });
  });
}
