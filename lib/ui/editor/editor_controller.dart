import 'dart:convert';
import 'dart:isolate';
import 'dart:ui' show Rect, Offset;

import 'package:flutter/foundation.dart';

import '../../engine/cleaner.dart';
import '../../engine/detector.dart';
import '../../models/models.dart';
import '../../services/page_processor.dart';
import '../../services/translation_service.dart';

enum EditorMode { detect, translate, clean, letter, compare }

class _Snap {
  final String regions;
  final int cleanIndex;
  final PageStage stage;
  const _Snap(this.regions, this.cleanIndex, this.stage);
}

/// State of the page editor. Every editing action first records a snapshot
/// so undo / redo covers detection, translation, cleaning and lettering.
class EditorController extends ChangeNotifier {
  final Project project;
  final Chapter chapter;
  final PageProcessor processor;
  final TranslationMemory memory;
  int pageIndex;

  EditorController({
    required this.project,
    required this.chapter,
    required this.processor,
    required this.memory,
    required this.pageIndex,
  });

  ComicPage get page => chapter.pages[pageIndex];

  EditorMode mode = EditorMode.detect;
  String? selectedId;
  String? busy;
  bool showOriginal = false;
  bool showLettering = true;
  int revision = 0;

  // Cleaning tools
  BrushMode brushMode = BrushMode.heal;
  double brushSize = 0; // image px; 0 = auto from page size
  int paintColor = 0xFFFFFFFF;
  bool drawEnabled = false;
  bool eyedropper = false;
  final List<Offset> currentStroke = [];

  // Manual region creation
  bool addingRegion = false;
  Rect? draftRect;

  double compareSplit = 0.5;

  /// Set by the screen to show errors from gesture-started operations.
  void Function(Object error)? onError;

  /// Runs [f] and reports failures through [onError] instead of throwing.
  Future<void> guard(Future<void> Function() f) async {
    try {
      await f();
    } catch (e) {
      onError?.call(e);
    }
  }

  final List<_Snap> _undo = [];
  final List<_Snap> _redo = [];

  bool get canUndo => _undo.isNotEmpty;
  bool get canRedo => _redo.isNotEmpty;

  double get effectiveBrush =>
      brushSize > 0 ? brushSize : (page.width + page.height) / 2 * 0.012 + 4;

  String get originalPath => processor.originalPath(project, page);
  String get displayPath => processor.displayPath(project, page);

  TextRegion? get selected {
    for (final r in page.regions) {
      if (r.id == selectedId) return r;
    }
    return null;
  }

  int indexOf(TextRegion r) => page.regions.indexOf(r);

  _Snap _snap() => _Snap(jsonEncode(page.regions.map((r) => r.toJson()).toList()),
      page.cleanIndex, page.stage);

  void _restore(_Snap s) {
    page.regions = (jsonDecode(s.regions) as List)
        .map((e) => TextRegion.fromJson((e as Map).cast<String, dynamic>()))
        .toList();
    page.cleanIndex = s.cleanIndex.clamp(-1, page.cleanVersions.length - 1);
    page.stage = s.stage;
    if (selected == null) selectedId = null;
  }

  /// Call before any change that should be undoable.
  void checkpoint() {
    _undo.add(_snap());
    if (_undo.length > 80) _undo.removeAt(0);
    _redo.clear();
  }

  void undo() {
    if (_undo.isEmpty) return;
    _redo.add(_snap());
    _restore(_undo.removeLast());
    changed();
  }

  void redo() {
    if (_redo.isEmpty) return;
    _undo.add(_snap());
    _restore(_redo.removeLast());
    changed();
  }

  /// Notifies listeners and schedules an autosave.
  void changed() {
    revision++;
    processor.store.touch(project);
    notifyListeners();
  }

  void refresh() {
    revision++;
    notifyListeners();
  }

  void setMode(EditorMode m) {
    mode = m;
    addingRegion = false;
    draftRect = null;
    eyedropper = false;
    if (m != EditorMode.clean) drawEnabled = false;
    notifyListeners();
  }

  void select(String? id) {
    selectedId = id;
    notifyListeners();
  }

  Future<void> goTo(int index) async {
    if (index < 0 || index >= chapter.pages.length || index == pageIndex) return;
    await processor.compact(project, page);
    pageIndex = index;
    _undo.clear();
    _redo.clear();
    selectedId = null;
    currentStroke.clear();
    addingRegion = false;
    draftRect = null;
    refresh();
  }

  Future<void> close() async {
    await processor.compact(project, page);
    await processor.store.flushAll();
  }

  Future<T> _busy<T>(String label, Future<T> Function() fn) async {
    busy = label;
    notifyListeners();
    try {
      return await fn();
    } finally {
      busy = null;
      revision++;
      notifyListeners();
    }
  }

  // ---- detection -----------------------------------------------------------

  Future<int> detect(String label) => _busy(label, () async {
        checkpoint();
        await processor.analyze(project, page);
        selectedId = null;
        changed();
        return page.regions.length;
      });

  Future<void> addRegion(Rect rect, String label) async {
    final r = Rect.fromLTRB(
      rect.left.clamp(0, page.width.toDouble()),
      rect.top.clamp(0, page.height.toDouble()),
      rect.right.clamp(0, page.width.toDouble()),
      rect.bottom.clamp(0, page.height.toDouble()),
    );
    if (r.width < 8 || r.height < 8) return;
    checkpoint();
    final region = TextRegion(
      type: RegionType.speech,
      bubbleRect: r,
      textRect: r,
      layoutRect: r.deflate(r.shortestSide * 0.06),
      manual: true,
    );
    region.style = processor.defaultStyleFor(region.type, null);
    page.regions.add(region);
    if (page.stage == PageStage.imported) page.stage = PageStage.detected;
    selectedId = region.id;
    addingRegion = false;
    draftRect = null;
    changed();
    await rereadText(region, label);
  }

  Future<void> rereadText(TextRegion r, String label) => _busy(label, () async {
        final text = await processor.ocrRegion(project, page, r);
        if (text.isNotEmpty) {
          r.sourceText = text;
          changed();
        }
      });

  void deleteSelected() {
    final r = selected;
    if (r == null) return;
    checkpoint();
    page.regions.remove(r);
    selectedId = null;
    changed();
  }

  void setType(TextRegion r, RegionType t) {
    checkpoint();
    r.type = t;
    r.style = processor.defaultStyleFor(t, r.fillColor)
      ..fontFamily = t == RegionType.sfx ? 'Lalezar' : r.style.fontFamily;
    changed();
  }

  void reorder(TextRegion r, int delta) {
    final i = page.regions.indexOf(r);
    final j = (i + delta).clamp(0, page.regions.length - 1);
    if (i == j) return;
    checkpoint();
    page.regions.removeAt(i);
    page.regions.insert(j, r);
    changed();
  }

  /// Moves a region (all of its boxes) by [d] image pixels.
  void moveRegion(TextRegion r, Offset d, {bool layoutOnly = false}) {
    if (layoutOnly) {
      r.layoutRect = r.layoutRect.shift(d);
    } else {
      r.bubbleRect = r.bubbleRect.shift(d);
      r.textRect = r.textRect.shift(d);
      r.layoutRect = r.layoutRect.shift(d);
    }
    refresh();
  }

  static Rect _mapRect(Rect r, Rect from, Rect to) {
    final sx = to.width / (from.width == 0 ? 1 : from.width);
    final sy = to.height / (from.height == 0 ? 1 : from.height);
    return Rect.fromLTRB(
      to.left + (r.left - from.left) * sx,
      to.top + (r.top - from.top) * sy,
      to.left + (r.right - from.left) * sx,
      to.top + (r.bottom - from.top) * sy,
    );
  }

  void resizeRegion(TextRegion r, Rect newRect, {bool layoutOnly = false}) {
    if (newRect.width < 8 || newRect.height < 8) return;
    if (layoutOnly) {
      r.layoutRect = newRect;
    } else {
      final old = r.bubbleRect;
      r.textRect = _mapRect(r.textRect, old, newRect);
      r.layoutRect = _mapRect(r.layoutRect, old, newRect);
      r.bubbleRect = newRect;
    }
    refresh();
  }

  void endGesture() => changed();

  void resetLayout(TextRegion r) {
    checkpoint();
    r.layoutRect = layoutFor(r.bubbleRect, r.textRect, r.type,
        r.type == RegionType.caption || r.manual);
    changed();
  }

  // ---- translation ---------------------------------------------------------

  Future<void> translatePage(String label, {bool force = false}) => _busy(label, () async {
        checkpoint();
        final prev = pageIndex > 0
            ? processor.contextLines(chapter.pages[pageIndex - 1])
            : const <String>[];
        await processor.translate(project, page, force: force, previousLines: prev);
        changed();
      });

  Future<void> translateOne(TextRegion r, String label) => _busy(label, () async {
        checkpoint();
        await processor.translate(project, page, onlyIds: {r.id}, force: true);
        changed();
      });

  void setTranslation(TextRegion r, String text) {
    r.translation = text;
    if (page.stage.index < PageStage.translated.index && text.trim().isNotEmpty) {
      page.stage = PageStage.translated;
    }
    changed();
  }

  /// Remembers an approved translation in the translation memory.
  void approve(TextRegion r) {
    if (r.sourceText.trim().isNotEmpty && r.translation.trim().isNotEmpty) {
      memory.remember(r.sourceText, r.translation);
    }
  }

  // ---- cleaning ------------------------------------------------------------

  Future<CleanReport> autoClean(String label) => _busy(label, () async {
        checkpoint();
        final r = await processor.autoClean(project, page);
        changed();
        return r;
      });

  Future<void> commitStroke(String label) async {
    if (currentStroke.isEmpty) return;
    final stroke = BrushStroke(
        List.of(currentStroke), effectiveBrush, brushMode, paintColor);
    await _busy(label, () async {
      checkpoint();
      await processor.applyStrokes(project, page, [stroke]);
      currentStroke.clear();
      changed();
    });
  }

  Future<void> pickColorAt(Offset p) async {
    final path = displayPath;
    final c = await Isolate.run(() => sampleColor(path, p));
    paintColor = c;
    eyedropper = false;
    notifyListeners();
  }

  void revertToOriginal() {
    checkpoint();
    page.cleanIndex = -1;
    changed();
  }

  // ---- lettering -----------------------------------------------------------

  void editStyle(TextRegion r, void Function(LetterStyle s) f, {bool record = true}) {
    if (record) checkpoint();
    f(r.style);
    changed();
  }

  void applyStyleToAll(TextRegion source) {
    checkpoint();
    for (final r in page.regions) {
      if (r.type != source.type || identical(r, source)) continue;
      final keep = r.style;
      r.style = source.style.copy()
        ..fontSize = keep.fontSize
        ..autoFit = keep.autoFit;
    }
    changed();
  }

  void markFinished() {
    checkpoint();
    for (final r in page.regions) {
      approve(r);
    }
    page.stage = PageStage.lettered;
    changed();
  }
}
