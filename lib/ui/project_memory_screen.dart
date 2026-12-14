import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../ai/project_memory.dart';
import '../l10n.dart';
import '../models/models.dart';
import '../services/page_processor.dart';
import 'dialogs.dart';
import 'glossary_screen.dart';
import 'theme.dart';

/// The translation memory of one project: characters (with how their names
/// are written in Arabic and how they talk), recurring terms, the story so
/// far and every remembered line. Everything here is sent to the AI
/// translator so the whole series stays consistent.
class ProjectMemoryScreen extends StatefulWidget {
  final Project project;
  const ProjectMemoryScreen({super.key, required this.project});
  @override
  State<ProjectMemoryScreen> createState() => _ProjectMemoryScreenState();
}

class _ProjectMemoryScreenState extends State<ProjectMemoryScreen> {
  late final Future<ProjectMemory> _mem =
      context.read<PageProcessor>().memoryOf(widget.project);
  String _query = '';

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<ProjectMemory>(
      future: _mem,
      builder: (context, snap) {
        final m = snap.data;
        return DefaultTabController(
          length: 3,
          child: Scaffold(
            backgroundColor: Colors.transparent,
            appBar: AppBar(
              title: Text(context.tr('translationMemory')),
              actions: [
                IconButton(
                  tooltip: context.tr('glossary'),
                  icon: const Icon(Icons.menu_book_rounded),
                  onPressed: () => Navigator.of(context)
                      .push(MaterialPageRoute(builder: (_) => const GlossaryScreen())),
                ),
              ],
              bottom: TabBar(
                indicatorColor: AppColors.accent,
                labelStyle: const TextStyle(fontFamily: 'Tajawal', fontWeight: FontWeight.w800),
                tabs: [
                  Tab(text: context.tr('characters')),
                  Tab(text: context.tr('terms')),
                  Tab(text: context.tr('lines')),
                ],
              ),
            ),
            body: AuroraBackground(
              intensity: 0.6,
              child: m == null
                  ? const Center(child: CircularProgressIndicator())
                  : ListenableBuilder(
                      listenable: m,
                      builder: (context, _) => TabBarView(children: [
                        _characters(m),
                        _terms(m),
                        _lines(m),
                      ]),
                    ),
            ),
          ),
        );
      },
    );
  }

  Widget _hint(String key) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 4, 4, 12),
        child: Text(context.tr(key),
            style: const TextStyle(color: AppColors.textDim, fontSize: 12.5, height: 1.45)),
      );

  Widget _characters(ProjectMemory m) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 100),
      children: [
        _hint('charactersHint'),
        for (final ch in m.characters)
          Card(
            margin: const EdgeInsets.only(bottom: 8),
            child: ListTile(
              leading: CircleAvatar(
                backgroundColor: AppColors.accent.withValues(alpha: 0.3),
                child: Text(ch.name.isEmpty ? '?' : ch.name.characters.first.toUpperCase(),
                    style: const TextStyle(fontWeight: FontWeight.w800)),
              ),
              title: Row(children: [
                Flexible(
                  child: Text('${ch.name}  →  ${ch.arabic.isEmpty ? '—' : ch.arabic}',
                      maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w700)),
                ),
                if (ch.locked) ...[
                  const SizedBox(width: 6),
                  const Icon(Icons.lock_rounded, size: 14, color: AppColors.textDim),
                ],
              ]),
              subtitle: ch.notes.isEmpty
                  ? null
                  : Text(ch.notes, maxLines: 3, overflow: TextOverflow.ellipsis),
              onTap: () => _editCharacter(m, ch),
              trailing: IconButton(
                icon: const Icon(Icons.delete_outline_rounded, color: AppColors.danger),
                onPressed: () => m.removeCharacter(ch),
              ),
            ),
          ),
        const SizedBox(height: 6),
        OutlinedButton.icon(
          onPressed: () => _editCharacter(m, null),
          icon: const Icon(Icons.person_add_alt_1_rounded),
          label: Text(context.tr('addCharacter')),
        ),
        const SizedBox(height: 20),
        SectionHeader(context.tr('storySoFar'), icon: Icons.auto_stories_rounded),
        _hint('storyHint'),
        Card(
          child: ListTile(
            title: Text(m.story.isEmpty ? context.tr('storyEmpty') : m.story,
                style: const TextStyle(fontSize: 13, height: 1.45)),
            trailing: const Icon(Icons.edit_rounded),
            onTap: () async {
              final t = await promptText(context,
                  title: context.tr('storySoFar'), initial: m.story, maxLines: 6);
              if (t != null) m.setStory(t);
            },
          ),
        ),
      ],
    );
  }

  Future<void> _editCharacter(ProjectMemory m, CharacterEntry? ch) async {
    final name = TextEditingController(text: ch?.name ?? '');
    final ar = TextEditingController(text: ch?.arabic ?? '');
    final notes = TextEditingController(text: ch?.notes ?? '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(context.tr(ch == null ? 'addCharacter' : 'editCharacter')),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            TextField(
                controller: name,
                textDirection: TextDirection.ltr,
                decoration: InputDecoration(labelText: context.tr('nameEnglish'))),
            const SizedBox(height: 10),
            TextField(
                controller: ar,
                textDirection: TextDirection.rtl,
                decoration: InputDecoration(labelText: context.tr('nameArabic'))),
            const SizedBox(height: 10),
            TextField(
                controller: notes,
                minLines: 2,
                maxLines: 4,
                decoration: InputDecoration(
                    labelText: context.tr('characterNotes'), hintText: context.tr('characterNotesHint'))),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(context.tr('cancel'))),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(context.tr('save'))),
        ],
      ),
    );
    if (ok == true && name.text.trim().isNotEmpty) {
      if (ch != null && ch.name.toLowerCase() != name.text.trim().toLowerCase()) {
        m.removeCharacter(ch);
      }
      m.upsertCharacter(name.text, ar.text, notes.text, byUser: true);
    }
    name.dispose();
    ar.dispose();
    notes.dispose();
  }

  Widget _terms(ProjectMemory m) {
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 100),
      children: [
        _hint('termsHint'),
        for (final t in m.terms)
          Card(
            margin: const EdgeInsets.only(bottom: 8),
            child: ListTile(
              title: Text(t.source, textDirection: TextDirection.ltr,
                  style: const TextStyle(fontWeight: FontWeight.w700)),
              subtitle: Text(t.arabic, textDirection: TextDirection.rtl),
              leading: Icon(t.locked ? Icons.lock_rounded : Icons.auto_awesome_rounded,
                  size: 18, color: t.locked ? AppColors.textDim : AppColors.accent2),
              onTap: () => _editTerm(m, t),
              trailing: IconButton(
                icon: const Icon(Icons.delete_outline_rounded, color: AppColors.danger),
                onPressed: () => m.removeTerm(t),
              ),
            ),
          ),
        const SizedBox(height: 6),
        OutlinedButton.icon(
          onPressed: () => _editTerm(m, null),
          icon: const Icon(Icons.add_rounded),
          label: Text(context.tr('addTerm')),
        ),
      ],
    );
  }

  Future<void> _editTerm(ProjectMemory m, TermEntry? t) async {
    final src = TextEditingController(text: t?.source ?? '');
    final ar = TextEditingController(text: t?.arabic ?? '');
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(context.tr('addTerm')),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
              controller: src,
              textDirection: TextDirection.ltr,
              decoration: InputDecoration(labelText: context.tr('english'))),
          const SizedBox(height: 10),
          TextField(
              controller: ar,
              textDirection: TextDirection.rtl,
              decoration: InputDecoration(labelText: context.tr('arabic'))),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(context.tr('cancel'))),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: Text(context.tr('save'))),
        ],
      ),
    );
    if (ok == true) {
      if (t != null && t.source.toLowerCase() != src.text.trim().toLowerCase()) m.removeTerm(t);
      m.upsertTerm(src.text, ar.text, byUser: true);
    }
    src.dispose();
    ar.dispose();
  }

  Widget _lines(ProjectMemory m) {
    final q = _query.toLowerCase();
    final entries = m.lines.entries
        .where((e) => q.isEmpty || e.key.contains(q) || e.value.arabic.contains(_query))
        .toList()
        .reversed
        .toList();
    return Column(children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: TextField(
          decoration: InputDecoration(
              prefixIcon: const Icon(Icons.search_rounded), hintText: context.tr('search')),
          onChanged: (v) => setState(() => _query = v),
        ),
      ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Row(children: [
          Expanded(
            child: Text('${m.lines.length} ${context.tr('linesRemembered')}',
                style: const TextStyle(color: AppColors.textDim, fontSize: 12.5)),
          ),
          if (m.lines.isNotEmpty)
            TextButton(
              onPressed: () async {
                final ok = await confirm(context,
                    title: context.tr('clearLines'), body: context.tr('clearLinesBody'), destructive: true);
                if (ok) m.clearLines();
              },
              child: Text(context.tr('clearLines')),
            ),
        ]),
      ),
      Expanded(
        child: ListView.builder(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 100),
          itemCount: entries.length,
          itemBuilder: (_, i) {
            final e = entries[i];
            return Card(
              margin: const EdgeInsets.only(bottom: 6),
              child: ListTile(
                dense: true,
                leading: Icon(
                    e.value.approved ? Icons.verified_rounded : Icons.smart_toy_outlined,
                    size: 18,
                    color: e.value.approved ? AppColors.success : AppColors.textDim),
                title: Text(e.key, textDirection: TextDirection.ltr, maxLines: 2, overflow: TextOverflow.ellipsis),
                subtitle: Text(e.value.arabic,
                    textDirection: TextDirection.rtl,
                    style: const TextStyle(fontSize: 14, color: AppColors.text)),
                trailing: IconButton(
                  icon: const Icon(Icons.close_rounded, size: 18),
                  onPressed: () => m.forgetLine(e.key),
                ),
              ),
            );
          },
        ),
      ),
    ]);
  }
}
