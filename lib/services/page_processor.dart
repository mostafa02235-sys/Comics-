import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show Offset, Rect;

import '../ai/llm_client.dart' show AiException;
import '../ai/project_memory.dart';
import '../ai/restoration_provider.dart';
import '../ai/translation_qa.dart';
import '../engine/cleaner.dart';
import '../engine/inspector.dart';
import '../engine/raster.dart';
import '../engine/ai_region.dart';
import '../engine/bubble_fill.dart' show measureShape;
import '../engine/smart_clean.dart';
import '../engine/lettering.dart' as lettering;
import '../models/models.dart';
import 'ocr_service.dart';
import 'page_doctor.dart';
import 'project_store.dart';
import 'settings.dart';
import 'translation_service.dart';

/// Page-level operations shared by the editor and the batch pipeline.
///
/// Image edits never touch the imported original: every operation reads the
/// current image and writes a NEW version file, so undo, "restore original"
/// and before/after comparisons are always possible.
class PageProcessor {
  final ProjectStore store;
  final AppSettings settings;
  final TranslationMemory memory;
  late final ProjectMemoryStore projectMemories =
      ProjectMemoryStore((id) => '${store.projectDir(id).path}/memory.json');
  MlKitOcrEngine? _ocr;

  PageProcessor(this.store, this.settings, this.memory);

  MlKitOcrEngine get ocr => _ocr ??= MlKitOcrEngine();

  String originalPath(Project p, ComicPage page) => store.abs(p, page.originalFile);

  /// Image currently shown for the page: latest cleaned version or original.
  String displayPath(Project p, ComicPage page) {
    final c = page.currentCleanFile;
    return c == null ? originalPath(p, page) : store.abs(p, c);
  }

  Future<ProjectMemory> memoryOf(Project p) => projectMemories.of(p.id);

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
        // Plain transparent lettering; an outline can be added by hand.
        s.color = 0xFF000000;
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

  /// Approximate size (image px) of the English lettering of [r].
  static double sourceFontPx(TextRegion r) => lettering.sourceFontPx(r);

  static int capacityOf(TextRegion r) =>
      balloonCapacity(r.layoutRect.width, r.layoutRect.height, sourceFontPx(r));

  static String positionOf(TextRegion r, ComicPage page) {
    final c = r.bubbleRect.center;
    final v = c.dy < page.height / 3
        ? 'top'
        : c.dy > page.height * 2 / 3
            ? 'bottom'
            : 'middle';
    final h = c.dx < page.width / 3
        ? 'left'
        : c.dx > page.width * 2 / 3
            ? 'right'
            : 'center';
    return '$v $h';
  }

  TranslationItem _item(TextRegion r, ComicPage page, {String draft = ''}) => TranslationItem(
        r.id,
        settings.sentenceCaseSource ? toSentenceCase(r.sourceText) : r.sourceText,
        r.type.name,
        maxChars: capacityOf(r),
        position: positionOf(r, page),
        draft: draft,
      );

  /// Dialogue of the pages before [page] (up to [maxLines] lines), with the
  /// Arabic chosen for it — gives the translator the conversation so far.
  List<ContextLine> historyFor(Project p, ComicPage page, {int maxLines = 24}) {
    final pages = <ComicPage>[for (final c in p.chapters) ...c.pages];
    final idx = pages.indexWhere((x) => x.id == page.id);
    if (idx <= 0) return const [];
    final out = <ContextLine>[];
    for (int i = idx - 1; i >= 0 && out.length < maxLines; i--) {
      final lines = pages[i]
          .regions
          .where((r) => r.translate && r.sourceText.trim().isNotEmpty)
          .map((r) => ContextLine(r.sourceText, r.translation, r.speaker))
          .toList();
      out.insertAll(0, lines.reversed.take(maxLines - out.length).toList().reversed);
      if (idx - i >= 4) break;
    }
    return out;
  }

  Future<TranslationContext> _context(Project p, ComicPage page, String allText,
      {List<String> previousLines = const [], bool withImage = false}) async {
    final mem = await memoryOf(p);
    Uint8List? image;
    if (withImage && settings.translator == TranslatorKind.llm && settings.useVision) {
      try {
        image = await pageJpeg(p, page);
      } catch (_) {
        image = null; // the text alone still works
      }
    }
    return TranslationContext(memory.termsIn(allText), previousLines, settings,
        memory: mem, history: historyFor(p, page), pageImage: image);
  }

  /// Reduced JPEG of the original page (longest side ≤ 1280 px) for
  /// vision-capable AI models. Made in a background isolate.
  Future<Uint8List> pageJpeg(Project p, ComicPage page) {
    final path = originalPath(p, page);
    return Isolate.run(() {
      var r = Raster.decodeFile(path);
      final long = math.max(r.width, r.height);
      if (long > 1280) {
        final f = 1280 / long;
        r = r.resized((r.width * f).round(), (r.height * f).round());
      }
      return r.encodeJpg(80);
    });
  }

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
    final mem = await memoryOf(p);
    final todo = <TranslationItem>[];
    for (final r in targets) {
      if (!force) {
        // Approved lines of this project first, then the global memory.
        final pm = mem.lookup(r.sourceText);
        final hit = (pm != null && pm.approved) ? pm.arabic : memory.lookup(r.sourceText);
        if (hit != null) {
          r.translation = hit;
          r.qaScore = null;
          r.qaNotes = [];
          continue;
        }
      }
      todo.add(_item(r, page));
    }
    if (todo.isNotEmpty) {
      final own = provider == null;
      final prov = provider ?? buildProvider(settings);
      try {
        final ctx = await _context(p, page, todo.map((e) => e.text).join(' '),
            previousLines: previousLines, withImage: true);
        final res = await prov.translate(todo, ctx);
        for (final r in targets) {
          final o = res[r.id];
          if (o == null) continue;
          if (o.artwork && r.type != RegionType.sfx) {
            // Part of the drawing (sign, logo…): keep the original artwork.
            r.translate = false;
            r.clean = false;
            r.qaNotes = ['artwork'];
            continue;
          }
          if (o.translation.trim().isEmpty) continue;
          r.translation = postProcessArabic(o.translation, settings);
          r.alternatives = o.alternatives.map((a) => postProcessArabic(a, settings)).toList();
          if (o.speaker.isNotEmpty) r.speaker = o.speaker;
          r.qaScore = o.score;
          r.qaNotes = o.notes;
          mem.rememberLine(r.sourceText, r.translation, approved: false);
        }
        // Make every new line fit its balloon (measured real shape); lines
        // that are still too long get shorter versions from the AI translator.
        await measureShapes(p, page, targets);
        final unfit = <String>{
          for (final r in targets)
            if (r.translation.trim().isNotEmpty && !PageDoctor.fitRegion(r)) r.id,
        };
        if (unfit.isNotEmpty && prov is AiTranslationProvider) {
          try {
            await shortenTranslations(p, page, unfit, provider: prov);
            for (final r in targets) {
              if (unfit.contains(r.id)) PageDoctor.fitRegion(r);
            }
          } on AiException {
            // The longer lines stay; the editor highlights them.
          }
        }
      } finally {
        if (own) await prov.dispose();
      }
    } else {
      for (final r in targets) {
        if (r.translation.trim().isNotEmpty) PageDoctor.fitRegion(r);
      }
    }
    if (page.stage.index < PageStage.translated.index &&
        page.regions.any((r) => r.translation.trim().isNotEmpty)) {
      page.stage = PageStage.translated;
    }
    page.error = null;
    store.touch(p);
  }

  /// Quality check: reviews the existing translations of the page (AI review
  /// with the online translator, offline rules otherwise), applies the
  /// corrections and stores a score + notes on every region.
  /// Returns how many lines were changed.
  Future<int> reviewTranslations(Project p, ComicPage page,
      {Set<String>? onlyIds, TranslationProvider? provider}) async {
    final targets = page.regions
        .where((r) =>
            r.translate &&
            r.translation.trim().isNotEmpty &&
            (onlyIds == null || onlyIds.contains(r.id)))
        .toList();
    if (targets.isEmpty) return 0;
    final own = provider == null;
    final prov = provider ?? buildProvider(settings);
    int changed = 0;
    try {
      final items = [for (final r in targets) _item(r, page, draft: r.translation)];
      final ctx = await _context(p, page, items.map((e) => e.text).join(' '));
      final res = await prov.review(items, ctx);
      final mem = await memoryOf(p);
      for (final r in targets) {
        final o = res[r.id];
        if (o == null) continue;
        final t = postProcessArabic(o.translation, settings);
        if (t.isNotEmpty && t != r.translation) {
          r.alternatives = [r.translation, ...r.alternatives.where((a) => a != t)].take(4).toList();
          r.translation = t;
          mem.rememberLine(r.sourceText, t, approved: false);
          changed++;
        }
        r.qaScore = o.score;
        r.qaNotes = o.notes;
      }
    } finally {
      if (own) await prov.dispose();
    }
    store.touch(p);
    return changed;
  }

  /// Asks the AI translator for shorter versions of the lines in [ids] that
  /// do not fit their balloon (same meaning, fewer words). The previous text
  /// is kept as an alternative. Returns how many lines changed.
  Future<int> shortenTranslations(Project p, ComicPage page, Set<String> ids,
      {TranslationProvider? provider}) async {
    final targets = page.regions
        .where((r) => ids.contains(r.id) && r.translation.trim().isNotEmpty)
        .toList();
    if (targets.isEmpty) return 0;
    final own = provider == null;
    final prov = provider ?? buildProvider(settings);
    if (prov is! AiTranslationProvider) {
      if (own) await prov.dispose();
      return 0;
    }
    int changed = 0;
    try {
      final items = [
        for (final r in targets)
          TranslationItem(r.id, r.sourceText, r.type.name,
              maxChars: math.max(4, (r.translation.length * fitRatio(r)).floor()),
              position: positionOf(r, page),
              draft: r.translation),
      ];
      final ctx = await _context(p, page, items.map((e) => e.text).join(' '));
      final res = await prov.shorten(items, ctx);
      final mem = await memoryOf(p);
      for (final r in targets) {
        final opts = res[r.id];
        if (opts == null || opts.isEmpty) continue;
        final before = r.translation;
        final cands = [
          for (final o in opts)
            if (o.text.trim().isNotEmpty && o.text.length < before.length)
              (text: postProcessArabic(o.text, settings), keeps: o.keepsMeaning, lost: o.lost),
        ];
        if (cands.isEmpty) continue;
        // Offer every version: the user can compare and choose.
        r.alternatives = [
          before,
          ...cands.map((c) => c.text),
          ...r.alternatives,
        ].where((a) => a.trim().isNotEmpty).toSet().take(6).toList();
        for (final c in cands) {
          r.altNotes[c.text] = c.keeps ? '' : (c.lost.isEmpty ? '-' : c.lost);
        }
        // Chosen automatically only when the editor says it keeps the
        // meaning and it really fits; the fullest such version wins.
        String? pick;
        for (final c in cands) {
          if (!c.keeps) continue;
          final test = r.copy()
            ..translation = c.text
            ..style.autoFit = true;
          if (lettering.letteringFits(test) && (pick == null || c.text.length > pick.length)) pick = c.text;
        }
        if (pick == null) continue;
        r.alternatives.remove(pick);
        r.translation = pick;
        r.style.autoFit = true;
        mem.rememberLine(r.sourceText, r.translation, approved: false);
        changed++;
      }
    } finally {
      if (own) await prov.dispose();
    }
    store.touch(p);
    return changed;
  }

  /// Measures the real interior shape of the balloons of [regions] that do
  /// not have one yet (projects made before, regions moved by hand).
  /// Returns how many balloons were measured.
  Future<int> measureShapes(Project p, ComicPage page, List<TextRegion> regions) async {
    final todo = [
      for (final r in regions)
        if (r.shape.isEmpty && r.fillColor != null && r.type != RegionType.sfx && !r.manual) r,
    ];
    if (todo.isEmpty) return 0;
    final path = originalPath(p, page);
    final jsons = [for (final r in todo) r.toJson()];
    final out = await Isolate.run(() {
      final ras = Raster.decodeFile(path);
      return [
        for (final j in jsons)
          () {
            final r = TextRegion.fromJson(j);
            return measureShape(ras, r) ? r.toJson() : null;
          }(),
      ];
    });
    int n = 0;
    for (int i = 0; i < todo.length; i++) {
      final j = out[i];
      if (j == null) continue;
      final m = TextRegion.fromJson(j);
      todo[i]
        ..bubbleRect = m.bubbleRect
        ..shape = m.shape
        ..layoutRect = m.layoutRect;
      n++;
    }
    return n;
  }

  /// Share of the current translation that fits the balloon at a readable
  /// size (1 = all of it).
  static double fitRatio(TextRegion r) {
    final l = lettering.layoutOf(r);
    if (l.fits || l.lines.isEmpty) return 1;
    final need = l.lines.length * l.lineHeight;
    final have = r.layoutRect.height;
    final ratio = (have / need) * 0.85;
    return ratio.clamp(0.3, 0.95);
  }

  /// Stores a translation the user confirmed or edited. When [before] (the
  /// machine version) differs, the edit is kept as a correction example.
  Future<void> approveLine(Project p, TextRegion r, {String? before}) async {
    if (r.sourceText.trim().isEmpty || r.translation.trim().isEmpty) return;
    memory.remember(r.sourceText, r.translation);
    final mem = await memoryOf(p);
    mem.rememberLine(r.sourceText, r.translation, approved: true);
    if (before != null) mem.addCorrection(r.sourceText, before, r.translation);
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

  String _newVersionPath(ComicPage page, [String prefix = 'clean']) =>
      'pages/${page.id}/${prefix}_${DateTime.now().microsecondsSinceEpoch}.png';

  void _pushVersion(ComicPage page, String rel) {
    if (page.cleanIndex < page.cleanVersions.length - 1) {
      page.cleanVersions = page.cleanVersions.sublist(0, page.cleanIndex + 1);
    }
    page.cleanVersions.add(rel);
    page.cleanIndex = page.cleanVersions.length - 1;
  }

  static CleanTarget targetOf(TextRegion r, {CleanMethod? method}) =>
      CleanTarget(r.textRect, r.bubbleRect, r.fillColor != null,
          method: method ?? r.cleanMethod, seed: r.bubbleSeed, id: r.id, letters: r.letterRects, type: r.type);

  /// Every lettering area of the page (sources for rebuilding avoid them).
  static List<CleanTarget> allTargetsOf(ComicPage page) => [for (final r in page.regions) targetOf(r)];

  /// Stores each region's cleaning outcome on the region.
  static void applyResults(ComicPage page, CleanReport rep) {
    for (final res in rep.regions) {
      final r = page.regions.where((x) => x.id == res.id).firstOrNull;
      if (r == null) continue;
      r.cleanStatus = res.status;
      r.cleanConfidence = res.confidence;
      if (res.kind != null) r.cleanKind = res.kind!.name;
      r.cleanIssues = List.of(res.issues);
    }
  }

  String _maskPathFor(Project p, String rel) => store.abs(p, rel.replaceFirst('.png', '_mask.png'));

  /// Path of the text mask layer saved with the current version, if any.
  String? maskPath(Project p, ComicPage page) {
    final rel = page.currentCleanFile;
    if (rel == null) return null;
    final f = File(_maskPathFor(p, rel));
    return f.existsSync() ? f.path : null;
  }

  RestorationProvider? _restoreProvider() => switch (settings.restoreEngine) {
        RestoreEngine.onDevice => null,
        RestoreEngine.stability => settings.hasRestoreKey ? StabilityEraseProvider(settings.restoreKey!) : null,
        RestoreEngine.iopaint => settings.iopaintUrl.trim().isEmpty
            ? null
            : IoPaintProvider(settings.iopaintUrl, token: settings.restoreKey),
      };

  /// AI Restoration: regions set to "AI restoration" are rebuilt by the
  /// configured inpainting model (IOPaint / Stability) — only a crop around
  /// each region with its precise lettering mask is sent. Each result is
  /// pasted on the lettering pixels only and verified; a failing result is
  /// dropped (the on-device result stays). Updates [outAbs] and [rep].
  Future<CleanReport> _aiRestore(Project p, ComicPage page, String outAbs, List<TextRegion> regions,
      CleanReport rep) async {
    final want = regions.where((r) => r.cleanMethod == CleanMethod.restore).toList();
    if (want.isEmpty || settings.restoreEngine == RestoreEngine.onDevice) return rep;
    final provider = _restoreProvider();
    if (provider == null) {
      return rep.copyWith(aiError: 'No AI restoration model is set up (Settings → Image restoration).');
    }
    final dir = await Directory('${store.projectDir(p.id).path}/tmp_restore_${DateTime.now().microsecondsSinceEpoch}')
        .create(recursive: true);
    try {
      final orig = originalPath(p, page);
      final targets = [for (final r in want) targetOf(r)];
      final dirPath = dir.path;
      final crops = await Isolate.run(() => makeAiCrops(AiCropArgs(orig, targets, dirPath)));
      final results = <String?>[];
      String? error;
      for (final c in crops) {
        try {
          final out = await provider.erase(await File(c.imagePath).readAsBytes(), await File(c.maskPath).readAsBytes());
          final f = File('$dirPath/${c.id}_out.png');
          await f.writeAsBytes(out);
          results.add(f.path);
        } on AiException catch (e) {
          error ??= e.message;
          results.add(null);
          if (e.message.contains('rejected') || e.message.contains('credits') || e.message.contains('reach')) break;
        }
      }
      while (results.length < crops.length) {
        results.add(null);
      }
      final used = await Isolate.run(
          () => pasteAiResults(AiPasteArgs(outAbs, orig, outAbs, targets, crops, results)));
      // The AI outcome replaces the on-device outcome of those regions.
      final merged = [
        for (final r in rep.regions)
          used.where((u) => u.id == r.id).firstOrNull ?? r,
      ];
      return CleanReport(rep.cleaned, rep.inpainted, rep.repaired, rep.reconstructed, rep.retries, rep.defects,
          used.length, error, merged);
    } finally {
      provider.close();
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    }
  }

  /// Removes the English text of all regions marked "clean". Always starts
  /// from the untouched original, which is never overwritten. Every cleaned
  /// area is re-checked and leftover lettering is removed automatically.
  Future<CleanReport> autoClean(Project p, ComicPage page) async {
    final targets = page.regions.where((r) => r.clean).map(targetOf).toList();
    final rel = _newVersionPath(page);
    final out = store.abs(p, rel);
    final base = originalPath(p, page);
    await File(out).parent.create(recursive: true);
    final mask = _maskPathFor(p, rel);
    final all = allTargetsOf(page);
    var report = await Isolate.run(
        () => runAutoClean(AutoCleanArgs(base, out, targets, verifyAgainst: base, maskPath: mask, allTargets: all)));
    report = await _aiRestore(p, page, out, page.regions.where((r) => r.clean).toList(), report);
    applyResults(page, report);
    _pushVersion(page, rel);
    if (page.stage.index < PageStage.cleaned.index) page.stage = PageStage.cleaned;
    store.touch(p);
    return report;
  }

  /// Removes the text of [regions] only, on top of the current image (other
  /// edits are kept).
  Future<CleanReport> cleanRegions(Project p, ComicPage page, List<TextRegion> regions,
      {CleanMethod? method}) async {
    final targets = regions.map((r) => targetOf(r, method: method)).toList();
    final rel = _newVersionPath(page);
    final out = store.abs(p, rel);
    final base = displayPath(p, page);
    final orig = originalPath(p, page);
    await File(out).parent.create(recursive: true);
    final mask = _maskPathFor(p, rel);
    final all = allTargetsOf(page);
    var report = await Isolate.run(
        () => runAutoClean(AutoCleanArgs(base, out, targets, verifyAgainst: orig, maskPath: mask, allTargets: all)));
    report = await _aiRestore(p, page, out, method == null ? regions : const [], report);
    applyResults(page, report);
    _pushVersion(page, rel);
    if (page.stage.index < PageStage.cleaned.index) page.stage = PageStage.cleaned;
    store.touch(p);
    return report;
  }

  /// Before / after previews of the cleaning methods for one region.
  Future<List<CleanAlternative>> alternatives(Project p, ComicPage page, TextRegion r) async {
    final dir = await Directory('${store.projectDir(p.id).path}/tmp_alt/${r.id}_${DateTime.now().microsecondsSinceEpoch}')
        .create(recursive: true);
    final args = AltArgs(originalPath(p, page), displayPath(p, page), targetOf(r), dir.path, allTargetsOf(page));
    return Isolate.run(() => runCleanAlternatives(args));
  }

  /// Balloon interior at the point the user tapped (null = none found).
  Future<Rect?> bubbleAtPoint(Project p, ComicPage page, TextRegion r, Offset at) {
    final path = originalPath(p, page);
    final text = r.textRect;
    return Isolate.run(() => bubbleAt(path, text, at));
  }

  /// Brings back the original pixels inside [rect] as a new version.
  Future<void> restoreArea(Project p, ComicPage page, Rect rect) async {
    final rel = _newVersionPath(page);
    final out = store.abs(p, rel);
    final base = displayPath(p, page);
    final orig = originalPath(p, page);
    await Isolate.run(() => runRestoreArea(RestoreArgs(base, orig, out, rect)));
    _pushVersion(page, rel);
    store.touch(p);
  }

  /// Applies image repairs. With [preview] the result is written to a
  /// temporary file that is NOT added to the page history (for
  /// before/after review); otherwise it becomes the new current version.
  Future<String> applyRepairs(Project p, ComicPage page, List<RepairOp> ops,
      {bool preview = false}) async {
    final rel = _newVersionPath(page, preview ? 'preview' : 'clean');
    final out = store.abs(p, rel);
    final base = displayPath(p, page);
    final orig = originalPath(p, page);
    final texts = page.regions.where((r) => r.clean).map((r) => r.textRect).toList();
    await File(out).parent.create(recursive: true);
    await Isolate.run(() => runRepairs(RepairArgs(base, orig, out, ops, texts)));
    if (!preview) {
      _pushVersion(page, rel);
      store.touch(p);
    }
    return out;
  }

  /// Adopts a preview file produced by [applyRepairs] as the new version.
  void adoptPreview(Project p, ComicPage page, String absPath) {
    final root = store.projectDir(p.id).path;
    if (!absPath.startsWith(root)) return;
    _pushVersion(page, absPath.substring(root.length + 1));
    store.touch(p);
  }

  /// Applies a polygon selection action as a new version.
  Future<int> applyPolygon(Project p, ComicPage page, List<Offset> points, PolyAction action) async {
    final rel = _newVersionPath(page);
    final out = store.abs(p, rel);
    final base = displayPath(p, page);
    final orig = originalPath(p, page);
    await File(out).parent.create(recursive: true);
    final n = await Isolate.run(() => runPolygon(PolygonArgs(base, orig, out, points, action)));
    _pushVersion(page, rel);
    if (page.stage.index < PageStage.cleaned.index) page.stage = PageStage.cleaned;
    store.touch(p);
    return n;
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
    await projectMemories.flushAll();
  }
}
