import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show Offset;

import 'package:comics_studio/ai/llm_client.dart' show AiException;
import 'package:comics_studio/ai/restoration_provider.dart';
import 'package:comics_studio/engine/ai_region.dart';
import 'package:comics_studio/engine/raster.dart';
import 'package:comics_studio/models/models.dart';
import 'package:comics_studio/services/import_service.dart' show uprightJpeg;
import 'package:comics_studio/services/page_processor.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;

import 'removal_benchmark_test.dart' show loadFixture;

void main() {
  late Directory tmp;
  setUp(() async => tmp = await Directory.systemTemp.createTemp('ai'));
  tearDown(() => tmp.delete(recursive: true));

  test('AI restoration: only a crop + precise mask leaves the device, result pasted on lettering only', () {
    final f = loadFixture('text_over_character');
    final page = '${tmp.path}/page.png', out = '${tmp.path}/out.png';
    File(page).writeAsBytesSync(f.page.encodePng());
    final targets = [for (final r in f.regions) PageProcessor.targetOf(r.copy()..cleanMethod = CleanMethod.restore)];
    final crops = makeAiCrops(AiCropArgs(page, targets, tmp.path));
    expect(crops, hasLength(targets.length));
    for (final c in crops) {
      expect(c.crop.width * c.crop.height, lessThan(f.page.width * f.page.height * 0.6), reason: 'never the whole page');
      expect(c.crop.width % 8, 0);
      final m = Raster.decodeFile(c.maskPath);
      int white = 0;
      for (int i = 0; i < m.px.length; i += 4) {
        if (m.px[i] > 127) white++;
      }
      expect(white / (m.width * m.height), lessThan(0.4), reason: 'mask is the lettering, not the crop');
    }
    // A "perfect model": returns the clean artwork of the crop.
    final results = <String?>[];
    for (final c in crops) {
      final r = f.clean.crop(c.crop.left.toInt(), c.crop.top.toInt(), c.crop.width.toInt(), c.crop.height.toInt());
      final p = '${tmp.path}/${c.id}_res.png';
      File(p).writeAsBytesSync(r.encodePng());
      results.add(p);
    }
    final used = pasteAiResults(AiPasteArgs(page, page, out, targets, crops, results));
    expect(used, isNotEmpty);
    // Model results are shown for approval, never auto-accepted.
    expect(used.every((u) => u.status == CleanStatus.review), isTrue);
    final o = Raster.decodeFile(out);
    // Outside the lettering areas nothing changed.
    int changedOutside = 0;
    for (int y = 0; y < o.height; y++) {
      for (int x = 0; x < o.width; x++) {
        final k = y * o.width + x;
        bool near = false;
        for (final r in f.regions) {
          var a = r.textRect;
          for (final l in r.letterRects) {
            a = a.expandToInclude(l);
          }
          if (a.inflate(4).contains(Offset(x + 0.5, y + 0.5))) near = true;
        }
        if (near) continue;
        if (o.px[k * 4] != f.page.px[k * 4] || o.px[k * 4 + 1] != f.page.px[k * 4 + 1]) changedOutside++;
      }
    }
    expect(changedOutside, 0);
  });

  test('a garbage model result is rejected (region keeps its previous pixels)', () {
    final f = loadFixture('text_over_background');
    final page = '${tmp.path}/page.png', out = '${tmp.path}/out.png';
    File(page).writeAsBytesSync(f.page.encodePng());
    final targets = [for (final r in f.regions) PageProcessor.targetOf(r)];
    final crops = makeAiCrops(AiCropArgs(page, targets, tmp.path));
    final results = <String?>[];
    for (final c in crops) {
      final r = Raster.blank(c.crop.width.toInt(), c.crop.height.toInt());
      for (int i = 0; i < r.px.length; i += 4) {
        r.px[i] = 255;
        r.px[i + 1] = 0;
        r.px[i + 2] = 255; // magenta
        r.px[i + 3] = 255;
      }
      final p = '${tmp.path}/${c.id}_bad.png';
      File(p).writeAsBytesSync(r.encodePng());
      results.add(p);
    }
    final used = pasteAiResults(AiPasteArgs(page, page, out, targets, crops, results));
    expect(used, isEmpty);
    final o = Raster.decodeFile(out);
    for (int i = 0; i < o.px.length; i += 4) {
      expect(o.px[i] == 255 && o.px[i + 1] == 0 && o.px[i + 2] == 255, isFalse);
    }
  });

  test('IOPaint provider: JSON request with base64 image and mask', () async {
    late http.Request seen;
    final client = MockClient((req) async {
      seen = req;
      return http.Response.bytes([1, 2, 3], 200, headers: {'content-type': 'image/png'});
    });
    final p = IoPaintProvider('http://192.168.1.5:8080', httpClient: client);
    final out = await p.erase(Uint8List.fromList([9]), Uint8List.fromList([8]));
    expect(out, [1, 2, 3]);
    expect(seen.url.toString(), 'http://192.168.1.5:8080/api/v1/inpaint');
    final body = jsonDecode(seen.body) as Map;
    expect(base64Decode(body['image'] as String), [9]);
    expect(base64Decode(body['mask'] as String), [8]);
    final bad = IoPaintProvider('http://x:1', httpClient: MockClient((_) async => http.Response('boom', 500)));
    expect(() => bad.erase(Uint8List(1), Uint8List(1)), throwsA(isA<AiException>()));
    expect(() => IoPaintProvider('').erase(Uint8List(1), Uint8List(1)), throwsA(isA<AiException>()));
  });

  test('rotated phone photos are turned upright at import', () {
    final im = img.Image(width: 40, height: 20);
    im.exif.imageIfd.orientation = 6; // rotate 90° clockwise
    final path = '${tmp.path}/photo.jpg';
    File(path).writeAsBytesSync(img.encodeJpg(im));
    final png = uprightJpeg(path);
    expect(png, isNotNull);
    final up = img.decodePng(png!)!;
    expect(up.width, 20);
    expect(up.height, 40);
    final plain = '${tmp.path}/plain.jpg';
    File(plain).writeAsBytesSync(img.encodeJpg(img.Image(width: 40, height: 20)));
    expect(uprightJpeg(plain), isNull);
  });
}
