import 'package:flutter/material.dart';

import '../l10n.dart';
import 'theme.dart';

Future<String?> promptText(BuildContext context,
    {required String title, String? initial, String? hint, int maxLines = 1}) {
  final c = TextEditingController(text: initial ?? '');
  return showDialog<String>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: c,
        autofocus: true,
        maxLines: maxLines,
        minLines: 1,
        decoration: InputDecoration(hintText: hint),
        onSubmitted: maxLines == 1 ? (v) => Navigator.pop(ctx, v.trim()) : null,
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx), child: Text(ctx.tr('cancel'))),
        FilledButton(
            onPressed: () => Navigator.pop(ctx, c.text.trim()), child: Text(ctx.tr('save'))),
      ],
    ),
  ).then((v) => (v == null || v.isEmpty) ? null : v);
}

Future<bool> confirm(BuildContext context,
    {required String title, required String body, bool destructive = false, String? action}) async {
  final r = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: Text(body),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(ctx.tr('cancel'))),
        FilledButton(
          style: destructive ? FilledButton.styleFrom(backgroundColor: AppColors.danger) : null,
          onPressed: () => Navigator.pop(ctx, true),
          child: Text(action ?? (destructive ? ctx.tr('delete') : ctx.tr('ok'))),
        ),
      ],
    ),
  );
  return r ?? false;
}

void showMessage(BuildContext context, String msg, {bool error = false}) {
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(
      content: Row(children: [
        Icon(error ? Icons.error_outline_rounded : Icons.check_circle_outline_rounded,
            color: error ? AppColors.danger : AppColors.success),
        const SizedBox(width: 10),
        Expanded(child: Text(msg)),
      ]),
      duration: Duration(seconds: error ? 6 : 3),
    ));
}

/// Progress dialog driven by a [ValueNotifier] with (done, total, label).
class ProgressInfo {
  final int done;
  final int total;
  final String label;
  const ProgressInfo(this.done, this.total, this.label);
}

Future<T> runWithProgress<T>(BuildContext context, String title,
    Future<T> Function(ValueNotifier<ProgressInfo> progress) task) async {
  final notifier = ValueNotifier(const ProgressInfo(0, 0, ''));
  final nav = Navigator.of(context, rootNavigator: true);
  showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => PopScope(
      canPop: false,
      child: AlertDialog(
        title: Text(title),
        content: ValueListenableBuilder<ProgressInfo>(
          valueListenable: notifier,
          builder: (_, p, _) => Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              LinearProgressIndicator(
                value: p.total > 0 ? p.done / p.total : null,
                borderRadius: BorderRadius.circular(8),
                minHeight: 6,
              ),
              const SizedBox(height: 12),
              Text(
                p.total > 0 ? '${p.done} / ${p.total}  ${p.label}' : p.label,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: AppColors.textDim),
              ),
            ],
          ),
        ),
      ),
    ),
  );
  try {
    return await task(notifier);
  } finally {
    nav.pop();
    notifier.dispose();
  }
}
