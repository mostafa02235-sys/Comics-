import 'dart:isolate';
import 'dart:math' as math;
import 'dart:ui' show Rect;

import '../ai/translation_qa.dart';
import '../engine/detector.dart' show layoutFor;
import '../engine/inspector.dart';
import '../engine/lettering.dart';
import '../models/models.dart';
import 'page_processor.dart';
import 'settings.dart';
import 'translation_service.dart';

/// Everything the page inspection can report.
enum IssueKind {
  // Cleaning / image
  notCleaned,
  textRemnant,
  strayMark,
  unevenFill,
  borderDamage,
  artworkDamage,
  // Translation
  missingTranslation,
  untranslatedText,
  renderingProblem,
  punctuation,
  translationQuality,
  // Lettering / placement
  overflow,
  outsideBubble,
  overlap,
  misaligned,
  tooSmall,
  inconsistentStyle,
}

enum IssueGroup { cleaning, translation, lettering }

enum IssueSeverity { info, warning, error }

enum IssueStatus { open, fixed, manual }

IssueGroup groupOf(IssueKind k) => switch (k) {
      IssueKind.notCleaned ||
      IssueKind.textRemnant ||
      IssueKind.strayMark ||
      IssueKind.unevenFill ||
      IssueKind.borderDamage ||
      IssueKind.artworkDamage =>
        IssueGroup.cleaning,
      IssueKind.missingTranslation ||
      IssueKind.untranslatedText ||
      IssueKind.renderingProblem ||
      IssueKind.punctuation ||
      IssueKind.translationQuality =>
        IssueGroup.translation,
      _ => IssueGroup.lettering,
    };

bool isImageIssue(IssueKind k) => const {
      IssueKind.notCleaned,
      IssueKind.textRemnant,
      IssueKind.strayMark,
      IssueKind.unevenFill,
      IssueKind.borderDamage,
      IssueKind.artworkDamage,
    }.contains(k);

class PageIssue {
  final IssueKind kind;
  final IssueSeverity severity;
  final String? regionId;
  final Rect area;

  /// Extra details (quality notes, sizes…), shown under the title.
  final String detail;

  /// Can be repaired automatically.
  final bool autoFix;

  /// The repair needs a translation engine (and internet for the AI one).
  final bool needsTranslator;

  /// Approved for repair (review mode lets the user reject single fixes).
  bool approved = true;
  IssueStatus status = IssueStatus.open;

  PageIssue(this.kind, this.severity, this.area,
      {this.regionId, this.detail = '', this.autoFix = true, this.needsTranslator = false});

  IssueGroup get group => groupOf(kind);

  /// Same problem in the same place (used to decide what a repair fixed).
  bool sameAs(PageIssue o) {
    if (kind != o.kind || regionId != o.regionId) return false;
    if (const {IssueKind.strayMark, IssueKind.artworkDamage, IssueKind.borderDamage}.contains(kind)) {
      return area.inflate(4).overlaps(o.area);
    }
    return true;
  }
}

/// Result of an inspection or a cleanup run.
class InspectionReport {
  final List<PageIssue> found;
  final List<PageIssue> fixed;
  final List<PageIssue> manual;

  /// Image before / after the repairs (for comparison), null if unchanged.
  final String? beforePath;
  final String? afterPath;
  final String? error;

  const InspectionReport(
      {this.found = const [],
      this.fixed = const [],
      this.manual = const [],
      this.beforePath,
      this.afterPath,
      this.error});

  bool get clean => found.isEmpty;
}

/// AI page inspection and automatic repair ("AI INSPECT", "AI COMIC
/// CLEANUP", "AUTO FIX", "QUALITY CHECK").
class PageDoctor {
  final PageProcessor processor;
  PageDoctor(this.processor);

  AppSettings get settings => processor.settings;

  // ---- inspection -----------------------------------------------------------

  Future<List<PageIssue>> inspect(Project p, ComicPage page,
      {bool image = true, bool translation = true, bool lettering = true}) async {
    final issues = <PageIssue>[];
    if (image) issues.addAll(await _imageIssues(p, page));
    if (translation) issues.addAll(translationIssues(page));
    if (lettering) issues.addAll(letteringIssues(page));
    issues.sort((a, b) => b.severity.index.compareTo(a.severity.index));
    return issues;
  }

  Future<List<PageIssue>> _imageIssues(Project p, ComicPage page) async {
    final out = <PageIssue>[];
    final toClean = page.regions.where((r) => r.clean).toList();
    if (page.cleanIndex < 0) {
      // Nothing removed yet: if Arabic lettering is placed over the English,
      // the original text will show through.
      final lettered = toClean.where((r) => r.translate && r.translation.trim().isNotEmpty);
      if (lettered.isNotEmpty) {
        out.add(PageIssue(IssueKind.notCleaned, IssueSeverity.error,
            lettered.map((r) => r.textRect).reduce((a, b) => a.expandToInclude(b)),
            detail: '${lettered.length}'));
      }
      return out;
    }
    final orig = processor.originalPath(p, page);
    final cur = processor.displayPath(p, page);
    final geoms = [
      for (final r in page.regions)
        // Regions the user still has to decide on (kept, rejected, waiting
        // for approval, balloon to select) are left alone: their original
        // text is there on purpose.
        RegionGeom(r.id, r.textRect, r.bubbleRect, r.fillColor != null,
            r.clean && (r.cleanStatus == CleanStatus.none || r.cleanStatus == CleanStatus.ok)),
    ];
    final findings = await Isolate.run(() => runImageInspection(ImageInspectArgs(orig, cur, geoms)));
    for (final f in findings) {
      switch (f.kind) {
        case ImageFindingKind.textRemnant:
          out.add(PageIssue(IssueKind.textRemnant, IssueSeverity.error, f.rect,
              regionId: f.regionId, detail: '${f.pixels}'));
        case ImageFindingKind.strayMark:
          // Reported only: a "mark" in a balloon can be part of the drawing.
          out.add(PageIssue(IssueKind.strayMark, IssueSeverity.warning, f.rect,
              regionId: f.regionId, autoFix: false));
        case ImageFindingKind.unevenFill:
          out.add(PageIssue(IssueKind.unevenFill, IssueSeverity.warning, f.rect,
              regionId: f.regionId, detail: '${f.pixels}', autoFix: false));
        case ImageFindingKind.borderDamage:
          out.add(PageIssue(IssueKind.borderDamage, IssueSeverity.error, f.rect, regionId: f.regionId));
        case ImageFindingKind.artworkDamage:
          // Could be an intentional manual edit: reported, repaired only on request.
          out.add(PageIssue(IssueKind.artworkDamage, IssueSeverity.warning, f.rect, autoFix: false));
      }
    }
    return out;
  }

  List<PageIssue> translationIssues(ComicPage page) {
    final out = <PageIssue>[];
    for (final r in page.regions) {
      if (!r.translate || r.sourceText.trim().isEmpty) continue;
      final t = r.translation.trim();
      if (t.isEmpty) {
        out.add(PageIssue(IssueKind.missingTranslation, IssueSeverity.error, r.bubbleRect,
            regionId: r.id, needsTranslator: true));
        continue;
      }
      final qa = checkTranslation(r.sourceText, t,
          maxChars: PageProcessor.capacityOf(r),
          allowedLatin: {
            for (final g in processor.memory.glossary)
              ...g.target.toLowerCase().split(RegExp(r'\s+')),
          });
      final ps = qa.problems.toSet();
      if (ps.contains(QaProblem.presentationForms)) {
        out.add(PageIssue(IssueKind.renderingProblem, IssueSeverity.error, r.layoutRect, regionId: r.id));
      }
      if (ps.contains(QaProblem.latinPunctuation) && settings.arabicPunctuation) {
        out.add(PageIssue(IssueKind.punctuation, IssueSeverity.info, r.layoutRect, regionId: r.id));
      }
      if (ps.intersection(const {
        QaProblem.noArabic,
        QaProblem.untranslatedEnglish,
        QaProblem.placeholderLeft,
        QaProblem.sameAsSource,
      }).isNotEmpty) {
        out.add(PageIssue(IssueKind.untranslatedText, IssueSeverity.error, r.layoutRect,
            regionId: r.id, detail: t, needsTranslator: true));
      } else if ((r.qaScore != null && r.qaScore! < 6) || ps.contains(QaProblem.repeated)) {
        out.add(PageIssue(IssueKind.translationQuality, IssueSeverity.warning, r.layoutRect,
            regionId: r.id,
            detail: r.qaNotes.join(' • '),
            needsTranslator: true,
            autoFix: settings.translator == TranslatorKind.llm));
      }
    }
    return out;
  }

  static bool _rectangular(TextRegion r) => r.type == RegionType.caption || r.manual;

  List<PageIssue> letteringIssues(ComicPage page) {
    final out = <PageIssue>[];
    final lettered = page.regions
        .where((r) => r.translate && r.translation.trim().isNotEmpty && r.layoutRect.width > 2)
        .toList();
    if (lettered.isEmpty) return out;
    final sizes = <String, double>{};
    for (final r in lettered) {
      final l = layoutOf(r);
      sizes[r.id] = l.fontSize;
      if (!l.fits) {
        out.add(PageIssue(IssueKind.overflow, IssueSeverity.error, r.layoutRect,
            regionId: r.id, needsTranslator: true));
      }
      final inBubble = r.fillColor != null && r.bubbleRect != r.textRect;
      if (inBubble && (r.type == RegionType.speech || r.type == RegionType.caption)) {
        if (!r.bubbleRect.inflate(2).contains(r.layoutRect.topLeft) ||
            !r.bubbleRect.inflate(2).contains(r.layoutRect.bottomRight)) {
          out.add(PageIssue(IssueKind.outsideBubble, IssueSeverity.error, r.layoutRect, regionId: r.id));
        } else if (r.type == RegionType.speech) {
          final d = r.layoutRect.center - r.bubbleRect.center;
          if (d.dx.abs() > r.bubbleRect.width * 0.2 || d.dy.abs() > r.bubbleRect.height * 0.2) {
            out.add(PageIssue(IssueKind.misaligned, IssueSeverity.warning, r.layoutRect, regionId: r.id));
          }
        }
      }
    }
    // Overlapping lettering.
    for (int i = 0; i < lettered.length; i++) {
      for (int j = i + 1; j < lettered.length; j++) {
        final a = lettered[i].layoutRect, b = lettered[j].layoutRect;
        final inter = a.intersect(b);
        if (inter.width <= 0 || inter.height <= 0) continue;
        final small = math.min(a.width * a.height, b.width * b.height);
        if (inter.width * inter.height > small * 0.04) {
          out.add(PageIssue(IssueKind.overlap, IssueSeverity.error, inter,
              regionId: lettered[i].id, detail: lettered[j].id));
        }
      }
    }
    // Text far smaller than the rest of the page / unreadably small.
    final speechSizes = [
      for (final r in lettered)
        if (r.type == RegionType.speech) sizes[r.id]!,
    ]..sort();
    final median = speechSizes.isEmpty ? 0.0 : speechSizes[speechSizes.length ~/ 2];
    final minReadable = math.max(8.0, page.width * 0.008);
    for (final r in lettered) {
      final s = sizes[r.id]!;
      if (r.type == RegionType.sfx) continue;
      if (s < minReadable || (speechSizes.length >= 3 && s < median * 0.55)) {
        out.add(PageIssue(IssueKind.tooSmall, IssueSeverity.warning, r.layoutRect,
            regionId: r.id, detail: s.toStringAsFixed(0)));
      }
    }
    // Inconsistent fonts between speech balloons.
    final speech = lettered.where((r) => r.type == RegionType.speech).toList();
    if (speech.length >= 3) {
      final counts = <String, int>{};
      for (final r in speech) {
        final k = '${r.style.fontFamily}|${r.style.bold}';
        counts[k] = (counts[k] ?? 0) + 1;
      }
      final top = counts.entries.reduce((a, b) => a.value >= b.value ? a : b);
      if (top.value >= speech.length * 0.6) {
        for (final r in speech) {
          if ('${r.style.fontFamily}|${r.style.bold}' != top.key) {
            out.add(PageIssue(IssueKind.inconsistentStyle, IssueSeverity.info, r.layoutRect,
                regionId: r.id, detail: top.key));
          }
        }
      }
    }
    return out;
  }

  // ---- repairs --------------------------------------------------------------

  TextRegion? _region(ComicPage page, String? id) {
    if (id == null) return null;
    for (final r in page.regions) {
      if (r.id == id) return r;
    }
    return null;
  }

  /// Image repair operations for the approved image issues.
  List<RepairOp> repairOps(ComicPage page, List<PageIssue> issues) {
    final ops = <RepairOp>[];
    for (final i in issues) {
      final r = _region(page, i.regionId);
      final bubble = r?.bubbleRect ?? i.area.inflate(8);
      final inBubble = r?.fillColor != null;
      switch (i.kind) {
        case IssueKind.textRemnant:
          ops.add(RepairOp(RepairKind.reclean, r?.textRect ?? i.area, bubble, inBubble));
        case IssueKind.strayMark:
          ops.add(RepairOp(RepairKind.removeMarks, i.area, bubble, true));
        case IssueKind.unevenFill:
          ops.add(RepairOp(RepairKind.flatten, r?.textRect ?? i.area, bubble, true));
        case IssueKind.borderDamage:
        case IssueKind.artworkDamage:
          ops.add(RepairOp(RepairKind.restore, i.area, bubble, inBubble));
        default:
          break;
      }
    }
    return ops;
  }

  /// Makes the lettering of [r] fit its balloon without changing the words:
  /// auto-fit first, then the full balloon area. Returns true when it fits.
  static bool fitRegion(TextRegion r) {
    if (letteringFits(r)) return true;
    r.style.autoFit = true;
    if (letteringFits(r)) return true;
    r.layoutRect = layoutFor(r.bubbleRect, r.textRect, r.type, _rectangular(r));
    return letteringFits(r);
  }

  /// Auto-fits every bubble of [page]; returns the regions that still do
  /// not fit (they need a shorter translation or manual editing).
  static List<TextRegion> fitPage(ComicPage page) => [
        for (final r in page.regions)
          if (r.translate && r.translation.trim().isNotEmpty && !fitRegion(r)) r,
      ];

  /// Applies the lettering / translation-text repairs that need no engine.
  /// Returns how many were applied.
  int applyLayoutFixes(ComicPage page, List<PageIssue> issues) {
    int n = 0;
    for (final i in issues) {
      final r = _region(page, i.regionId);
      if (r == null) continue;
      switch (i.kind) {
        case IssueKind.overflow:
          if (fitRegion(r)) n++;
        case IssueKind.outsideBubble:
          final inner = r.bubbleRect.deflate(r.bubbleRect.shortestSide * 0.05);
          final clipped = r.layoutRect.intersect(inner);
          r.layoutRect = clipped.width > 12 && clipped.height > 12
              ? clipped
              : layoutFor(r.bubbleRect, r.textRect, r.type, _rectangular(r));
          r.style.autoFit = true;
          n++;
        case IssueKind.misaligned:
          final shift = r.bubbleRect.center - r.layoutRect.center;
          var moved = r.layoutRect.shift(shift);
          if (moved.width > r.bubbleRect.width || moved.height > r.bubbleRect.height) {
            moved = layoutFor(r.bubbleRect, r.textRect, r.type, _rectangular(r));
          }
          r.layoutRect = moved;
          n++;
        case IssueKind.tooSmall:
          r.layoutRect = layoutFor(r.bubbleRect, r.textRect, r.type, _rectangular(r));
          r.style.autoFit = true;
          n++;
        case IssueKind.overlap:
          final other = _region(page, i.detail);
          r.layoutRect = layoutFor(r.bubbleRect, r.textRect, r.type, _rectangular(r));
          if (other != null) {
            other.layoutRect =
                layoutFor(other.bubbleRect, other.textRect, other.type, _rectangular(other));
            // Still overlapping (balloons touch): split the shared area.
            final inter = r.layoutRect.intersect(other.layoutRect);
            if (inter.width > 0 && inter.height > 0) {
              final horizontal = inter.width < inter.height;
              if (horizontal) {
                final mid = inter.center.dx;
                if (r.layoutRect.center.dx < other.layoutRect.center.dx) {
                  r.layoutRect = Rect.fromLTRB(r.layoutRect.left, r.layoutRect.top, mid - 2, r.layoutRect.bottom);
                  other.layoutRect = Rect.fromLTRB(mid + 2, other.layoutRect.top, other.layoutRect.right, other.layoutRect.bottom);
                } else {
                  other.layoutRect = Rect.fromLTRB(other.layoutRect.left, other.layoutRect.top, mid - 2, other.layoutRect.bottom);
                  r.layoutRect = Rect.fromLTRB(mid + 2, r.layoutRect.top, r.layoutRect.right, r.layoutRect.bottom);
                }
              } else {
                final mid = inter.center.dy;
                if (r.layoutRect.center.dy < other.layoutRect.center.dy) {
                  r.layoutRect = Rect.fromLTRB(r.layoutRect.left, r.layoutRect.top, r.layoutRect.right, mid - 2);
                  other.layoutRect = Rect.fromLTRB(other.layoutRect.left, mid + 2, other.layoutRect.right, other.layoutRect.bottom);
                } else {
                  other.layoutRect = Rect.fromLTRB(other.layoutRect.left, other.layoutRect.top, other.layoutRect.right, mid - 2);
                  r.layoutRect = Rect.fromLTRB(r.layoutRect.left, mid + 2, r.layoutRect.right, r.layoutRect.bottom);
                }
              }
            }
            other.style.autoFit = true;
          }
          r.style.autoFit = true;
          n++;
        case IssueKind.inconsistentStyle:
          final parts = i.detail.split('|');
          if (parts.length == 2) {
            r.style.fontFamily = parts[0];
            r.style.bold = parts[1] == 'true';
            n++;
          }
        case IssueKind.renderingProblem:
        case IssueKind.punctuation:
          r.translation = autoCorrectArabic(r.translation, arabicPunctuation: settings.arabicPunctuation);
          n++;
        default:
          break;
      }
    }
    return n;
  }

  /// Repairs [issues] (only those approved). Image repairs become one new
  /// version of the page; lettering repairs edit the regions; translation
  /// repairs use the configured translator. Failures of one kind of repair
  /// never undo the others.
  Future<String?> applyFixes(Project p, ComicPage page, List<PageIssue> issues,
      {String? adoptPreview}) async {
    final todo = issues.where((i) => i.approved && i.autoFix).toList();
    String? error;
    // 1. Translation repairs first (they change the text that is laid out).
    final missing = todo
        .where((i) => i.kind == IssueKind.missingTranslation || i.kind == IssueKind.untranslatedText)
        .map((i) => i.regionId)
        .whereType<String>()
        .toSet();
    final weak = todo
        .where((i) => i.kind == IssueKind.translationQuality)
        .map((i) => i.regionId)
        .whereType<String>()
        .toSet();
    if (missing.isNotEmpty || weak.isNotEmpty) {
      final provider = buildProvider(settings);
      try {
        if (missing.isNotEmpty) {
          await processor.translate(p, page, force: true, onlyIds: missing, provider: provider);
        }
        if (weak.isNotEmpty) {
          await processor.reviewTranslations(p, page, onlyIds: weak, provider: provider);
        }
      } catch (e) {
        error = '$e';
      } finally {
        await provider.dispose();
      }
    }
    // Lines that are still too long for their balloon after re-layout get a
    // shorter translation from the AI (keeping the meaning).
    final tooLong = todo
        .where((i) => i.kind == IssueKind.overflow)
        .map((i) => _region(page, i.regionId))
        .whereType<TextRegion>()
        .where((r) => !fitRegion(r))
        .map((r) => r.id)
        .toSet();
    if (tooLong.isNotEmpty && settings.translator == TranslatorKind.llm) {
      try {
        await processor.shortenTranslations(p, page, tooLong);
      } catch (e) {
        error ??= '$e';
      }
    }
    // 2. Removing the original text where nothing was cleaned yet.
    if (todo.any((i) => i.kind == IssueKind.notCleaned)) {
      await processor.autoClean(p, page);
    }
    // 3. Left-over lettering: the region is cleaned again by the text
    // removal engine, from its original pixels (precise mask, verified).
    final remnantRegions = {
      for (final i in todo.where((i) => i.kind == IssueKind.textRemnant))
        if (_region(page, i.regionId) case final r?) r.id: r
    };
    if (remnantRegions.isNotEmpty) {
      await processor.cleanRegions(p, page, remnantRegions.values.toList());
    }
    // 4. Other image repairs (as one new version).
    final imageIssues = todo
        .where((i) =>
            isImageIssue(i.kind) &&
            i.kind != IssueKind.notCleaned &&
            !(i.kind == IssueKind.textRemnant && remnantRegions.containsKey(i.regionId)))
        .toList();
    if (adoptPreview != null && imageIssues.isNotEmpty) {
      processor.adoptPreview(p, page, adoptPreview);
    } else {
      final ops = repairOps(page, imageIssues);
      if (ops.isNotEmpty) await processor.applyRepairs(p, page, ops);
    }
    // 5. Lettering repairs.
    applyLayoutFixes(page, todo);
    processor.store.touch(p);
    return error;
  }

  /// Inspect → repair → re-inspect. [issues] are the approved problems from
  /// an earlier inspection (review mode); when null everything auto-fixable
  /// is repaired (auto mode).
  Future<InspectionReport> repair(Project p, ComicPage page,
      {List<PageIssue>? issues,
      String? adoptPreview,
      bool image = true,
      bool translation = true,
      bool lettering = true}) async {
    final before = issues ??
        await inspect(p, page, image: image, translation: translation, lettering: lettering);
    final beforePath = processor.displayPath(p, page);
    final error = await applyFixes(p, page, before, adoptPreview: adoptPreview);
    final after = await inspect(p, page, image: image, translation: translation, lettering: lettering);
    final fixed = <PageIssue>[];
    final manual = <PageIssue>[];
    for (final i in before) {
      final still = after.any((a) => a.sameAs(i));
      if (!still && (i.approved && i.autoFix)) {
        fixed.add(i..status = IssueStatus.fixed);
      }
    }
    for (final a in after) {
      manual.add(a..status = IssueStatus.manual);
    }
    final afterPath = processor.displayPath(p, page);
    return InspectionReport(
      found: before,
      fixed: fixed,
      manual: manual,
      beforePath: beforePath == afterPath ? null : beforePath,
      afterPath: beforePath == afterPath ? null : afterPath,
      error: error,
    );
  }

  /// Writes the image repairs for [issues] to a preview file (not added to
  /// the history) so the user can compare before/after before approving.
  Future<String?> preview(Project p, ComicPage page, List<PageIssue> issues) async {
    final ops = repairOps(page, issues.where((i) => i.autoFix && isImageIssue(i.kind)).toList());
    if (ops.isEmpty) return null;
    return processor.applyRepairs(p, page, ops, preview: true);
  }
}
