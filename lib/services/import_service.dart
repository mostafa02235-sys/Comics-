import 'dart:io';
import 'dart:isolate';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';
import 'package:printing/printing.dart';

import '../models/models.dart';
import 'project_store.dart';

const imageExtensions = {'png', 'jpg', 'jpeg', 'webp'};

class ImportResult {
  final int added;
  final List<String> skipped;
  const ImportResult(this.added, this.skipped);
}

typedef ImportProgress = void Function(int done, int total, String label);

/// Natural ("human") sort so page2 comes before page10.
int naturalCompare(String a, String b) {
  final re = RegExp(r'(\d+)|(\D+)');
  final ma = re.allMatches(a.toLowerCase()).toList();
  final mb = re.allMatches(b.toLowerCase()).toList();
  for (int i = 0; i < ma.length && i < mb.length; i++) {
    final x = ma[i].group(0)!, y = mb[i].group(0)!;
    final nx = int.tryParse(x), ny = int.tryParse(y);
    int c;
    if (nx != null && ny != null) {
      c = nx.compareTo(ny);
      if (c == 0) c = x.length.compareTo(y.length);
    } else {
      c = x.compareTo(y);
    }
    if (c != 0) return c;
  }
  return ma.length.compareTo(mb.length);
}

String _ext(String name) {
  final i = name.lastIndexOf('.');
  return i < 0 ? '' : name.substring(i + 1).toLowerCase();
}

Future<(int, int)> imageSize(String path) async {
  final buffer = await ui.ImmutableBuffer.fromFilePath(path);
  try {
    final desc = await ui.ImageDescriptor.encoded(buffer);
    final s = (desc.width, desc.height);
    desc.dispose();
    return s;
  } finally {
    buffer.dispose();
  }
}

class ImportService {
  final ProjectStore store;
  ImportService(this.store);

  /// Opens the system picker for images, ZIP/CBZ archives or PDFs.
  /// Unsupported files are skipped (and reported) after picking, because
  /// Android has no MIME type for some comic formats such as CBZ.
  Future<List<PlatformFile>> pick() => FilePicker.pickFiles(type: FileType.any);

  Future<List<PlatformFile>> pickSingleImage() async {
    final f = await FilePicker.pickFile(type: FileType.image);
    return f == null ? [] : [f];
  }

  /// Copies a picked file into the app sandbox (streamed, no full read).
  Future<File> _stage(PlatformFile f) async {
    final dir = await Directory('${store.root.parent.path}/staging').create(recursive: true);
    final out = File('${dir.path}/${DateTime.now().microsecondsSinceEpoch}_${f.name.replaceAll(RegExp(r'[^\w.\-]'), '_')}');
    final sink = out.openWrite();
    await sink.addStream(f.readAsByteStream());
    await sink.close();
    return out;
  }

  Future<ComicPage> _addImageFile(Project p, File src, String ext) async {
    final page = ComicPage(originalFile: '', width: 0, height: 0);
    final rel = 'pages/${page.id}/original.${ext == 'jpeg' ? 'jpg' : ext}';
    final dest = File(store.abs(p, rel));
    await dest.parent.create(recursive: true);
    await src.copy(dest.path); // bit-exact copy: resolution is preserved
    final (w, h) = await imageSize(dest.path);
    page
      ..originalFile = rel
      ..width = w
      ..height = h;
    return page;
  }

  Future<ImportResult> importFiles(Project p, Chapter ch, List<PlatformFile> files,
      {ImportProgress? onProgress}) async {
    final skipped = <String>[];
    final pages = <ComicPage>[];
    final sorted = [...files]..sort((a, b) => naturalCompare(a.name, b.name));
    int i = 0;
    for (final f in sorted) {
      i++;
      onProgress?.call(i, sorted.length, f.name);
      final ext = _ext(f.name);
      if (!imageExtensions.contains(ext) && !const {'zip', 'cbz', 'pdf'}.contains(ext)) {
        skipped.add(f.name);
        continue;
      }
      File? staged;
      try {
        staged = await _stage(f);
        pages.addAll(await _importStaged(p, staged, f.name, skipped, onProgress));
      } catch (e) {
        skipped.add('${f.name} ($e)');
      } finally {
        try {
          await staged?.delete();
        } catch (_) {}
      }
    }
    ch.pages.addAll(pages);
    store.touch(p);
    await store.saveNow(p);
    return ImportResult(pages.length, skipped);
  }

  /// Imports files that are already on the device (used by tests and by
  /// future share-intent support). Source files are copied, not moved.
  Future<ImportResult> importLocalFiles(Project p, Chapter ch, List<File> files) async {
    final skipped = <String>[];
    final pages = <ComicPage>[];
    final sorted = [...files]..sort((a, b) => naturalCompare(a.path, b.path));
    for (final f in sorted) {
      try {
        pages.addAll(await _importStaged(p, f, f.path.split('/').last, skipped, null));
      } catch (e) {
        skipped.add('${f.path} ($e)');
      }
    }
    ch.pages.addAll(pages);
    store.touch(p);
    await store.saveNow(p);
    return ImportResult(pages.length, skipped);
  }

  Future<List<ComicPage>> _importStaged(Project p, File staged, String name,
      List<String> skipped, ImportProgress? onProgress) async {
    final ext = _ext(name);
    if (imageExtensions.contains(ext)) return [await _addImageFile(p, staged, ext)];
    if (ext == 'zip' || ext == 'cbz') return _importZip(p, staged, skipped, onProgress);
    if (ext == 'pdf') return _importPdf(p, staged, onProgress);
    skipped.add(name);
    return [];
  }

  Future<List<ComicPage>> _importZip(Project p, File zip, List<String> skipped,
      ImportProgress? onProgress) async {
    final tmpDir = Directory('${zip.path}_x');
    final zipPath = zip.path, outDir = tmpDir.path;
    final names = await Isolate.run(() => _extractZip(zipPath, outDir));
    names.sort((a, b) => naturalCompare(a.split('\u0000').first, b.split('\u0000').first));
    final pages = <ComicPage>[];
    int i = 0;
    for (final entry in names) {
      final parts = entry.split('\u0000');
      i++;
      onProgress?.call(i, names.length, parts.first);
      try {
        pages.add(await _addImageFile(p, File(parts[1]), _ext(parts[1])));
      } catch (e) {
        skipped.add(parts.first);
      }
    }
    try {
      await tmpDir.delete(recursive: true);
    } catch (_) {}
    if (pages.isEmpty) skipped.add('${zip.path.split('/').last}: no images found');
    return pages;
  }

  Future<List<ComicPage>> _importPdf(
      Project p, File pdf, ImportProgress? onProgress) async {
    final bytes = await pdf.readAsBytes();
    final pages = <ComicPage>[];
    int i = 0;
    // 200 dpi keeps printed comics sharp without exhausting memory.
    await for (final raster in Printing.raster(bytes, dpi: 200)) {
      i++;
      onProgress?.call(i, 0, 'PDF page $i');
      final png = await raster.toPng();
      final page = ComicPage(originalFile: '', width: raster.width, height: raster.height);
      final rel = 'pages/${page.id}/original.png';
      final dest = File(store.abs(p, rel));
      await dest.parent.create(recursive: true);
      await dest.writeAsBytes(png, flush: true);
      page.originalFile = rel;
      pages.add(page);
    }
    return pages;
  }

  /// Replaces the image of an existing page; detection and edits are reset.
  Future<void> replacePage(Project p, ComicPage page, PlatformFile f) async {
    final ext = _ext(f.name);
    if (!imageExtensions.contains(ext)) {
      throw const FormatException('Choose a PNG, JPG or WEBP image');
    }
    final staged = await _stage(f);
    try {
      final fresh = await _addImageFile(p, staged, ext);
      page
        ..originalFile = fresh.originalFile
        ..width = fresh.width
        ..height = fresh.height
        ..cleanVersions = []
        ..cleanIndex = -1
        ..regions = []
        ..stage = PageStage.imported
        ..error = null;
      store.touch(p);
      await store.saveNow(p);
      await store.collectGarbage(p);
    } finally {
      try {
        await staged.delete();
      } catch (_) {}
    }
  }
}

/// Extracts the images of a ZIP/CBZ into [outDir]; returns "name\0path".
List<String> _extractZip(String zipPath, String outDir) {
  final archive = ZipDecoder().decodeBytes(File(zipPath).readAsBytesSync());
  final out = <String>[];
  Directory(outDir).createSync(recursive: true);
  int n = 0;
  for (final f in archive) {
    if (!f.isFile) continue;
    final name = f.name;
    final base = name.split('/').last;
    if (name.startsWith('__MACOSX') || base.startsWith('.')) continue;
    if (!imageExtensions.contains(_ext(base))) continue;
    final target = '$outDir/${n++}_${base.replaceAll(RegExp(r'[^\w.\-]'), '_')}';
    File(target).writeAsBytesSync(f.content);
    out.add('$name\u0000$target');
  }
  return out;
}
