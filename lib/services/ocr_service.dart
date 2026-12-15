import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:ui' show Rect;

import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:path_provider/path_provider.dart';

import '../engine/bubble_fill.dart' show refineBalloons;
import '../engine/detector.dart';
import '../engine/raster.dart';
import '../models/models.dart';

/// Pluggable OCR engine interface so other OCR providers can be added.
abstract class OcrEngine {
  String get name;
  bool get worksOffline;
  Future<List<OcrLine>> recognizeFile(String path, int width, int height);
  Future<void> dispose();
}

/// Google ML Kit on-device Latin text recognition (fully offline; the model
/// is bundled inside the APK).
class MlKitOcrEngine implements OcrEngine {
  final TextRecognizer _rec = TextRecognizer(script: TextRecognitionScript.latin);

  @override
  String get name => 'ML Kit (on-device)';
  @override
  bool get worksOffline => true;

  /// Tall pages (webtoons) are split into overlapping tiles, otherwise the
  /// recognizer downsamples them so much that lettering becomes unreadable.
  @override
  Future<List<OcrLine>> recognizeFile(String path, int width, int height) async {
    final tileH = math.max(1200, (width * 1.6).round());
    if (height <= tileH * 1.3) {
      return _recognize(path, 0, 1.0);
    }
    final tmp = await getTemporaryDirectory();
    final tmpPath = tmp.path;
    final tiles = await Isolate.run(
        () => _makeTiles(path, tmpPath, tileH, (tileH * 0.15).round()));
    final out = <OcrLine>[];
    try {
      for (final t in tiles) {
        final lines = await _recognize(t.$1, t.$2, 1.0);
        for (final l in lines) {
          // Drop duplicates from the overlapping band.
          final dup = out.any((o) => _iou(o.box, l.box) > 0.5);
          if (!dup) out.add(l);
        }
      }
    } finally {
      for (final t in tiles) {
        try {
          File(t.$1).deleteSync();
        } catch (_) {}
      }
    }
    return out;
  }

  /// OCR of a cropped area (used when the user draws a region manually).
  Future<String> recognizeCrop(String path, Rect area) async {
    final tmp = await getTemporaryDirectory();
    final out = '${tmp.path}/crop_${newId()}.png';
    await Isolate.run(() => _cropToFile(path, area.left, area.top, area.width, area.height, out));
    try {
      final lines = await _recognize(out, 0, 1.0);
      return joinLines(lines);
    } finally {
      try {
        File(out).deleteSync();
      } catch (_) {}
    }
  }

  Future<List<OcrLine>> _recognize(String path, int yOffset, double s) async {
    final res = await _rec.processImage(InputImage.fromFilePath(path));
    final out = <OcrLine>[];
    for (final b in res.blocks) {
      for (final l in b.lines) {
        final r = l.boundingBox;
        Rect map(Rect b) => Rect.fromLTRB(b.left / s, b.top / s + yOffset, b.right / s, b.bottom / s + yOffset);
        // Letter boxes (Android gives symbols; otherwise word boxes).
        final chars = <Rect>[
          for (final e in l.elements)
            if (e.symbols.isNotEmpty)
              for (final sym in e.symbols) map(sym.boundingBox)
            else
              map(e.boundingBox),
        ];
        out.add(OcrLine(map(r), l.text, chars));
      }
    }
    return out;
  }

  @override
  Future<void> dispose() => _rec.close();
}

double _iou(Rect a, Rect b) {
  final i = a.intersect(b);
  if (i.width <= 0 || i.height <= 0) return 0;
  final ia = i.width * i.height;
  return ia / (a.width * a.height + b.width * b.height - ia);
}

List<(String, int)> _makeTiles(String path, String dir, int tileH, int overlap) {
  final ras = Raster.decodeFile(path);
  final out = <(String, int)>[];
  int y = 0;
  int n = 0;
  while (y < ras.height) {
    final h = math.min(tileH, ras.height - y);
    final c = ras.crop(0, y, ras.width, h);
    final p = '$dir/tile_${DateTime.now().microsecondsSinceEpoch}_$n.png';
    File(p).writeAsBytesSync(c.encodePng());
    out.add((p, y));
    n++;
    if (y + h >= ras.height) break;
    y += tileH - overlap;
  }
  return out;
}

/// Runs OCR + balloon detection for one page.
class PageAnalyzer {
  final MlKitOcrEngine ocr;
  PageAnalyzer(this.ocr);

  Future<List<TextRegion>> analyze(
      String imagePath, int width, int height, bool rtl) async {
    final lines = await ocr.recognizeFile(imagePath, width, height);
    if (lines.isEmpty) return [];
    final lineJson = lines.map((l) => l.toJson()).toList();
    final result = await Isolate.run(() => _detect(imagePath, lineJson, rtl));
    return result.map(TextRegion.fromJson).toList();
  }
}

List<Map<String, dynamic>> _detect(
    String imagePath, List<Map<String, dynamic>> lineJson, bool rtl) {
  final ras = Raster.decodeFile(imagePath);
  final (lum, w, h, scale) = ras.luminance();
  final found = detectRegions(DetectInput(
    lum: lum,
    w: w,
    h: h,
    scale: scale,
    origW: ras.width,
    origH: ras.height,
    lines: lineJson.map(OcrLine.fromJson).toList(),
    rightToLeft: rtl,
  ));
  final regions = found.map(TextRegion.fromJson).toList();
  refineBalloons(ras, regions);
  return regions.map((r) => r.toJson()).toList();
}

void _cropToFile(String path, double l, double t, double w, double h, String out) {
  final ras = Raster.decodeFile(path);
  var c = ras.crop(l.floor(), t.floor(), w.ceil(), h.ceil());
  // Small crops are upscaled; the recognizer likes letters ~30px tall.
  if (c.height < 300) {
    final f = (300 / c.height).clamp(1.0, 4.0);
    c = c.resized((c.width * f).round(), (c.height * f).round());
  }
  File(out).writeAsBytesSync(c.encodePng());
}
