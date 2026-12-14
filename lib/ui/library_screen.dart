import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n.dart';
import '../models/models.dart';
import '../services/page_processor.dart';
import '../services/project_store.dart';
import 'dialogs.dart';
import 'new_comic_screen.dart';
import 'project_screen.dart';
import 'settings_screen.dart';
import 'theme.dart';

class LibraryScreen extends StatelessWidget {
  const LibraryScreen({super.key});

  /// Opens the "New comic translation" flow.
  void _create(BuildContext context) =>
      Navigator.of(context).push(MaterialPageRoute(builder: (_) => const NewComicScreen()));

  @override
  Widget build(BuildContext context) {
    final store = context.watch<ProjectStore>();
    final projects = store.projects;
    final pages = projects.fold<int>(0, (a, p) => a + p.pageCount);
    final recent = [...projects.where((p) => p.pageCount > 0 && p.progress < 0.999)]
      ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
    return Scaffold(
      appBar: AppBar(
        title: Text(context.tr('myLibrary')),
        actions: [
          IconButton(
            tooltip: context.tr('settings'),
            icon: const Icon(Icons.settings_outlined),
            onPressed: () =>
                Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SettingsScreen())),
          ),
          const SizedBox(width: 4),
        ],
      ),
      body: !store.loaded
          ? const Center(child: CircularProgressIndicator())
          : projects.isEmpty
              ? _Empty(onCreate: () => _create(context))
              : CustomScrollView(
                  slivers: [
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                        child: _NewComicCard(onTap: () => _create(context)),
                      ),
                    ),
                    if (recent.isNotEmpty)
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                          child: _ContinueCard(project: recent.first),
                        ),
                      ),
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(18, 20, 18, 10),
                        child: Row(children: [
                          Expanded(
                            child: Text(context.tr('allProjects'),
                                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
                          ),
                          Text('${projects.length} ${context.tr('projectsStat')} • $pages ${context.tr('pagesStat')}',
                              style: TextStyle(color: AppColors.textDim, fontSize: 12.5)),
                        ]),
                      ),
                    ),
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 96),
                      sliver: SliverGrid(
                        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                          maxCrossAxisExtent: 220,
                          mainAxisSpacing: 12,
                          crossAxisSpacing: 12,
                          childAspectRatio: 0.62,
                        ),
                        delegate: SliverChildBuilderDelegate(
                          (context, i) => _ProjectCard(project: projects[i]),
                          childCount: projects.length,
                        ),
                      ),
                    ),
                  ],
                ),
    );
  }
}

/// The main action of the home screen.
class _NewComicCard extends StatelessWidget {
  final VoidCallback onTap;
  const _NewComicCard({required this.onTap});
  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.accent,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
          child: Row(children: [
            Icon(Icons.add_photo_alternate_outlined, color: AppColors.onAccent, size: 28),
            const SizedBox(width: 14),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(context.tr('newComicTranslation'),
                    style: TextStyle(color: AppColors.onAccent, fontSize: 16, fontWeight: FontWeight.w800)),
                const SizedBox(height: 2),
                Text(context.tr('newComicHint'),
                    style: TextStyle(color: AppColors.onAccent.withValues(alpha: 0.7), fontSize: 12.5)),
              ]),
            ),
            Icon(Icons.chevron_right_rounded, color: AppColors.onAccent),
          ]),
        ),
      ),
    );
  }
}

class _ContinueCard extends StatelessWidget {
  final Project project;
  const _ContinueCard({required this.project});
  @override
  Widget build(BuildContext context) {
    final processor = context.read<PageProcessor>();
    final cover = project.coverPage;
    return GestureDetector(
      onTap: () => Navigator.of(context)
          .push(MaterialPageRoute(builder: (_) => ProjectScreen(projectId: project.id))),
      child: Glass(
        padding: const EdgeInsets.all(12),
        tint: AppColors.accent,
        child: Row(children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: SizedBox(
              width: 62,
              height: 84,
              child: cover == null
                  ? const _CoverPlaceholder()
                  : Image.file(File(processor.displayPath(project, cover)),
                      fit: BoxFit.cover,
                      cacheWidth: 180,
                      errorBuilder: (_, _, _) => const _CoverPlaceholder()),
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(context.tr('continueWorking'),
                  style: TextStyle(color: AppColors.accent2, fontSize: 12, fontWeight: FontWeight.w800)),
              const SizedBox(height: 3),
              Text(project.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w900)),
              const SizedBox(height: 4),
              Text('${project.pageCount} ${context.tr('pagesShort')}',
                  style: TextStyle(color: AppColors.textDim, fontSize: 12)),
            ]),
          ),
          ProgressRing(value: project.progress, size: 50),
        ]),
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  final VoidCallback onCreate;
  const _Empty({required this.onCreate});
  @override
  Widget build(BuildContext context) {
    Widget step(int n, String key) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(children: [
            CircleAvatar(
              radius: 13,
              backgroundColor: AppColors.surface3,
              child: Text('$n', style: TextStyle(fontWeight: FontWeight.w800, color: AppColors.text)),
            ),
            const SizedBox(width: 12),
            Expanded(child: Text(context.tr(key), style: const TextStyle(fontSize: 14, height: 1.35))),
          ]),
        );
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Icon(Icons.collections_bookmark_outlined, size: 52, color: AppColors.textDim),
            const SizedBox(height: 14),
            Text(context.tr('emptyTitle'),
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
            const SizedBox(height: 18),
            step(1, 'howStep1'),
            step(2, 'howStep2'),
            step(3, 'howStep3'),
            const SizedBox(height: 22),
            FilledButton.icon(
              onPressed: onCreate,
              icon: const Icon(Icons.add_photo_alternate_outlined),
              label: Text(context.tr('newComicTranslation')),
            ),
          ]),
        ),
      ),
    );
  }
}

class _ProjectCard extends StatelessWidget {
  final Project project;
  const _ProjectCard({required this.project});

  Future<void> _menu(BuildContext context) async {
    final store = context.read<ProjectStore>();
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (c) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          ListTile(
            leading: const Icon(Icons.edit_rounded),
            title: Text(context.tr('rename')),
            onTap: () => Navigator.pop(c, 'rename'),
          ),
          ListTile(
            leading: const Icon(Icons.delete_outline_rounded, color: AppColors.danger),
            title: Text(context.tr('delete'), style: const TextStyle(color: AppColors.danger)),
            onTap: () => Navigator.pop(c, 'delete'),
          ),
        ]),
      ),
    );
    if (!context.mounted) return;
    if (action == 'rename') {
      final n = await promptText(context,
          title: context.tr('rename'), initial: project.name, hint: context.tr('projectName'));
      if (n != null) await store.rename(project, n);
    } else if (action == 'delete') {
      final ok = await confirm(context,
          title: context.tr('deleteProject'),
          body: context.tr('deleteProjectBody').replaceAll('{name}', project.name),
          destructive: true);
      if (ok) await store.delete(project);
    }
  }

  @override
  Widget build(BuildContext context) {
    final processor = context.read<PageProcessor>();
    final cover = project.coverPage;
    final progress = project.progress;
    return GestureDetector(
      onTap: () => Navigator.of(context)
          .push(MaterialPageRoute(builder: (_) => ProjectScreen(projectId: project.id))),
      onLongPress: () => _menu(context),
      child: Container(
        decoration: BoxDecoration(
          color: AppColors.surface2,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Stack(fit: StackFit.expand, children: [
                if (cover != null)
                  Hero(
                    tag: 'cover_${project.id}',
                    child: Image.file(
                      File(processor.displayPath(project, cover)),
                      fit: BoxFit.cover,
                      cacheWidth: 400,
                      errorBuilder: (_, _, _) => const _CoverPlaceholder(),
                    ),
                  )
                else
                  const _CoverPlaceholder(),
                PositionedDirectional(
                  top: 6,
                  end: 6,
                  child: Material(
                    color: Colors.black54,
                    shape: const CircleBorder(),
                    child: IconButton(
                      visualDensity: VisualDensity.compact,
                      icon: const Icon(Icons.more_horiz_rounded, size: 20),
                      onPressed: () => _menu(context),
                    ),
                  ),
                ),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(project.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
                  const SizedBox(height: 4),
                  Text(
                    '${project.chapters.length} ${context.tr('chaptersShort')} • ${project.pageCount} ${context.tr('pagesShort')}',
                    style: TextStyle(color: AppColors.textDim, fontSize: 12),
                  ),
                  const SizedBox(height: 8),
                  Row(children: [
                    Expanded(child: ProgressPill(value: progress)),
                    const SizedBox(width: 8),
                    Text('${(progress * 100).round()}%',
                        style: TextStyle(fontSize: 11, color: AppColors.textDim)),
                  ]),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CoverPlaceholder extends StatelessWidget {
  const _CoverPlaceholder();
  @override
  Widget build(BuildContext context) => Container(
        decoration: BoxDecoration(
          gradient: LinearGradient(colors: [
            AppColors.accent.withValues(alpha: 0.35),
            AppColors.accent2.withValues(alpha: 0.15),
          ], begin: Alignment.topLeft, end: Alignment.bottomRight),
        ),
        child: Icon(Icons.image_outlined, size: 42, color: AppColors.textFaint),
      );
}
