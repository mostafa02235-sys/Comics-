import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n.dart';
import '../models/models.dart';
import '../services/page_processor.dart';
import '../services/project_store.dart';
import 'dialogs.dart';
import 'project_screen.dart';
import 'settings_screen.dart';
import 'theme.dart';

class LibraryScreen extends StatelessWidget {
  const LibraryScreen({super.key});

  Future<void> _create(BuildContext context) async {
    final name = await promptText(context,
        title: context.tr('newProject'), hint: context.tr('projectName'));
    if (name == null || !context.mounted) return;
    final p = await context.read<ProjectStore>().create(name);
    if (!context.mounted) return;
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => ProjectScreen(projectId: p.id)));
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<ProjectStore>();
    final projects = store.projects;
    return Scaffold(
      body: SafeArea(
        child: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(20, 18, 8, 6),
                child: Row(
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        gradient: AppColors.gradient,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: const Icon(Icons.auto_stories_rounded, color: Colors.white),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const GradientText('COMICS STUDIO',
                              style: TextStyle(
                                  fontSize: 22, fontWeight: FontWeight.w800, letterSpacing: 1.2)),
                          Text(context.tr('tagline'),
                              style: const TextStyle(color: AppColors.textDim, fontSize: 13)),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: context.tr('settings'),
                      icon: const Icon(Icons.tune_rounded),
                      onPressed: () => Navigator.of(context).push(
                          MaterialPageRoute(builder: (_) => const SettingsScreen())),
                    ),
                  ],
                ),
              ),
            ),
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 8),
                child: Text(context.tr('myLibrary'),
                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
              ),
            ),
            if (!store.loaded)
              const SliverFillRemaining(child: Center(child: CircularProgressIndicator()))
            else if (projects.isEmpty)
              SliverFillRemaining(hasScrollBody: false, child: _Empty(onCreate: () => _create(context)))
            else
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 110),
                sliver: SliverGrid(
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 240,
                    mainAxisSpacing: 14,
                    crossAxisSpacing: 14,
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
      ),
      floatingActionButton: projects.isEmpty
          ? null
          : FloatingActionButton.extended(
              onPressed: () => _create(context),
              backgroundColor: AppColors.accent,
              foregroundColor: Colors.white,
              icon: const Icon(Icons.add_rounded),
              label: Text(context.tr('newProject'),
                  style: const TextStyle(fontWeight: FontWeight.w700)),
            ),
    );
  }
}

class _Empty extends StatelessWidget {
  final VoidCallback onCreate;
  const _Empty({required this.onCreate});
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(28),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 120,
            height: 120,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: RadialGradient(colors: [
                AppColors.accent.withValues(alpha: 0.45),
                Colors.transparent,
              ]),
            ),
            child: const Icon(Icons.collections_bookmark_rounded, size: 56, color: Colors.white),
          ),
          const SizedBox(height: 18),
          Text(context.tr('emptyTitle'),
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
          const SizedBox(height: 8),
          Text(context.tr('emptyBody'),
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.textDim, height: 1.5)),
          const SizedBox(height: 22),
          FilledButton.icon(
            onPressed: onCreate,
            icon: const Icon(Icons.add_rounded),
            label: Text(context.tr('newProject')),
          ),
        ],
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
          borderRadius: BorderRadius.circular(22),
          border: Border.all(color: AppColors.glassBorder),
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
                    style: const TextStyle(color: AppColors.textDim, fontSize: 12),
                  ),
                  const SizedBox(height: 8),
                  Row(children: [
                    Expanded(child: ProgressPill(value: progress)),
                    const SizedBox(width: 8),
                    Text('${(progress * 100).round()}%',
                        style: const TextStyle(fontSize: 11, color: AppColors.textDim)),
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
        child: const Icon(Icons.image_outlined, size: 42, color: Colors.white54),
      );
}
