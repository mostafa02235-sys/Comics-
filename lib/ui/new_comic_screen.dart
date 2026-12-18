import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n.dart';
import '../services/import_service.dart';
import '../services/project_store.dart';
import 'dialogs.dart';
import 'editor/editor_screen.dart';
import 'project_screen.dart';
import 'theme.dart';

/// "NEW COMIC TRANSLATION" — تعريب كومك جديد.
///
/// The user names the project, picks the languages and chooses exactly which
/// pages to translate (images, a folder, ZIP/CBZ or PDF). Pages are only
/// previewed here; nothing is added to the library until START TRANSLATION.
class NewComicScreen extends StatefulWidget {
  const NewComicScreen({super.key});
  @override
  State<NewComicScreen> createState() => _NewComicScreenState();
}

class _NewComicScreenState extends State<NewComicScreen> {
  final _name = TextEditingController();
  final List<StagedPage> _pages = [];
  Directory? _session;
  String _source = 'en';
  String _target = 'ar';

  late final ImportService _importer = context.read<ImportService>();

  @override
  void dispose() {
    _name.dispose();
    final s = _session;
    if (s != null) {
      // Leaving without starting: drop the previewed files.
      _importer.endSession(s);
    }
    super.dispose();
  }

  Future<Directory> _dir() async => _session ??= await _importer.newSession();

  Future<void> _add(
    Future<List<StagedPage>> Function(Directory dir, List<String> skipped, ValueNotifier<ProgressInfo> n) load,
  ) async {
    final skipped = <String>[];
    try {
      final dir = await _dir();
      if (!mounted) return;
      final added = await runWithProgress(context, context.tr('preparingPages'), (n) => load(dir, skipped, n));
      if (!mounted) return;
      setState(() => _pages.addAll(added));
      if (added.isEmpty && skipped.isEmpty) return;
      showMessage(
        context,
        skipped.isEmpty
            ? context.tr('pagesAddedN').replaceAll('{n}', '${added.length}')
            : '${context.tr('pagesAddedN').replaceAll('{n}', '${added.length}')} • ${context.tr('skippedN').replaceAll('{n}', '${skipped.length}')}',
        error: added.isEmpty,
      );
    } catch (e) {
      if (mounted) showMessage(context, '${context.tr('importFailed')}: $e', error: true);
    }
  }

  Future<void> _pickFiles({required bool images}) async {
    final files = await _importer.pickForNewComic(images: images);
    if (files.isEmpty || !mounted) return;
    await _add(
      (dir, skipped, n) =>
          _importer.stagePicked(files, dir, skipped, onProgress: (d, t, label) => n.value = ProgressInfo(d, t, label)),
    );
  }

  Future<void> _pickFolder() async {
    String? folder;
    try {
      folder = await _importer.pickFolder();
    } catch (_) {}
    if (folder == null || !mounted) return;
    final path = folder;
    try {
      await _add(
        (dir, skipped, n) =>
            _importer.stageFolder(path, dir, skipped, onProgress: (d, t, label) => n.value = ProgressInfo(d, t, label)),
      );
    } on FileSystemException {
      if (mounted) showMessage(context, context.tr('folderNotReadable'), error: true);
    }
  }

  void _move(int from, int to) {
    if (from == to) return;
    setState(() {
      final p = _pages.removeAt(from);
      _pages.insert(to.clamp(0, _pages.length), p);
    });
  }

  List<StagedPage> get _selected => _pages.where((p) => p.selected).toList();

  void _continue() {
    if (_selected.isEmpty) {
      showMessage(context, context.tr('selectPagesFirst'), error: true);
      return;
    }
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => _ConfirmScreen(
          name: _name.text.trim().isEmpty ? context.tr('untitledComic') : _name.text.trim(),
          source: _source,
          target: _target,
          pages: _selected,
          onStarted: () => _session = null, // files now belong to the project flow
          session: _session,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final selected = _selected.length;
    return Scaffold(
      appBar: AppBar(title: Text(context.tr('newComicTranslation'))),
      body: DesktopWidth(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 120),
          children: [
            Text(context.tr('newComicIntro'), style: TextStyle(color: AppColors.textDim, height: 1.45)),
            const SizedBox(height: 16),
            _Label(context.tr('projectName')),
            TextField(
              controller: _name,
              textInputAction: TextInputAction.done,
              decoration: InputDecoration(hintText: context.tr('projectNameHint')),
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _Label(context.tr('sourceLanguage')),
                      DropdownButtonFormField<String>(
                        initialValue: _source,
                        items: [DropdownMenuItem(value: 'en', child: Text(context.tr('langEnglish')))],
                        onChanged: (v) => setState(() => _source = v ?? 'en'),
                      ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(8, 22, 8, 0),
                  child: Icon(Icons.arrow_forward_rounded, color: AppColors.textDim),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _Label(context.tr('targetLanguage')),
                      DropdownButtonFormField<String>(
                        initialValue: _target,
                        items: [DropdownMenuItem(value: 'ar', child: Text(context.tr('langArabic')))],
                        onChanged: (v) => setState(() => _target = v ?? 'ar'),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            Row(
              children: [
                Expanded(child: _Label(context.tr('pagesToTranslate'))),
                if (_pages.isNotEmpty)
                  TextButton(
                    onPressed: () => setState(() {
                      final all = _pages.every((p) => p.selected);
                      for (final p in _pages) {
                        p.selected = !all;
                      }
                    }),
                    child: Text(context.tr(_pages.every((p) => p.selected) ? 'selectNone' : 'selectAll')),
                  ),
              ],
            ),
            GridView.count(
              crossAxisCount: 2,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
              childAspectRatio: 3.2,
              children: [
                _SourceButton(Icons.image_outlined, context.tr('pickImages'), () => _pickFiles(images: true)),
                _SourceButton(Icons.folder_open_outlined, context.tr('pickFolder'), _pickFolder),
                _SourceButton(Icons.folder_zip_outlined, context.tr('pickZip'), () => _pickFiles(images: false)),
                _SourceButton(Icons.picture_as_pdf_outlined, context.tr('pickPdf'), () => _pickFiles(images: false)),
              ],
            ),
            const SizedBox(height: 14),
            if (_pages.isEmpty)
              Container(
                padding: const EdgeInsets.symmetric(vertical: 36, horizontal: 20),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: AppColors.border),
                ),
                child: Column(
                  children: [
                    Icon(Icons.photo_library_outlined, size: 40, color: AppColors.textFaint),
                    const SizedBox(height: 10),
                    Text(
                      context.tr('noPagesYet'),
                      textAlign: TextAlign.center,
                      style: TextStyle(color: AppColors.textDim, height: 1.45),
                    ),
                  ],
                ),
              )
            else ...[
              Text(
                '${context.tr('selectedOf').replaceAll('{n}', '$selected').replaceAll('{m}', '${_pages.length}')} • ${context.tr('reorderHint')}',
                style: TextStyle(color: AppColors.textDim, fontSize: 12.5),
              ),
              const SizedBox(height: 8),
              GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 130,
                  mainAxisSpacing: 10,
                  crossAxisSpacing: 10,
                  childAspectRatio: 0.66,
                ),
                itemCount: _pages.length,
                itemBuilder: (context, i) => _PageTile(
                  key: ValueKey(_pages[i].file.path),
                  index: i,
                  page: _pages[i],
                  number: _pages[i].selected ? _selected.indexOf(_pages[i]) + 1 : null,
                  onToggle: () => setState(() => _pages[i].selected = !_pages[i].selected),
                  onRemove: () => setState(() => _pages.removeAt(i)),
                  onMove: _move,
                ),
              ),
            ],
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: FilledButton.icon(
            onPressed: selected == 0 ? null : _continue,
            icon: const Icon(Icons.arrow_forward_rounded),
            label: Text(
              selected == 0
                  ? context.tr('selectPagesFirst')
                  : context.tr('continueWithN').replaceAll('{n}', '$selected'),
            ),
          ),
        ),
      ),
    );
  }
}

class _Label extends StatelessWidget {
  final String text;
  const _Label(this.text);
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Text(text, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14)),
  );
}

class _SourceButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  const _SourceButton(this.icon, this.label, this.onTap);
  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
    style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 10)),
    onPressed: onTap,
    icon: Icon(icon, size: 20),
    label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
  );
}

/// Thumbnail with page number, selection, remove and drag-to-reorder.
class _PageTile extends StatelessWidget {
  final int index;
  final StagedPage page;
  final int? number;
  final VoidCallback onToggle;
  final VoidCallback onRemove;
  final void Function(int from, int to) onMove;
  const _PageTile({
    super.key,
    required this.index,
    required this.page,
    required this.number,
    required this.onToggle,
    required this.onRemove,
    required this.onMove,
  });

  Widget _thumb(BuildContext context, {bool dragging = false}) {
    final sel = page.selected;
    return AnimatedOpacity(
      duration: const Duration(milliseconds: 150),
      opacity: sel ? 1 : 0.45,
      child: Container(
        decoration: BoxDecoration(
          color: AppColors.surface2,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: sel ? AppColors.text : AppColors.border, width: sel ? 2 : 1),
        ),
        clipBehavior: Clip.antiAlias,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Image.file(
              page.file,
              fit: BoxFit.cover,
              cacheWidth: 260,
              gaplessPlayback: true,
              errorBuilder: (_, _, _) => Icon(Icons.broken_image_outlined, color: AppColors.textFaint),
            ),
            PositionedDirectional(
              top: 6,
              start: 6,
              child: Container(
                width: 24,
                height: 24,
                alignment: Alignment.center,
                decoration: BoxDecoration(color: sel ? AppColors.accent : AppColors.surface3, shape: BoxShape.circle),
                child: sel
                    ? Text(
                        '${number ?? ''}',
                        style: TextStyle(fontSize: 11, fontWeight: FontWeight.w900, color: AppColors.onAccent),
                      )
                    : Icon(Icons.remove_rounded, size: 14, color: AppColors.textDim),
              ),
            ),
            if (!dragging)
              PositionedDirectional(
                top: 2,
                end: 2,
                child: IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: context.tr('removePage'),
                  style: IconButton.styleFrom(backgroundColor: Colors.black54, foregroundColor: Colors.white),
                  iconSize: 16,
                  onPressed: onRemove,
                  icon: const Icon(Icons.close_rounded),
                ),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return DragTarget<int>(
      onWillAcceptWithDetails: (d) => d.data != index,
      onAcceptWithDetails: (d) => onMove(d.data, index),
      builder: (context, candidates, _) => LayoutBuilder(
        builder: (context, box) => LongPressDraggable<int>(
          data: index,
          feedback: SizedBox(
            width: box.maxWidth,
            height: box.maxHeight,
            child: Material(color: Colors.transparent, child: _thumb(context, dragging: true)),
          ),
          childWhenDragging: Opacity(opacity: 0.3, child: _thumb(context, dragging: true)),
          child: GestureDetector(
            onTap: onToggle,
            child: AnimatedScale(
              duration: const Duration(milliseconds: 150),
              scale: candidates.isNotEmpty ? 0.92 : 1,
              child: _thumb(context),
            ),
          ),
        ),
      ),
    );
  }
}

/// Confirmation before the project is created.
class _ConfirmScreen extends StatefulWidget {
  final String name;
  final String source;
  final String target;
  final List<StagedPage> pages;
  final Directory? session;
  final VoidCallback onStarted;
  const _ConfirmScreen({
    required this.name,
    required this.source,
    required this.target,
    required this.pages,
    required this.session,
    required this.onStarted,
  });
  @override
  State<_ConfirmScreen> createState() => _ConfirmScreenState();
}

class _ConfirmScreenState extends State<_ConfirmScreen> {
  bool _starting = false;

  Future<void> _start() async {
    setState(() => _starting = true);
    final store = context.read<ProjectStore>();
    final importer = context.read<ImportService>();
    final nav = Navigator.of(context);
    try {
      final p = await store.create(widget.name);
      final ch = p.chapters.first;
      if (!mounted) return;
      final res = await runWithProgress(
        context,
        context.tr('creatingProject'),
        (n) => importer.importStaged(
          p,
          ch,
          widget.pages,
          onProgress: (d, t, label) => n.value = ProgressInfo(d, t, label),
        ),
      );
      final session = widget.session;
      widget.onStarted();
      if (session != null) await importer.endSession(session);
      if (!mounted) return;
      if (res.skipped.isNotEmpty) {
        showMessage(context, context.tr('skippedN').replaceAll('{n}', '${res.skipped.length}'), error: true);
      }
      if (ch.pages.isEmpty) {
        setState(() => _starting = false);
        return;
      }
      // Library → project → translation workspace on the first page.
      nav.popUntil((r) => r.isFirst);
      nav.push(MaterialPageRoute(builder: (_) => ProjectScreen(projectId: p.id)));
      nav.push(
        MaterialPageRoute(
          builder: (_) => EditorScreen(project: p, chapter: ch, initialPage: 0),
        ),
      );
    } catch (e) {
      if (mounted) {
        setState(() => _starting = false);
        showMessage(context, '${context.tr('importFailed')}: $e', error: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    Widget row(IconData icon, String label, String value) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Icon(icon, size: 20, color: AppColors.textDim),
          const SizedBox(width: 12),
          Text(label, style: TextStyle(color: AppColors.textDim)),
          const Spacer(),
          Flexible(
            child: Text(
              value,
              textAlign: TextAlign.end,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
    );
    return Scaffold(
      appBar: AppBar(title: Text(context.tr('confirmTitle'))),
      body: DesktopWidth(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
          children: [
            Glass(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
              child: Column(
                children: [
                  row(Icons.drive_file_rename_outline_rounded, context.tr('projectName'), widget.name),
                  const Divider(),
                  row(
                    Icons.translate_rounded,
                    context.tr('languages'),
                    '${context.tr(widget.source == 'en' ? 'langEnglish' : widget.source)} → ${context.tr(widget.target == 'ar' ? 'langArabic' : widget.target)}',
                  ),
                  const Divider(),
                  row(Icons.photo_library_outlined, context.tr('pagesToTranslate'), '${widget.pages.length}'),
                ],
              ),
            ),
            const SizedBox(height: 16),
            SizedBox(
              height: 150,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: widget.pages.length,
                separatorBuilder: (_, _) => const SizedBox(width: 8),
                itemBuilder: (_, i) => Column(
                  children: [
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(10),
                        child: AspectRatio(
                          aspectRatio: 0.68,
                          child: Image.file(widget.pages[i].file, fit: BoxFit.cover, cacheWidth: 220),
                        ),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text('${i + 1}', style: TextStyle(color: AppColors.textDim, fontSize: 12)),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 18),
            Text(context.tr('whatNext'), style: const TextStyle(fontWeight: FontWeight.w800)),
            const SizedBox(height: 6),
            Text(context.tr('whatNextBody'), style: TextStyle(color: AppColors.textDim, height: 1.5)),
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
          child: FilledButton.icon(
            onPressed: _starting ? null : _start,
            icon: _starting
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.play_arrow_rounded),
            label: Text(context.tr('startTranslation')),
          ),
        ),
      ),
    );
  }
}
