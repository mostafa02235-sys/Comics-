import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../engine/cleaner.dart';
import '../../engine/lettering.dart';
import '../../l10n.dart';
import '../../models/models.dart';
import '../../services/page_doctor.dart';
import '../dialogs.dart';
import '../theme.dart';
import 'editor_controller.dart';

Color regionColor(RegionType t) {
  switch (t) {
    case RegionType.speech:
      return AppColors.accent2;
    case RegionType.caption:
      return AppColors.warning;
    case RegionType.sfx:
      return AppColors.pink;
    case RegionType.other:
      return AppColors.success;
  }
}

/// Decoding limits so huge pages (e.g. long webtoon strips) stay within
/// memory and GPU texture limits; geometry always stays in full-res pixels.
int? decodeWidthFor(ComicPage p) {
  const maxPixels = 24e6;
  const maxSide = 8192;
  double f = 1;
  final px = p.width * p.height.toDouble();
  if (px > maxPixels) f = math.sqrt(maxPixels / px);
  final longSide = math.max(p.width, p.height) * f;
  if (longSide > maxSide) f *= maxSide / longSide;
  return f < 0.999 ? math.max(1, (p.width * f).round()) : null;
}

class PageCanvas extends StatefulWidget {
  final EditorController c;
  final EdgeInsets viewPadding;
  const PageCanvas({super.key, required this.c, required this.viewPadding});
  @override
  State<PageCanvas> createState() => _PageCanvasState();
}

class _PageCanvasState extends State<PageCanvas> {
  final _tc = TransformationController();
  String? _fittedFor;
  Size _viewport = Size.zero;
  double _scale = 1;
  Offset? _draftStart;

  @override
  void initState() {
    super.initState();
    _tc.addListener(_onTransform);
  }

  @override
  void dispose() {
    _tc.removeListener(_onTransform);
    _tc.dispose();
    super.dispose();
  }

  void _onTransform() {
    final s = _tc.value.getMaxScaleOnAxis();
    if ((s - _scale).abs() / _scale > 0.02) setState(() => _scale = s);
  }

  void _fit() {
    final page = widget.c.page;
    final pad = widget.viewPadding;
    final avail = Size(_viewport.width - pad.horizontal, _viewport.height - pad.vertical);
    if (avail.width <= 0 || avail.height <= 0) return;
    double s = math.min(avail.width / page.width, avail.height / page.height);
    // Very tall pages (webtoons): fit width instead and start at the top.
    final tall = page.height / page.width > 2.5;
    if (tall) s = avail.width / page.width;
    final dx = pad.left + (avail.width - page.width * s) / 2;
    final dy = tall ? pad.top : pad.top + (avail.height - page.height * s) / 2;
    _tc.value = Matrix4.identity()
      ..setEntry(0, 0, s)
      ..setEntry(1, 1, s)
      ..setEntry(0, 3, dx)
      ..setEntry(1, 3, dy);
    _scale = s;
  }

  double get _hs => 24 / _scale; // handle size in image pixels

  // White cover gesture in progress.
  Offset? _coverDragStart;
  final List<Offset> _coverPath = [];

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final page = c.page;
    return LayoutBuilder(builder: (context, box) {
      _viewport = box.biggest;
      if (_fittedFor != page.id) {
        _fittedFor = page.id;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) setState(_fit);
        });
      }
      final w = page.width.toDouble(), h = page.height.toDouble();
      final cacheW = decodeWidthFor(page);
      final selected = c.selected;
      final interactiveSelection = selected != null &&
          (c.mode == EditorMode.detect || c.mode == EditorMode.letter);
      final brushActive =
          c.mode == EditorMode.clean && (c.drawEnabled || c.eyedropper || c.pickingBubble || c.lasso);
      final drawingRegion = c.mode == EditorMode.detect && c.addingRegion;
      final coverMode = c.mode == EditorMode.cover && !c.preview;
      final lockPan = brushActive || drawingRegion || (coverMode && c.coverTool != CoverTool.select);

      return InteractiveViewer(
        transformationController: _tc,
        constrained: false,
        minScale: 0.02,
        maxScale: 12,
        panEnabled: !lockPan,
        boundaryMargin: const EdgeInsets.all(double.infinity),
        child: SizedBox(
          width: w,
          height: h,
          child: Stack(clipBehavior: Clip.none, children: [
            // Tap on empty page area clears the selection.
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: () => c.select(null),
                child: Image.file(
                  File(c.displayPath),
                  key: ValueKey(c.displayPath),
                  fit: BoxFit.fill,
                  cacheWidth: cacheW,
                  gaplessPlayback: true,
                  filterQuality: FilterQuality.medium,
                  errorBuilder: (_, e, _) => Container(
                      color: AppColors.surface2,
                      alignment: Alignment.center,
                      child: Text('$e', style: const TextStyle(color: AppColors.danger))),
                ),
              ),
            ),
            // White covers: their own layer over the image, under the text.
            if (page.covers.isNotEmpty || c.coverDraft != null || c.coverStroke.isNotEmpty)
              Positioned.fill(
                child: IgnorePointer(
                  child: CustomPaint(
                    painter: CoversPainter(
                      page.covers,
                      draft: coverMode ? c.coverDraft : null,
                      stroke: coverMode ? List.of(c.coverStroke) : const [],
                      strokeErase: c.coverTool == CoverTool.eraser,
                      strokeRadius: c.effectiveCoverBrush,
                      strokeOpacity: c.coverOpacity,
                      revision: c.revision,
                    ),
                  ),
                ),
              ),
            if (c.showLettering && c.mode != EditorMode.detect)
              Positioned.fill(
                child: IgnorePointer(
                  child: RepaintBoundary(
                    child: CustomPaint(painter: _LetteringPainter(page.regions, c.revision)),
                  ),
                ),
              ),
            if (c.mode == EditorMode.compare)
              Positioned.fill(
                child: IgnorePointer(
                  child: ClipRect(
                    clipper: _SplitClipper(c.compareSplit),
                    child: Image.file(File(c.originalPath),
                        fit: BoxFit.fill, cacheWidth: cacheW, gaplessPlayback: true),
                  ),
                ),
              ),
            if (c.mode == EditorMode.compare)
              Positioned(
                left: w * c.compareSplit - 1.5 / _scale,
                top: 0,
                bottom: 0,
                width: 3 / _scale,
                child: const IgnorePointer(child: ColoredBox(color: Colors.white)),
              ),
            if (c.showOriginal && c.mode != EditorMode.compare)
              Positioned.fill(
                child: IgnorePointer(
                  child: Image.file(File(c.originalPath),
                      fit: BoxFit.fill, cacheWidth: cacheW, gaplessPlayback: true),
                ),
              ),
            if (c.showMask && !c.showOriginal && c.maskPath != null)
              Positioned.fill(
                child: IgnorePointer(
                  child: ColorFiltered(
                    colorFilter: const ColorFilter.matrix(<double>[
                      0, 0, 0, 0, 240, //
                      0, 0, 0, 0, 40, //
                      0, 0, 0, 0, 60, //
                      0.55, 0, 0, 0, 0,
                    ]),
                    child: Image.file(File(c.maskPath!),
                        key: ValueKey(c.maskPath), fit: BoxFit.fill, cacheWidth: cacheW, gaplessPlayback: true),
                  ),
                ),
              ),
            if (!c.showOriginal && !c.preview) ..._regionOverlays(c, interactiveSelection),
            if (!c.showOriginal &&
                !c.preview &&
                c.showLettering &&
                (c.mode == EditorMode.letter || c.mode == EditorMode.translate))
              Positioned.fill(
                child: IgnorePointer(
                  child: CustomPaint(painter: _FitPainter(c.page.regions, _scale, c.revision)),
                ),
              ),
            if (!c.showOriginal &&
                !c.preview &&
                c.issues.isNotEmpty &&
                (c.mode == EditorMode.ai || c.mode == EditorMode.clean))
              Positioned.fill(
                child: IgnorePointer(
                  child: CustomPaint(painter: _IssuePainter(c.issues, _scale, c.revision)),
                ),
              ),
            if (brushActive) _brushLayer(c, w, h),
            if (drawingRegion) _draftLayer(c),
            if (coverMode && !c.showOriginal) ..._coverLayer(c, w, h),
          ]),
        ),
      );
    });
  }

  List<Widget> _regionOverlays(EditorController c, bool interactive) {
    final out = <Widget>[];
    if (c.mode == EditorMode.compare ||
        c.mode == EditorMode.ai ||
        c.mode == EditorMode.export ||
        c.mode == EditorMode.cover) {
      return out;
    }
    final layoutMode = c.mode == EditorMode.letter;
    final cleanMode = c.mode == EditorMode.clean;
    for (int i = 0; i < c.page.regions.length; i++) {
      final r = c.page.regions[i];
      final rect = layoutMode ? r.layoutRect : (cleanMode ? r.textRect : r.bubbleRect);
      final sel = r.id == c.selectedId;
      final color = cleanMode ? cleanStatusColor(r) : regionColor(r.type);
      final stroke = (sel ? 2.5 : 1.5) / _scale;
      if (cleanMode && !r.clean) continue;
      if (layoutMode && (!r.translate)) continue;
      out.add(Positioned.fromRect(
        rect: rect,
        child: GestureDetector(
          behavior: HitTestBehavior.translucent,
          onTap: () => c.select(r.id),
          onPanStart: sel && interactive ? (_) => c.checkpoint() : null,
          onPanUpdate: sel && interactive
              ? (d) => c.moveRegion(r, d.delta, layoutOnly: layoutMode)
              : null,
          onPanEnd: sel && interactive ? (_) => c.endGesture() : null,
          // Transparent text layer: in the lettering workspace the Arabic
          // text sits directly on the artwork — no fill and no box; only
          // the selected text box shows a thin outline while editing.
          child: Container(
            decoration: BoxDecoration(
              color: sel && !layoutMode ? color.withValues(alpha: 0.12) : null,
              border: layoutMode && !sel
                  ? null
                  : Border.all(
                      color: color.withValues(
                          alpha: cleanMode
                              ? (sel || r.cleanStatus != CleanStatus.none ? 0.9 : 0.35)
                              : (sel ? (layoutMode ? 0.8 : 1) : 0.75)),
                      width: layoutMode ? 1.2 / _scale : stroke),
              borderRadius: BorderRadius.circular(
                  r.type == RegionType.speech && !layoutMode ? rect.shortestSide * 0.2 : 2 / _scale),
            ),
          ),
        ),
      ));
      if (c.mode == EditorMode.detect) {
        // Reading-order badge.
        final bs = 22 / _scale;
        out.add(Positioned(
          left: rect.left - bs * 0.3,
          top: rect.top - bs * 0.3,
          width: bs,
          height: bs,
          child: IgnorePointer(
            child: Container(
              alignment: Alignment.center,
              decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              child: Text('${i + 1}',
                  style: TextStyle(
                      fontSize: 12 / _scale,
                      color: Colors.black,
                      fontWeight: FontWeight.w800,
                      height: 1)),
            ),
          ),
        ));
      }
      if (sel && interactive) out.addAll(_handles(c, r, rect, layoutMode, color));
    }
    return out;
  }

  List<Widget> _handles(
      EditorController c, TextRegion r, Rect rect, bool layoutOnly, Color color) {
    final hs = _hs;
    Widget handle(Alignment a, Rect Function(Rect, Offset) apply) {
      final pos = Offset(rect.left + rect.width * (a.x + 1) / 2,
          rect.top + rect.height * (a.y + 1) / 2);
      return Positioned(
        left: pos.dx - hs / 2,
        top: pos.dy - hs / 2,
        width: hs,
        height: hs,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanStart: (_) => c.checkpoint(),
          onPanUpdate: (d) {
            final cur = layoutOnly ? r.layoutRect : r.bubbleRect;
            c.resizeRegion(r, apply(cur, d.delta), layoutOnly: layoutOnly);
          },
          onPanEnd: (_) => c.endGesture(),
          child: Container(
            decoration: BoxDecoration(
              color: Colors.white,
              shape: BoxShape.circle,
              border: Border.all(color: color, width: 3 / _scale),
            ),
          ),
        ),
      );
    }

    return [
      handle(Alignment.topLeft,
          (x, d) => Rect.fromLTRB(x.left + d.dx, x.top + d.dy, x.right, x.bottom)),
      handle(Alignment.topRight,
          (x, d) => Rect.fromLTRB(x.left, x.top + d.dy, x.right + d.dx, x.bottom)),
      handle(Alignment.bottomLeft,
          (x, d) => Rect.fromLTRB(x.left + d.dx, x.top, x.right, x.bottom + d.dy)),
      handle(Alignment.bottomRight,
          (x, d) => Rect.fromLTRB(x.left, x.top, x.right + d.dx, x.bottom + d.dy)),
    ];
  }

  Offset _clampTo(Offset p, double w, double h) => Offset(p.dx.clamp(0, w), p.dy.clamp(0, h));

  /// White Cover mode: drawing / selection gestures, handles of the shape
  /// being drawn and of the selected cover.
  List<Widget> _coverLayer(EditorController c, double w, double h) {
    final out = <Widget>[];
    final tool = c.coverTool;
    final drawing = _coverPath;
    // 1. Gestures on the whole page.
    out.add(Positioned.fill(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: (d) {
          final p = _clampTo(d.localPosition, w, h);
          switch (tool) {
            case CoverTool.polygon:
              c.addPolygonPoint(p);
            case CoverTool.select:
              c.selectCoverAt(p);
            case CoverTool.brush || CoverTool.eraser:
              c.coverStroke
                ..clear()
                ..add(p);
              c.commitCoverStroke();
            default:
              break;
          }
        },
        onPanStart: tool == CoverTool.select || tool == CoverTool.polygon
            ? null
            : (d) {
                final p = _clampTo(d.localPosition, w, h);
                _coverDragStart = p;
                drawing
                  ..clear()
                  ..add(p);
                if (tool == CoverTool.brush || tool == CoverTool.eraser) {
                  c.coverStroke
                    ..clear()
                    ..add(p);
                  c.refresh();
                }
              },
        onPanUpdate: tool == CoverTool.select || tool == CoverTool.polygon
            ? null
            : (d) {
                final p = _clampTo(d.localPosition, w, h);
                switch (tool) {
                  case CoverTool.brush || CoverTool.eraser:
                    if (c.coverStroke.isEmpty || (c.coverStroke.last - p).distance > c.effectiveCoverBrush * 0.2) {
                      c.coverStroke.add(p);
                      c.refresh();
                    }
                  case CoverTool.rect || CoverTool.ellipse:
                    final a = _coverDragStart;
                    if (a != null) c.dragDraft(a, p);
                  case CoverTool.freehand:
                    if ((drawing.last - p).distance > 2 / _scale) {
                      drawing.add(p);
                      c.freehandDraft(drawing);
                    }
                  default:
                    break;
                }
              },
        onPanEnd: tool == CoverTool.select || tool == CoverTool.polygon
            ? null
            : (_) {
                if (tool == CoverTool.brush || tool == CoverTool.eraser) c.commitCoverStroke();
                _coverDragStart = null;
              },
        child: CustomPaint(painter: _CoverOutlinePainter(c.coverDraft, c.selectedCover, _scale, c.revision)),
      ),
    ));
    // 2. The shape being drawn: drag inside to move it, corners to adjust.
    final d = c.coverDraft;
    if (d != null) {
      final b = d.bounds;
      if (d.shape != CoverShape.polygon || d.points.length >= 3) {
        out.add(Positioned.fromRect(
          rect: b,
          child: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onPanUpdate: (e) => c.moveDraft(e.delta),
          ),
        ));
      }
      if (d.shape == CoverShape.rect || d.shape == CoverShape.ellipse) {
        for (final corner in [b.topLeft, b.topRight, b.bottomLeft, b.bottomRight]) {
          out.add(_handle(corner, (delta) {
            final r = c.coverDraft!.bounds;
            final nr = Rect.fromLTRB(
              corner == r.topLeft || corner == r.bottomLeft ? r.left + delta.dx : r.left,
              corner == r.topLeft || corner == r.topRight ? r.top + delta.dy : r.top,
              corner == r.topRight || corner == r.bottomRight ? r.right + delta.dx : r.right,
              corner == r.bottomLeft || corner == r.bottomRight ? r.bottom + delta.dy : r.bottom,
            );
            c.coverDraft!.points = [nr.topLeft, nr.bottomRight];
            c.refresh();
          }));
        }
      } else if (d.shape == CoverShape.polygon && d.points.length <= 40) {
        for (int i = 0; i < d.points.length; i++) {
          out.add(_handle(d.points[i], (delta) => c.moveDraftPoint(i, delta)));
        }
      }
    }
    // 3. The selected cover: move and resize.
    final sel = c.selectedCover;
    if (sel != null && tool == CoverTool.select) {
      final b = sel.bounds;
      out.add(Positioned.fromRect(
        rect: b,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanStart: (_) => c.checkpoint(),
          onPanUpdate: (e) => c.moveSelectedCover(e.delta),
          onPanEnd: (_) => c.endCoverEdit(),
        ),
      ));
      for (final corner in [b.topLeft, b.topRight, b.bottomLeft, b.bottomRight]) {
        out.add(_handle(corner, (delta) {
          final r = c.selectedCover!.bounds;
          final left = corner.dx <= r.center.dx, top = corner.dy <= r.center.dy;
          c.resizeSelectedCover(Rect.fromLTRB(
            left ? r.left + delta.dx : r.left,
            top ? r.top + delta.dy : r.top,
            left ? r.right : r.right + delta.dx,
            top ? r.bottom : r.bottom + delta.dy,
          ));
        }, onStart: c.checkpoint, onEnd: c.endCoverEdit));
      }
    }
    return out;
  }

  Widget _handle(Offset at, void Function(Offset delta) onMove, {VoidCallback? onStart, VoidCallback? onEnd}) {
    final s = _hs * 1.2;
    return Positioned(
      left: at.dx - s / 2,
      top: at.dy - s / 2,
      width: s,
      height: s,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanStart: onStart == null ? null : (_) => onStart(),
        onPanUpdate: (e) => onMove(e.delta),
        onPanEnd: onEnd == null ? null : (_) => onEnd(),
        child: Container(
          decoration: BoxDecoration(
            color: Colors.white,
            shape: BoxShape.circle,
            border: Border.all(color: AppColors.accent, width: 2.5 / _scale),
          ),
        ),
      ),
    );
  }

  Widget _brushLayer(EditorController c, double w, double h) {
    if (c.lasso) {
      return Positioned.fill(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanStart: (d) {
            c.lassoPts
              ..clear()
              ..add(d.localPosition);
            c.refresh();
          },
          onPanUpdate: (d) {
            final p = Offset(d.localPosition.dx.clamp(0, w), d.localPosition.dy.clamp(0, h));
            if ((c.lassoPts.last - p).distance > 3 / _scale) {
              c.lassoPts.add(p);
              c.refresh();
            }
          },
          onPanEnd: (_) => c.guard(() async {
            if (c.lassoPts.length < 3) return;
            final action = await showPolygonActions(context);
            if (action == null) {
              c.lassoPts.clear();
              c.refresh();
              return;
            }
            if (!context.mounted) return;
            final n = await c.applyPolygon(context.tr('applyingSelection'), action);
            if (context.mounted && action == PolyAction.removeText && n == 0) {
              showMessage(context, context.tr('noTextInSelection'), error: true);
            }
          }),
          child: CustomPaint(painter: _LassoPainter(List.of(c.lassoPts), _scale, c.revision)),
        ),
      );
    }
    return Positioned.fill(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapUp: c.pickingBubble
            ? (d) => c.guard(() async {
                  final ok = await c.pickBubbleAt(context.tr('whiteFilling'), d.localPosition);
                  if (!ok && context.mounted) showMessage(context, context.tr('noBubbleHere'), error: true);
                })
            : c.eyedropper
                ? (d) => c.guard(() => c.pickColorAt(d.localPosition))
                : null,
        onPanStart: c.eyedropper || c.pickingBubble
            ? null
            : (d) {
                c.currentStroke
                  ..clear()
                  ..add(d.localPosition);
                c.refresh();
              },
        onPanUpdate: c.eyedropper || c.pickingBubble
            ? null
            : (d) {
                final p = d.localPosition;
                if (c.currentStroke.isEmpty ||
                    (c.currentStroke.last - p).distance > c.effectiveBrush * 0.25) {
                  c.currentStroke.add(Offset(p.dx.clamp(0, w), p.dy.clamp(0, h)));
                  c.refresh();
                }
              },
        onPanEnd: c.eyedropper || c.pickingBubble ? null : (_) => c.guard(() => c.commitStroke(context.tr('applyingBrush'))),
        child: CustomPaint(
          painter: _StrokePainter(
              List.of(c.currentStroke), c.effectiveBrush, c.brushMode, c.paintColor, c.revision),
        ),
      ),
    );
  }

  Widget _draftLayer(EditorController c) {
    return Positioned.fill(
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanStart: (d) {
          _draftStart = d.localPosition;
          c.draftRect = Rect.fromPoints(d.localPosition, d.localPosition);
          c.refresh();
        },
        onPanUpdate: (d) {
          if (_draftStart == null) return;
          c.draftRect = Rect.fromPoints(_draftStart!, d.localPosition);
          c.refresh();
        },
        onPanEnd: (_) {
          final r = c.draftRect;
          _draftStart = null;
          if (r != null) c.guard(() => c.addRegion(r, context.tr('readingText')));
        },
        child: CustomPaint(painter: _DraftPainter(c.draftRect, _scale)),
      ),
    );
  }
}

class _SplitClipper extends CustomClipper<Rect> {
  final double split;
  _SplitClipper(this.split);
  @override
  Rect getClip(Size size) => Rect.fromLTWH(0, 0, size.width * split, size.height);
  @override
  bool shouldReclip(_SplitClipper old) => old.split != split;
}

class _LetteringPainter extends CustomPainter {
  final List<TextRegion> regions;
  final int revision;
  _LetteringPainter(this.regions, this.revision);
  @override
  void paint(Canvas canvas, Size size) => paintPageLettering(canvas, regions);
  @override
  bool shouldRepaint(_LetteringPainter old) =>
      old.revision != revision || !identical(old.regions, regions);
}

class _StrokePainter extends CustomPainter {
  final List<Offset> pts;
  final double radius;
  final BrushMode mode;
  final int color;
  final int revision;
  _StrokePainter(this.pts, this.radius, this.mode, this.color, this.revision);
  @override
  void paint(Canvas canvas, Size size) {
    if (pts.isEmpty) return;
    final Color c;
    switch (mode) {
      case BrushMode.heal:
        c = AppColors.accent2.withValues(alpha: 0.45);
      case BrushMode.paint:
        c = Color(color).withValues(alpha: 0.8);
      case BrushMode.restore:
        c = AppColors.pink.withValues(alpha: 0.45);
    }
    final paint = Paint()
      ..color = c
      ..strokeWidth = radius * 2
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    final path = Path()..moveTo(pts.first.dx, pts.first.dy);
    for (final p in pts.skip(1)) {
      path.lineTo(p.dx, p.dy);
    }
    if (pts.length == 1) {
      canvas.drawCircle(pts.first, radius, paint..style = PaintingStyle.fill);
    } else {
      canvas.drawPath(path, paint);
    }
  }

  @override
  bool shouldRepaint(_StrokePainter old) => true;
}

class _DraftPainter extends CustomPainter {
  final Rect? rect;
  final double scale;
  _DraftPainter(this.rect, this.scale);
  @override
  void paint(Canvas canvas, Size size) {
    final r = rect;
    if (r == null) return;
    canvas.drawRect(r, Paint()..color = AppColors.accent.withValues(alpha: 0.18));
    canvas.drawRect(
        r,
        Paint()
          ..color = AppColors.accent
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2 / scale);
  }

  @override
  bool shouldRepaint(_DraftPainter old) => true;
}

Color severityColor(IssueSeverity s) => switch (s) {
      IssueSeverity.error => AppColors.danger,
      IssueSeverity.warning => AppColors.warning,
      IssueSeverity.info => AppColors.accent2,
    };

/// Highlights the problems found by the inspection.
class _IssuePainter extends CustomPainter {
  final List<PageIssue> issues;
  final double scale;
  final int revision;
  _IssuePainter(this.issues, this.scale, this.revision);

  @override
  void paint(Canvas canvas, Size size) {
    for (final i in issues) {
      final col = severityColor(i.severity);
      final r = i.area.inflate(4 / scale);
      final rr = RRect.fromRectAndRadius(r, Radius.circular(6 / scale));
      canvas.drawRRect(rr, Paint()..color = col.withValues(alpha: 0.14));
      // Dashed outline.
      final paint = Paint()
        ..color = col
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2 / scale;
      final path = Path()..addRRect(rr);
      final dash = 8 / scale, gap = 5 / scale;
      for (final m in path.computeMetrics()) {
        double d = 0;
        while (d < m.length) {
          canvas.drawPath(m.extractPath(d, math.min(d + dash, m.length)), paint);
          d += dash + gap;
        }
      }
    }
  }

  @override
  bool shouldRepaint(_IssuePainter old) =>
      old.revision != revision || old.scale != scale || !identical(old.issues, issues);
}

/// Red dashed outline around bubbles whose Arabic text does not fit.
class _FitPainter extends CustomPainter {
  final List<TextRegion> regions;
  final double scale;
  final int revision;
  _FitPainter(this.regions, this.scale, this.revision);

  @override
  void paint(Canvas canvas, Size size) {
    for (final r in regions) {
      if (!r.translate || r.translation.trim().isEmpty || letteringFits(r)) continue;
      final rr = RRect.fromRectAndRadius(r.layoutRect.inflate(3 / scale), Radius.circular(8 / scale));
      final paint = Paint()
        ..color = AppColors.danger
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5 / scale;
      final path = Path()..addRRect(rr);
      for (final m in path.computeMetrics()) {
        double d = 0;
        while (d < m.length) {
          canvas.drawPath(m.extractPath(d, math.min(d + 7 / scale, m.length)), paint);
          d += 12 / scale;
        }
      }
      canvas.drawCircle(rr.outerRect.topRight, 9 / scale, Paint()..color = AppColors.danger);
      final tp = TextPainter(
        text: TextSpan(text: '!', style: TextStyle(color: const Color(0xFFFFFFFF), fontSize: 13 / scale, fontWeight: FontWeight.w900)),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, rr.outerRect.topRight - Offset(tp.width / 2, tp.height / 2));
      tp.dispose();
    }
  }

  @override
  bool shouldRepaint(_FitPainter old) => old.revision != revision || old.scale != scale;
}


/// Clean-mode colour of a region: green cleaned, amber needs a choice,
/// red balloon must be selected, grey original kept.
Color cleanStatusColor(TextRegion r) => switch (r.cleanStatus) {
      CleanStatus.ok => const Color(0xFF34C77B),
      CleanStatus.offered || CleanStatus.review => const Color(0xFFF2B33D),
      CleanStatus.needsBubble || CleanStatus.failed => const Color(0xFFE5484D),
      CleanStatus.kept => const Color(0xFF9AA0A6),
      CleanStatus.none => regionColor(r.type),
    };


class _LassoPainter extends CustomPainter {
  final List<Offset> pts;
  final double scale;
  final int revision;
  _LassoPainter(this.pts, this.scale, this.revision);
  @override
  void paint(Canvas canvas, Size size) {
    if (pts.length < 2) return;
    final path = Path()..moveTo(pts.first.dx, pts.first.dy);
    for (final p in pts.skip(1)) {
      path.lineTo(p.dx, p.dy);
    }
    path.close();
    canvas.drawPath(path, Paint()..color = AppColors.accent.withValues(alpha: 0.18));
    canvas.drawPath(
        path,
        Paint()
          ..color = AppColors.accent
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2 / scale);
  }

  @override
  bool shouldRepaint(_LassoPainter old) => old.revision != revision || old.pts.length != pts.length;
}

/// What to do with a drawn selection.
Future<PolyAction?> showPolygonActions(BuildContext context) => showModalBottomSheet<PolyAction>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          for (final (a, icon, key) in const [
            (PolyAction.removeText, Icons.format_clear_rounded, 'poly_removeText'),
            (PolyAction.rebuild, Icons.auto_fix_high_rounded, 'poly_rebuild'),
            (PolyAction.whiteFill, Icons.format_color_fill_rounded, 'poly_white'),
            (PolyAction.restoreOriginal, Icons.history_rounded, 'poly_restore'),
          ])
            ListTile(
              leading: Icon(icon),
              title: Text(context.tr(key)),
              subtitle: Text(context.tr('${key}Hint'), style: TextStyle(color: AppColors.textDim, fontSize: 12)),
              onTap: () => Navigator.pop(ctx, a),
            ),
        ]),
      ),
    );


/// Draws the white cover layer exactly like the export (covers in order in
/// their own layer; erasers remove what is below them in that layer).
class CoversPainter extends CustomPainter {
  final List<CoverOp> covers;
  final CoverOp? draft;
  final List<Offset> stroke;
  final bool strokeErase;
  final double strokeRadius, strokeOpacity;
  final int revision;
  CoversPainter(this.covers,
      {this.draft,
      this.stroke = const [],
      this.strokeErase = false,
      this.strokeRadius = 10,
      this.strokeOpacity = 1,
      this.revision = 0});

  static void paintOp(Canvas canvas, CoverOp c) {
    final paint = Paint()..isAntiAlias = true;
    if (c.erase) {
      paint
        ..blendMode = BlendMode.dstOut
        ..color = const Color(0xFF000000);
    } else {
      paint.color = Color(c.color).withValues(alpha: c.opacity.clamp(0.0, 1.0));
    }
    switch (c.shape) {
      case CoverShape.brush:
        if (c.points.length == 1) {
          canvas.drawCircle(c.points.first, c.radius, paint);
          return;
        }
        final path = Path()..moveTo(c.points.first.dx, c.points.first.dy);
        for (final p in c.points.skip(1)) {
          path.lineTo(p.dx, p.dy);
        }
        canvas.drawPath(
            path,
            paint
              ..style = PaintingStyle.stroke
              ..strokeWidth = c.radius * 2
              ..strokeCap = StrokeCap.round
              ..strokeJoin = StrokeJoin.round);
      case CoverShape.rect:
        if (c.points.length < 2) return;
        canvas.drawRect(Rect.fromPoints(c.points[0], c.points[1]), paint);
      case CoverShape.ellipse:
        if (c.points.length < 2) return;
        canvas.drawOval(Rect.fromPoints(c.points[0], c.points[1]), paint);
      case CoverShape.polygon:
        if (c.points.length < 3) return;
        final path = Path()..addPolygon(c.points, true);
        canvas.drawPath(path, paint);
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas.saveLayer(Offset.zero & size, Paint());
    for (final c in covers) {
      paintOp(canvas, c);
    }
    if (stroke.isNotEmpty) {
      paintOp(
          canvas,
          CoverOp(
              shape: CoverShape.brush,
              points: stroke,
              radius: strokeRadius,
              erase: strokeErase,
              opacity: strokeErase ? 1 : strokeOpacity));
    }
    final d = draft;
    if (d != null) paintOp(canvas, d);
    canvas.restore();
  }

  @override
  bool shouldRepaint(CoversPainter old) => true;
}

/// Dashed outline of the shape being drawn and frame of the selected cover.
class _CoverOutlinePainter extends CustomPainter {
  final CoverOp? draft, selected;
  final double scale;
  final int revision;
  _CoverOutlinePainter(this.draft, this.selected, this.scale, this.revision);
  @override
  void paint(Canvas canvas, Size size) {
    final line = Paint()
      ..color = AppColors.accent
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2 / scale;
    final d = draft;
    if (d != null) {
      final path = Path();
      switch (d.shape) {
        case CoverShape.rect:
          if (d.points.length > 1) path.addRect(Rect.fromPoints(d.points[0], d.points[1]));
        case CoverShape.ellipse:
          if (d.points.length > 1) path.addOval(Rect.fromPoints(d.points[0], d.points[1]));
        case CoverShape.polygon:
          if (d.points.length > 1) path.addPolygon(d.points, d.points.length > 2);
        case CoverShape.brush:
          break;
      }
      _dashed(canvas, path, line);
      for (final p in d.shape == CoverShape.polygon && d.points.length < 3 ? d.points : const <Offset>[]) {
        canvas.drawCircle(p, 4 / scale, Paint()..color = AppColors.accent);
      }
    }
    final s = selected;
    if (s != null) _dashed(canvas, Path()..addRect(s.bounds), line..color = AppColors.accent2);
  }

  void _dashed(Canvas canvas, Path path, Paint p) {
    final dash = 8 / scale, gap = 5 / scale;
    for (final m in path.computeMetrics()) {
      double t = 0;
      while (t < m.length) {
        canvas.drawPath(m.extractPath(t, math.min(m.length, t + dash)), p);
        t += dash + gap;
      }
    }
  }

  @override
  bool shouldRepaint(_CoverOutlinePainter old) => true;
}
