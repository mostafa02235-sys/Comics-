import 'dart:io';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n.dart';
import '../models/models.dart';
import '../services/batch_controller.dart';
import '../services/page_processor.dart';
import '../services/settings.dart';
import 'editor/editor_screen.dart';
import 'export_sheet.dart';
import 'theme.dart';

class BatchScreen extends StatefulWidget {
  final Project project;
  final Chapter chapter;
  const BatchScreen({super.key, required this.project, required this.chapter});
  @override
  State<BatchScreen> createState() => _BatchScreenState();
}

class _BatchScreenState extends State<BatchScreen> {
  @override
  void initState() {
    super.initState();
    final b = context.read<BatchController>();
    if (!b.running) b.prepare(widget.project, widget.chapter);
  }

  String _stepLabel(BuildContext c, BatchStep s) => c.tr('step_${s.name}');

  @override
  Widget build(BuildContext context) {
    final b = context.watch<BatchController>();
    final settings = context.watch<AppSettings>();
    final processor = context.read<PageProcessor>();
    final mine = b.chapter?.id == widget.chapter.id;
    final otherRunning = b.running && !mine;
    final finished = !b.running && b.done > 0 && mine;

    return Scaffold(
      appBar: AppBar(title: Text(context.tr('batchTitle'))),
      body: DesktopWidth(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: Glass(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(widget.chapter.name, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
                    const SizedBox(height: 4),
                    Text(
                      settings.translator == TranslatorKind.onDevice
                          ? context.tr('engineOffline')
                          : '${context.tr('engineOnline')} • ${settings.llmModel}',
                      style: TextStyle(color: AppColors.textDim, fontSize: 12),
                    ),
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final s in BatchStep.values)
                          FilterChip(
                            label: Text(_stepLabel(context, s)),
                            selected: b.steps.contains(s),
                            onSelected: b.running
                                ? null
                                : (v) {
                                    setState(() {
                                      v ? b.steps.add(s) : b.steps.remove(s);
                                    });
                                    b.prepare(widget.project, widget.chapter);
                                  },
                            selectedColor: AppColors.accent.withValues(alpha: 0.35),
                            side: BorderSide(color: AppColors.glassBorder),
                          ),
                      ],
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(context.tr('redoAll')),
                      subtitle: Text(
                        context.tr('redoAllHint'),
                        style: TextStyle(color: AppColors.textDim, fontSize: 12),
                      ),
                      value: b.redo,
                      onChanged: b.running ? null : (v) => setState(() => b.redo = v),
                    ),
                    const SizedBox(height: 6),
                    ProgressPill(value: mine ? b.progress : 0, height: 8),
                    const SizedBox(height: 8),
                    Text(
                      mine ? '${(b.progress * 100).round()}% • ${b.failedCount} ${context.tr('errors')}' : '',
                      style: TextStyle(color: AppColors.textDim, fontSize: 12),
                    ),
                    const SizedBox(height: 10),
                    if (otherRunning)
                      Text(context.tr('otherRunning'), style: const TextStyle(color: AppColors.warning))
                    else
                      Row(
                        children: [
                          if (!b.running)
                            Expanded(
                              child: FilledButton.icon(
                                onPressed: b.steps.isEmpty
                                    ? null
                                    : () {
                                        b.prepare(widget.project, widget.chapter);
                                        b.start();
                                      },
                                icon: const Icon(Icons.play_arrow_rounded),
                                label: Text(finished ? context.tr('runAgain') : context.tr('start')),
                              ),
                            )
                          else ...[
                            Expanded(
                              child: FilledButton.icon(
                                onPressed: b.paused ? b.resume : b.pause,
                                icon: Icon(b.paused ? Icons.play_arrow_rounded : Icons.pause_rounded),
                                label: Text(b.paused ? context.tr('resume') : context.tr('pause')),
                              ),
                            ),
                            const SizedBox(width: 8),
                            OutlinedButton(onPressed: b.cancel, child: Text(context.tr('stop'))),
                          ],
                          if (finished) ...[
                            const SizedBox(width: 8),
                            IconButton.filledTonal(
                              tooltip: context.tr('export'),
                              onPressed: () => showExportSheet(
                                context,
                                widget.project,
                                widget.chapter.pages,
                                '${widget.project.name} - ${widget.chapter.name}',
                              ),
                              icon: const Icon(Icons.ios_share_rounded),
                            ),
                          ],
                        ],
                      ),
                    if (b.fatal != null && mine)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(b.fatal!, style: const TextStyle(color: AppColors.danger)),
                      ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Text(context.tr('batchKeepOpen'), style: TextStyle(color: AppColors.textDim, fontSize: 12)),
            ),
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                itemCount: widget.chapter.pages.length,
                itemBuilder: (context, i) {
                  final page = widget.chapter.pages[i];
                  final info = mine ? b.info[page.id] : null;
                  final state = info?.state ?? PageRunState.waiting;
                  Widget lead;
                  switch (state) {
                    case PageRunState.running:
                      lead = const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5));
                    case PageRunState.done:
                      lead = const Icon(Icons.check_circle_rounded, color: AppColors.success);
                    case PageRunState.failed:
                      lead = const Icon(Icons.error_rounded, color: AppColors.danger);
                    case PageRunState.skipped:
                    case PageRunState.waiting:
                      lead = Icon(Icons.radio_button_unchecked_rounded, color: AppColors.textDim);
                  }
                  return Card(
                    margin: const EdgeInsets.only(bottom: 8),
                    child: ListTile(
                      leading: ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: SizedBox(
                          width: 40,
                          height: 56,
                          child: Image.file(
                            File(processor.displayPath(widget.project, page)),
                            key: ValueKey(processor.displayPath(widget.project, page)),
                            fit: BoxFit.cover,
                            cacheWidth: 100,
                            gaplessPlayback: true,
                            errorBuilder: (_, _, _) => const Icon(Icons.image_outlined),
                          ),
                        ),
                      ),
                      title: Text('${context.tr('page')} ${i + 1}'),
                      subtitle: Text(
                        info?.error ??
                            (state == PageRunState.running && info?.step != null
                                ? _stepLabel(context, info!.step!)
                                : [
                                    context.tr('stage_${page.stage.name}'),
                                    ...?info?.warnings.map((w) => '⚠ $w'),
                                  ].join('\n')),
                        maxLines: 4,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: info?.error != null
                              ? AppColors.danger
                              : (info?.warnings.isNotEmpty ?? false)
                              ? AppColors.warning
                              : AppColors.textDim,
                          fontSize: 12,
                        ),
                      ),
                      trailing: lead,
                      onTap: b.running
                          ? null
                          : () => Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) =>
                                    EditorScreen(project: widget.project, chapter: widget.chapter, initialPage: i),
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
    );
  }
}
