import 'dart:io';
import 'dart:isolate';

import '../engine/cleaner.dart';
import '../models/models.dart';
import 'ocr_service.dart';
import 'project_store.dart';
import 'settings.dart';
import 'translation_service.dart';

/// Page-level operations shared by the editor and the batch pipeline.
class PageProcessor {
  final ProjectStore store;
  final AppSettings settings;
  final TranslationMemory memory;
  MlKitOcrEngine? _ocr;

  PageProcessor(this.store, this.settings, this.memory);

  MlKitOcrEngine get ocr => _ocr ??= MlKitOcrEngine();

  String originalPath(Project p, ComicPage page) => store.abs(p, page.originalFile);

  /// Image currently shown for the page: latest cleaned version or original.
  String displayPath(Project p, ComicPage page) {
    final c = page.currentCleanFile;
    return c == null ? originalPath(p, page) : store.abs(p, c);
  }

  LetterStyle defaultStyleFor(RegionType t, int? fillColor) {
    final dark = fillColor != null && fillColor == 0xFF000000;
    final s = LetterStyle(fontFamily: settings.defaultFont);
    switch (t) {
      case RegionType.speech:
      case RegionType.caption:
        s.color = dark ? 0xFFFFFFFF : 0xFF000000;
      case RegionType.sfx:
        s
          ..fontFamily = 'Lalezar'
          ..color = 0xFFFFFFFF
          ..strokeColor = 0xFF000000
          ..strokeWidth = 3
          ..bold = false;
      case RegionType.other:
        s
          ..color = 0xFF000000
          ..strokeColor = 0xFFFFFFFF
          ..strokeWidth = 2;
    }
    return s;
  }

  // ---- 1-3: analyze (OCR + balloon detection) ----------------------------

  Future<void> analyze(Project p, ComicPage page) async {
    final regions = await PageAnalyzer(ocr).analyze(originalPath(p, page),
        page.width, page.height, settings.readingOrder == ReadingOrder.rightToLeft);
    for (final r in regions) {
      r.style = defaultStyleFor(r.type, r.fillColor);
      if (r.type == RegionType.sfx && settings.translateSfx) {
        r.translate = true;
        r.clean = true;
      }
    }
    page.regions = regions;
    page.stage = PageStage.detected;
    page.error = null;
    store.touch(p);
  }

  /// Re-reads the English text inside a region (after manual edits).
  Future<String> ocrRegion(Project p, ComicPage page, TextRegion r) async {
    return ocr.recognizeCrop(originalPath(p, page), r.textRect);
  }

  // ---- 4: translate -------------------------------------------------------

  Future<void> translate(Project p, ComicPage page,
      {bool force = false,
      List<String> previousLines = const [],
      TranslationProvider? provider,
      Set<String>? onlyIds}) async {
    final targets = page.regions.where((r) {
      if (!r.translate || r.sourceText.trim().isEmpty) return false;
      if (onlyIds != null) return onlyIds.contains(r.id);
      return force || r.translation.trim().isEmpty;
    }).toList();
    final todo = <TranslationItem>[];
    for (final r in targets) {
      final hit = force ? null : memory.lookup(r.sourceText);
      if (hit != null) {
        r.translation = hit;
        continue;
      }
      final src = settings.sentenceCaseSource ? toSentenceCase(r.sourceText) : r.sourceText;
      todo.add(TranslationItem(r.id, src, r.type.name));
    }
    if (todo.isNotEmpty) {
      final own = provider == null;
      final prov = provider ?? buildProvider(settings);
      try {
        final allText = todo.map((e) => e.text).join(' ');
        final ctx = TranslationContext(memory.termsIn(allText), previousLines, settings);
        final res = await prov.translate(todo, ctx);
        for (final r in targets) {
          final o = res[r.id];
          if (o == null) continue;
          r.translation = postProcessArabic(o.translation, settings);
          r.alternatives = o.alternatives.map((a) => postProcessArabic(a, settings)).toList();
        }
      } finally {
        if (own) await prov.dispose();
      }
    }
    if (page.stage.index < PageStage.translated.index) page.stage = PageStage.translated;
    page.error = null;
    store.touch(p);
  }

  /// Last translated lines of a page (context for the next page).
  List<String> contextLines(ComicPage page, {int max = 6}) {
    final lines = page.regions
        .where((r) => r.translate && r.sourceText.isNotEmpty)
        .map((r) => r.sourceText)
        .toList();
    return lines.length <= max ? lines : lines.sublist(lines.length - max);
  }

  // ---- 5: clean -----------------------------------------------------------

  String _newVersionPath(ComicPage page) =>
      'pages/${page.id}/clean_${DateTime.now().microsecondsSinceEpoch}.png';

  void _pushVersion(ComicPage page, String rel) {
    if (page.cleanIndex < page.cleanVersions.length - 1) {
      page.cleanVersions = page.cleanVersions.sublist(0, page.cleanIndex + 1);
    }
    page.cleanVersions.add(rel);
    page.cleanIndex = page.cleanVersions.length - 1;
  }

  /// Removes the English text of all regions marked "clean". Always starts
  /// from the untouched original, which is never overwritten.
  Future<CleanReport> autoClean(Project p, ComicPage page) async {
    final targets = page.regions
        .where((r) => r.clean)
        .map((r) => CleanTarget(r.textRect, r.bubbleRect, r.fillColor != null))
        .toList();
    final rel = _newVersionPath(page);
    final out = store.abs(p, rel);
    final base = originalPath(p, page);
    await File(out).parent.create(recursive: true);
    final report = await Isolate.run(() => runAutoClean(AutoCleanArgs(base, out, targets)));
    _pushVersion(page, rel);
    if (page.stage.index < PageStage.cleaned.index) page.stage = PageStage.cleaned;
    store.touch(p);
    return report;
  }

  /// Applies manual erase / paint / restore strokes as a new version.
  Future<void> applyStrokes(Project p, ComicPage page, List<BrushStroke> strokes) async {
    final rel = _newVersionPath(page);
    final out = store.abs(p, rel);
    final base = displayPath(p, page);
    final orig = originalPath(p, page);
    await File(out).parent.create(recursive: true);
    await Isolate.run(() => runStrokes(StrokeArgs(base, orig, out, strokes)));
    _pushVersion(page, rel);
    store.touch(p);
  }

  // ---- 6: letter ----------------------------------------------------------

  void markLettered(Project p, ComicPage page) {
    page.stage = PageStage.lettered;
    store.touch(p);
  }

  /// After leaving the editor: keep only the current cleaned image to save
  /// storage (undo history is per editing session).
  Future<void> compact(Project p, ComicPage page) async {
    final cur = page.currentCleanFile;
    page.cleanVersions = cur == null ? [] : [cur];
    page.cleanIndex = cur == null ? -1 : 0;
    await store.saveNow(p);
    await store.collectGarbage(p);
  }

  Future<void> dispose() async {
    await _ocr?.dispose();
    _ocr = null;
  }
}
