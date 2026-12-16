import 'dart:io';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:comics_studio/engine/raster.dart';
import 'package:comics_studio/main.dart' as app;
import 'package:comics_studio/models/models.dart';
import 'package:comics_studio/services/export_service.dart';
import 'package:comics_studio/services/import_service.dart';
import 'package:comics_studio/services/page_doctor.dart';
import 'package:comics_studio/services/page_processor.dart';
import 'package:comics_studio/ui/editor/editor_controller.dart';
import 'package:comics_studio/services/project_store.dart';
import 'package:comics_studio/services/settings.dart';
import 'package:comics_studio/ui/library_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

/// Draws an English comic-like page: grey hatched artwork, a white speech
/// balloon with black outline and bold lettering, plus a caption box.
Future<File> makeTestPage(String path) async {
  const w = 1000.0, h = 1400.0;
  final rec = ui.PictureRecorder();
  final c = Canvas(rec);
  c.drawRect(const Rect.fromLTWH(0, 0, w, h), Paint()..color = const Color(0xFF8A8F99));
  final hatch = Paint()
    ..color = const Color(0xFF6B707A)
    ..strokeWidth = 6;
  for (double x = -h; x < w; x += 24) {
    c.drawLine(Offset(x, 0), Offset(x + h, h), hatch);
  }
  // Caption box at the top.
  const cap = Rect.fromLTWH(60, 60, 600, 140);
  c.drawRect(cap, Paint()..color = const Color(0xFFFFF4C2));
  c.drawRect(
      cap,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 5
        ..color = Colors.black);
  // Speech balloon.
  const balloon = Rect.fromLTWH(180, 520, 640, 420);
  c.drawOval(balloon, Paint()..color = Colors.white);
  c.drawOval(
      balloon,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 7
        ..color = Colors.black);

  void text(String s, Rect box, double size) {
    final tp = TextPainter(
      text: TextSpan(
          text: s,
          style: TextStyle(
              color: Colors.black, fontSize: size, fontWeight: FontWeight.w800, height: 1.2)),
      textAlign: TextAlign.center,
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: box.width);
    tp.paint(c, Offset(box.left + (box.width - tp.width) / 2, box.top + (box.height - tp.height) / 2));
  }

  text('MEANWHILE, IN THE CITY...', cap.deflate(20), 40);
  text('HELLO THERE!\nHOW ARE YOU\nTODAY, MY FRIEND?', balloon.deflate(90), 50);
  final img = await rec.endRecording().toImage(w.toInt(), h.toInt());
  final png = await img.toByteData(format: ui.ImageByteFormat.png);
  final f = File(path);
  await f.writeAsBytes(png!.buffer.asUint8List());
  return f;
}

int darkPixels(Raster r, Rect area, {int below = 100}) {
  int n = 0;
  for (int y = area.top.floor(); y < area.bottom; y++) {
    for (int x = area.left.floor(); x < area.right; x++) {
      if (r.lumAt(x.clamp(0, r.width - 1), y.clamp(0, r.height - 1)) < below) n++;
    }
  }
  return n;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('full workflow: import → detect → translate → clean → letter → export',
      (tester) async {
    app.main();
    for (int i = 0; i < 40 && find.byType(LibraryScreen).evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    expect(find.text('مكتبتي'), findsWidgets);
    expect(find.text('COMICS STUDIO'), findsNothing, reason: 'home header removed');

    final ctx = tester.element(find.byType(LibraryScreen));
    final store = ctx.read<ProjectStore>();
    final processor = ctx.read<PageProcessor>();
    final importer = ctx.read<ImportService>();
    final exporter = ctx.read<ExportService>();
    final settings = ctx.read<AppSettings>();
    await settings.update((s) => s.translator = TranslatorKind.onDevice);

    // 1. Project + import (with persistence).
    final project = await store.create('Integration Test');
    final ch = project.chapters.first;
    final tmp = await getTemporaryDirectory();
    final src = await makeTestPage('${tmp.path}/test_page_01.png');
    final res = await importer.importLocalFiles(project, ch, [src]);
    expect(res.added, 1);
    final page = ch.pages.single;
    expect(page.width, 1000);
    expect(page.height, 1400);
    expect(File(processor.originalPath(project, page)).lengthSync(), src.lengthSync(),
        reason: 'original is copied bit-for-bit');

    // 2-3. OCR + balloon detection.
    await processor.analyze(project, page);
    debugPrint('DETECTED: ${page.regions.map((r) => '${r.type.name}:"${r.sourceText}" ${r.bubbleRect}').join(' | ')}');
    final speech = page.regions.firstWhere((r) => r.sourceText.toUpperCase().contains('HELLO'));
    expect(speech.type, RegionType.speech);
    expect(speech.sourceText.toUpperCase(), contains('FRIEND'));
    expect(speech.bubbleRect.width, greaterThan(450));
    expect(speech.bubbleRect.contains(const Offset(500, 730)), isTrue);
    final caption = page.regions.where((r) => r.sourceText.toUpperCase().contains('MEANWHILE'));
    expect(caption, isNotEmpty);
    expect(caption.first.type, RegionType.caption);

    // 4. On-device translation (downloads the model on first run).
    // The emulator's network is sometimes slow, so allow a few attempts.
    for (int attempt = 1; attempt <= 3; attempt++) {
      try {
        await processor.translate(project, page).timeout(const Duration(minutes: 5));
      } catch (e) {
        debugPrint('translate attempt $attempt failed: $e');
      }
      if (RegExp(r'[؀-ۿ]').hasMatch(speech.translation)) break;
      await Future<void>.delayed(const Duration(seconds: 5));
    }
    debugPrint('TRANSLATED: ${page.regions.map((r) => r.translation).join(' | ')}');
    expect(RegExp(r'[؀-ۿ]').hasMatch(speech.translation), isTrue,
        reason: 'Arabic translation expected');

    // 5. Cleaning: the English letters disappear, original stays untouched.
    final before = Raster.decodeFile(processor.originalPath(project, page));
    final darkBefore = darkPixels(before, speech.textRect);
    await processor.autoClean(project, page);
    final cleaned = Raster.decodeFile(processor.displayPath(project, page));
    final darkAfter = darkPixels(cleaned, speech.textRect.deflate(4));
    debugPrint('DARK before=$darkBefore after=$darkAfter');
    expect(darkBefore, greaterThan(1000));
    expect(darkAfter, lessThan(darkBefore * 0.02));
    expect(darkPixels(Raster.decodeFile(processor.originalPath(project, page)), speech.textRect),
        darkBefore);

    // 6. Lettering is rendered into the export at full resolution.
    processor.markLettered(project, page);
    final out = await exporter.renderPage(project, page, '${tmp.path}/export_test.png');
    final rendered = Raster.decodeFile(out.path);
    expect(rendered.width, 1000);
    expect(rendered.height, 1400);
    expect(darkPixels(rendered, speech.layoutRect), greaterThan(200),
        reason: 'Arabic text must be drawn inside the balloon');

    // 8. Export formats.
    final work = await Directory('${tmp.path}/exp').create(recursive: true);
    final zip = await exporter.buildExport(project, ch.pages, const ExportOptions(format: ExportFormat.zip),
        baseName: 'chapter', workDir: work);
    final archive = ZipDecoder().decodeBytes(zip.readAsBytesSync());
    expect(archive.files.map((f) => f.name), ['001.png']);
    final pdf = await exporter.buildExport(project, ch.pages, const ExportOptions(format: ExportFormat.pdf),
        baseName: 'chapter', workDir: work);
    expect(String.fromCharCodes(pdf.readAsBytesSync().take(5)), '%PDF-');

    // 7. AI inspection of the finished page: no cleaning or placement errors.
    final doctor = PageDoctor(processor);
    final issues = await doctor.inspect(project, page);
    debugPrint('INSPECT: ${issues.map((i) => '${i.kind.name}/${i.severity.name} ${i.area} ${i.detail}').join(', ')}');
    debugPrint('CLEAN: ${page.regions.map((r) => '${r.sourceText}: ${r.cleanKind} ${r.cleanStatus.name} ${r.cleanIssues} letters=${r.letterRects.length}').join(' | ')}');
    expect(issues.where((i) => i.kind == IssueKind.textRemnant || i.kind == IssueKind.notCleaned), isEmpty);
    expect(issues.where((i) => i.kind == IssueKind.overflow || i.kind == IssueKind.outsideBubble), isEmpty);
    final report = await doctor.repair(project, page);
    debugPrint('REPAIR: found=${report.found.length} fixed=${report.fixed.length} manual=${report.manual.length}');
    expect(File(processor.originalPath(project, page)).lengthSync(), src.lengthSync(),
        reason: 'repairs never touch the original');

    debugPrint('STEP quality-check');
    // Offline quality check scores every translated line.
    await processor.reviewTranslations(project, page);
    debugPrint('STEP quality-check done');
    expect(speech.qaScore, isNotNull);

    // One-tap REMOVE TEXT on a fresh page: detects, removes, re-checks.
    final src2 = await makeTestPage('${tmp.path}/test_page_02.png');
    debugPrint('STEP page2 drawn');
    await importer.importLocalFiles(project, ch, [src2]);
    debugPrint('STEP page2 imported');
    final ec = EditorController(
        project: project, chapter: ch, processor: processor, memory: ctx.read(), pageIndex: 1);
    final rep = await ec.removeText('remove', ['detect', 'remove', 'check']);
    debugPrint('STEP remove-text done');
    expect(rep, isNotNull);
    final page2 = ch.pages[1];
    expect(page2.regions, isNotEmpty);
    final cleaned2 = Raster.decodeFile(processor.displayPath(project, page2));
    final sp2 = page2.regions.firstWhere((r) => r.sourceText.toUpperCase().contains('HELLO'));
    expect(darkPixels(cleaned2, sp2.textRect.deflate(4)), lessThan(darkBefore * 0.02));
    ec.undo();
    expect(page2.cleanIndex, -1, reason: 'undo restores the original view');
    ec.dispose();

    debugPrint('STEP persistence');
    // Persistence: reload from disk.
    await store.flushAll();
    final reloaded = await ProjectStore.open();
    final again = reloaded.byId(project.id)!;
    expect(again.chapters.first.pages.first.regions.length, page.regions.length);
    expect(again.chapters.first.pages.first.stage, PageStage.lettered);
    expect(again.chapters.first.pages.first.regions.any((r) => r.qaScore != null), isTrue);

    // UI navigation: library → project → editor and every editor mode.
    store.touch(project);
    Future<void> hold([int ms = 1600]) async {
      for (int i = 0; i < ms ~/ 200; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
    }

    debugPrint('STEP ui');
    await hold(2400); // library
    await tester.tap(find.text('Integration Test').first);
    await hold(2400); // project
    final pageTile = find.textContaining(RegExp(r'^(Page|صفحة|الصفحة) 1$'));
    expect(pageTile, findsOneWidget);
    await tester.tap(pageTile);
    for (int i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    for (final label in ['كشف', 'ترجمة', 'تنظيف', 'كتابة', 'أدوات ذكية', 'تصدير']) {
      final f = find.text(label);
      expect(f, findsWidgets, reason: 'dock tab $label');
      await tester.tap(f.last);
      await hold(2000);
    }
    // AI Tools → AI Inspect opens the report sheet.
    await tester.tap(find.text('أدوات ذكية').last);
    for (int i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    await tester.tap(find.text('الفحص الذكي').first);
    for (int i = 0; i < 40 && find.text('أخطاء').evaluate().isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    expect(find.text('أخطاء'), findsWidgets, reason: 'inspection report is shown');
    await hold(2400);
    await tester.tapAt(const Offset(20, 60));
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    // Cleaning tab shows the one-tap REMOVE TEXT button.
    await tester.tap(find.text('تنظيف').last);
    for (int i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 200));
    }
    expect(find.text('إزالة النص'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await store.delete(project);
  }, timeout: const Timeout(Duration(minutes: 25)));
}
