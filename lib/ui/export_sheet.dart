import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../l10n.dart';
import '../models/models.dart';
import '../services/export_service.dart';
import '../services/page_doctor.dart';
import '../services/project_store.dart';
import 'dialogs.dart';
import 'theme.dart';

Future<void> showExportSheet(
    BuildContext context, Project p, List<ComicPage> pages, String baseName,
    {ExportFormat? initial}) async {
  await context.read<ProjectStore>().flushAll();
  if (!context.mounted) return;
  final opts = await showModalBottomSheet<ExportOptions>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _ExportSheet(single: pages.length == 1, initial: initial),
  );
  if (opts == null || !context.mounted) return;
  // Text-fit validation: never export overflowing text silently.
  final store = context.read<ProjectStore>();
  final problems = <String>[];
  for (int i = 0; i < pages.length; i++) {
    final bad = PageDoctor.fitPage(pages[i]);
    if (bad.isNotEmpty) {
      final no = p.chapters.expand((c) => c.pages).toList().indexOf(pages[i]) + 1;
      problems.add('${context.tr('page')} $no: ${bad.length}');
    }
  }
  store.touch(p);
  if (problems.isNotEmpty) {
    final go = await confirm(context,
        title: context.tr('fitProblemsTitle'),
        body: '${context.tr('fitProblemsBody')}\n\n${problems.join('\n')}',
        action: context.tr('exportAnyway'));
    if (!go || !context.mounted) return;
  }
  final exporter = context.read<ExportService>();
  try {
    final saved = await runWithProgress(context, context.tr('exporting'),
        (n) => exporter.export(p, pages, opts,
            baseName: baseName,
            onProgress: (d, t) => n.value = ProgressInfo(d, t, '')));
    if (!context.mounted) return;
    if (saved != null) showMessage(context, context.tr('exportDone'));
  } catch (e) {
    if (context.mounted) showMessage(context, '${context.tr('exportFailed')}: $e', error: true);
  }
}

class _ExportSheet extends StatefulWidget {
  final bool single;
  final ExportFormat? initial;
  const _ExportSheet({required this.single, this.initial});
  @override
  State<_ExportSheet> createState() => _ExportSheetState();
}

class _ExportSheetState extends State<_ExportSheet> {
  late ExportFormat format = widget.initial ?? (widget.single ? ExportFormat.png : ExportFormat.zip);
  double quality = 92;
  double scale = 1.0;
  bool zipAsJpg = false;

  @override
  Widget build(BuildContext context) {
    final usesJpg = format == ExportFormat.jpg ||
        format == ExportFormat.pdf ||
        (format == ExportFormat.zip && zipAsJpg);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SectionHeader(context.tr('exportTitle'), icon: Icons.ios_share_rounded),
            const SizedBox(height: 4),
            SegmentedButton<ExportFormat>(
              segments: const [
                ButtonSegment(value: ExportFormat.png, label: Text('PNG')),
                ButtonSegment(value: ExportFormat.jpg, label: Text('JPG')),
                ButtonSegment(value: ExportFormat.pdf, label: Text('PDF')),
                ButtonSegment(value: ExportFormat.zip, label: Text('ZIP')),
              ],
              selected: {format},
              onSelectionChanged: (s) => setState(() => format = s.first),
            ),
            const SizedBox(height: 8),
            Text(context.tr('exportHint_${format.name}'),
                style: TextStyle(color: AppColors.textDim, fontSize: 12)),
            if (format == ExportFormat.zip)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(context.tr('zipAsJpg')),
                value: zipAsJpg,
                onChanged: (v) => setState(() => zipAsJpg = v),
              ),
            if (usesJpg) ...[
              const SizedBox(height: 10),
              Text('${context.tr('quality')}: ${quality.round()}'),
              Slider(
                  min: 50, max: 100, divisions: 50, value: quality,
                  onChanged: (v) => setState(() => quality = v)),
            ],
            const SizedBox(height: 6),
            Text(context.tr('resolution')),
            const SizedBox(height: 6),
            SegmentedButton<double>(
              segments: [
                ButtonSegment(value: 1.0, label: Text(context.tr('original'))),
                const ButtonSegment(value: 0.75, label: Text('75%')),
                const ButtonSegment(value: 0.5, label: Text('50%')),
              ],
              selected: {scale},
              onSelectionChanged: (s) => setState(() => scale = s.first),
            ),
            const SizedBox(height: 18),
            SizedBox(
              width: double.infinity,
              child: GradientButton(
                icon: Icons.download_rounded,
                label: context.tr('exportNow'),
                onPressed: () => Navigator.pop(
                    context,
                    ExportOptions(
                        format: format,
                        jpgQuality: quality.round(),
                        scale: scale,
                        zipAsJpg: zipAsJpg)),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
