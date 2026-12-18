import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n.dart';
import '../models/models.dart';
import '../services/batch_controller.dart';
import '../services/import_service.dart';
import '../services/page_processor.dart';
import '../services/project_store.dart';
import 'batch_screen.dart';
import 'dialogs.dart';
import 'editor/editor_screen.dart';
import 'export_sheet.dart';
import 'project_memory_screen.dart';
import 'theme.dart';

String stageLabel(BuildContext context, PageStage s) => context.tr('stage_${s.name}');

Color stageColor(PageStage s) {
  switch (s) {
    case PageStage.imported:
      return AppColors.textDim;
    case PageStage.detected:
      return AppColors.warning;
    case PageStage.translated:
      return AppColors.accent2;
    case PageStage.cleaned:
      return AppColors.pink;
    case PageStage.lettered:
      return AppColors.success;
  }
}

class ProjectScreen extends StatefulWidget {
  final String projectId;
  const ProjectScreen({super.key, required this.projectId});
  @override
  State<ProjectScreen> createState() => _ProjectScreenState();
}

class _ProjectScreenState extends State<ProjectScreen> {
  int _chapter = 0;

  Future<void> _import(Project p, Chapter ch) async {
    final importer = context.read<ImportService>();
    final files = await importer.pick();
    if (files.isEmpty || !mounted) return;
    final res = await runWithProgress(
      context,
      context.tr('importing'),
      (n) => importer.importFiles(p, ch, files, onProgress: (d, t, l) => n.value = ProgressInfo(d, t, l)),
    );
    if (!mounted) return;
    setState(() {});
    final msg = context.tr('importedN').replaceAll('{n}', '${res.added}');
    showMessage(
      context,
      res.skipped.isEmpty ? msg : '$msg\n${context.tr('skipped')}: ${res.skipped.join(', ')}',
      error: res.added == 0,
    );
  }

  Future<void> _addChapter(Project p) async {
    final name = await promptText(
      context,
      title: context.tr('newChapter'),
      initial: '${context.tr('chapter')} ${p.chapters.length + 1}',
    );
    if (name == null || !mounted) return;
    p.chapters.add(Chapter(name: name));
    context.read<ProjectStore>().touch(p);
    setState(() => _chapter = p.chapters.length - 1);
  }

  Future<void> _chapterMenu(Project p, int i) async {
    final store = context.read<ProjectStore>();
    final ch = p.chapters[i];
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (c) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.edit_rounded),
              title: Text(context.tr('renameChapter')),
              onTap: () => Navigator.pop(c, 'rename'),
            ),
            if (p.chapters.length > 1)
              ListTile(
                leading: const Icon(Icons.delete_outline_rounded, color: AppColors.danger),
                title: Text(context.tr('deleteChapter'), style: const TextStyle(color: AppColors.danger)),
                onTap: () => Navigator.pop(c, 'delete'),
              ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    if (action == 'rename') {
      final n = await promptText(context, title: context.tr('renameChapter'), initial: ch.name);
      if (n != null) {
        ch.name = n;
        store.touch(p);
        setState(() {});
      }
    } else if (action == 'delete') {
      final ok = await confirm(
        context,
        title: context.tr('deleteChapter'),
        body: context.tr('deleteChapterBody').replaceAll('{name}', ch.name),
        destructive: true,
      );
      if (ok) {
        p.chapters.removeAt(i);
        _chapter = _chapter.clamp(0, p.chapters.length - 1);
        await store.saveNow(p);
        await store.collectGarbage(p);
        setState(() {});
      }
    }
  }

  Future<void> _pageMenu(Project p, Chapter ch, int index) async {
    final store = context.read<ProjectStore>();
    final page = ch.pages[index];
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (c) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.edit_note_rounded),
              title: Text(context.tr('openEditor')),
              onTap: () => Navigator.pop(c, 'open'),
            ),
            ListTile(
              leading: const Icon(Icons.swap_horiz_rounded),
              title: Text(context.tr('replacePage')),
              onTap: () => Navigator.pop(c, 'replace'),
            ),
            ListTile(
              leading: const Icon(Icons.ios_share_rounded),
              title: Text(context.tr('exportPage')),
              onTap: () => Navigator.pop(c, 'export'),
            ),
            ListTile(
              leading: const Icon(Icons.delete_outline_rounded, color: AppColors.danger),
              title: Text(context.tr('deletePage'), style: const TextStyle(color: AppColors.danger)),
              onTap: () => Navigator.pop(c, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (!mounted) return;
    switch (action) {
      case 'open':
        _open(p, ch, index);
      case 'replace':
        final importer = context.read<ImportService>();
        final f = await importer.pickSingleImage();
        if (f.isEmpty || !mounted) return;
        try {
          await importer.replacePage(p, page, f.first);
          if (mounted) setState(() {});
        } catch (e) {
          if (mounted) showMessage(context, '$e', error: true);
        }
      case 'export':
        await showExportSheet(context, p, [page], '${p.name} - ${index + 1}');
      case 'delete':
        final ok = await confirm(
          context,
          title: context.tr('deletePage'),
          body: context.tr('deletePageBody'),
          destructive: true,
        );
        if (ok) {
          ch.pages.removeAt(index);
          await store.saveNow(p);
          await store.collectGarbage(p);
          if (mounted) setState(() {});
        }
    }
  }

  void _open(Project p, Chapter ch, int index) async {
    await Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => EditorScreen(project: p, chapter: ch, initialPage: index),
      ),
    );
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<ProjectStore>();
    final p = store.byId(widget.projectId);
    if (p == null) {
      return Scaffold(
        appBar: AppBar(),
        body: Center(child: Text(context.tr('notFound'))),
      );
    }
    if (p.chapters.isEmpty) p.chapters.add(Chapter(name: '${context.tr('chapter')} 1'));
    _chapter = _chapter.clamp(0, p.chapters.length - 1);
    final ch = p.chapters[_chapter];
    final processor = context.read<PageProcessor>();
    final batch = context.watch<BatchController>();
    final busy = batch.running && batch.chapter?.id == ch.id;

    return AuroraBackground(
      intensity: 0.75,
      child: Scaffold(
        backgroundColor: Colors.transparent,
        appBar: AppBar(
          title: Text(p.name, style: const TextStyle(fontWeight: FontWeight.w800)),
          actions: [
            IconButton(
              tooltip: context.tr('translationMemory'),
              icon: const Icon(Icons.psychology_rounded),
              onPressed: () =>
                  Navigator.of(context).push(MaterialPageRoute(builder: (_) => ProjectMemoryScreen(project: p))),
            ),
            IconButton(
              tooltip: context.tr('rename'),
              icon: const Icon(Icons.edit_rounded),
              onPressed: () async {
                final n = await promptText(
                  context,
                  title: context.tr('rename'),
                  initial: p.name,
                  hint: context.tr('projectName'),
                );
                if (n != null) await store.rename(p, n);
              },
            ),
          ],
        ),
        body: DesktopWidth(
          child: Column(
            children: [
              SizedBox(
                height: 48,
                child: ListView(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  children: [
                    for (int i = 0; i < p.chapters.length; i++)
                      Padding(
                        padding: const EdgeInsetsDirectional.only(end: 8),
                        child: GestureDetector(
                          onLongPress: () => _chapterMenu(p, i),
                          child: ChoiceChip(
                            label: Text(p.chapters[i].name),
                            selected: i == _chapter,
                            onSelected: (_) => setState(() => _chapter = i),
                            selectedColor: AppColors.accent,
                            backgroundColor: AppColors.surface2,
                            side: BorderSide(color: AppColors.glassBorder),
                            showCheckmark: false,
                          ),
                        ),
                      ),
                    ActionChip(
                      avatar: const Icon(Icons.add_rounded, size: 18),
                      label: Text(context.tr('chapter')),
                      onPressed: () => _addChapter(p),
                      backgroundColor: AppColors.surface2,
                      side: BorderSide(color: AppColors.glassBorder),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                child: Glass(
                  padding: const EdgeInsets.all(14),
                  child: Column(
                    children: [
                      Row(
                        children: [
                          ProgressRing(value: ch.progress, size: 52),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  ch.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontWeight: FontWeight.w900, fontSize: 16),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  '${ch.pages.length} ${context.tr('pagesShort')} • ${ch.pages.where((x) => x.stage == PageStage.lettered).length} ${context.tr('finishedStat')}',
                                  style: TextStyle(color: AppColors.textDim, fontSize: 12.5),
                                ),
                              ],
                            ),
                          ),
                          if (busy)
                            StatusPill(
                              label: batch.paused ? context.tr('paused') : context.tr('processing'),
                              color: AppColors.accent2,
                              icon: Icons.bolt_rounded,
                            ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      Row(
                        children: [
                          Expanded(
                            child: OutlinedButton.icon(
                              onPressed: busy ? null : () => _import(p, ch),
                              icon: const Icon(Icons.add_photo_alternate_rounded),
                              label: Text(context.tr('import')),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: GradientButton(
                              compact: true,
                              onPressed: ch.pages.isEmpty
                                  ? null
                                  : () async {
                                      await Navigator.of(context).push(
                                        MaterialPageRoute(
                                          builder: (_) => BatchScreen(project: p, chapter: ch),
                                        ),
                                      );
                                      if (mounted) setState(() {});
                                    },
                              icon: Icons.auto_awesome_rounded,
                              label: context.tr('process'),
                            ),
                          ),
                          const SizedBox(width: 8),
                          IconButton.filledTonal(
                            tooltip: context.tr('export'),
                            onPressed: ch.pages.isEmpty || busy
                                ? null
                                : () => showExportSheet(context, p, ch.pages, '${p.name} - ${ch.name}'),
                            icon: const Icon(Icons.ios_share_rounded),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              Expanded(
                child: ch.pages.isEmpty
                    ? Center(
                        child: Padding(
                          padding: const EdgeInsets.all(32),
                          child: Text(
                            context.tr('noPages'),
                            textAlign: TextAlign.center,
                            style: TextStyle(color: AppColors.textDim, height: 1.6),
                          ),
                        ),
                      )
                    : ReorderableListView.builder(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
                        itemCount: ch.pages.length,
                        buildDefaultDragHandles: false,
                        onReorderItem: busy
                            ? (_, _) {}
                            : (from, to) {
                                setState(() {
                                  final pg = ch.pages.removeAt(from);
                                  ch.pages.insert(to, pg);
                                });
                                store.touch(p);
                              },
                        itemBuilder: (context, i) {
                          final page = ch.pages[i];
                          return Padding(
                            key: ValueKey(page.id),
                            padding: const EdgeInsets.only(bottom: 10),
                            child: Material(
                              color: AppColors.surface2.withValues(alpha: 0.92),
                              borderRadius: BorderRadius.circular(20),
                              clipBehavior: Clip.antiAlias,
                              child: InkWell(
                                onTap: () => _open(p, ch, i),
                                onLongPress: () => _pageMenu(p, ch, i),
                                child: Padding(
                                  padding: const EdgeInsets.all(8),
                                  child: Row(
                                    children: [
                                      ClipRRect(
                                        borderRadius: BorderRadius.circular(12),
                                        child: SizedBox(
                                          width: 64,
                                          height: 90,
                                          child: Image.file(
                                            File(processor.displayPath(p, page)),
                                            fit: BoxFit.cover,
                                            cacheWidth: 160,
                                            gaplessPlayback: true,
                                            errorBuilder: (_, _, _) => const Icon(Icons.broken_image_outlined),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              '${context.tr('page')} ${i + 1}',
                                              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
                                            ),
                                            const SizedBox(height: 4),
                                            Text(
                                              '${page.width} × ${page.height} • ${page.regions.length} ${context.tr('regionsShort')}',
                                              style: TextStyle(color: AppColors.textDim, fontSize: 12),
                                            ),
                                            const SizedBox(height: 6),
                                            Row(
                                              children: [
                                                StatusPill(
                                                  label: stageLabel(context, page.stage),
                                                  color: stageColor(page.stage),
                                                ),
                                                if (page.error != null) ...[
                                                  const SizedBox(width: 6),
                                                  const Icon(
                                                    Icons.error_outline_rounded,
                                                    size: 16,
                                                    color: AppColors.danger,
                                                  ),
                                                ],
                                              ],
                                            ),
                                          ],
                                        ),
                                      ),
                                      IconButton(
                                        icon: const Icon(Icons.more_vert_rounded),
                                        onPressed: () => _pageMenu(p, ch, i),
                                      ),
                                      ReorderableDragStartListener(
                                        index: i,
                                        enabled: !busy,
                                        child: Padding(
                                          padding: EdgeInsets.all(8),
                                          child: Icon(Icons.drag_indicator_rounded, color: AppColors.textDim),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
