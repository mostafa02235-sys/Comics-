import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../engine/cleaner.dart';
import '../../engine/lettering.dart';
import '../../l10n.dart';
import '../../models/models.dart';
import '../../services/page_processor.dart';
import '../../services/translation_service.dart';
import '../color_picker.dart';
import '../dialogs.dart';
import '../glossary_screen.dart';
import '../theme.dart';
import 'editor_controller.dart';
import 'page_canvas.dart';

class EditorScreen extends StatefulWidget {
  final Project project;
  final Chapter chapter;
  final int initialPage;
  const EditorScreen(
      {super.key, required this.project, required this.chapter, required this.initialPage});
  @override
  State<EditorScreen> createState() => _EditorScreenState();
}

class _EditorScreenState extends State<EditorScreen> {
  late final EditorController c;

  @override
  void initState() {
    super.initState();
    c = EditorController(
      project: widget.project,
      chapter: widget.chapter,
      processor: context.read<PageProcessor>(),
      memory: context.read<TranslationMemory>(),
      pageIndex: widget.initialPage.clamp(0, widget.chapter.pages.length - 1),
    );
    c.onError = (e) {
      if (mounted) showMessage(context, '$e', error: true);
    };
    final p = c.page;
    if (p.stage == PageStage.lettered || p.stage == PageStage.cleaned) {
      c.mode = EditorMode.letter;
    } else if (p.stage == PageStage.translated) {
      c.mode = EditorMode.clean;
    } else if (p.stage == PageStage.detected) {
      c.mode = EditorMode.translate;
    }
  }

  @override
  void dispose() {
    c.close();
    c.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() f) => c.guard(f);

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final panelH = c.mode == EditorMode.translate
            ? mq.size.height * 0.46
            : (c.mode == EditorMode.letter && c.selected != null ? mq.size.height * 0.40 : 150.0);
        return PopScope(
          canPop: c.busy == null,
          child: Scaffold(
            backgroundColor: Colors.black,
            resizeToAvoidBottomInset: true,
            body: Stack(children: [
              Positioned.fill(
                child: PageCanvas(
                  key: ValueKey('canvas_${c.page.id}'),
                  c: c,
                  viewPadding: EdgeInsets.only(
                      top: mq.padding.top + 70, bottom: panelH + 90, left: 12, right: 12),
                ),
              ),
              Positioned(
                top: mq.padding.top + 8,
                left: 10,
                right: 10,
                child: _TopBar(c: c),
              ),
              Positioned(
                left: 10,
                right: 10,
                bottom: mq.padding.bottom + 10,
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  AnimatedSwitcher(
                    duration: const Duration(milliseconds: 220),
                    child: ConstrainedBox(
                      key: ValueKey('${c.mode}_${c.selectedId != null}'),
                      constraints: BoxConstraints(maxHeight: panelH),
                      child: _panel(context),
                    ),
                  ),
                  const SizedBox(height: 8),
                  _ModeBar(c: c),
                ]),
              ),
              if (c.busy != null)
                Positioned.fill(
                  child: ColoredBox(
                    color: Colors.black54,
                    child: Center(
                      child: Glass(
                        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
                        child: Column(mainAxisSize: MainAxisSize.min, children: [
                          const CircularProgressIndicator(),
                          const SizedBox(height: 14),
                          Text(c.busy!, style: const TextStyle(fontWeight: FontWeight.w600)),
                        ]),
                      ),
                    ),
                  ),
                ),
            ]),
          ),
        );
      },
    );
  }

  Widget _panel(BuildContext context) {
    switch (c.mode) {
      case EditorMode.detect:
        return _DetectPanel(c: c, run: _run);
      case EditorMode.translate:
        return _TranslatePanel(c: c, run: _run);
      case EditorMode.clean:
        return _CleanPanel(c: c, run: _run);
      case EditorMode.letter:
        return _LetterPanel(c: c);
      case EditorMode.compare:
        return _ComparePanel(c: c);
    }
  }
}

// ---------------------------------------------------------------------------

class _TopBar extends StatelessWidget {
  final EditorController c;
  const _TopBar({required this.c});
  @override
  Widget build(BuildContext context) {
    final n = c.chapter.pages.length;
    return Glass(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      radius: BorderRadius.circular(20),
      child: Row(children: [
        IconButton(
          icon: const BackButtonIcon(),
          onPressed: c.busy == null ? () => Navigator.of(context).maybePop() : null,
        ),
        IconButton(
          tooltip: context.tr('prevPage'),
          icon: const Icon(Icons.chevron_left_rounded),
          onPressed: c.busy == null && c.pageIndex > 0 ? () => c.goTo(c.pageIndex - 1) : null,
        ),
        Expanded(
          child: Text('${context.tr('page')} ${c.pageIndex + 1}/$n',
              textAlign: TextAlign.center,
              style: const TextStyle(fontWeight: FontWeight.w700)),
        ),
        IconButton(
          tooltip: context.tr('nextPage'),
          icon: const Icon(Icons.chevron_right_rounded),
          onPressed:
              c.busy == null && c.pageIndex < n - 1 ? () => c.goTo(c.pageIndex + 1) : null,
        ),
        ToolButton(
            icon: Icons.undo_rounded,
            tooltip: context.tr('undo'),
            onPressed: c.canUndo && c.busy == null ? c.undo : null),
        ToolButton(
            icon: Icons.redo_rounded,
            tooltip: context.tr('redo'),
            onPressed: c.canRedo && c.busy == null ? c.redo : null),
        Tooltip(
          message: context.tr('holdOriginal'),
          child: GestureDetector(
            onTapDown: (_) {
              c.showOriginal = true;
              c.refresh();
            },
            onTapUp: (_) {
              c.showOriginal = false;
              c.refresh();
            },
            onTapCancel: () {
              c.showOriginal = false;
              c.refresh();
            },
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Icon(Icons.flip_rounded,
                  color: c.showOriginal ? AppColors.accent2 : Colors.white),
            ),
          ),
        ),
      ]),
    );
  }
}

class _ModeBar extends StatelessWidget {
  final EditorController c;
  const _ModeBar({required this.c});
  @override
  Widget build(BuildContext context) {
    const icons = {
      EditorMode.detect: Icons.crop_free_rounded,
      EditorMode.translate: Icons.translate_rounded,
      EditorMode.clean: Icons.auto_fix_high_rounded,
      EditorMode.letter: Icons.text_fields_rounded,
      EditorMode.compare: Icons.compare_rounded,
    };
    return Glass(
      padding: const EdgeInsets.all(6),
      radius: BorderRadius.circular(22),
      child: Row(children: [
        for (final m in EditorMode.values)
          Expanded(
            child: GestureDetector(
              onTap: c.busy == null ? () => c.setMode(m) : null,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOut,
                padding: const EdgeInsets.symmetric(vertical: 8),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  gradient: c.mode == m ? AppColors.gradient : null,
                ),
                child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Icon(icons[m], size: 21),
                  const SizedBox(height: 2),
                  Text(context.tr('mode_${m.name}'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600)),
                ]),
              ),
            ),
          ),
      ]),
    );
  }
}

typedef _Runner = Future<void> Function(Future<void> Function() f);

class _PanelBox extends StatelessWidget {
  final Widget child;
  const _PanelBox({required this.child});
  @override
  Widget build(BuildContext context) => Glass(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
        child: child,
      );
}

// ---------------------------------------------------------------------------
// Detect

class _DetectPanel extends StatelessWidget {
  final EditorController c;
  final _Runner run;
  const _DetectPanel({required this.c, required this.run});

  @override
  Widget build(BuildContext context) {
    final r = c.selected;
    if (r == null) {
      return _PanelBox(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(
            c.addingRegion
                ? context.tr('drawRegionHint')
                : c.page.regions.isEmpty
                    ? context.tr('detectHint')
                    : '${c.page.regions.length} ${context.tr('regionsFound')} • ${context.tr('tapToSelect')}',
            textAlign: TextAlign.center,
            style: const TextStyle(color: AppColors.textDim, fontSize: 13),
          ),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(
              child: FilledButton.icon(
                onPressed: () => run(() async {
                  if (c.page.regions.isNotEmpty) {
                    final ok = await confirm(context,
                        title: context.tr('detectAgain'),
                        body: context.tr('detectAgainBody'),
                        action: context.tr('detect'));
                    if (!ok) return;
                  }
                  if (!context.mounted) return;
                  final n = await c.detect(context.tr('detecting'));
                  if (context.mounted) {
                    showMessage(context, '$n ${context.tr('regionsFound')}', error: n == 0);
                  }
                }),
                icon: const Icon(Icons.document_scanner_rounded),
                label: Text(c.page.regions.isEmpty ? context.tr('detect') : context.tr('detectAgain')),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () {
                  c.addingRegion = !c.addingRegion;
                  c.draftRect = null;
                  c.refresh();
                },
                icon: Icon(c.addingRegion ? Icons.close_rounded : Icons.add_box_outlined),
                label: Text(c.addingRegion ? context.tr('cancel') : context.tr('addRegion')),
              ),
            ),
          ]),
        ]),
      );
    }
    return _PanelBox(
      child: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(
              child: Text(
                r.sourceText.isEmpty ? context.tr('noTextRead') : r.sourceText,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textDirection: TextDirection.ltr,
                style: const TextStyle(fontSize: 13),
              ),
            ),
            IconButton(
              tooltip: context.tr('moveEarlier'),
              icon: const Icon(Icons.arrow_upward_rounded, size: 20),
              onPressed: () => c.reorder(r, -1),
            ),
            IconButton(
              tooltip: context.tr('moveLater'),
              icon: const Icon(Icons.arrow_downward_rounded, size: 20),
              onPressed: () => c.reorder(r, 1),
            ),
          ]),
          const SizedBox(height: 6),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(children: [
              for (final t in RegionType.values)
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 6),
                  child: ChoiceChip(
                    label: Text(context.tr('type_${t.name}')),
                    selected: r.type == t,
                    onSelected: (_) => c.setType(r, t),
                    selectedColor: regionColor(t).withValues(alpha: 0.4),
                    showCheckmark: false,
                  ),
                ),
            ]),
          ),
          Row(children: [
            Expanded(
              child: CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: Text(context.tr('translateIt')),
                value: r.translate,
                onChanged: (v) {
                  c.checkpoint();
                  r.translate = v ?? true;
                  c.changed();
                },
              ),
            ),
            Expanded(
              child: CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: Text(context.tr('cleanIt')),
                value: r.clean,
                onChanged: (v) {
                  c.checkpoint();
                  r.clean = v ?? true;
                  c.changed();
                },
              ),
            ),
          ]),
          Row(children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () => run(() => c.rereadText(r, context.tr('readingText'))),
                icon: const Icon(Icons.text_snippet_outlined),
                label: Text(context.tr('rereadText')),
              ),
            ),
            const SizedBox(width: 8),
            IconButton.filledTonal(
              tooltip: context.tr('delete'),
              onPressed: c.deleteSelected,
              icon: const Icon(Icons.delete_outline_rounded, color: AppColors.danger),
            ),
          ]),
        ]),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Translate

class _TranslatePanel extends StatelessWidget {
  final EditorController c;
  final _Runner run;
  const _TranslatePanel({required this.c, required this.run});

  @override
  Widget build(BuildContext context) {
    final regions = c.page.regions.where((r) => r.translate).toList();
    return _PanelBox(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          Expanded(
            child: FilledButton.icon(
              onPressed: regions.isEmpty
                  ? null
                  : () => run(() => c.translatePage(context.tr('translating'))),
              icon: const Icon(Icons.translate_rounded),
              label: Text(context.tr('translateMissing')),
            ),
          ),
          const SizedBox(width: 8),
          IconButton.filledTonal(
            tooltip: context.tr('retranslateAll'),
            onPressed: regions.isEmpty
                ? null
                : () => run(() async {
                      final ok = await confirm(context,
                          title: context.tr('retranslateAll'),
                          body: context.tr('retranslateAllBody'),
                          action: context.tr('retranslate'));
                      if (ok && context.mounted) {
                        await c.translatePage(context.tr('translating'), force: true);
                      }
                    }),
            icon: const Icon(Icons.refresh_rounded),
          ),
          IconButton.filledTonal(
            tooltip: context.tr('glossary'),
            onPressed: () => Navigator.of(context)
                .push(MaterialPageRoute(builder: (_) => const GlossaryScreen())),
            icon: const Icon(Icons.menu_book_rounded),
          ),
        ]),
        const SizedBox(height: 8),
        if (regions.isEmpty)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(context.tr('nothingToTranslate'),
                textAlign: TextAlign.center, style: const TextStyle(color: AppColors.textDim)),
          )
        else
          Flexible(
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: regions.length,
              itemBuilder: (_, i) => _RegionCard(
                key: ValueKey(regions[i].id),
                c: c,
                r: regions[i],
                index: c.indexOf(regions[i]) + 1,
                run: run,
              ),
            ),
          ),
      ]),
    );
  }
}

class _RegionCard extends StatefulWidget {
  final EditorController c;
  final TextRegion r;
  final int index;
  final _Runner run;
  const _RegionCard(
      {super.key, required this.c, required this.r, required this.index, required this.run});
  @override
  State<_RegionCard> createState() => _RegionCardState();
}

class _RegionCardState extends State<_RegionCard> {
  late final TextEditingController src = TextEditingController(text: widget.r.sourceText);
  late final TextEditingController tr = TextEditingController(text: widget.r.translation);
  bool _dirty = false;

  @override
  void didUpdateWidget(covariant _RegionCard old) {
    super.didUpdateWidget(old);
    if (src.text != widget.r.sourceText) src.text = widget.r.sourceText;
    if (tr.text != widget.r.translation) tr.text = widget.r.translation;
  }

  @override
  void dispose() {
    if (_dirty) widget.c.approve(widget.r);
    src.dispose();
    tr.dispose();
    super.dispose();
  }

  void _beginEdit() {
    if (!_dirty) {
      widget.c.checkpoint();
      _dirty = true;
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = widget.r;
    final c = widget.c;
    final sel = c.selectedId == r.id;
    return GestureDetector(
      onTap: () => c.select(r.id),
      child: Container(
        margin: const EdgeInsets.only(bottom: 8),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: AppColors.surface2.withValues(alpha: 0.85),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: sel ? regionColor(r.type) : AppColors.glassBorder),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            CircleAvatar(
              radius: 11,
              backgroundColor: regionColor(r.type),
              child: Text('${widget.index}',
                  style: const TextStyle(fontSize: 11, color: Colors.black, fontWeight: FontWeight.w800)),
            ),
            const SizedBox(width: 8),
            Text(context.tr('type_${r.type.name}'),
                style: const TextStyle(fontSize: 12, color: AppColors.textDim)),
            const Spacer(),
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: context.tr('retranslate'),
              icon: const Icon(Icons.auto_awesome_rounded, size: 19),
              onPressed: () => widget.run(() => c.translateOne(r, context.tr('translating'))),
            ),
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: context.tr('addTerm'),
              icon: const Icon(Icons.bookmark_add_outlined, size: 19),
              onPressed: () {
                final sel = src.selection;
                final picked = sel.isValid && !sel.isCollapsed
                    ? src.text.substring(sel.start, sel.end)
                    : '';
                editGlossaryTerm(context, source: picked);
              },
            ),
          ]),
          TextField(
            controller: src,
            textDirection: TextDirection.ltr,
            maxLines: 3,
            minLines: 1,
            style: const TextStyle(fontSize: 13),
            decoration: InputDecoration(
                isDense: true, labelText: context.tr('english')),
            onChanged: (v) {
              _beginEdit();
              r.sourceText = v;
              c.changed();
            },
          ),
          const SizedBox(height: 6),
          TextField(
            controller: tr,
            textDirection: TextDirection.rtl,
            textAlign: TextAlign.right,
            maxLines: 4,
            minLines: 1,
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
            decoration: InputDecoration(isDense: true, labelText: context.tr('arabic')),
            onChanged: (v) {
              _beginEdit();
              c.setTranslation(r, v);
            },
            onEditingComplete: () => c.approve(r),
          ),
          if (r.alternatives.isNotEmpty) ...[
            const SizedBox(height: 6),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final a in r.alternatives)
                ActionChip(
                  label: Text(a, textDirection: TextDirection.rtl),
                  onPressed: () {
                    c.checkpoint();
                    final old = r.translation;
                    c.setTranslation(r, a);
                    r.alternatives = [
                      ...r.alternatives.where((x) => x != a),
                      if (old.trim().isNotEmpty) old,
                    ];
                    c.approve(r);
                    c.changed();
                  },
                ),
            ]),
          ],
        ]),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Clean

class _CleanPanel extends StatelessWidget {
  final EditorController c;
  final _Runner run;
  const _CleanPanel({required this.c, required this.run});

  @override
  Widget build(BuildContext context) {
    final maxBrush = (c.page.width + c.page.height) / 2 * 0.08 + 10;
    return _PanelBox(
      child: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Row(children: [
            Expanded(
              child: FilledButton.icon(
                onPressed: c.page.regions.every((r) => !r.clean)
                    ? null
                    : () => run(() async {
                          final rep = await c.autoClean(context.tr('cleaning'));
                          if (context.mounted) {
                            showMessage(context,
                                context.tr('cleanedN').replaceAll('{n}', '${rep.cleaned}'));
                          }
                        }),
                icon: const Icon(Icons.auto_fix_high_rounded),
                label: Text(context.tr('autoClean')),
              ),
            ),
            const SizedBox(width: 8),
            ToolButton(
              icon: c.drawEnabled ? Icons.brush_rounded : Icons.pan_tool_alt_rounded,
              tooltip: c.drawEnabled ? context.tr('drawOn') : context.tr('drawOff'),
              active: c.drawEnabled,
              onPressed: () {
                c.drawEnabled = !c.drawEnabled;
                c.eyedropper = false;
                c.refresh();
              },
            ),
            ToolButton(
              icon: Icons.restart_alt_rounded,
              tooltip: context.tr('revertOriginal'),
              onPressed: c.page.cleanIndex < 0 ? null : c.revertToOriginal,
            ),
          ]),
          const SizedBox(height: 8),
          Row(children: [
            for (final m in BrushMode.values)
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 6),
                child: ChoiceChip(
                  label: Text(context.tr('brush_${m.name}')),
                  selected: c.brushMode == m,
                  showCheckmark: false,
                  onSelected: (_) {
                    c.brushMode = m;
                    c.drawEnabled = true;
                    c.eyedropper = false;
                    c.refresh();
                  },
                ),
              ),
            if (c.brushMode == BrushMode.paint) ...[
              GestureDetector(
                onTap: () async {
                  final col = await pickColor(context, c.paintColor);
                  if (col != null) {
                    c.paintColor = col;
                    c.refresh();
                  }
                },
                child: Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: Color(c.paintColor),
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 2),
                  ),
                ),
              ),
              IconButton(
                tooltip: context.tr('eyedropper'),
                icon: Icon(Icons.colorize_rounded,
                    color: c.eyedropper ? AppColors.accent2 : Colors.white),
                onPressed: () {
                  c.eyedropper = !c.eyedropper;
                  c.refresh();
                },
              ),
            ],
          ]),
          Row(children: [
            const Icon(Icons.circle, size: 10),
            Expanded(
              child: Slider(
                min: 2,
                max: maxBrush,
                value: c.effectiveBrush.clamp(2, maxBrush),
                onChanged: (v) {
                  c.brushSize = v;
                  c.refresh();
                },
              ),
            ),
            const Icon(Icons.circle, size: 22),
          ]),
          Text(
            c.eyedropper
                ? context.tr('eyedropperHint')
                : c.drawEnabled
                    ? context.tr('brushHint_${c.brushMode.name}')
                    : context.tr('panHint'),
            textAlign: TextAlign.center,
            style: const TextStyle(color: AppColors.textDim, fontSize: 12),
          ),
        ]),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Letter

class _LetterPanel extends StatefulWidget {
  final EditorController c;
  const _LetterPanel({required this.c});
  @override
  State<_LetterPanel> createState() => _LetterPanelState();
}

class _LetterPanelState extends State<_LetterPanel> {
  TextEditingController? _text;
  String? _forId;
  bool _dirty = false;

  @override
  void dispose() {
    _text?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final r = c.selected;
    if (r == null) {
      return _PanelBox(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Text(context.tr('letterHint'),
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.textDim, fontSize: 13)),
          const SizedBox(height: 10),
          Row(children: [
            Expanded(
              child: OutlinedButton.icon(
                onPressed: () {
                  c.showLettering = !c.showLettering;
                  c.refresh();
                },
                icon: Icon(c.showLettering ? Icons.visibility_rounded : Icons.visibility_off_rounded),
                label: Text(context.tr('showText')),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: FilledButton.icon(
                onPressed: () {
                  c.markFinished();
                  showMessage(context, context.tr('pageFinished'));
                },
                icon: const Icon(Icons.task_alt_rounded),
                label: Text(context.tr('finishPage')),
              ),
            ),
          ]),
        ]),
      );
    }
    if (_forId != r.id) {
      _text?.dispose();
      _text = TextEditingController(text: r.translation);
      _forId = r.id;
      _dirty = false;
    } else if (_text!.text != r.translation) {
      _text!.text = r.translation;
    }
    final s = r.style;
    final size = effectiveFontSize(r);
    return _PanelBox(
      child: SingleChildScrollView(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          TextField(
            controller: _text,
            textDirection: TextDirection.rtl,
            textAlign: TextAlign.right,
            minLines: 1,
            maxLines: 3,
            style: TextStyle(fontFamily: s.fontFamily, fontSize: 16),
            decoration: InputDecoration(isDense: true, labelText: context.tr('arabic')),
            onChanged: (v) {
              if (!_dirty) {
                c.checkpoint();
                _dirty = true;
              }
              c.setTranslation(r, v);
            },
            onEditingComplete: () => c.approve(r),
          ),
          const SizedBox(height: 8),
          DropdownButtonFormField<String>(
            key: ValueKey('font_${r.id}_${s.fontFamily}'),
            initialValue: fontInfo(s.fontFamily).family,
            isDense: true,
            decoration: InputDecoration(labelText: context.tr('font'), isDense: true),
            items: [
              for (final f in fontCatalog)
                DropdownMenuItem(
                  value: f.family,
                  child: Text(f.label, style: TextStyle(fontFamily: f.family, fontSize: 15)),
                ),
            ],
            onChanged: (v) => c.editStyle(r, (s) => s.fontFamily = v ?? 'Tajawal'),
          ),
          const SizedBox(height: 4),
          Row(children: [
            Text(context.tr('autoFit')),
            Switch(
              value: s.autoFit,
              onChanged: (v) => c.editStyle(r, (st) {
                st.autoFit = v;
                if (!v) st.fontSize = size;
              }),
            ),
            const Spacer(),
            Text('${size.toStringAsFixed(0)} px',
                style: const TextStyle(color: AppColors.textDim)),
          ]),
          if (!s.autoFit)
            Slider(
              min: 6,
              max: (r.layoutRect.height).clamp(12, 600).toDouble(),
              value: s.fontSize.clamp(6, (r.layoutRect.height).clamp(12, 600)).toDouble(),
              onChangeStart: (_) => c.checkpoint(),
              onChanged: (v) => c.editStyle(r, (st) => st.fontSize = v, record: false),
            ),
          Row(children: [
            Text(context.tr('lineSpacing')),
            Expanded(
              child: Slider(
                min: 0.8,
                max: 2.0,
                value: s.lineHeight.clamp(0.8, 2.0),
                onChangeStart: (_) => c.checkpoint(),
                onChanged: (v) => c.editStyle(r, (st) => st.lineHeight = v, record: false),
              ),
            ),
          ]),
          SegmentedButton<TextAlignment>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: TextAlignment.right, icon: Icon(Icons.format_align_right_rounded)),
              ButtonSegment(value: TextAlignment.center, icon: Icon(Icons.format_align_center_rounded)),
              ButtonSegment(value: TextAlignment.left, icon: Icon(Icons.format_align_left_rounded)),
              ButtonSegment(value: TextAlignment.justify, icon: Icon(Icons.format_align_justify_rounded)),
            ],
            selected: {s.align},
            onSelectionChanged: (v) => c.editStyle(r, (st) => st.align = v.first),
          ),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            FilterChip(
              label: const Text('B', style: TextStyle(fontWeight: FontWeight.w900)),
              selected: s.bold,
              onSelected: (v) => c.editStyle(r, (st) => st.bold = v),
            ),
            FilterChip(
              label: const Text('I', style: TextStyle(fontStyle: FontStyle.italic)),
              selected: s.italic,
              onSelected: (v) => c.editStyle(r, (st) => st.italic = v),
            ),
            _ColorDot(
              label: context.tr('textColor'),
              color: s.color,
              onPick: (v) => c.editStyle(r, (st) => st.color = v),
            ),
            _ColorDot(
              label: context.tr('outline'),
              color: s.strokeColor,
              onPick: (v) => c.editStyle(r, (st) {
                st.strokeColor = v;
                if (st.strokeWidth == 0) st.strokeWidth = 2;
              }),
            ),
          ]),
          Row(children: [
            Text(context.tr('outlineWidth')),
            Expanded(
              child: Slider(
                min: 0,
                max: 12,
                value: s.strokeWidth.clamp(0, 12),
                onChangeStart: (_) => c.checkpoint(),
                onChanged: (v) => c.editStyle(r, (st) => st.strokeWidth = v, record: false),
              ),
            ),
          ]),
          Row(children: [
            Expanded(
              child: OutlinedButton(
                onPressed: () => c.resetLayout(r),
                child: Text(context.tr('resetBox'), maxLines: 1),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: OutlinedButton(
                onPressed: () {
                  c.applyStyleToAll(r);
                  showMessage(context, context.tr('styleApplied'));
                },
                child: Text(context.tr('applyToAll'), maxLines: 1),
              ),
            ),
          ]),
        ]),
      ),
    );
  }
}

class _ColorDot extends StatelessWidget {
  final String label;
  final int color;
  final ValueChanged<int> onPick;
  const _ColorDot({required this.label, required this.color, required this.onPick});
  @override
  Widget build(BuildContext context) {
    return ActionChip(
      avatar: Container(
        width: 18,
        height: 18,
        decoration: BoxDecoration(
          color: Color(color),
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white54),
        ),
      ),
      label: Text(label),
      onPressed: () async {
        final v = await pickColor(context, color);
        if (v != null) onPick(v);
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Compare

class _ComparePanel extends StatelessWidget {
  final EditorController c;
  const _ComparePanel({required this.c});
  @override
  Widget build(BuildContext context) {
    return _PanelBox(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Row(children: [
          Text(context.tr('original'), style: const TextStyle(fontSize: 12)),
          Expanded(
            child: Slider(
              value: c.compareSplit,
              onChanged: (v) {
                c.compareSplit = v;
                c.refresh();
              },
            ),
          ),
          Text(context.tr('translated'), style: const TextStyle(fontSize: 12)),
        ]),
        Text(context.tr('compareHint'),
            style: const TextStyle(color: AppColors.textDim, fontSize: 12)),
      ]),
    );
  }
}
