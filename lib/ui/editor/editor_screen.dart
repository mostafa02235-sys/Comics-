import 'dart:math' as math;
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../engine/cleaner.dart';
import '../../engine/lettering.dart';
import '../../engine/smart_clean.dart';
import '../../l10n.dart';
import '../../models/models.dart';
import '../../services/export_service.dart';
import '../../services/page_doctor.dart';
import '../../services/page_processor.dart';
import '../../services/settings.dart';
import '../../services/translation_service.dart';
import '../color_picker.dart';
import '../dialogs.dart';
import '../export_sheet.dart';
import '../glossary_screen.dart';
import '../project_memory_screen.dart';
import '../theme.dart';
import 'ai_report_sheet.dart';
import 'editor_controller.dart';
import 'page_canvas.dart';

class EditorScreen extends StatefulWidget {
  final Project project;
  final Chapter chapter;
  final int initialPage;
  const EditorScreen({super.key, required this.project, required this.chapter, required this.initialPage});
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
        final h = mq.size.height;
        final panelH = switch (c.mode) {
          EditorMode.translate => h * 0.46,
          EditorMode.letter => c.selected != null ? h * 0.40 : h * 0.26,
          EditorMode.clean || EditorMode.ai => h * 0.40,
          EditorMode.cover => h * 0.34,
          _ => h * 0.30,
        };
        // Desktop / tablet landscape: tools in a side column, page at full
        // height. Phones: tools at the bottom.
        final wide = mq.size.width >= 1000;
        const sideW = 400.0;
        final rtl = Directionality.of(context) == TextDirection.rtl;
        final panelBox = AnimatedSwitcher(
          duration: const Duration(milliseconds: 240),
          switchInCurve: Curves.easeOutCubic,
          transitionBuilder: (child, a) => FadeTransition(
            opacity: a,
            child: SlideTransition(
              position: Tween(begin: wide ? const Offset(0.04, 0) : const Offset(0, 0.06), end: Offset.zero).animate(a),
              child: child,
            ),
          ),
          child: ConstrainedBox(
            key: ValueKey('${c.mode}_${c.selectedId != null}'),
            constraints: BoxConstraints(maxHeight: wide ? h - mq.padding.top - 190 : panelH),
            child: _panel(context),
          ),
        );
        return PopScope(
          canPop: c.busy == null,
          child: CallbackShortcuts(
            bindings: _shortcuts(context),
            child: Focus(
              autofocus: true,
              child: Scaffold(
                backgroundColor: AppColors.background,
                resizeToAvoidBottomInset: true,
                body: Stack(
                  children: [
                    Positioned.fill(
                      child: PageCanvas(
                        key: ValueKey('canvas_${c.page.id}'),
                        c: c,
                        viewPadding: wide
                            ? EdgeInsets.only(
                                top: mq.padding.top + 70,
                                bottom: 16,
                                left: rtl ? sideW + 24 : 16,
                                right: rtl ? 16 : sideW + 24)
                            : EdgeInsets.only(top: mq.padding.top + 70, bottom: panelH + 96, left: 12, right: 12),
                      ),
                    ),
                    PositionedDirectional(
                      top: mq.padding.top + 8,
                      start: 10,
                      end: wide ? sideW + 22 : 10,
                      child: _TopBar(c: c),
                    ),
                    if (wide)
                      PositionedDirectional(
                        top: mq.padding.top + 8,
                        end: 10,
                        bottom: 10,
                        width: sideW,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _Dock(c: c),
                            const SizedBox(height: 10),
                            Flexible(child: Align(alignment: Alignment.topCenter, child: panelBox)),
                          ],
                        ),
                      )
                    else
                      Positioned(
                        left: 10,
                        right: 10,
                        bottom: mq.padding.bottom + 10,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [panelBox, const SizedBox(height: 8), _Dock(c: c)],
                        ),
                      ),
                    if (c.busy != null) _BusyOverlay(c: c),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// Keyboard shortcuts (desktop): Ctrl+Z / Ctrl+Y / Ctrl+Shift+Z undo-redo,
  /// Ctrl+S save, Delete, Esc, Page Up / Down, Ctrl+P preview, Alt+1…8 tabs.
  Map<ShortcutActivator, VoidCallback> _shortcuts(BuildContext context) {
    bool idle() => c.busy == null;
    final modes = [
      EditorMode.detect,
      EditorMode.translate,
      EditorMode.clean,
      EditorMode.letter,
      EditorMode.cover,
      EditorMode.ai,
      EditorMode.export,
      EditorMode.compare,
    ];
    const digits = [
      LogicalKeyboardKey.digit1,
      LogicalKeyboardKey.digit2,
      LogicalKeyboardKey.digit3,
      LogicalKeyboardKey.digit4,
      LogicalKeyboardKey.digit5,
      LogicalKeyboardKey.digit6,
      LogicalKeyboardKey.digit7,
      LogicalKeyboardKey.digit8,
    ];
    return {
      const SingleActivator(LogicalKeyboardKey.keyZ, control: true): () {
        if (idle() && c.canUndo) c.undo();
      },
      const SingleActivator(LogicalKeyboardKey.keyY, control: true): () {
        if (idle() && c.canRedo) c.redo();
      },
      const SingleActivator(LogicalKeyboardKey.keyZ, control: true, shift: true): () {
        if (idle() && c.canRedo) c.redo();
      },
      const SingleActivator(LogicalKeyboardKey.keyS, control: true): () async {
        await c.processor.store.saveNow(c.project);
        if (context.mounted) showMessage(context, context.tr('saved'));
      },
      const SingleActivator(LogicalKeyboardKey.keyP, control: true): c.togglePreview,
      const SingleActivator(LogicalKeyboardKey.delete): () {
        if (!idle()) return;
        if (c.mode == EditorMode.cover && c.selectedCover != null) {
          c.deleteSelectedCover();
        } else if (c.selected != null && c.mode == EditorMode.detect) {
          c.deleteSelected();
        }
      },
      const SingleActivator(LogicalKeyboardKey.escape): () {
        if (c.coverDraft != null) {
          c.cancelCoverDraft();
        } else if (c.selectedCoverId != null) {
          c.selectedCoverId = null;
          c.refresh();
        } else if (c.preview) {
          c.togglePreview();
        } else {
          c.select(null);
        }
      },
      const SingleActivator(LogicalKeyboardKey.enter, control: true): () {
        if (c.mode == EditorMode.cover) c.applyCoverDraft();
      },
      const SingleActivator(LogicalKeyboardKey.pageUp): () {
        if (idle() && c.pageIndex > 0) c.goTo(c.pageIndex - 1);
      },
      const SingleActivator(LogicalKeyboardKey.pageDown): () {
        if (idle() && c.pageIndex < c.chapter.pages.length - 1) c.goTo(c.pageIndex + 1);
      },
      for (int i = 0; i < modes.length; i++)
        SingleActivator(digits[i], alt: true): () {
          if (idle()) c.setMode(modes[i]);
        },
    };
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
      case EditorMode.ai:
        return _AiPanel(c: c, run: _run);
      case EditorMode.export:
        return _ExportPanel(c: c);
      case EditorMode.compare:
        return _ComparePanel(c: c);
      case EditorMode.cover:
        return _CoverPanel(c: c);
    }
  }
}

// ---------------------------------------------------------------------------

class _BusyOverlay extends StatelessWidget {
  final EditorController c;
  const _BusyOverlay({required this.c});
  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: ColoredBox(
        color: Colors.black54,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Glass(
              padding: const EdgeInsets.symmetric(horizontal: 26, vertical: 22),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 54,
                    height: 54,
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        CircularProgressIndicator(
                          value: c.busyProgress,
                          strokeWidth: 4,
                          backgroundColor: AppColors.glassBorder,
                        ),
                        Icon(Icons.auto_awesome_rounded, size: 22, color: AppColors.accent2),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    c.busy!,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
                  ),
                  if (c.busyDetail != null) ...[
                    const SizedBox(height: 6),
                    AnimatedSwitcher(
                      duration: const Duration(milliseconds: 200),
                      child: Text(
                        c.busyDetail!,
                        key: ValueKey(c.busyDetail),
                        textAlign: TextAlign.center,
                        style: TextStyle(color: AppColors.textDim, fontSize: 12.5),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TopBar extends StatelessWidget {
  final EditorController c;
  const _TopBar({required this.c});
  @override
  Widget build(BuildContext context) {
    final n = c.chapter.pages.length;
    final idle = c.busy == null;
    // Small phones (320–379 dp): Preview moves into the ⋮ menu.
    final narrow = MediaQuery.sizeOf(context).width < 380;
    return Glass(
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 2),
      radius: BorderRadius.circular(22),
      child: Row(
        children: [
          IconButton(icon: const BackButtonIcon(), onPressed: idle ? () => Navigator.of(context).maybePop() : null),
          if (n > 1)
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: context.tr('prevPage'),
              icon: const Icon(Icons.chevron_left_rounded),
              onPressed: idle && c.pageIndex > 0 ? () => c.goTo(c.pageIndex - 1) : null,
            ),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '${context.tr('page')} ${c.pageIndex + 1}/$n',
                  maxLines: 1,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
                ),
                Text(
                  context.tr('stage_${c.page.stage.name}'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: AppColors.textDim, fontSize: 10.5),
                ),
              ],
            ),
          ),
          if (n > 1)
            IconButton(
              visualDensity: VisualDensity.compact,
              tooltip: context.tr('nextPage'),
              icon: const Icon(Icons.chevron_right_rounded),
              onPressed: idle && c.pageIndex < n - 1 ? () => c.goTo(c.pageIndex + 1) : null,
            ),
          ToolButton(
            icon: Icons.undo_rounded,
            tooltip: context.tr('undo'),
            onPressed: c.canUndo && idle ? c.undo : null,
          ),
          ToolButton(
            icon: Icons.redo_rounded,
            tooltip: context.tr('redo'),
            onPressed: c.canRedo && idle ? c.redo : null,
          ),
          if (!narrow)
            ToolButton(
              icon: c.preview ? Icons.visibility_off_rounded : Icons.visibility_rounded,
              tooltip: context.tr('preview'),
              active: c.preview,
              onPressed: c.togglePreview,
            ),
          PopupMenuButton<String>(
            tooltip: context.tr('more'),
            icon: const Icon(Icons.more_vert_rounded),
            enabled: idle,
            onSelected: (v) async {
              switch (v) {
                case 'preview':
                  c.togglePreview();
                case 'save':
                  await c.processor.store.saveNow(c.project);
                  if (context.mounted) showMessage(context, context.tr('saved'));
                case 'compare':
                  c.toggleCompare();
                case 'layers':
                  await showLayersSheet(context, c);
              }
            },
            itemBuilder: (ctx) => [
              if (narrow)
                PopupMenuItem(
                  value: 'preview',
                  child: ListTile(
                    leading: Icon(c.preview ? Icons.visibility_off_rounded : Icons.visibility_rounded),
                    title: Text(context.tr('preview')),
                  ),
                ),
              PopupMenuItem(
                value: 'save',
                child: ListTile(leading: const Icon(Icons.save_rounded), title: Text(context.tr('save'))),
              ),
              PopupMenuItem(
                value: 'compare',
                child: ListTile(leading: const Icon(Icons.compare_rounded), title: Text(context.tr('mode_compare'))),
              ),
              PopupMenuItem(
                value: 'layers',
                child: ListTile(leading: const Icon(Icons.layers_outlined), title: Text(context.tr('layers'))),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Non-destructive layers of the page: the untouched original, the
/// restored image (with its history) and the transparent Arabic text layer.
Future<void> showLayersSheet(BuildContext context, EditorController c) {
  return showModalBottomSheet<void>(
    context: context,
    builder: (ctx) => ListenableBuilder(
      listenable: c,
      builder: (ctx, _) {
        final versions = c.page.cleanVersions.length;
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(18, 0, 18, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SectionHeader(context.tr('layers'), icon: Icons.layers_outlined),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  secondary: const Icon(Icons.text_fields_rounded),
                  title: Text(context.tr('layerText')),
                  subtitle: Text(context.tr('layerTextHint'), style: TextStyle(color: AppColors.textDim, fontSize: 12)),
                  value: c.showLettering,
                  onChanged: (v) {
                    c.showLettering = v;
                    c.refresh();
                  },
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  secondary: const Icon(Icons.image_outlined),
                  title: Text(context.tr('layerOriginal')),
                  subtitle: Text(
                    context.tr('layerOriginalHint'),
                    style: TextStyle(color: AppColors.textDim, fontSize: 12),
                  ),
                  value: c.showOriginal,
                  onChanged: (v) {
                    c.showOriginal = v;
                    c.refresh();
                  },
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  secondary: const Icon(Icons.gradient_rounded),
                  title: Text(context.tr('layerMask')),
                  subtitle: Text(
                    c.maskPath == null ? context.tr('layerMaskNone') : context.tr('layerMaskHint'),
                    style: TextStyle(color: AppColors.textDim, fontSize: 12),
                  ),
                  value: c.showMask && c.maskPath != null,
                  onChanged: c.maskPath == null
                      ? null
                      : (v) {
                          c.showMask = v;
                          c.refresh();
                        },
                ),
                const Divider(),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.auto_fix_high_rounded),
                  title: Text(context.tr('layerRestored')),
                  subtitle: Text(
                    versions == 0
                        ? context.tr('layerRestoredNone')
                        : context
                              .tr('versionOf')
                              .replaceAll('{n}', '${c.page.cleanIndex + 1}')
                              .replaceAll('{m}', '$versions'),
                    style: TextStyle(color: AppColors.textDim, fontSize: 12),
                  ),
                ),
                if (versions > 0)
                  Row(
                    children: [
                      Text(context.tr('original'), style: const TextStyle(fontSize: 12)),
                      Expanded(
                        child: Slider(
                          min: -1,
                          max: (versions - 1).toDouble(),
                          divisions: versions,
                          value: c.page.cleanIndex.toDouble(),
                          onChanged: c.busy != null ? null : (v) => c.selectVersion(v.round()),
                        ),
                      ),
                      Text(context.tr('latest'), style: const TextStyle(fontSize: 12)),
                    ],
                  ),
                Text(context.tr('layersNote'), style: TextStyle(color: AppColors.textFaint, fontSize: 11.5)),
              ],
            ),
          ),
        );
      },
    ),
  );
}

/// Bottom dock: the editor's workspaces.
class _Dock extends StatelessWidget {
  final EditorController c;
  const _Dock({required this.c});
  @override
  Widget build(BuildContext context) {
    const items = [
      (EditorMode.detect, Icons.crop_free_rounded),
      (EditorMode.translate, Icons.translate_rounded),
      (EditorMode.clean, Icons.cleaning_services_rounded),
      (EditorMode.letter, Icons.text_fields_rounded),
      (EditorMode.cover, Icons.format_paint_rounded),
      (EditorMode.ai, Icons.auto_awesome_rounded),
      (EditorMode.export, Icons.ios_share_rounded),
    ];
    final issueCount = c.issues.length;
    return Glass(
      padding: const EdgeInsets.all(5),
      radius: BorderRadius.circular(24),
      child: Row(
        children: [
          for (final (m, icon) in items)
            Expanded(
              child: Semantics(
                button: true,
                selected: c.mode == m,
                label: context.tr('mode_${m.name}'),
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: c.busy == null ? () => c.setMode(m) : null,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 240),
                    curve: Curves.easeOutCubic,
                    padding: const EdgeInsets.symmetric(vertical: 7),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(14),
                      color: c.mode == m ? AppColors.accent : null,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Badge(
                          isLabelVisible: m == EditorMode.ai && issueCount > 0,
                          label: Text('$issueCount'),
                          backgroundColor: AppColors.danger,
                          child: Icon(
                            icon,
                            size: 21,
                            color: c.mode == m ? AppColors.onAccent : AppColors.text.withValues(alpha: 0.85),
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          context.tr('dock_${m.name}'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            color: c.mode == m ? AppColors.onAccent : AppColors.textDim,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

typedef _Runner = Future<void> Function(Future<void> Function() f);

class _PanelBox extends StatelessWidget {
  final Widget child;
  const _PanelBox({required this.child});
  @override
  // Scrolls when the panel is taller than the room left on small phones.
  Widget build(BuildContext context) => Glass(
    padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
    child: SingleChildScrollView(child: child),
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
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              c.addingRegion
                  ? context.tr('drawRegionHint')
                  : c.page.regions.isEmpty
                  ? context.tr('detectHint')
                  : '${c.page.regions.length} ${context.tr('regionsFound')} • ${context.tr('tapToSelect')}',
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.textDim, fontSize: 13),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: () => run(() async {
                      if (c.page.regions.isNotEmpty) {
                        final ok = await confirm(
                          context,
                          title: context.tr('detectAgain'),
                          body: context.tr('detectAgainBody'),
                          action: context.tr('detect'),
                        );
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
              ],
            ),
          ],
        ),
      );
    }
    return _PanelBox(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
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
              ],
            ),
            const SizedBox(height: 6),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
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
                ],
              ),
            ),
            Row(
              children: [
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
              ],
            ),
            Row(
              children: [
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
              ],
            ),
          ],
        ),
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
    final online = context.read<AppSettings>().translator == TranslatorKind.llm;
    final translated = regions.where((r) => r.translation.trim().isNotEmpty).length;
    return _PanelBox(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: GradientButton(
                  compact: true,
                  onPressed: regions.isEmpty
                      ? null
                      : () => run(() => c.translatePage(context.tr(online ? 'aiTranslating' : 'translating'))),
                  icon: Icons.auto_awesome_rounded,
                  label: context.tr(translated == 0 ? 'aiTranslate' : 'translateMissing'),
                ),
              ),
              const SizedBox(width: 6),
              IconButton.filledTonal(
                tooltip: context.tr('retranslateAll'),
                onPressed: regions.isEmpty
                    ? null
                    : () => run(() async {
                        final ok = await confirm(
                          context,
                          title: context.tr('retranslateAll'),
                          body: context.tr('retranslateAllBody'),
                          action: context.tr('retranslate'),
                        );
                        if (ok && context.mounted) {
                          await c.translatePage(context.tr('aiTranslating'), force: true);
                        }
                      }),
                icon: const Icon(Icons.refresh_rounded),
              ),
              IconButton.filledTonal(
                tooltip: context.tr('qualityCheck'),
                onPressed: translated == 0
                    ? null
                    : () => run(() async {
                        final n = await c.qualityCheck(context.tr('checkingQuality'));
                        if (context.mounted) {
                          showMessage(context, context.tr('qualityDone').replaceAll('{n}', '$n'));
                        }
                      }),
                icon: const Icon(Icons.fact_check_rounded),
              ),
              IconButton.filledTonal(
                tooltip: context.tr('translationMemory'),
                onPressed: () => Navigator.of(
                  context,
                ).push(MaterialPageRoute(builder: (_) => ProjectMemoryScreen(project: c.project))),
                icon: const Icon(Icons.psychology_rounded),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(top: 6, bottom: 4),
            child: Row(
              children: [
                Icon(online ? Icons.cloud_rounded : Icons.offline_bolt_rounded, size: 14, color: AppColors.textDim),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '${context.tr(online ? 'engineOnline' : 'engineOffline')} • $translated/${regions.length}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: AppColors.textDim, fontSize: 11.5),
                  ),
                ),
              ],
            ),
          ),
          if (regions.isEmpty)
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(
                context.tr('nothingToTranslate'),
                textAlign: TextAlign.center,
                style: TextStyle(color: AppColors.textDim),
              ),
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
        ],
      ),
    );
  }
}

Color qaColor(int score) => score >= 8
    ? AppColors.success
    : score >= 6
    ? AppColors.warning
    : AppColors.danger;

class _RegionCard extends StatefulWidget {
  final EditorController c;
  final TextRegion r;
  final int index;
  final _Runner run;
  const _RegionCard({super.key, required this.c, required this.r, required this.index, required this.run});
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
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                CircleAvatar(
                  radius: 11,
                  backgroundColor: regionColor(r.type),
                  child: Text(
                    '${widget.index}',
                    style: const TextStyle(fontSize: 11, color: Colors.black, fontWeight: FontWeight.w800),
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    r.speaker.isNotEmpty
                        ? '${context.tr('type_${r.type.name}')} • ${r.speaker}'
                        : context.tr('type_${r.type.name}'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, color: AppColors.textDim),
                  ),
                ),
                if (r.qaScore != null) ...[
                  const SizedBox(width: 6),
                  Tooltip(
                    message: context.tr('qualityScore'),
                    child: StatusPill(
                      label: '${r.qaScore}/10',
                      color: qaColor(r.qaScore!),
                      icon: Icons.verified_rounded,
                    ),
                  ),
                ],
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
                    final picked = sel.isValid && !sel.isCollapsed ? src.text.substring(sel.start, sel.end) : '';
                    editGlossaryTerm(context, source: picked);
                  },
                ),
              ],
            ),
            TextField(
              controller: src,
              textDirection: TextDirection.ltr,
              maxLines: 3,
              minLines: 1,
              style: const TextStyle(fontSize: 13),
              decoration: InputDecoration(isDense: true, labelText: context.tr('english')),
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
            if (r.qaNotes.isNotEmpty) ...[
              const SizedBox(height: 6),
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: AppColors.warning.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(Icons.rate_review_rounded, size: 15, color: AppColors.warning),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        r.qaNotes.join('\n'),
                        style: TextStyle(fontSize: 11.5, color: AppColors.textDim, height: 1.35),
                      ),
                    ),
                  ],
                ),
              ),
            ],
            if (r.alternatives.isNotEmpty) ...[
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final a in r.alternatives)
                    ActionChip(
                      label: Text(a, textDirection: TextDirection.rtl),
                      onPressed: () {
                        c.checkpoint();
                        final old = r.translation;
                        c.setTranslation(r, a);
                        r.alternatives = [...r.alternatives.where((x) => x != a), if (old.trim().isNotEmpty) old];
                        c.approve(r);
                        c.changed();
                      },
                    ),
                ],
              ),
            ],
          ],
        ),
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

  List<String> _steps(BuildContext context) => [
    context.tr('detecting'),
    context.tr('removingText'),
    context.tr('checkingResult'),
  ];

  Future<void> _remove(BuildContext context, {required bool selectedOnly}) => run(() async {
    final rep = await c.removeText(context.tr('removeTextBusy'), _steps(context), selectedOnly: selectedOnly);
    if (!context.mounted) return;
    if (rep == null) {
      showMessage(context, context.tr('nothingToRemove'), error: true);
      return;
    }
    var msg = context.tr('cleanedN').replaceAll('{n}', '${rep.cleaned}');
    if (rep.reconstructed > 0) {
      msg += ' • ${context.tr('reconstructedN').replaceAll('{n}', '${rep.reconstructed}')}';
    }
    if (rep.repaired + rep.retries > 0) {
      msg += ' • ${context.tr('remnantsFixed').replaceAll('{n}', '${rep.repaired + rep.retries}')}';
    }
    if (rep.aiRestored > 0) msg += ' • ${context.tr('aiRestoredN').replaceAll('{n}', '${rep.aiRestored}')}';
    final left = rep.defects.length - rep.aiRestored;
    if (left > 0) msg += ' • ${context.tr('checkAreasN').replaceAll('{n}', '$left')}';
    if (rep.whiteFilled > 0) msg += ' • ${context.tr('whiteFilledN').replaceAll('{n}', '${rep.whiteFilled}')}';
    if (rep.review > 0) msg += '\n${context.tr('reviewN').replaceAll('{n}', '${rep.review}')}';
    final unsure = rep.offered + rep.needsBubble;
    if (unsure > 0) msg += '\n${context.tr('unsureN').replaceAll('{n}', '$unsure')}';
    if (rep.aiError != null) msg += '\n${context.tr('aiRestoreFailed')}: ${rep.aiError}';
    showMessage(context, msg, error: rep.aiError != null);
  });

  @override
  Widget build(BuildContext context) {
    final maxBrush = (c.page.width + c.page.height) / 2 * 0.08 + 10;
    final sel = c.selected;
    final brushTools =
        c.drawEnabled &&
        (c.brushMode == BrushMode.heal || c.brushMode == BrushMode.restore || c.brushMode == BrushMode.paint);
    return _PanelBox(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // One-tap text removal.
            Row(
              children: [
                Expanded(
                  child: GradientButton(
                    onPressed: () => _remove(context, selectedOnly: false),
                    icon: Icons.format_clear_rounded,
                    label: context.tr('removeText'),
                  ),
                ),
                if (sel != null) ...[
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => _remove(context, selectedOnly: true),
                      icon: const Icon(Icons.highlight_alt_rounded),
                      label: Text(context.tr('removeSelected'), maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                  ),
                ],
              ],
            ),
            if (sel != null && sel.clean) _BubbleClean(c: c, r: sel, run: run),
            if (sel == null &&
                c.page.regions.any(
                  (r) => r.cleanStatus == CleanStatus.offered || r.cleanStatus == CleanStatus.needsBubble,
                ))
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(context.tr('tapAmberHint'), style: TextStyle(color: AppColors.textDim, fontSize: 12)),
              ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: _MiniTool(
                    icon: Icons.auto_fix_high_rounded,
                    label: context.tr('aiCleanup'),
                    onTap: c.page.cleanIndex < 0 && c.page.regions.every((r) => !r.clean || r.translation.isEmpty)
                        ? null
                        : () => openCleanup(context, c),
                  ),
                ),
                Expanded(
                  child: _MiniTool(
                    icon: Icons.healing_rounded,
                    label: context.tr('eraser'),
                    active: c.drawEnabled && c.brushMode == BrushMode.heal,
                    onTap: () {
                      final on = !(c.drawEnabled && c.brushMode == BrushMode.heal);
                      c.brushMode = BrushMode.heal;
                      c.drawEnabled = on;
                      c.eyedropper = false;
                      c.refresh();
                    },
                  ),
                ),
                Expanded(
                  child: _MiniTool(
                    icon: Icons.settings_backup_restore_rounded,
                    label: context.tr('restoreBrush'),
                    active: c.drawEnabled && c.brushMode == BrushMode.restore,
                    onTap: () {
                      final on = !(c.drawEnabled && c.brushMode == BrushMode.restore);
                      c.brushMode = BrushMode.restore;
                      c.drawEnabled = on;
                      c.eyedropper = false;
                      c.refresh();
                    },
                  ),
                ),
                Expanded(
                  child: _MiniTool(
                    icon: Icons.format_paint_rounded,
                    label: context.tr('brush_paint'),
                    active: c.drawEnabled && c.brushMode == BrushMode.paint,
                    onTap: () {
                      final on = !(c.drawEnabled && c.brushMode == BrushMode.paint);
                      c.brushMode = BrushMode.paint;
                      c.drawEnabled = on;
                      c.eyedropper = false;
                      c.refresh();
                    },
                  ),
                ),
                Expanded(
                  child: _MiniTool(
                    icon: Icons.history_rounded,
                    label: context.tr('revertOriginalShort'),
                    onTap: c.page.cleanIndex < 0
                        ? null
                        : () async {
                            final ok = await confirm(
                              context,
                              title: context.tr('revertOriginal'),
                              body: context.tr('revertOriginalBody'),
                              action: context.tr('restore'),
                            );
                            if (ok) c.revertToOriginal();
                          },
                  ),
                ),
              ],
            ),
            Row(
              children: [
                Expanded(
                  child: _MiniTool(
                    icon: Icons.gesture_rounded,
                    label: context.tr('selectionTool'),
                    active: c.lasso,
                    onTap: () {
                      c.lasso = !c.lasso;
                      c.lassoPts.clear();
                      c.drawEnabled = false;
                      c.eyedropper = false;
                      c.pickingBubble = false;
                      c.refresh();
                      if (c.lasso) showMessage(context, context.tr('selectionHint'));
                    },
                  ),
                ),
                Expanded(
                  child: _MiniTool(
                    icon: Icons.brush_rounded,
                    label: context.tr('whiteBrush'),
                    active: c.drawEnabled && c.brushMode == BrushMode.paint && c.paintColor == 0xFFFFFFFF,
                    onTap: () {
                      final on = !(c.drawEnabled && c.brushMode == BrushMode.paint && c.paintColor == 0xFFFFFFFF);
                      c.brushMode = BrushMode.paint;
                      c.paintColor = 0xFFFFFFFF;
                      c.drawEnabled = on;
                      c.lasso = false;
                      c.eyedropper = false;
                      c.refresh();
                    },
                  ),
                ),
                Expanded(
                  child: _MiniTool(
                    icon: Icons.compare_rounded,
                    label: context.tr('beforeAfter'),
                    onTap: c.page.cleanIndex < 0 ? null : () => c.setMode(EditorMode.compare),
                  ),
                ),
                Expanded(
                  child: _MiniTool(
                    icon: Icons.done_all_rounded,
                    label: context.tr('approveAll').replaceAll('{n}', '${c.pendingReview}'),
                    onTap: c.pendingReview == 0
                        ? null
                        : () {
                            final n = c.approveAllCleans();
                            showMessage(context, context.tr('approvedN').replaceAll('{n}', '$n'));
                          },
                  ),
                ),
              ],
            ),
            if (sel != null && c.page.cleanIndex >= 0)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: TextButton.icon(
                  onPressed: () => run(() => c.restoreSelected(context.tr('restoring'))),
                  icon: const Icon(Icons.undo_rounded, size: 18),
                  label: Text(context.tr('restoreSelectedArea')),
                ),
              ),
            if (brushTools) ...[
              const SizedBox(height: 6),
              Row(
                children: [
                  Icon(Icons.circle, size: 9, color: AppColors.textDim),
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
                  Icon(Icons.circle, size: 20, color: AppColors.textDim),
                  if (c.brushMode == BrushMode.paint) ...[
                    const SizedBox(width: 8),
                    GestureDetector(
                      onTap: () async {
                        final col = await pickColor(context, c.paintColor);
                        if (col != null) {
                          c.paintColor = col;
                          c.refresh();
                        }
                      },
                      child: Container(
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(
                          color: Color(c.paintColor),
                          shape: BoxShape.circle,
                          border: Border.all(color: AppColors.text, width: 2),
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: context.tr('eyedropper'),
                      icon: Icon(Icons.colorize_rounded, color: c.eyedropper ? AppColors.accent2 : AppColors.text),
                      onPressed: () {
                        c.eyedropper = !c.eyedropper;
                        c.refresh();
                      },
                    ),
                  ],
                ],
              ),
            ],
            const SizedBox(height: 4),
            Text(
              c.eyedropper
                  ? context.tr('eyedropperHint')
                  : c.drawEnabled
                  ? context.tr('brushHint_${c.brushMode.name}')
                  : context.tr('removeTextHint'),
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.textDim, fontSize: 11.5),
            ),
          ],
        ),
      ),
    );
  }
}

class _MiniTool extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool active;
  const _MiniTool({required this.icon, required this.label, this.onTap, this.active = false});
  @override
  Widget build(BuildContext context) {
    return Opacity(
      opacity: onTap == null ? 0.4 : 1,
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          margin: const EdgeInsets.symmetric(horizontal: 2),
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            color: active ? AppColors.accent : AppColors.surface3,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 20, color: active ? AppColors.onAccent : AppColors.text),
              const SizedBox(height: 3),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                  color: active ? AppColors.onAccent : AppColors.text,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// AI tools

class _AiPanel extends StatelessWidget {
  final EditorController c;
  final _Runner run;
  const _AiPanel({required this.c, required this.run});

  @override
  Widget build(BuildContext context) {
    final hasRegions = c.page.regions.isNotEmpty;
    final translated = c.page.regions.any((r) => r.translation.trim().isNotEmpty);
    final issues = c.issues;
    final errors = issues.where((i) => i.severity == IssueSeverity.error).length;
    return _PanelBox(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ToolTile(
              icon: Icons.radar_rounded,
              title: context.tr('aiInspect'),
              subtitle: context.tr('aiInspectHint'),
              highlight: true,
              onTap: !hasRegions
                  ? null
                  : () => run(() async {
                      final found = await c.inspect(context.tr('inspecting'));
                      if (context.mounted) {
                        await showInspectionSheet(context, c, issues: found, title: context.tr('aiInspect'));
                      }
                    }),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: ToolTile(
                    icon: Icons.auto_fix_high_rounded,
                    title: context.tr('aiCleanup'),
                    subtitle: context.tr('aiCleanupShort'),
                    gradient: AppColors.warmGradient,
                    onTap: !hasRegions ? null : () => openCleanup(context, c),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: ToolTile(
                    icon: Icons.build_circle_rounded,
                    title: context.tr('autoFix'),
                    subtitle: context.tr('autoFixShort'),
                    gradient: AppColors.tinted(AppColors.success),
                    onTap: !hasRegions
                        ? null
                        : () => run(() async {
                            final rep = await c.autoRepair(context.tr('autoFixing'));
                            if (context.mounted) {
                              await showInspectionSheet(context, c, report: rep, title: context.tr('autoFix'));
                            }
                          }),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            ToolTile(
              icon: Icons.fact_check_rounded,
              title: context.tr('qualityCheck'),
              subtitle: context.tr('qualityCheckHint'),
              gradient: AppColors.tinted(AppColors.blue),
              onTap: !translated
                  ? null
                  : () => run(() async {
                      final n = await c.qualityCheck(context.tr('checkingQuality'));
                      if (!context.mounted) return;
                      showMessage(context, context.tr('qualityDone').replaceAll('{n}', '$n'));
                      c.setMode(EditorMode.translate);
                    }),
            ),
            if (issues.isNotEmpty) ...[
              const SizedBox(height: 10),
              InkWell(
                borderRadius: BorderRadius.circular(14),
                onTap: () => showInspectionSheet(context, c, issues: issues, title: context.tr('aiInspect')),
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: (errors > 0 ? AppColors.danger : AppColors.warning).withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: (errors > 0 ? AppColors.danger : AppColors.warning).withValues(alpha: 0.4),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.report_rounded, color: errors > 0 ? AppColors.danger : AppColors.warning),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          context.tr('openIssues').replaceAll('{n}', '${issues.length}'),
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                      IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: context.tr('hideMarks'),
                        icon: const Icon(Icons.close_rounded, size: 18),
                        onPressed: c.clearIssues,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Opens AI COMIC CLEANUP: choose auto or review mode.
Future<void> openCleanup(BuildContext context, EditorController c) async {
  final mode = await showModalBottomSheet<String>(
    context: context,
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 0, 18, 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SectionHeader(context.tr('aiCleanup'), icon: Icons.auto_fix_high_rounded),
            Text(context.tr('aiCleanupHint'), style: TextStyle(color: AppColors.textDim, fontSize: 13, height: 1.45)),
            const SizedBox(height: 14),
            ToolTile(
              icon: Icons.bolt_rounded,
              title: context.tr('autoCleanup'),
              subtitle: context.tr('autoCleanupHint'),
              highlight: true,
              onTap: () => Navigator.pop(ctx, 'auto'),
            ),
            const SizedBox(height: 8),
            ToolTile(
              icon: Icons.checklist_rounded,
              title: context.tr('reviewMode'),
              subtitle: context.tr('reviewModeHint'),
              gradient: AppColors.tinted(AppColors.blue),
              onTap: () => Navigator.pop(ctx, 'review'),
            ),
          ],
        ),
      ),
    ),
  );
  if (mode == null || !context.mounted) return;
  await c.guard(() async {
    if (mode == 'auto') {
      final rep = await c.autoRepair(context.tr('cleaningUp'), imageOnly: true);
      if (context.mounted) {
        await showInspectionSheet(context, c, report: rep, title: context.tr('aiCleanup'));
      }
    } else {
      final (found, preview) = await c.reviewCleanup(context.tr('inspecting'));
      if (context.mounted) {
        await showInspectionSheet(
          context,
          c,
          issues: found,
          previewPath: preview,
          reviewMode: true,
          title: context.tr('aiCleanup'),
        );
      }
    }
  });
}

// ---------------------------------------------------------------------------
// Export

class _ExportPanel extends StatelessWidget {
  final EditorController c;
  const _ExportPanel({required this.c});
  @override
  Widget build(BuildContext context) {
    final p = c.project;
    final ch = c.chapter;
    return _PanelBox(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ToolTile(
              icon: Icons.image_rounded,
              title: context.tr('exportPage'),
              subtitle: context.tr('exportPageHint'),
              highlight: true,
              onTap: () =>
                  showExportSheet(context, p, [c.page], '${p.name} - ${c.pageIndex + 1}', initial: ExportFormat.png),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: ToolTile(
                    icon: Icons.folder_zip_rounded,
                    title: context.tr('exportChapter'),
                    subtitle: '${ch.pages.length} ${context.tr('pagesShort')}',
                    gradient: AppColors.tinted(AppColors.blue),
                    onTap: () =>
                        showExportSheet(context, p, ch.pages, '${p.name} - ${ch.name}', initial: ExportFormat.zip),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: ToolTile(
                    icon: Icons.picture_as_pdf_rounded,
                    title: context.tr('exportPdf'),
                    subtitle: ch.name,
                    gradient: AppColors.warmGradient,
                    onTap: () =>
                        showExportSheet(context, p, ch.pages, '${p.name} - ${ch.name}', initial: ExportFormat.pdf),
                  ),
                ),
              ],
            ),
          ],
        ),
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
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              context.tr('letterHint'),
              textAlign: TextAlign.center,
              style: TextStyle(color: AppColors.textDim, fontSize: 13),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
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
              ],
            ),
          ],
        ),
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
    final lay = layoutOf(r);
    final size = lay.fontSize > 0 ? lay.fontSize : s.fontSize;
    final online = context.read<AppSettings>().translator == TranslatorKind.llm;
    final maxSize = (r.layoutRect.height * 0.9).clamp(12.0, 600.0);
    Widget iconBtn(IconData i, String tip, VoidCallback onTap) => IconButton.filledTonal(
      visualDensity: VisualDensity.compact,
      tooltip: tip,
      onPressed: onTap,
      icon: Icon(i, size: 20),
    );
    return _PanelBox(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Preview original / translated.
            SegmentedButton<bool>(
              showSelectedIcon: false,
              segments: [
                ButtonSegment(
                  value: true,
                  icon: const Icon(Icons.image_outlined, size: 18),
                  label: Text(context.tr('original')),
                ),
                ButtonSegment(
                  value: false,
                  icon: const Icon(Icons.translate_rounded, size: 18),
                  label: Text(context.tr('translated')),
                ),
              ],
              selected: {c.showOriginal},
              onSelectionChanged: (v) {
                c.showOriginal = v.first;
                c.refresh();
              },
            ),
            const SizedBox(height: 8),
            // Text tools: A− A+ AUTO FIT, line spacing, versions.
            SizedBox(
              height: 64,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  for (final (icon, key, onTap) in <(IconData, String, VoidCallback)>[
                    (Icons.text_decrease_rounded, 'fontSmaller', () => c.stepFont(r, 1 / 1.1)),
                    (Icons.text_increase_rounded, 'fontBigger', () => c.stepFont(r, 1.1)),
                    (
                      Icons.fit_screen_rounded,
                      'autoFitBtn',
                      () => c.guard(() async {
                        final ok = await c.autoFit(r, context.tr('fitting'));
                        if (context.mounted) {
                          showMessage(context, context.tr(ok ? 'fitOk' : 'fitStillTooLong'), error: !ok);
                        }
                      }),
                    ),
                    (Icons.format_line_spacing_rounded, 'spacingLess', () => c.stepSpacing(r, -0.1)),
                    (Icons.expand_rounded, 'spacingMore', () => c.stepSpacing(r, 0.1)),
                    if (r.alternatives.isNotEmpty)
                      (Icons.compare_arrows_rounded, 'versions', () => showVersionsSheet(context, c, r)),
                  ])
                    SizedBox(
                      width: 74,
                      child: _MiniTool(icon: icon, label: context.tr(key), onTap: onTap),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            TextField(
              controller: _text,
              textDirection: TextDirection.rtl,
              textAlign: TextAlign.right,
              minLines: 1,
              maxLines: 4,
              style: TextStyle(fontFamily: s.fontFamily, fontSize: 16),
              decoration: InputDecoration(
                isDense: true,
                labelText: context.tr('editTranslation'),
                helperText: r.sourceText.isEmpty ? null : r.sourceText,
                helperMaxLines: 2,
              ),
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
            // Fit status.
            Container(
              padding: const EdgeInsets.fromLTRB(10, 6, 6, 6),
              decoration: BoxDecoration(
                color: (lay.fits ? AppColors.success : AppColors.danger).withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: (lay.fits ? AppColors.success : AppColors.danger).withValues(alpha: 0.4)),
              ),
              child: Row(
                children: [
                  Icon(
                    lay.fits ? Icons.check_circle_rounded : Icons.error_rounded,
                    size: 18,
                    color: lay.fits ? AppColors.success : AppColors.danger,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      lay.fits
                          ? '${context.tr('textFits')} • ${size.toStringAsFixed(0)} px • ${lay.lines.length} ${context.tr('linesShort')}'
                          : context.tr('textDoesNotFit'),
                      style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                    ),
                  ),
                  TextButton(
                    onPressed: () => c.guard(() async {
                      final ok = await c.autoFit(r, context.tr('fitting'));
                      if (context.mounted)
                        showMessage(context, context.tr(ok ? 'fitOk' : 'fitStillTooLong'), error: !ok);
                    }),
                    child: Text(context.tr('autoFitBtn')),
                  ),
                ],
              ),
            ),
            if (!lay.fits && online)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: OutlinedButton.icon(
                  onPressed: () => c.guard(() async {
                    final ok = await c.shorten(r, context.tr('shortening'));
                    if (context.mounted) {
                      showMessage(context, context.tr(ok ? 'shortened' : 'fitStillTooLong'), error: !ok);
                    }
                  }),
                  icon: const Icon(Icons.short_text_rounded),
                  label: Text(context.tr('shortenAi')),
                ),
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
            Row(
              children: [
                Expanded(child: Text(context.tr('fontSize'))),
                Text(context.tr('autoFit'), style: TextStyle(fontSize: 12.5, color: AppColors.textDim)),
                Switch(
                  value: s.autoFit,
                  onChanged: (v) => c.editStyle(r, (st) {
                    st.autoFit = v;
                    if (!v) st.fontSize = size;
                  }),
                ),
              ],
            ),
            Slider(
              min: 6,
              max: maxSize,
              value: size.clamp(6, maxSize).toDouble(),
              label: size.toStringAsFixed(0),
              onChangeStart: (_) => c.checkpoint(),
              onChanged: (v) => c.editStyle(r, (st) {
                st.autoFit = false;
                st.fontSize = v;
              }, record: false),
            ),
            Row(
              children: [
                Text(context.tr('lineSpacing')),
                Expanded(
                  child: Slider(
                    min: 0.9,
                    max: 2.0,
                    value: (s.autoFit ? lay.lineSpacing : s.lineHeight).clamp(0.9, 2.0),
                    onChangeStart: (_) => c.checkpoint(),
                    onChanged: (v) => c.editStyle(r, (st) => st.lineHeight = v, record: false),
                  ),
                ),
              ],
            ),
            SegmentedButton<TextAlignment>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: TextAlignment.right, icon: Icon(Icons.format_align_right_rounded)),
                ButtonSegment(value: TextAlignment.center, icon: Icon(Icons.format_align_center_rounded)),
                ButtonSegment(value: TextAlignment.left, icon: Icon(Icons.format_align_left_rounded)),
              ],
              selected: {s.align == TextAlignment.justify ? TextAlignment.center : s.align},
              onSelectionChanged: (v) => c.editStyle(r, (st) => st.align = v.first),
            ),
            const SizedBox(height: 10),
            // Position & size of the text box.
            Text(context.tr('textPosition'), style: TextStyle(fontSize: 12.5, color: AppColors.textDim)),
            const SizedBox(height: 4),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 4,
              runSpacing: 4,
              children: [
                iconBtn(Icons.arrow_upward_rounded, context.tr('moveUp'), () => c.nudge(r, 0, -0.04)),
                iconBtn(Icons.arrow_downward_rounded, context.tr('moveDown'), () => c.nudge(r, 0, 0.04)),
                iconBtn(Icons.arrow_back_rounded, context.tr('moveLeft'), () => c.nudge(r, -0.04, 0)),
                iconBtn(Icons.arrow_forward_rounded, context.tr('moveRight'), () => c.nudge(r, 0.04, 0)),
                iconBtn(Icons.filter_center_focus_rounded, context.tr('centerText'), () => c.centerBox(r)),
                iconBtn(Icons.zoom_out_map_rounded, context.tr('biggerBox'), () => c.scaleBox(r, 1.1)),
                iconBtn(Icons.zoom_in_map_rounded, context.tr('smallerBox'), () => c.scaleBox(r, 0.9)),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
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
              ],
            ),
            Row(
              children: [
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
              ],
            ),
            Row(
              children: [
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
              ],
            ),
          ],
        ),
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
          border: Border.all(color: AppColors.border),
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
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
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
            ],
          ),
          Text(context.tr('compareHint'), style: TextStyle(color: AppColors.textDim, fontSize: 12)),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Per-balloon cleaning

class _BubbleClean extends StatelessWidget {
  final EditorController c;
  final TextRegion r;
  final _Runner run;
  const _BubbleClean({required this.c, required this.r, required this.run});

  String _statusText(BuildContext context) {
    final conf = r.cleanConfidence == null ? '' : ' (${(r.cleanConfidence! * 100).round()}%)';
    return switch (r.cleanStatus) {
      CleanStatus.ok => context.tr('st_ok') + conf,
      CleanStatus.offered => context.tr('st_offered'),
      CleanStatus.review => context.tr('st_review') + conf,
      CleanStatus.needsBubble => context.tr('st_needsBubble'),
      CleanStatus.kept => context.tr('st_kept'),
      CleanStatus.failed => context.tr('st_failed'),
      CleanStatus.none => context.tr('st_none'),
    };
  }

  void _apply(BuildContext context, CleanMethod m) => run(() async {
    final rep = await c.cleanWith(context.tr('cleaningBubble'), r, m);
    if (!context.mounted || rep == null) return;
    if (r.cleanStatus == CleanStatus.needsBubble) {
      showMessage(context, context.tr('st_needsBubble'), error: true);
    } else if (r.cleanStatus == CleanStatus.offered) {
      showMessage(context, context.tr('st_offered'), error: true);
    }
  });

  @override
  Widget build(BuildContext context) {
    final methods = [
      (CleanMethod.auto, Icons.auto_awesome_rounded, 'm_auto'),
      (CleanMethod.restore, Icons.auto_fix_high_rounded, 'm_restore'),
      (CleanMethod.whiteFill, Icons.format_color_fill_rounded, 'm_white'),
      (CleanMethod.keep, Icons.history_rounded, 'm_keep'),
    ];
    final color = cleanStatusColor(r);
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.surface2,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.6)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(Icons.circle, size: 10, color: color),
              const SizedBox(width: 6),
              Expanded(
                child: Text(_statusText(context), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13)),
              ),
            ],
          ),
          if (r.cleanKind != null || r.cleanIssues.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                [
                  if (r.cleanKind != null) context.tr('kind_${r.cleanKind}'),
                  ...r.cleanIssues.map((i) => context.tr('issue_clean_${i.replaceAll(' ', '_').replaceAll('/', '')}')),
                ].join(' • '),
                style: TextStyle(color: AppColors.textDim, fontSize: 12),
              ),
            ),
          if (r.cleanStatus == CleanStatus.review) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: c.busy != null ? null : () => c.approveClean(r),
                    icon: const Icon(Icons.check_rounded, size: 18),
                    label: Text(context.tr('approve')),
                  ),
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: OutlinedButton.icon(
                    onPressed: c.busy != null ? null : () => run(() => c.rejectClean(context.tr('restoring'), r)),
                    icon: const Icon(Icons.close_rounded, size: 18),
                    label: Text(context.tr('reject')),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final (m, icon, key) in methods)
                ChoiceChip(
                  avatar: Icon(icon, size: 16),
                  label: Text(context.tr(key)),
                  selected: r.cleanMethod == m,
                  onSelected: c.busy != null ? null : (_) => _apply(context, m),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: c.busy != null ? null : () => showAlternativesSheet(context, c, r, run),
                  icon: const Icon(Icons.compare_rounded, size: 18),
                  label: Text(context.tr('compareOptions'), maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: c.busy != null
                      ? null
                      : () {
                          c.startPickBubble();
                          showMessage(context, context.tr('tapInsideBubble'));
                        },
                  icon: Icon(c.pickingBubble ? Icons.touch_app : Icons.touch_app_outlined, size: 18),
                  label: Text(context.tr('selectBubble'), maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Before / after previews of the methods for one balloon; the user picks.
Future<void> showAlternativesSheet(BuildContext context, EditorController c, TextRegion r, _Runner run) async {
  List<CleanAlternative> alts = const [];
  await run(() async {
    alts = await c.alternatives(context.tr('preparingPreviews'), r);
  });
  if (!context.mounted || alts.isEmpty) return;
  String name(CleanMethod m) => switch (m) {
    CleanMethod.keep => context.tr('original'),
    CleanMethod.restore => context.tr('m_restore'),
    CleanMethod.whiteFill => context.tr('m_white'),
    CleanMethod.auto => context.tr('m_auto'),
  };
  final chosen = await showModalBottomSheet<CleanMethod>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SectionHeader(context.tr('compareOptions'), icon: Icons.compare_rounded),
            Text(context.tr('compareOptionsHint'), style: TextStyle(color: AppColors.textDim, fontSize: 12)),
            const SizedBox(height: 10),
            SizedBox(
              height: 260,
              child: Row(
                children: [
                  for (final a in alts)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 3),
                        child: Column(
                          children: [
                            Expanded(
                              child: InkWell(
                                onTap: a.path.isEmpty ? null : () => Navigator.pop(ctx, a.method),
                                borderRadius: BorderRadius.circular(10),
                                child: Container(
                                  decoration: BoxDecoration(
                                    color: AppColors.surface2,
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(
                                      color: a.status == CleanStatus.ok
                                          ? const Color(0xFF34C77B)
                                          : a.status == CleanStatus.kept
                                          ? AppColors.textFaint
                                          : const Color(0xFFF2B33D),
                                    ),
                                  ),
                                  clipBehavior: Clip.antiAlias,
                                  alignment: Alignment.center,
                                  child: a.path.isEmpty
                                      ? Padding(
                                          padding: const EdgeInsets.all(8),
                                          child: Text(
                                            context.tr('st_needsBubble'),
                                            textAlign: TextAlign.center,
                                            style: const TextStyle(fontSize: 11.5),
                                          ),
                                        )
                                      : Image.file(File(a.path), fit: BoxFit.contain),
                                ),
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(name(a.method), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 12)),
                            if (a.method != CleanMethod.keep && a.path.isNotEmpty)
                              Text(
                                a.status == CleanStatus.ok
                                    ? '${(a.confidence * 100).round()}%'
                                    : context.tr('checkFailed'),
                                style: TextStyle(color: AppColors.textDim, fontSize: 11),
                              ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
  if (chosen == null || !context.mounted) return;
  await run(() async {
    await c.cleanWith(context.tr('cleaningBubble'), r, chosen);
  });
}

// ---------------------------------------------------------------------------
// White Cover

class _CoverPanel extends StatelessWidget {
  final EditorController c;
  const _CoverPanel({required this.c});

  @override
  Widget build(BuildContext context) {
    final tools = [
      (CoverTool.brush, Icons.brush_rounded, 'cover_brush'),
      (CoverTool.eraser, Icons.auto_fix_off_rounded, 'cover_eraser'),
      (CoverTool.rect, Icons.crop_square_rounded, 'cover_rect'),
      (CoverTool.ellipse, Icons.circle_outlined, 'cover_ellipse'),
      (CoverTool.freehand, Icons.gesture_rounded, 'cover_freehand'),
      (CoverTool.polygon, Icons.polyline_rounded, 'cover_polygon'),
      (CoverTool.select, Icons.open_with_rounded, 'cover_select'),
    ];
    final t = c.coverTool;
    final draft = c.coverDraft;
    final sel = c.selectedCover;
    final maxBrush = math.max(40.0, (c.page.width + c.page.height) / 2 * 0.08);
    return Glass(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            SectionHeader(context.tr('whiteCover'), icon: Icons.format_paint_rounded),
            SizedBox(
              height: 64,
              child: ListView(
                scrollDirection: Axis.horizontal,
                children: [
                  for (final (tool, icon, key) in tools)
                    SizedBox(
                      width: 72,
                      child: _MiniTool(
                        icon: icon,
                        label: context.tr(key),
                        active: t == tool,
                        onTap: () => c.setCoverTool(tool),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 4),
            Text(context.tr('coverHint_${t.name}'), style: TextStyle(color: AppColors.textDim, fontSize: 12)),
            if (t == CoverTool.brush || t == CoverTool.eraser)
              Row(
                children: [
                  Text(context.tr('brushSize')),
                  Expanded(
                    child: Slider(
                      min: 2,
                      max: maxBrush,
                      value: c.effectiveCoverBrush.clamp(2.0, maxBrush),
                      label: c.effectiveCoverBrush.toStringAsFixed(0),
                      onChanged: (v) {
                        c.coverBrush = v;
                        c.refresh();
                      },
                    ),
                  ),
                ],
              ),
            if (t != CoverTool.eraser)
              Row(
                children: [
                  Text(context.tr('opacity')),
                  Expanded(
                    child: Slider(
                      min: 0.1,
                      max: 1,
                      value: (sel?.opacity ?? c.coverOpacity).clamp(0.1, 1.0),
                      label: '${((sel?.opacity ?? c.coverOpacity) * 100).round()}%',
                      onChangeStart: sel == null ? null : (_) => c.checkpoint(),
                      onChanged: (v) => c.setSelectedCoverOpacity(v, record: false),
                    ),
                  ),
                ],
              ),
            if (draft != null) ...[
              const SizedBox(height: 4),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () {
                        if (!c.applyCoverDraft()) showMessage(context, context.tr('coverTooSmall'), error: true);
                      },
                      icon: const Icon(Icons.check_rounded),
                      label: Text(context.tr('applyWhiteCover'), maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                  ),
                  const SizedBox(width: 6),
                  OutlinedButton(onPressed: c.cancelCoverDraft, child: Text(context.tr('cancel'))),
                ],
              ),
            ],
            if (t == CoverTool.select && sel != null) ...[
              const SizedBox(height: 4),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: c.deleteSelectedCover,
                      icon: const Icon(Icons.delete_outline_rounded),
                      label: Text(context.tr('deleteCover')),
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: Text(
                    context.tr('coverCount').replaceAll('{n}', '${c.page.covers.where((x) => !x.erase).length}'),
                    style: TextStyle(color: AppColors.textDim, fontSize: 12),
                  ),
                ),
                Flexible(
                  child: TextButton.icon(
                    onPressed: c.page.covers.isEmpty
                        ? null
                        : () async {
                            final ok = await confirm(
                              context,
                              title: context.tr('removeAllCovers'),
                              body: context.tr('removeAllCoversHint'),
                            );
                            if (ok) c.clearCovers();
                          },
                    icon: const Icon(Icons.history_rounded, size: 18),
                    label: Text(context.tr('removeAllCovers'), maxLines: 1, overflow: TextOverflow.ellipsis),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Compare the translation with its other versions (earlier ones and the
/// AI's shorter ones) — with whether each fits — and choose one.
Future<void> showVersionsSheet(BuildContext context, EditorController c, TextRegion r) {
  final versions = [r.translation, ...r.alternatives.where((a) => a != r.translation)];
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (ctx) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SectionHeader(context.tr('versions'), icon: Icons.compare_arrows_rounded),
            if (r.sourceText.isNotEmpty) Text(r.sourceText, style: TextStyle(color: AppColors.textDim, fontSize: 12.5)),
            const SizedBox(height: 8),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final v in versions)
                    Builder(
                      builder: (_) {
                        final test = r.copy()
                          ..translation = v
                          ..style.autoFit = true;
                        final lay = layoutOf(test);
                        final note = r.altNotes[v];
                        final current = v == r.translation;
                        return Card(
                          color: current ? AppColors.accent.withValues(alpha: 0.12) : null,
                          child: ListTile(
                            title: Text(v, textDirection: TextDirection.rtl, textAlign: TextAlign.right),
                            subtitle: Text(
                              [
                                if (current) context.tr('currentVersion'),
                                '${v.length} ${context.tr('chars')}',
                                lay.fits
                                    ? '${context.tr('textFits')} • ${lay.fontSize.toStringAsFixed(0)} px'
                                    : context.tr('textDoesNotFit'),
                                if (note != null)
                                  note.isEmpty
                                      ? context.tr('keepsMeaning')
                                      : '${context.tr('loses')}: ${note == '-' ? '…' : note}',
                              ].join(' • '),
                              style: TextStyle(fontSize: 12, color: lay.fits ? AppColors.textDim : AppColors.danger),
                            ),
                            onTap: current
                                ? null
                                : () {
                                    c.chooseTranslation(r, v);
                                    Navigator.pop(ctx);
                                  },
                          ),
                        );
                      },
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}
