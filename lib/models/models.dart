import 'dart:math' as math;
import 'dart:ui' show Rect, Color, Offset;

/// Generates short unique ids without external packages.
String newId() {
  final r = math.Random();
  final t = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
  final s = List.generate(6, (_) => r.nextInt(36).toRadixString(36)).join();
  return '$t$s';
}

Map<String, dynamic> rectToJson(Rect r) =>
    {'l': r.left, 't': r.top, 'r': r.right, 'b': r.bottom};

Rect rectFromJson(dynamic j) {
  final m = (j as Map).cast<String, dynamic>();
  return Rect.fromLTRB((m['l'] as num).toDouble(), (m['t'] as num).toDouble(),
      (m['r'] as num).toDouble(), (m['b'] as num).toDouble());
}

/// Kind of a detected text region.
enum RegionType { speech, caption, sfx, other }

RegionType regionTypeFrom(String? s) => RegionType.values
    .firstWhere((e) => e.name == s, orElse: () => RegionType.speech);

enum TextAlignment { right, center, left, justify }

/// Style of the Arabic lettering placed inside a region.
class LetterStyle {
  String fontFamily;
  bool autoFit;
  double fontSize; // in image pixels
  double lineHeight; // multiplier
  TextAlignment align;
  bool bold;
  bool italic;
  int color; // ARGB
  int strokeColor;
  double strokeWidth; // in image pixels, 0 = none

  LetterStyle({
    this.fontFamily = 'Tajawal',
    this.autoFit = true,
    this.fontSize = 32,
    this.lineHeight = 1.15,
    this.align = TextAlignment.center,
    this.bold = true,
    this.italic = false,
    this.color = 0xFF000000,
    this.strokeColor = 0xFFFFFFFF,
    this.strokeWidth = 0,
  });

  Color get textColor => Color(color);
  Color get outlineColor => Color(strokeColor);

  LetterStyle copy() => LetterStyle.fromJson(toJson());

  Map<String, dynamic> toJson() => {
        'font': fontFamily,
        'auto': autoFit,
        'size': fontSize,
        'lh': lineHeight,
        'align': align.name,
        'bold': bold,
        'italic': italic,
        'color': color,
        'sColor': strokeColor,
        'sWidth': strokeWidth,
      };

  factory LetterStyle.fromJson(Map<String, dynamic> j) => LetterStyle(
        fontFamily: j['font'] as String? ?? 'Tajawal',
        autoFit: j['auto'] as bool? ?? true,
        fontSize: (j['size'] as num?)?.toDouble() ?? 32,
        lineHeight: (j['lh'] as num?)?.toDouble() ?? 1.15,
        align: TextAlignment.values.firstWhere((e) => e.name == j['align'],
            orElse: () => TextAlignment.center),
        bold: j['bold'] as bool? ?? true,
        italic: j['italic'] as bool? ?? false,
        color: j['color'] as int? ?? 0xFF000000,
        strokeColor: j['sColor'] as int? ?? 0xFFFFFFFF,
        strokeWidth: (j['sWidth'] as num?)?.toDouble() ?? 0,
      );
}

/// A detected (or manually drawn) text region on a page.
/// How the original text of a region is removed.
/// auto       – choose the safest method (white fill for clean balloons,
///              artwork restoration elsewhere, ask when unsure);
/// restore    – reconstruct the artwork behind the text;
/// whiteFill  – empty the balloon interior (outline, shape and tail kept);
/// keep       – leave the original text untouched.
enum CleanMethod { auto, restore, whiteFill, keep }

/// Result of the last cleaning of a region.
/// ok – cleaned and verified; offered – the result was not reliable, so the
/// original was kept and alternatives are offered; needsBubble – the balloon
/// outline could not be found, the user should tap / select it; kept – the
/// user chose to keep the text; failed – the chosen method could not run;
/// review – applied, but the check was not sure: waits for the user's
/// approval (approve keeps it, reject brings the original back).
enum CleanStatus { none, ok, offered, needsBubble, kept, failed, review }

class TextRegion {
  String id;
  RegionType type;

  /// Area of the bubble/balloon (or the text area when no bubble was found).
  Rect bubbleRect;

  /// Tight box around the original English text (used for cleaning).
  Rect textRect;

  /// Box where the Arabic lettering is placed.
  Rect layoutRect;

  String sourceText;
  String translation;
  List<String> alternatives;

  /// Notes on alternatives (text → note), e.g. what a shorter version
  /// leaves out ("" = keeps the meaning).
  Map<String, String> altNotes;

  /// Whether the region should be translated / lettered.
  bool translate;

  /// Whether the original text should be removed when cleaning.
  bool clean;

  /// Manually created by the user.
  bool manual;

  /// Bubble background colour estimated during detection (ARGB) or null.
  int? fillColor;
  LetterStyle style;

  /// Who says the line (from the AI scene analysis), may be empty.
  String speaker;

  CleanMethod cleanMethod;
  CleanStatus cleanStatus;

  /// Confidence (0–1) of the last cleaning result.
  double? cleanConfidence;

  /// What the engine found the lettering to be on (whiteBubble, colorBubble,
  /// shadedBubble, overArt, sfx) and its notes from the last check.
  String? cleanKind;
  List<String> cleanIssues;

  /// Point inside the balloon chosen by the user (image coordinates).
  Offset? bubbleSeed;

  /// Real inner shape of the balloon: for [shapeRows] evenly spaced rows
  /// across [bubbleRect], the left and right edge of the interior (image
  /// coordinates; NaN = no interior on that row). Empty = unknown, the
  /// lettering then assumes a rounded balloon.
  List<double> shape;
  static const shapeRows = 32;

  /// OCR boxes of the single letters (or words / lines). The lettering mask
  /// is built only inside these. Empty for manual regions → [textRect].
  List<Rect> letterRects;

  /// Translation quality 0–10 from the review / quality check (null = not checked).
  int? qaScore;

  /// Problems the review found (already corrected where possible).
  List<String> qaNotes;

  TextRegion({
    String? id,
    this.type = RegionType.speech,
    required this.bubbleRect,
    required this.textRect,
    Rect? layoutRect,
    this.sourceText = '',
    this.translation = '',
    List<String>? alternatives,
    this.translate = true,
    this.clean = true,
    this.manual = false,
    this.fillColor,
    LetterStyle? style,
    this.speaker = '',
    this.cleanMethod = CleanMethod.auto,
    this.cleanStatus = CleanStatus.none,
    this.cleanConfidence,
    this.cleanKind,
    List<String>? cleanIssues,
    this.bubbleSeed,
    List<Rect>? letterRects,
    List<double>? shape,
    Map<String, String>? altNotes,
    this.qaScore,
    List<String>? qaNotes,
  })  : id = id ?? newId(),
        layoutRect = layoutRect ?? textRect,
        alternatives = alternatives ?? [],
        letterRects = letterRects ?? [],
        shape = shape ?? [],
        altNotes = altNotes ?? {},
        cleanIssues = cleanIssues ?? [],
        qaNotes = qaNotes ?? [],
        style = style ?? LetterStyle();

  TextRegion copy() => TextRegion.fromJson(toJson());

  Map<String, dynamic> toJson() => {
        'id': id,
        'type': type.name,
        'bubble': rectToJson(bubbleRect),
        'text': rectToJson(textRect),
        'layout': rectToJson(layoutRect),
        'src': sourceText,
        'tr': translation,
        'alts': alternatives,
        'translate': translate,
        'clean': clean,
        'manual': manual,
        'fill': fillColor,
        'style': style.toJson(),
        if (speaker.isNotEmpty) 'spk': speaker,
        if (cleanMethod != CleanMethod.auto) 'cm': cleanMethod.name,
        if (cleanStatus != CleanStatus.none) 'cs': cleanStatus.name,
        if (cleanConfidence != null) 'cc': cleanConfidence,
        if (cleanKind != null) 'ck': cleanKind,
        if (cleanIssues.isNotEmpty) 'ci': cleanIssues,
        if (bubbleSeed != null) 'seed': [bubbleSeed!.dx, bubbleSeed!.dy],
        if (altNotes.isNotEmpty) 'an': altNotes,
        if (shape.isNotEmpty) 'shp': [for (final v in shape) v.isNaN ? null : double.parse(v.toStringAsFixed(1))],
        if (letterRects.isNotEmpty) 'lr': [for (final r in letterRects) rectToJson(r)],
        if (qaScore != null) 'qa': qaScore,
        if (qaNotes.isNotEmpty) 'qaN': qaNotes,
      };

  factory TextRegion.fromJson(Map<String, dynamic> j) => TextRegion(
        id: j['id'] as String?,
        type: regionTypeFrom(j['type'] as String?),
        bubbleRect: rectFromJson(j['bubble']),
        textRect: rectFromJson(j['text']),
        layoutRect: rectFromJson(j['layout']),
        sourceText: j['src'] as String? ?? '',
        translation: j['tr'] as String? ?? '',
        alternatives:
            (j['alts'] as List?)?.map((e) => e.toString()).toList() ?? [],
        translate: j['translate'] as bool? ?? true,
        clean: j['clean'] as bool? ?? true,
        manual: j['manual'] as bool? ?? false,
        fillColor: j['fill'] as int?,
        style: j['style'] is Map
            ? LetterStyle.fromJson((j['style'] as Map).cast<String, dynamic>())
            : null,
        speaker: j['spk'] as String? ?? '',
        letterRects: [for (final r in (j['lr'] as List? ?? const [])) rectFromJson(r)],
        altNotes: {for (final e in ((j['an'] as Map?) ?? const {}).entries) '${e.key}': '${e.value}'},
        shape: [for (final v in (j['shp'] as List? ?? const [])) v == null ? double.nan : (v as num).toDouble()],
        cleanMethod: CleanMethod.values.firstWhere((e) => e.name == j['cm'], orElse: () => CleanMethod.auto),
        cleanStatus: CleanStatus.values.firstWhere((e) => e.name == j['cs'], orElse: () => CleanStatus.none),
        cleanConfidence: (j['cc'] as num?)?.toDouble(),
        cleanKind: j['ck'] as String?,
        cleanIssues: [for (final v in (j['ci'] as List? ?? const [])) '$v'],
        bubbleSeed: j['seed'] is List && (j['seed'] as List).length == 2
            ? Offset(((j['seed'] as List)[0] as num).toDouble(), ((j['seed'] as List)[1] as num).toDouble())
            : null,
        qaScore: j['qa'] as int?,
        qaNotes: (j['qaN'] as List?)?.map((e) => e.toString()).toList(),
      );
}

/// Processing stage reached by a page.
enum PageStage { imported, detected, translated, cleaned, lettered }

PageStage stageFrom(String? s) => PageStage.values
    .firstWhere((e) => e.name == s, orElse: () => PageStage.imported);

/// Last part of a path on any platform ("C:\\x\\a.png", "/x/a.png", ZIP
/// entries "dir/a.png" → "a.png").
String fileNameOf(String path) {
  final i = path.lastIndexOf(RegExp(r'[/\\]'));
  return i < 0 ? path : path.substring(i + 1);
}

/// Shape of a white cover.
/// brush – a finger stroke (points + radius); rect / ellipse – a box;
/// polygon – a closed outline (polygon or freehand selection).
enum CoverShape { brush, rect, ellipse, polygon }

/// One white cover (or cover eraser) on a page. Covers are a separate,
/// non-destructive layer drawn over the page image in their order: a cover
/// paints white, an eraser ([erase]) removes earlier covers where it goes.
/// The page image itself is never modified.
class CoverOp {
  String id;
  CoverShape shape;
  bool erase;

  /// Image coordinates. brush: the stroke; polygon: the outline;
  /// rect / ellipse: two opposite corners.
  List<Offset> points;
  double radius; // brush only
  double opacity; // 0..1
  int color; // ARGB, white by default

  CoverOp({
    String? id,
    required this.shape,
    required this.points,
    this.erase = false,
    this.radius = 12,
    this.opacity = 1,
    this.color = 0xFFFFFFFF,
  }) : id = id ?? newId();

  Rect get bounds {
    if (points.isEmpty) return Rect.zero;
    var r = Rect.fromPoints(points.first, points.first);
    for (final p in points) {
      r = r.expandToInclude(Rect.fromPoints(p, p));
    }
    return shape == CoverShape.brush ? r.inflate(radius) : r;
  }

  /// Moves the cover by [d].
  void move(Offset d) => points = [for (final p in points) p + d];

  /// Maps the cover from bounds [from] to [to] (resize / move).
  void reshape(Rect from, Rect to) {
    final f = shape == CoverShape.brush ? from.deflate(radius) : from;
    final t = shape == CoverShape.brush ? to.deflate(radius) : to;
    final sx = f.width.abs() < 1e-6 ? 1.0 : t.width / f.width;
    final sy = f.height.abs() < 1e-6 ? 1.0 : t.height / f.height;
    points = [for (final p in points) Offset(t.left + (p.dx - f.left) * sx, t.top + (p.dy - f.top) * sy)];
    if (shape == CoverShape.brush) radius = (radius * ((sx.abs() + sy.abs()) / 2)).clamp(1.0, 2000.0);
  }

  CoverOp copy() => CoverOp.fromJson(toJson());

  Map<String, dynamic> toJson() => {
        'id': id,
        's': shape.name,
        if (erase) 'e': true,
        'p': [for (final p in points) ...[p.dx, p.dy]],
        if (shape == CoverShape.brush) 'r': radius,
        if (opacity != 1) 'o': opacity,
        if (color != 0xFFFFFFFF) 'c': color,
      };

  factory CoverOp.fromJson(Map<String, dynamic> j) {
    final raw = (j['p'] as List? ?? const []).map((e) => (e as num).toDouble()).toList();
    return CoverOp(
      id: j['id'] as String?,
      shape: CoverShape.values.firstWhere((e) => e.name == j['s'], orElse: () => CoverShape.polygon),
      erase: j['e'] as bool? ?? false,
      points: [for (int i = 0; i + 1 < raw.length; i += 2) Offset(raw[i], raw[i + 1])],
      radius: (j['r'] as num?)?.toDouble() ?? 12,
      opacity: (j['o'] as num?)?.toDouble() ?? 1,
      color: j['c'] as int? ?? 0xFFFFFFFF,
    );
  }
}

class ComicPage {
  String id;

  /// Relative path (inside the project folder) of the untouched original.
  String originalFile;
  int width;
  int height;

  /// Relative paths of the cleaned versions. Index [cleanIndex] is current;
  /// -1 means "no cleaning yet" (the original is shown).
  List<String> cleanVersions;
  int cleanIndex;
  List<TextRegion> regions;
  PageStage stage;
  String? error;

  /// White covers: a separate layer over the image (non-destructive).
  List<CoverOp> covers;

  ComicPage({
    String? id,
    required this.originalFile,
    required this.width,
    required this.height,
    List<String>? cleanVersions,
    this.cleanIndex = -1,
    List<TextRegion>? regions,
    this.stage = PageStage.imported,
    this.error,
    List<CoverOp>? covers,
  })  : id = id ?? newId(),
        cleanVersions = cleanVersions ?? [],
        regions = regions ?? [],
        covers = covers ?? [];

  String? get currentCleanFile =>
      cleanIndex >= 0 && cleanIndex < cleanVersions.length
          ? cleanVersions[cleanIndex]
          : null;

  Map<String, dynamic> toJson() => {
        'id': id,
        'orig': originalFile,
        'w': width,
        'h': height,
        'cleanVersions': cleanVersions,
        'cleanIndex': cleanIndex,
        'regions': regions.map((r) => r.toJson()).toList(),
        'stage': stage.name,
        'error': error,
        if (covers.isNotEmpty) 'covers': [for (final c in covers) c.toJson()],
      };

  factory ComicPage.fromJson(Map<String, dynamic> j) => ComicPage(
        id: j['id'] as String?,
        originalFile: j['orig'] as String,
        width: j['w'] as int,
        height: j['h'] as int,
        cleanVersions: (j['cleanVersions'] as List?)
                ?.map((e) => e.toString())
                .toList() ??
            [],
        cleanIndex: j['cleanIndex'] as int? ?? -1,
        regions: (j['regions'] as List?)
                ?.map((e) =>
                    TextRegion.fromJson((e as Map).cast<String, dynamic>()))
                .toList() ??
            [],
        stage: stageFrom(j['stage'] as String?),
        error: j['error'] as String?,
        covers: [
          for (final c in (j['covers'] as List? ?? const []))
            CoverOp.fromJson((c as Map).cast<String, dynamic>())
        ],
      );
}

class Chapter {
  String id;
  String name;
  List<ComicPage> pages;

  Chapter({String? id, required this.name, List<ComicPage>? pages})
      : id = id ?? newId(),
        pages = pages ?? [];

  /// 0..1 progress: lettered pages count fully, other stages partially.
  double get progress {
    if (pages.isEmpty) return 0;
    double sum = 0;
    for (final p in pages) {
      sum += p.stage.index / PageStage.lettered.index;
    }
    return sum / pages.length;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'pages': pages.map((p) => p.toJson()).toList(),
      };

  factory Chapter.fromJson(Map<String, dynamic> j) => Chapter(
        id: j['id'] as String?,
        name: j['name'] as String? ?? 'Chapter',
        pages: (j['pages'] as List?)
                ?.map((e) =>
                    ComicPage.fromJson((e as Map).cast<String, dynamic>()))
                .toList() ??
            [],
      );
}

class Project {
  String id;
  String name;
  DateTime createdAt;
  DateTime updatedAt;
  List<Chapter> chapters;

  Project({
    String? id,
    required this.name,
    DateTime? createdAt,
    DateTime? updatedAt,
    List<Chapter>? chapters,
  })  : id = id ?? newId(),
        createdAt = createdAt ?? DateTime.now(),
        updatedAt = updatedAt ?? DateTime.now(),
        chapters = chapters ?? [];

  int get pageCount => chapters.fold(0, (a, c) => a + c.pages.length);

  double get progress {
    final n = pageCount;
    if (n == 0) return 0;
    double sum = 0;
    for (final c in chapters) {
      sum += c.progress * c.pages.length;
    }
    return sum / n;
  }

  ComicPage? get coverPage {
    for (final c in chapters) {
      if (c.pages.isNotEmpty) return c.pages.first;
    }
    return null;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'created': createdAt.toIso8601String(),
        'updated': updatedAt.toIso8601String(),
        'chapters': chapters.map((c) => c.toJson()).toList(),
        'v': 1,
      };

  factory Project.fromJson(Map<String, dynamic> j) => Project(
        id: j['id'] as String?,
        name: j['name'] as String? ?? 'Project',
        createdAt: DateTime.tryParse(j['created'] as String? ?? ''),
        updatedAt: DateTime.tryParse(j['updated'] as String? ?? ''),
        chapters: (j['chapters'] as List?)
                ?.map(
                    (e) => Chapter.fromJson((e as Map).cast<String, dynamic>()))
                .toList() ??
            [],
      );
}
