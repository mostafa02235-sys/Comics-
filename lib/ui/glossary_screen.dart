import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n.dart';
import '../services/translation_service.dart';
import 'dialogs.dart';
import 'theme.dart';

Future<void> editGlossaryTerm(BuildContext context,
    {GlossaryEntry? existing, String? source}) async {
  final tm = context.read<TranslationMemory>();
  final s = TextEditingController(text: existing?.source ?? source ?? '');
  final t = TextEditingController(text: existing?.target ?? '');
  final n = TextEditingController(text: existing?.note ?? '');
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(existing == null ? ctx.tr('addTerm') : ctx.tr('editTerm')),
      content: Column(mainAxisSize: MainAxisSize.min, children: [
        TextField(
            controller: s,
            textDirection: TextDirection.ltr,
            decoration: InputDecoration(labelText: ctx.tr('termEnglish'))),
        const SizedBox(height: 10),
        TextField(
            controller: t,
            textDirection: TextDirection.rtl,
            decoration: InputDecoration(labelText: ctx.tr('termArabic'))),
        const SizedBox(height: 10),
        TextField(controller: n, decoration: InputDecoration(labelText: ctx.tr('termNote'))),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(ctx.tr('cancel'))),
        FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(ctx.tr('save'))),
      ],
    ),
  );
  if (ok == true) {
    tm.upsertTerm(GlossaryEntry(s.text, t.text, n.text), replacing: existing);
  }
}

class GlossaryScreen extends StatelessWidget {
  const GlossaryScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final tm = context.watch<TranslationMemory>();
    final mem = tm.memory.entries.toList().reversed.toList();
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: Text(context.tr('glossaryAndMemory')),
          bottom: TabBar(
            indicatorColor: AppColors.accent,
            tabs: [
              Tab(text: '${context.tr('glossary')} (${tm.glossary.length})'),
              Tab(text: '${context.tr('memory')} (${tm.memory.length})'),
            ],
          ),
        ),
        floatingActionButton: FloatingActionButton(
          backgroundColor: AppColors.accent,
          onPressed: () => editGlossaryTerm(context),
          child: const Icon(Icons.add_rounded, color: Colors.white),
        ),
        body: TabBarView(children: [
          tm.glossary.isEmpty
              ? _hint(context, 'glossaryEmpty')
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(12, 12, 12, 90),
                  itemCount: tm.glossary.length,
                  itemBuilder: (c, i) {
                    final g = tm.glossary[i];
                    return Card(
                      child: ListTile(
                        title: Text(g.source, textDirection: TextDirection.ltr),
                        subtitle: Text(
                            g.note.isEmpty ? g.target : '${g.target}  •  ${g.note}',
                            style: const TextStyle(color: AppColors.accent2)),
                        onTap: () => editGlossaryTerm(context, existing: g),
                        trailing: IconButton(
                          icon: const Icon(Icons.delete_outline_rounded),
                          onPressed: () => tm.removeTerm(g),
                        ),
                      ),
                    );
                  },
                ),
          mem.isEmpty
              ? _hint(context, 'memoryEmpty')
              : Column(children: [
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: Row(children: [
                      Expanded(
                          child: Text(context.tr('memoryHint'),
                              style: const TextStyle(color: AppColors.textDim, fontSize: 12))),
                      TextButton(
                        onPressed: () async {
                          final ok = await confirm(context,
                              title: context.tr('clearMemory'),
                              body: context.tr('clearMemoryBody'),
                              destructive: true);
                          if (ok) tm.clearMemory();
                        },
                        child: Text(context.tr('clearMemory')),
                      ),
                    ]),
                  ),
                  Expanded(
                    child: ListView.builder(
                      padding: const EdgeInsets.fromLTRB(12, 0, 12, 90),
                      itemCount: mem.length,
                      itemBuilder: (c, i) => Card(
                        child: ListTile(
                          title: Text(mem[i].key, textDirection: TextDirection.ltr),
                          subtitle: Text(mem[i].value,
                              textDirection: TextDirection.rtl,
                              style: const TextStyle(color: AppColors.accent2)),
                          trailing: IconButton(
                            icon: const Icon(Icons.delete_outline_rounded),
                            onPressed: () => tm.forget(mem[i].key),
                          ),
                        ),
                      ),
                    ),
                  ),
                ]),
        ]),
      ),
    );
  }

  Widget _hint(BuildContext c, String key) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text(c.tr(key),
              textAlign: TextAlign.center,
              style: const TextStyle(color: AppColors.textDim, height: 1.6)),
        ),
      );
}
