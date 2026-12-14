import 'dart:async';

import 'package:flutter/foundation.dart';

import '../models/models.dart';
import 'page_processor.dart';
import 'translation_service.dart';

enum BatchStep { detect, translate, clean, letter }

enum PageRunState { waiting, running, done, failed, skipped }

class PageRunInfo {
  PageRunState state = PageRunState.waiting;
  BatchStep? step;
  String? error;
}

/// Runs the whole chapter workflow page by page:
/// detect → translate → clean → letter. Errors on a page are recorded and the
/// run continues with the next page. Can be paused, resumed and cancelled.
class BatchController extends ChangeNotifier {
  final PageProcessor processor;
  BatchController(this.processor);

  Project? project;
  Chapter? chapter;
  final Map<String, PageRunInfo> info = {};
  Set<BatchStep> steps = BatchStep.values.toSet();
  bool redo = false;
  bool running = false;
  bool paused = false;
  bool _cancel = false;
  Completer<void>? _resume;
  int done = 0;
  int total = 0;
  String? fatal;

  double get progress => total == 0 ? 0 : done / total;
  int get failedCount =>
      info.values.where((i) => i.state == PageRunState.failed).length;

  void prepare(Project p, Chapter ch) {
    if (running) return;
    project = p;
    chapter = ch;
    info
      ..clear()
      ..addEntries(ch.pages.map((pg) => MapEntry(pg.id, PageRunInfo())));
    done = 0;
    total = ch.pages.length * steps.length;
    fatal = null;
    notifyListeners();
  }

  void pause() {
    if (!running || paused) return;
    paused = true;
    _resume = Completer<void>();
    notifyListeners();
  }

  void resume() {
    if (!paused) return;
    paused = false;
    _resume?.complete();
    _resume = null;
    notifyListeners();
  }

  void cancel() {
    _cancel = true;
    resume();
  }

  Future<void> _gate() async {
    if (paused && _resume != null) await _resume!.future;
  }

  bool _needs(ComicPage page, BatchStep s) {
    if (redo) return true;
    switch (s) {
      case BatchStep.detect:
        return page.stage.index < PageStage.detected.index;
      case BatchStep.translate:
        return page.regions.any((r) => r.translate && r.translation.trim().isEmpty);
      case BatchStep.clean:
        return page.currentCleanFile == null;
      case BatchStep.letter:
        return page.stage != PageStage.lettered;
    }
  }

  Future<void> start() async {
    final p = project, ch = chapter;
    if (p == null || ch == null || running) return;
    running = true;
    _cancel = false;
    paused = false;
    done = 0;
    total = ch.pages.length * steps.length;
    notifyListeners();
    TranslationProvider? provider;
    final order = BatchStep.values.where(steps.contains).toList();
    List<String> context = const [];
    try {
      for (final page in [...ch.pages]) {
        final pi = info.putIfAbsent(page.id, PageRunInfo.new);
        if (_cancel) break;
        pi
          ..state = PageRunState.running
          ..error = null;
        notifyListeners();
        for (final s in order) {
          await _gate();
          if (_cancel) break;
          pi.step = s;
          notifyListeners();
          try {
            if (_needs(page, s)) {
              switch (s) {
                case BatchStep.detect:
                  await processor.analyze(p, page);
                case BatchStep.translate:
                  if (page.stage.index < PageStage.detected.index) {
                    throw StateError('Text not detected yet');
                  }
                  provider ??= buildProvider(processor.settings);
                  await processor.translate(p, page,
                      force: redo, previousLines: context, provider: provider);
                case BatchStep.clean:
                  await processor.autoClean(p, page);
                case BatchStep.letter:
                  processor.markLettered(p, page);
              }
            }
          } catch (e) {
            pi
              ..state = PageRunState.failed
              ..error = '${s.name}: $e';
            page.error = pi.error;
            processor.store.touch(p);
            done += order.length - order.indexOf(s);
            notifyListeners();
            break;
          }
          done++;
          notifyListeners();
        }
        if (pi.state == PageRunState.running) {
          pi.state = _cancel ? PageRunState.waiting : PageRunState.done;
        }
        context = processor.contextLines(page);
        notifyListeners();
      }
    } catch (e) {
      fatal = e.toString();
    } finally {
      await provider?.dispose();
      await processor.store.flushAll();
      running = false;
      paused = false;
      notifyListeners();
    }
  }
}
