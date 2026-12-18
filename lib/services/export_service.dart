import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/painting.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../engine/covers.dart';
import '../engine/lettering.dart';
import '../engine/raster.dart';
import '../models/models.dart';
import 'page_processor.dart';

enum ExportFormat { png, jpg, pdf, zip }

class ExportOptions {
  final ExportFormat format;
  final int jpgQuality; // 1..100
  final double scale; // 1.0 = original resolution
  final bool zipAsJpg;
  const ExportOptions(
      {this.format = ExportFormat.zip,
      this.jpgQuality = 92,
      this.scale = 1.0,
      this.zipAsJpg = false});
}

typedef ExportProgress = void Function(int done, int total);

class _Overlay {
  final int x, y, w, h;
  final Uint8List rgba;
  const _Overlay(this.x, this.y, this.w, this.h, this.rgba);
}

class _ComposeArgs {
  final String basePath;
  final List<_Overlay> overlays;
  final double scale;
  final bool jpg;
  final int quality;
  final String outPath;
  final List<CoverOp> covers;
  const _ComposeArgs(this.basePath, this.overlays, this.scale, this.jpg,
      this.quality, this.outPath, [this.covers = const []]);
}

void _compose(_ComposeArgs a) {
  var ras = Raster.decodeFile(a.basePath);
  // Order as in the editor: image → white covers → Arabic lettering.
  applyCovers(ras, a.covers);
  for (final o in a.overlays) {
    ras.blendOver(Raster(o.w, o.h, o.rgba), o.x, o.y);
  }
  if ((a.scale - 1.0).abs() > 0.01) {
    ras = ras.resized(math.max(1, (ras.width * a.scale).round()),
        math.max(1, (ras.height * a.scale).round()));
  }
  File(a.outPath).writeAsBytesSync(a.jpg ? ras.encodeJpg(a.quality) : ras.encodePng());
}

/// Renders final pages at full resolution: cleaned image + Arabic lettering.
/// The lettering is drawn with exactly the same code as the editor preview.
class ExportService {
  final PageProcessor processor;
  ExportService(this.processor);

  /// Renders the lettering of [page] into small RGBA patches (one per
  /// region) so huge pages never exceed GPU texture limits.
  Future<List<_Overlay>> _overlays(ComicPage page) async {
    final out = <_Overlay>[];
    for (final r in page.regions) {
      if (!r.translate || r.translation.trim().isEmpty) continue;
      final margin = r.style.strokeWidth * 2 + r.layoutRect.height * 0.25 + 4;
      final area = r.layoutRect
          .inflate(margin)
          .intersect(Rect.fromLTWH(0, 0, page.width.toDouble(), page.height.toDouble()));
      if (area.width < 1 || area.height < 1) continue;
      const maxTile = 4096;
      for (double ty = area.top; ty < area.bottom; ty += maxTile) {
        for (double tx = area.left; tx < area.right; tx += maxTile) {
          final x = tx.floor(), y = ty.floor();
          final w = math.min(maxTile, (area.right - tx).ceil());
          final h = math.min(maxTile, (area.bottom - ty).ceil());
          final rec = ui.PictureRecorder();
          final canvas = Canvas(rec);
          canvas.translate(-x.toDouble(), -y.toDouble());
          paintLettering(canvas, r);
          final pic = rec.endRecording();
          final image = await pic.toImage(w, h);
          final bd = await image.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
          image.dispose();
          pic.dispose();
          if (bd != null) out.add(_Overlay(x, y, w, h, bd.buffer.asUint8List()));
        }
      }
    }
    return out;
  }

  Future<File> renderPage(Project p, ComicPage page, String outPath,
      {bool jpg = false, int quality = 92, double scale = 1.0}) async {
    final overlays = await _overlays(page);
    final base = processor.displayPath(p, page);
    await Isolate.run(() =>
        _compose(_ComposeArgs(base, overlays, scale, jpg, quality, outPath, [for (final c in page.covers) c.copy()])));
    return File(outPath);
  }

  Future<Directory> _tmpDir() async {
    final t = await getTemporaryDirectory();
    final d = Directory('${t.path}/export_${DateTime.now().millisecondsSinceEpoch}');
    return d.create(recursive: true);
  }

  static String safeName(String s) {
    final n = s.replaceAll(RegExp(r'[^\p{L}\p{N} _.\-]', unicode: true), '').trim();
    return n.isEmpty ? 'comic' : n;
  }

  /// Exports [pages] and opens the system "save as" dialog.
  /// Returns the saved location, or null if the user cancelled.
  Future<String?> export(Project p, List<ComicPage> pages, ExportOptions o,
      {required String baseName, ExportProgress? onProgress}) async {
    final dir = await _tmpDir();
    try {
      final f = await buildExport(p, pages, o,
          baseName: baseName, workDir: dir, onProgress: onProgress);
      final name = fileNameOf(f.path);
      final mime = name.endsWith('.pdf')
          ? 'application/pdf'
          : name.endsWith('.zip')
              ? 'application/zip'
              : name.endsWith('.png')
                  ? 'image/png'
                  : 'image/jpeg';
      return await _save(f, name, mime);
    } finally {
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    }
  }

  /// Renders the pages and packs them into the requested format inside
  /// [workDir]; returns the final file (PNG/JPG for one page, ZIP or PDF).
  Future<File> buildExport(Project p, List<ComicPage> pages, ExportOptions o,
      {required String baseName,
      required Directory workDir,
      ExportProgress? onProgress}) async {
    final jpgPages = o.format == ExportFormat.jpg ||
        (o.format == ExportFormat.zip && o.zipAsJpg) ||
        o.format == ExportFormat.pdf;
    final ext = jpgPages ? 'jpg' : 'png';
    final pagesDir = await Directory('${workDir.path}/pages').create(recursive: true);
    final files = <File>[];
    final digits = math.max(3, pages.length.toString().length);
    for (int i = 0; i < pages.length; i++) {
      onProgress?.call(i, pages.length);
      final name = '${(i + 1).toString().padLeft(digits, '0')}.$ext';
      files.add(await renderPage(p, pages[i], '${pagesDir.path}/$name',
          jpg: jpgPages, quality: o.jpgQuality, scale: o.scale));
    }
    onProgress?.call(pages.length, pages.length);
    final name = safeName(baseName);
    switch (o.format) {
      case ExportFormat.png:
      case ExportFormat.jpg:
        if (files.length == 1) {
          return files.first.rename('${workDir.path}/$name.$ext');
        }
        return _zip(files, '${workDir.path}/$name.zip');
      case ExportFormat.zip:
        return _zip(files, '${workDir.path}/$name.zip');
      case ExportFormat.pdf:
        return _pdf(files, pages, o.scale, '${workDir.path}/$name.pdf');
    }
  }

  Future<File> _zip(List<File> files, String out) async {
    final paths = files.map((f) => f.path).toList();
    await Isolate.run(() {
      final archive = Archive();
      for (final path in paths) {
        final bytes = File(path).readAsBytesSync();
        // Images are already compressed: store them without deflate.
        archive.add(ArchiveFile.noCompress(fileNameOf(path), bytes.length, bytes));
      }
      File(out).writeAsBytesSync(ZipEncoder().encodeBytes(archive));
    });
    return File(out);
  }

  Future<File> _pdf(List<File> files, List<ComicPage> pages, double scale, String out) async {
    final doc = pw.Document(title: 'COMICS STUDIO export', creator: 'COMICS STUDIO');
    for (int i = 0; i < files.length; i++) {
      final img = pw.MemoryImage(await files[i].readAsBytes());
      // 1 image pixel = 1 PDF point keeps the full resolution available.
      final w = pages[i].width * scale, h = pages[i].height * scale;
      doc.addPage(pw.Page(
        pageFormat: PdfPageFormat(w, h, marginAll: 0),
        margin: pw.EdgeInsets.zero,
        build: (_) => pw.SizedBox.expand(child: pw.Image(img, fit: pw.BoxFit.fill)),
      ));
    }
    final f = File(out);
    await f.writeAsBytes(await doc.save());
    return f;
  }

  Future<String?> _save(File f, String name, String mime) async {
    final Uri? uri;
    if (FilePicker.supportsSaveFileFromStream) {
      uri = await FilePicker.saveFileFromStream(
          fileName: name,
          mimeType: mime,
          data: f.openRead().map((c) => c is Uint8List ? c : Uint8List.fromList(c)));
    } else {
      uri = await FilePicker.saveFile(
          fileName: name, mimeType: mime, bytes: await f.readAsBytes());
    }
    if (uri == null) return null;
    // Windows / desktop: show a normal path ("C:\\Users\\…\\page.png").
    if (uri.scheme == 'file') {
      try {
        return uri.toFilePath();
      } catch (_) {}
    }
    return uri.toString();
  }
}
