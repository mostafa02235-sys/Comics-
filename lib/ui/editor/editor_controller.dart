import 'dart:convert';
import 'dart:isolate';
import 'dart:ui' show Rect, Offset;

import 'package:flutter/foundation.dart';

import '../../engine/cleaner.dart';
import '../../engine/detector.dart';
import '../../engine/covers.dart';
import '../../engine/lettering.dart';
import '../../engine/smart_clean.dart';
import '../../models/models.dart';
import '../../services/page_doctor.dart';
import '../../services/page_processor.dart';
import '../../services/translation_service.dart';

/// Workspaces of the editor dock. Compare is a view toggle in the top bar.
enum EditorMode { detect, translate, clean, letter, ai, export, compare, cover }

/// Tools of the White Cover mode.
enum CoverTool { brush, eraser, rect, ellipse, freehand, polygon, select }

class _Snap {
  final String regions;
  final int cleanIndex;
  final PageStage stage;
  final String covers;
  const _Snap(this.regions, this.cleanIndex, this.stage, [this.covers = '[]']);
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

  /// Optional second line under the busy label (current step) and progress.
  String? busyDetail;
  double? busyProgress;

  late final PageDoctor doctor = PageDoctor(processor);

  /// Problems from the last inspection, highlighted on the page.
  List<PageIssue> issues = [];
  String? focusIssueArea;
  bool showOriginal = false;
  bool showLettering = true;
  int revision = 0;

  // Cleaning tools
  BrushMode brushMode = BrushMode.heal;
  double brushSize = 0; // image px; 0 = auto from page size
  int paintColor = 0xFFFFFFFF;
  bool drawEnabled = false;
  bool eyedropper = false;

  /// Waiting for the user to tap inside the selected region's balloon.
  bool pickingBubble = false;

  // ---- white covers (separate, non-destructive layer) -----------------------

  CoverTool coverTool = CoverTool.brush;

  /// Preview: the finished page (image, covers, text) without boxes,
  /// handles or markers.
  bool preview = false;

  void togglePreview() {
    preview = !preview;
    notifyListeners();
  }
  double coverBrush = 0; // radius in image px; 0 = automatic
  double coverOpacity = 1;
  String? selectedCoverId;

  /// Finger stroke being drawn (brush / eraser), image coordinates.
  final List<Offset> coverStroke = [];

  /// Shape drawn but not applied yet (rect / ellipse / freehand / polygon):
  /// it can still be adjusted, then APPLY WHITE COVER adds it.
  CoverOp? coverDraft;

  double get effectiveCoverBrush =>
      coverBrush > 0 ? coverBrush : (page.width + page.height) / 2 * 0.012 + 4;

  CoverOp? get selectedCover {
    for (final c in page.covers) {
      if (c.id == selectedCoverId) return c;
    }
    return null;
  }

  void setCoverTool(CoverTool t) {
    coverTool = t;
    coverStroke.clear();
    if (t != CoverTool.select) selectedCoverId = null;
    if (coverDraft != null && !_draftFits(t)) coverDraft = null;
    notifyListeners();
  }

  bool _draftFits(CoverTool t) => switch (coverDraft!.shape) {
        CoverShape.rect => t == CoverTool.rect,
        CoverShape.ellipse => t == CoverTool.ellipse,
        CoverShape.polygon => t == CoverTool.freehand || t == CoverTool.polygon,
        CoverShape.brush => false,
      };

  /// Adds the finished brush / eraser stroke as a cover.
  void commitCoverStroke() {
    if (coverStroke.isEmpty) return;
    checkpoint();
    page.covers.add(CoverOp(
      shape: CoverShape.brush,
      erase: coverTool == CoverTool.eraser,
      points: List.of(coverStroke),
      radius: effectiveCoverBrush,
      opacity: coverTool == CoverTool.eraser ? 1 : coverOpacity,
    ));
    coverStroke.clear();
    changed();
  }

  /// Starts / updates the shape draft from a drag ([a] → [b]).
  void dragDraft(Offset a, Offset b) {
    final shape = switch (coverTool) {
      CoverTool.ellipse => CoverShape.ellipse,
      _ => CoverShape.rect,
    };
    coverDraft = CoverOp(shape: shape, points: [a, b], opacity: coverOpacity);
    notifyListeners();
  }

  /// Freehand selection: the finger path becomes the draft outline.
  void freehandDraft(List<Offset> pts) {
    coverDraft = pts.length < 3 ? null : CoverOp(shape: CoverShape.polygon, points: List.of(pts), opacity: coverOpacity);
    notifyListeners();
  }

  /// Polygon: each tap adds a corner to the draft.
  void addPolygonPoint(Offset p) {
    final d = coverDraft;
    if (d == null || d.shape != CoverShape.polygon) {
      coverDraft = CoverOp(shape: CoverShape.polygon, points: [p], opacity: coverOpacity);
    } else {
      d.points = [...d.points, p];
    }
    notifyListeners();
  }

  /// Moves one point of the draft (handles) or the whole draft.
  void moveDraftPoint(int i, Offset d) {
    final c = coverDraft;
    if (c == null || i < 0 || i >= c.points.length) return;
    c.points = [for (int k = 0; k < c.points.length; k++) k == i ? c.points[k] + d : c.points[k]];
    notifyListeners();
  }

  void moveDraft(Offset d) {
    coverDraft?.move(d);
    notifyListeners();
  }

  /// APPLY WHITE COVER: the draft becomes a cover of the layer.
  bool applyCoverDraft() {
    final d = coverDraft;
    if (d == null) return false;
    final ok = d.shape == CoverShape.polygon ? d.points.length >= 3 : d.bounds.width >= 1 && d.bounds.height >= 1;
    if (!ok) return false;
    checkpoint();
    d.opacity = coverOpacity;
    page.covers.add(d);
    coverDraft = null;
    changed();
    return true;
  }

  void cancelCoverDraft() {
    coverDraft = null;
    notifyListeners();
  }

  /// Selects the topmost cover at [p] (or none).
  void selectCoverAt(Offset p) {
    selectedCoverId = coverAt(page.covers, p)?.id;
    final c = selectedCover;
    if (c != null) coverOpacity = c.opacity;
    notifyListeners();
  }

  /// Moves the selected cover (call [checkpoint] when the gesture starts).
  void moveSelectedCover(Offset d) {
    final c = selectedCover;
    if (c == null) return;
    c.move(d);
    revision++;
    notifyListeners();
  }

  /// Resizes the selected cover to [bounds].
  void resizeSelectedCover(Rect bounds) {
    final c = selectedCover;
    if (c == null || bounds.width < 2 || bounds.height < 2) return;
    c.reshape(c.bounds, bounds);
    revision++;
    notifyListeners();
  }

  void endCoverEdit() => changed();

  void setSelectedCoverOpacity(double v, {bool record = true}) {
    coverOpacity = v;
    final c = selectedCover;
    if (c != null) {
      if (record) checkpoint();
      c.opacity = v;
      changed();
    } else {
      notifyListeners();
    }
  }

  void deleteSelectedCover() {
    final c = selectedCover;
    if (c == null) return;
    checkpoint();
    page.covers.remove(c);
    selectedCoverId = null;
    changed();
  }

  /// Removes every cover of the page (the original image is unchanged).
  void clearCovers() {
    if (page.covers.isEmpty) return;
    checkpoint();
    page.covers.clear();
    selectedCoverId = null;
    coverDraft = null;
    changed();
  }

  /// Polygon (lasso) selection tool and the points drawn so far.
  bool lasso = false;
  final List<Offset> lassoPts = [];

  Future<int> applyPolygon(String label, PolyAction action) async {
    final pts = List.of(lassoPts);
    lassoPts.clear();
    if (pts.length < 3) {
      notifyListeners();
      return 0;
    }
    return _busy(label, () async {
      checkpoint();
      final n = await processor.applyPolygon(project, page, pts, action);
      changed();
      return n;
    });
  }

  /// Shows the text mask layer (pixels changed by the clean) in red.
  bool showMask = false;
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
      page.cleanIndex, page.stage, jsonEncode([for (final c in page.covers) c.toJson()]));

  void _restore(_Snap s) {
    page.regions = (jsonDecode(s.regions) as List)
        .map((e) => TextRegion.fromJson((e as Map).cast<String, dynamic>()))
        .toList();
    page.cleanIndex = s.cleanIndex.clamp(-1, page.cleanVersions.length - 1);
    page.stage = s.stage;
    page.covers = [
      for (final c in jsonDecode(s.covers) as List) CoverOp.fromJson((c as Map).cast<String, dynamic>())
    ];
    if (page.covers.every((c) => c.id != selectedCoverId)) selectedCoverId = null;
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
    if (m != EditorMode.cover) {
      coverDraft = null;
      coverStroke.clear();
      selectedCoverId = null;
    }
    if (m != EditorMode.clean) {
      drawEnabled = false;
      lasso = false;
      lassoPts.clear();
    }
    notifyListeners();
  }

  /// Shows restoration version [i] (-1 = the original image). Undoable.
  void selectVersion(int i) {
    final k = i.clamp(-1, page.cleanVersions.length - 1);
    if (k == page.cleanIndex) return;
    checkpoint();
    page.cleanIndex = k;
    changed();
  }

  EditorMode _beforeCompare = EditorMode.letter;

  /// Before/after view on and off, returning to the previous workspace.
  void toggleCompare() {
    if (mode == EditorMode.compare) {
      setMode(_beforeCompare);
    } else {
      _beforeCompare = mode;
      setMode(EditorMode.compare);
    }
  }

  void select(String? id) {
    selectedId = id;
    notifyListeners();
  }

  Future<void> goTo(int index) async {
    if (index < 0 || index >= chapter.pages.length || index == pageIndex) return;
    await processor.compact(project, page);
    pageIndex = index;
    issues = [];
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
    busyDetail = null;
    busyProgress = null;
    notifyListeners();
    try {
      return await fn();
    } finally {
      busy = null;
      busyDetail = null;
      busyProgress = null;
      revision++;
      notifyListeners();
    }
  }

  void _step(String detail, double progress) {
    busyDetail = detail;
    busyProgress = progress;
    notifyListeners();
  }

  /// Restores the page state if [fn] fails, so a failed AI or image
  /// operation never loses or half-applies the user's edits.
  Future<T> _safe<T>(Future<T> Function() fn) async {
    final snap = _snap();
    try {
      return await fn();
    } catch (_) {
      _restore(snap);
      processor.store.touch(project);
      rethrow;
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
      // The OCR letter boxes no longer match: the mask uses the text box.
      r.letterRects = [];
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
      r.letterRects = [];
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

  /// Moves the text box of [r] by a fraction of its balloon size.
  void nudge(TextRegion r, double fx, double fy) {
    checkpoint();
    final b = r.bubbleRect;
    r.layoutRect = r.layoutRect.shift(Offset(b.width * fx, b.height * fy));
    changed();
  }

  /// Grows or shrinks the text box of [r] around its centre.
  void scaleBox(TextRegion r, double f) {
    checkpoint();
    final l = r.layoutRect;
    r.layoutRect = Rect.fromCenter(
        center: l.center,
        width: (l.width * f).clamp(12.0, page.width.toDouble()),
        height: (l.height * f).clamp(12.0, page.height.toDouble()));
    changed();
  }

  /// Centres the text box in its balloon.
  void centerBox(TextRegion r) {
    checkpoint();
    r.layoutRect = r.layoutRect.shift(r.bubbleRect.center - r.layoutRect.center);
    changed();
  }

  /// Recalculates the text fit (auto size, then full balloon area).
  /// Returns true when the text now fits.
  bool recalcFit(TextRegion r) {
    checkpoint();
    final ok = PageDoctor.fitRegion(r);
    changed();
    return ok;
  }

  /// AUTO FIT: measures the balloon's real shape if needed, gives the text
  /// the whole balloon again and lets the fitter choose lines, spacing and
  /// size. Returns whether it fits.
  Future<bool> autoFit(TextRegion r, String label) => _busy(label, () async {
        checkpoint();
        if (r.shape.isEmpty) await _safe(() => processor.measureShapes(project, page, [r]));
        if (r.shape.isNotEmpty) {
          r.layoutRect = r.bubbleRect;
        } else if (!r.manual) {
          r.layoutRect = layoutFor(r.bubbleRect, r.textRect, r.type, r.type == RegionType.caption);
        }
        r.style.autoFit = true;
        r.style.lineHeight = 1.15;
        final ok = PageDoctor.fitRegion(r);
        changed();
        return ok;
      });

  /// A+ / A−: one step bigger or smaller than the size shown now (turns
  /// automatic sizing off for this text).
  void stepFont(TextRegion r, double factor) {
    final now = effectiveFontSize(r);
    editStyle(r, (s) {
      s.autoFit = false;
      s.fontSize = (now * factor).clamp(6.0, 400.0);
    });
  }

  /// Line spacing one step up / down.
  void stepSpacing(TextRegion r, double delta) {
    final now = r.style.autoFit ? layoutOf(r).lineSpacing : r.style.lineHeight;
    editStyle(r, (s) => s.lineHeight = (now + delta).clamp(0.8, 2.2));
  }

  /// Uses another version (alternative / shorter one) as the translation;
  /// the current one is kept among the alternatives.
  void chooseTranslation(TextRegion r, String text) {
    if (text == r.translation) return;
    checkpoint();
    final old = r.translation;
    r.alternatives = [old, ...r.alternatives.where((a) => a != text && a != old)];
    r.translation = text;
    r.style.autoFit = true;
    PageDoctor.fitRegion(r);
    changed();
  }

  /// Asks the AI for a shorter translation of [r] that fits its balloon.
  Future<bool> shorten(TextRegion r, String label) => _busy(label, () async {
        checkpoint();
        final n = await _safe(() => processor.shortenTranslations(project, page, {r.id}));
        PageDoctor.fitRegion(r);
        changed();
        return n > 0;
      });

  // ---- translation ---------------------------------------------------------

  Future<void> translatePage(String label, {bool force = false}) => _busy(label, () async {
        checkpoint();
        await _safe(() => processor.translate(project, page, force: force));
        changed();
      });

  Future<void> translateOne(TextRegion r, String label) => _busy(label, () async {
        checkpoint();
        await _safe(() => processor.translate(project, page, onlyIds: {r.id}, force: true));
        changed();
      });

  /// Quality check of the page's translations; returns changed line count.
  Future<int> qualityCheck(String label) => _busy(label, () async {
        checkpoint();
        final n = await _safe(() => processor.reviewTranslations(project, page));
        changed();
        return n;
      });

  /// Machine translation of each region before the user started editing it
  /// (kept as a correction example when the edit is approved).
  final Map<String, String> _beforeEdit = {};

  void setTranslation(TextRegion r, String text) {
    if (r.translation.trim().isNotEmpty) _beforeEdit.putIfAbsent(r.id, () => r.translation);
    r.translation = text;
    if (page.stage.index < PageStage.translated.index && text.trim().isNotEmpty) {
      page.stage = PageStage.translated;
    }
    changed();
  }

  /// Remembers an approved translation in the global and project memory.
  void approve(TextRegion r) {
    if (r.sourceText.trim().isNotEmpty && r.translation.trim().isNotEmpty) {
      r.qaNotes = [];
      final before = _beforeEdit.remove(r.id);
      processor.approveLine(project, r, before: before != r.translation ? before : null);
    }
  }

  // ---- cleaning ------------------------------------------------------------

  Future<CleanReport> autoClean(String label) => _busy(label, () async {
        checkpoint();
        final r = await processor.autoClean(project, page);
        changed();
        return r;
      });

  /// One-tap REMOVE TEXT: detects the text if needed, removes it (all areas,
  /// or only the selected one), re-checks the result and repairs leftovers.
  /// [labels]: detecting, removing, checking.
  Future<CleanReport?> removeText(String label, List<String> labels, {bool selectedOnly = false}) =>
      _busy(label, () async {
        checkpoint();
        return _safe(() async {
          if (page.regions.isEmpty) {
            _step(labels[0], 0.15);
            await processor.analyze(project, page);
            changed();
          }
          final targets = selectedOnly && selected != null
              ? [selected!]
              : page.regions.where((r) => r.clean).toList();
          if (targets.isEmpty) return null;
          _step(labels[1], 0.45);
          final rep = selectedOnly
              ? await processor.cleanRegions(project, page, targets)
              : await processor.autoClean(project, page);
          _step(labels[2], 0.9);
          issues = [];
          changed();
          return rep;
        });
      });

  /// Cleans [r] again with [method] (from its original pixels) and remembers
  /// the choice for that balloon. keep = restore the original text.
  Future<CleanReport?> cleanWith(String label, TextRegion r, CleanMethod method) =>
      _busy(label, () async {
        checkpoint();
        return _safe(() async {
          r.cleanMethod = method;
          if (method != CleanMethod.keep) r.clean = true;
          final rep = await processor.cleanRegions(project, page, [r]);
          changed();
          return rep;
        });
      });

  /// Keeps a result that was waiting for approval.
  void approveClean(TextRegion r) {
    if (r.cleanStatus != CleanStatus.review) return;
    checkpoint();
    r.cleanStatus = CleanStatus.ok;
    changed();
  }

  /// Approves every result waiting for approval on this page.
  int approveAllCleans() {
    final todo = page.regions.where((r) => r.cleanStatus == CleanStatus.review).toList();
    if (todo.isEmpty) return 0;
    checkpoint();
    for (final r in todo) {
      r.cleanStatus = CleanStatus.ok;
    }
    changed();
    return todo.length;
  }

  /// Rejects a result: the original pixels of the region come back and the
  /// region waits for another method (marked amber).
  Future<void> rejectClean(String label, TextRegion r) => _busy(label, () async {
        checkpoint();
        await _safe(() async {
          final method = r.cleanMethod;
          r.cleanMethod = CleanMethod.keep;
          await processor.cleanRegions(project, page, [r]);
          r.cleanMethod = method == CleanMethod.keep ? CleanMethod.auto : method;
          r.cleanStatus = CleanStatus.offered;
          r.cleanConfidence = null;
        });
        changed();
      });

  int get pendingReview => page.regions.where((r) => r.cleanStatus == CleanStatus.review).length;

  /// Before / after previews (original, AI restore, white fill) of [r].
  Future<List<CleanAlternative>> alternatives(String label, TextRegion r) =>
      _busy(label, () => processor.alternatives(project, page, r));

  void startPickBubble() {
    pickingBubble = true;
    drawEnabled = false;
    eyedropper = false;
    notifyListeners();
  }

  void cancelPickBubble() {
    pickingBubble = false;
    notifyListeners();
  }

  /// The user tapped inside the balloon of the selected region: remember the
  /// point and white-fill that balloon. Returns false when no closed balloon
  /// was found there.
  Future<bool> pickBubbleAt(String label, Offset p) async {
    final r = selected;
    pickingBubble = false;
    notifyListeners();
    if (r == null) return false;
    final b = await processor.bubbleAtPoint(project, page, r, p);
    if (b == null) return false;
    r.bubbleSeed = p;
    await cleanWith(label, r, CleanMethod.whiteFill);
    return r.cleanStatus == CleanStatus.ok;
  }

  /// Text mask layer of the current version (removed pixels), if saved.
  String? get maskPath => processor.maskPath(project, page);

  /// Brings back the original pixels of the selected area.
  Future<void> restoreSelected(String label) async {
    final r = selected;
    if (r == null) return;
    await _busy(label, () async {
      checkpoint();
      await processor.restoreArea(project, page, r.textRect.inflate(3));
      changed();
    });
  }

  // ---- AI tools ------------------------------------------------------------

  /// AI INSPECT: full check of the page (no changes).
  Future<List<PageIssue>> inspect(String label) => _busy(label, () async {
        issues = await doctor.inspect(project, page);
        return issues;
      });

  /// AI COMIC CLEANUP (auto) / AUTO FIX: inspect, repair, re-check.
  Future<InspectionReport> autoRepair(String label,
          {bool imageOnly = false, List<PageIssue>? approved, String? adoptPreview}) =>
      _busy(label, () async {
        checkpoint();
        final rep = await _safe(() => doctor.repair(project, page,
            issues: approved,
            adoptPreview: adoptPreview,
            translation: !imageOnly,
            lettering: !imageOnly));
        issues = rep.manual;
        changed();
        return rep;
      });

  /// Review mode: inspect and render a before/after preview of the image
  /// repairs without changing the page.
  Future<(List<PageIssue>, String?)> reviewCleanup(String label, {bool imageOnly = true}) =>
      _busy(label, () async {
        final found = await doctor.inspect(project, page,
            translation: !imageOnly, lettering: !imageOnly);
        final preview = await doctor.preview(project, page, found);
        issues = found;
        return (found, preview);
      });

  void clearIssues() {
    issues = [];
    notifyListeners();
  }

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
