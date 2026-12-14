import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../l10n.dart';
import '../../models/models.dart';
import '../../services/page_doctor.dart';
import '../dialogs.dart';
import '../theme.dart';
import 'editor_controller.dart';
import 'page_canvas.dart' show severityColor;

/// Shows the result of AI INSPECT / AI COMIC CLEANUP / AUTO FIX.
///
/// * [issues] only: an inspection — the user can apply the recommended fixes.
/// * [reviewMode]: every repair can be approved or rejected; [previewPath]
///   holds the repaired image for the before/after comparison.
/// * [report]: the result of a repair run (found / fixed / needs attention).
Future<void> showInspectionSheet(BuildContext context, EditorController c,
    {List<PageIssue>? issues,
    InspectionReport? report,
    String? previewPath,
    bool reviewMode = false,
    required String title}) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => _ReportSheet(
      c: c,
      title: title,
      issues: issues ?? report?.found ?? const [],
      report: report,
      previewPath: previewPath,
      reviewMode: reviewMode,
    ),
  );
}

class _ReportSheet extends StatefulWidget {
  final EditorController c;
  final String title;
  final List<PageIssue> issues;
  final InspectionReport? report;
  final String? previewPath;
  final bool reviewMode;
  const _ReportSheet(
      {required this.c,
      required this.title,
      required this.issues,
      this.report,
      this.previewPath,
      required this.reviewMode});
  @override
  State<_ReportSheet> createState() => _ReportSheetState();
}

class _ReportSheetState extends State<_ReportSheet> {
  EditorController get c => widget.c;

  List<PageIssue> get _fixable => widget.issues.where((i) => i.autoFix).toList();

  Future<void> _apply() async {
    final nav = Navigator.of(context);
    final label = context.tr('repairing');
    final reportTitle = context.tr('cleanupReport');
    final approved = widget.issues;
    // The preview can be adopted as-is only when every image repair in it
    // was approved; otherwise the approved repairs are recomputed.
    final imageFixes = approved.where((i) => i.autoFix && isImageIssue(i.kind) && i.kind != IssueKind.notCleaned);
    final adopt = widget.previewPath != null && imageFixes.every((i) => i.approved) ? widget.previewPath : null;
    nav.pop();
    await c.guard(() async {
      final rep = await c.autoRepair(label,
          approved: approved, adoptPreview: adopt, imageOnly: widget.reviewMode);
      // This sheet is closed now; show the report from the navigator.
      final ctx = nav.context;
      if (ctx.mounted) await showInspectionSheet(ctx, c, report: rep, title: reportTitle);
    });
  }

  @override
  Widget build(BuildContext context) {
    final rep = widget.report;
    final issues = widget.issues;
    final groups = <IssueGroup, List<PageIssue>>{};
    final shown = rep == null ? issues : [...rep.fixed, ...rep.manual];
    for (final i in shown) {
      groups.putIfAbsent(i.group, () => []).add(i);
    }
    final before = rep?.beforePath ?? (widget.previewPath != null ? c.displayPath : null);
    final after = rep?.afterPath ?? widget.previewPath;
    final approvedCount = _fixable.where((i) => i.approved).length;

    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.82,
      minChildSize: 0.4,
      maxChildSize: 0.95,
      builder: (context, scroll) => Column(children: [
        Expanded(
          child: ListView(
            controller: scroll,
            padding: const EdgeInsets.fromLTRB(18, 0, 18, 12),
            children: [
              SectionHeader(widget.title, icon: Icons.auto_awesome_rounded),
              _Summary(issues: issues, report: rep),
              if (rep?.error != null) ...[
                const SizedBox(height: 10),
                _Note(icon: Icons.cloud_off_rounded, color: AppColors.warning, text: rep!.error!),
              ],
              if (before != null && after != null && before != after) ...[
                const SizedBox(height: 14),
                Text(context.tr('beforeAfter'),
                    style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
                const SizedBox(height: 8),
                _BeforeAfter(page: c.page, before: before, after: after),
              ],
              const SizedBox(height: 8),
              if (shown.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 28),
                  child: Column(children: [
                    Container(
                      width: 64,
                      height: 64,
                      decoration: BoxDecoration(
                          gradient: AppColors.tinted(AppColors.success), shape: BoxShape.circle),
                      child: const Icon(Icons.check_rounded, size: 36, color: Colors.white),
                    ),
                    const SizedBox(height: 12),
                    Text(context.tr('noProblems'),
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
                  ]),
                ),
              for (final g in IssueGroup.values)
                if (groups[g] != null) ...[
                  const SizedBox(height: 10),
                  Text(context.tr('group_${g.name}'),
                      style: const TextStyle(
                          color: AppColors.textDim, fontWeight: FontWeight.w800, fontSize: 12.5, letterSpacing: 0.4)),
                  const SizedBox(height: 6),
                  for (final i in groups[g]!)
                    _IssueTile(
                      issue: i,
                      c: c,
                      reviewMode: widget.reviewMode && rep == null,
                      previewPath: widget.previewPath,
                      onToggle: () => setState(() => i.approved = !i.approved),
                    ),
                ],
            ],
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
            child: rep != null
                ? Row(children: [
                    if (rep.fixed.isNotEmpty || rep.afterPath != null)
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: () {
                            c.undo();
                            Navigator.pop(context);
                            showMessage(context, context.tr('changesUndone'));
                          },
                          icon: const Icon(Icons.undo_rounded),
                          label: Text(context.tr('undoRepairs')),
                        ),
                      ),
                    if (rep.fixed.isNotEmpty || rep.afterPath != null) const SizedBox(width: 8),
                    Expanded(
                      child: GradientButton(
                        onPressed: () => Navigator.pop(context),
                        icon: Icons.check_rounded,
                        label: context.tr('doneButton'),
                      ),
                    ),
                  ])
                : GradientButton(
                    onPressed: approvedCount == 0 ? null : _apply,
                    icon: Icons.build_rounded,
                    label: (widget.reviewMode ? context.tr('applySelected') : context.tr('applyFixes'))
                        .replaceAll('{n}', '$approvedCount'),
                  ),
          ),
        ),
      ]),
    );
  }
}

class _Summary extends StatelessWidget {
  final List<PageIssue> issues;
  final InspectionReport? report;
  const _Summary({required this.issues, this.report});
  @override
  Widget build(BuildContext context) {
    Widget stat(String label, int n, Color color, IconData icon) => Expanded(
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
            margin: const EdgeInsets.symmetric(horizontal: 3),
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(color: color.withValues(alpha: 0.35)),
            ),
            child: Column(children: [
              Icon(icon, color: color, size: 20),
              const SizedBox(height: 4),
              Text('$n', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w900, color: color)),
              Text(label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11.5, color: AppColors.textDim)),
            ]),
          ),
        );
    final r = report;
    if (r != null) {
      return Row(children: [
        stat(context.tr('found'), r.found.length, AppColors.accent2, Icons.search_rounded),
        stat(context.tr('fixed'), r.fixed.length, AppColors.success, Icons.task_alt_rounded),
        stat(context.tr('needsAttention'), r.manual.length, AppColors.warning, Icons.back_hand_rounded),
      ]);
    }
    final errors = issues.where((i) => i.severity == IssueSeverity.error).length;
    final warnings = issues.where((i) => i.severity == IssueSeverity.warning).length;
    final fixable = issues.where((i) => i.autoFix).length;
    return Row(children: [
      stat(context.tr('errorsTitle'), errors, AppColors.danger, Icons.error_rounded),
      stat(context.tr('warnings'), warnings, AppColors.warning, Icons.warning_rounded),
      stat(context.tr('autoFixable'), fixable, AppColors.success, Icons.auto_fix_high_rounded),
    ]);
  }
}

class _Note extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String text;
  const _Note({required this.icon, required this.color, required this.text});
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
            color: color.withValues(alpha: 0.10), borderRadius: BorderRadius.circular(12)),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(icon, size: 18, color: color),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: const TextStyle(fontSize: 12.5, height: 1.4))),
        ]),
      );
}

class _IssueTile extends StatelessWidget {
  final PageIssue issue;
  final EditorController c;
  final bool reviewMode;
  final String? previewPath;
  final VoidCallback onToggle;
  const _IssueTile(
      {required this.issue,
      required this.c,
      required this.reviewMode,
      required this.previewPath,
      required this.onToggle});

  void _show(BuildContext context) {
    final mode = switch (issue.group) {
      IssueGroup.cleaning => EditorMode.clean,
      IssueGroup.translation => EditorMode.translate,
      IssueGroup.lettering => EditorMode.letter,
    };
    Navigator.pop(context);
    c.setMode(mode);
    if (issue.regionId != null) c.select(issue.regionId);
  }

  @override
  Widget build(BuildContext context) {
    final i = issue;
    final col = i.status == IssueStatus.fixed ? AppColors.success : severityColor(i.severity);
    final region = i.regionId == null
        ? null
        : c.page.regions.where((r) => r.id == i.regionId).firstOrNull;
    final detail = switch (i.kind) {
      IssueKind.translationQuality => i.detail,
      IssueKind.untranslatedText => i.detail,
      IssueKind.tooSmall => '${i.detail} px',
      IssueKind.notCleaned => context.tr('areasN').replaceAll('{n}', i.detail),
      _ => '',
    };
    final showCrop = isImageIssue(i.kind) && i.kind != IssueKind.notCleaned;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.surface2,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: col.withValues(alpha: 0.35)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Container(
            width: 30,
            height: 30,
            decoration: BoxDecoration(color: col.withValues(alpha: 0.18), borderRadius: BorderRadius.circular(10)),
            child: Icon(
                i.status == IssueStatus.fixed
                    ? Icons.check_rounded
                    : i.severity == IssueSeverity.error
                        ? Icons.error_outline_rounded
                        : i.severity == IssueSeverity.warning
                            ? Icons.warning_amber_rounded
                            : Icons.info_outline_rounded,
                size: 18,
                color: col),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(context.tr('issue_${i.kind.name}'),
                  style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 13.5)),
              const SizedBox(height: 2),
              Text(context.tr('issueFix_${i.kind.name}'),
                  style: const TextStyle(color: AppColors.textDim, fontSize: 12, height: 1.35)),
              if (region != null && region.sourceText.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text('“${region.sourceText}”',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    textDirection: TextDirection.ltr,
                    style: const TextStyle(color: AppColors.textFaint, fontSize: 11.5)),
              ],
              if (detail.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(detail, style: const TextStyle(fontSize: 12, height: 1.35)),
              ],
            ]),
          ),
          if (reviewMode && i.autoFix)
            Checkbox(value: i.approved, onChanged: (_) => onToggle())
          else if (i.status != IssueStatus.open)
            StatusPill(
                label: context.tr(i.status == IssueStatus.fixed ? 'fixed' : 'manualShort'),
                color: col)
          else if (!i.autoFix)
            StatusPill(label: context.tr('manualShort'), color: AppColors.textDim),
        ]),
        if (showCrop) ...[
          const SizedBox(height: 8),
          Row(children: [
            Expanded(child: _Crop(path: c.displayPath, page: c.page, rect: i.area, label: context.tr('before'))),
            if (previewPath != null && reviewMode) ...[
              const SizedBox(width: 6),
              Expanded(child: _Crop(path: previewPath!, page: c.page, rect: i.area, label: context.tr('after'))),
            ],
          ]),
        ],
        if (i.regionId != null && i.status != IssueStatus.fixed)
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: TextButton.icon(
              style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
              onPressed: () => _show(context),
              icon: const Icon(Icons.my_location_rounded, size: 16),
              label: Text(context.tr('showOnPage')),
            ),
          ),
      ]),
    );
  }
}

/// Shows the part [rect] (with some margin) of a page image.
class _Crop extends StatelessWidget {
  final String path;
  final ComicPage page;
  final Rect rect;
  final String label;
  const _Crop({required this.path, required this.page, required this.rect, required this.label});

  @override
  Widget build(BuildContext context) {
    final margin = math.max(16.0, rect.longestSide * 0.35);
    final area = rect
        .inflate(margin)
        .intersect(Rect.fromLTWH(0, 0, page.width.toDouble(), page.height.toDouble()));
    return LayoutBuilder(builder: (context, box) {
      final w = box.maxWidth;
      final s = w / area.width;
      final h = (area.height * s).clamp(40.0, 160.0);
      final dpr = MediaQuery.devicePixelRatioOf(context);
      final cacheW = math.min(page.width, (page.width * s * dpr).round().clamp(64, 3000));
      return ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: SizedBox(
          width: w,
          height: h,
          child: Stack(clipBehavior: Clip.hardEdge, children: [
            Positioned(
              left: -area.left * s,
              top: -area.top * s + (h - area.height * s) / 2,
              width: page.width * s,
              height: page.height * s,
              child: Image.file(File(path),
                  fit: BoxFit.fill, cacheWidth: cacheW, gaplessPlayback: true,
                  errorBuilder: (_, _, _) => const ColoredBox(color: AppColors.surface3)),
            ),
            PositionedDirectional(
              top: 4,
              start: 4,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(color: Colors.black87, borderRadius: BorderRadius.circular(6)),
                child: Text(label, style: const TextStyle(fontSize: 10, fontWeight: FontWeight.w700)),
              ),
            ),
          ]),
        ),
      );
    });
  }
}

/// Whole-page before/after slider.
class _BeforeAfter extends StatefulWidget {
  final ComicPage page;
  final String before;
  final String after;
  const _BeforeAfter({required this.page, required this.before, required this.after});
  @override
  State<_BeforeAfter> createState() => _BeforeAfterState();
}

class _BeforeAfterState extends State<_BeforeAfter> {
  double split = 0.5;
  @override
  Widget build(BuildContext context) {
    final p = widget.page;
    return LayoutBuilder(builder: (context, box) {
      final w = box.maxWidth;
      final h = math.min(w * p.height / p.width, 420.0);
      final iw = h * p.width / p.height;
      final cacheW = math.min(p.width, (iw * MediaQuery.devicePixelRatioOf(context)).round());
      Widget img(String path) => Image.file(File(path),
          width: iw, height: h, fit: BoxFit.fill, cacheWidth: cacheW, gaplessPlayback: true);
      return Center(
        child: GestureDetector(
          onHorizontalDragUpdate: (d) =>
              setState(() => split = (split + d.delta.dx / iw).clamp(0.0, 1.0)),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: SizedBox(
              width: iw,
              height: h,
              child: Stack(children: [
                img(widget.after),
                ClipRect(clipper: _Split(split), child: img(widget.before)),
                Positioned(
                  left: iw * split - 1,
                  top: 0,
                  bottom: 0,
                  width: 2,
                  child: const ColoredBox(color: Colors.white),
                ),
                Positioned(
                  left: iw * split - 14,
                  top: h / 2 - 14,
                  child: Container(
                    width: 28,
                    height: 28,
                    decoration: const BoxDecoration(color: Colors.white, shape: BoxShape.circle),
                    child: const Icon(Icons.compare_arrows_rounded, size: 18, color: Colors.black),
                  ),
                ),
                Positioned(left: 6, top: 6, child: _tag(context.tr('before'))),
                Positioned(right: 6, top: 6, child: _tag(context.tr('after'))),
              ]),
            ),
          ),
        ),
      );
    });
  }

  Widget _tag(String t) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(color: Colors.black87, borderRadius: BorderRadius.circular(7)),
        child: Text(t, style: const TextStyle(fontSize: 10.5, fontWeight: FontWeight.w800)),
      );
}

class _Split extends CustomClipper<Rect> {
  final double v;
  _Split(this.v);
  @override
  Rect getClip(Size size) => Rect.fromLTWH(0, 0, size.width * v, size.height);
  @override
  bool shouldReclip(_Split old) => old.v != v;
}
