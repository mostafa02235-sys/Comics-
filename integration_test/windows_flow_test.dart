// End-to-end test of the Windows build, run on a real Windows machine in CI:
//   flutter test integration_test/windows_flow_test.dart -d windows
// Covers: app start, importing images / ZIP / PDF, Windows OCR, balloon
// detection, AI translation over real HTTP, text removal, Arabic lettering
// (RTL, shaping), white covers, export, saving and reopening.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:archive/archive.dart';
import 'package:comics_studio/engine/raster.dart';
import 'package:comics_studio/main.dart' show ComicsStudioApp;
import 'package:comics_studio/models/models.dart';
import 'package:comics_studio/services/export_service.dart';
import 'package:comics_studio/services/import_service.dart';
import 'package:comics_studio/services/ocr_service.dart';
import 'package:comics_studio/services/page_processor.dart';
import 'package:comics_studio/services/platform_caps.dart';
import 'package:comics_studio/services/project_store.dart';
import 'package:comics_studio/services/settings.dart';
import 'package:comics_studio/services/translation_service.dart' show TranslationMemory;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

const arabic = 'مرحباً يا صديقي! كيف حالك اليوم؟';

/// A comic page: hatched artwork, a caption box and a speech balloon with
/// English lettering (drawn with the bundled Tajawal font).
Future<List<int>> comicPage() async {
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
  const balloon = Rect.fromLTWH(180, 420, 640, 420);
  c.drawOval(balloon, Paint()..color = Colors.white);
  c.drawOval(
      balloon,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 7
        ..color = Colors.black);
  final tp = TextPainter(
    text: const TextSpan(
        text: 'HELLO THERE!\nHOW ARE YOU\nTODAY, MY FRIEND?',
        style: TextStyle(fontFamily: 'Tajawal', fontSize: 54, fontWeight: FontWeight.w800, color: Colors.black, height: 1.2)),
    textAlign: TextAlign.center,
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: 460);
  tp.paint(c, Offset(balloon.center.dx - tp.width / 2, balloon.center.dy - tp.height / 2));
  final img = await rec.endRecording().toImage(w.toInt(), h.toInt());
  return (await img.toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List();
}

/// A local server that answers like an OpenAI-compatible chat API: every
/// balloon id in the request gets an Arabic translation (drafts, reviews and
/// shorter versions use the same JSON shape).
Future<(HttpServer, List<String>)> fakeAi() async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final seen = <String>[];
  server.listen((req) async {
    final body = await utf8.decoder.bind(req).join();
    seen.add(req.uri.path);
    final ids = RegExp(r'\\?"id\\?":\s*\\?"([^"\\]+)\\?"').allMatches(body).map((m) => m.group(1)!).toSet();
    final content = jsonEncode({
      'scene': 'Two friends meet.',
      'characters': [],
      'terms': [],
      'items': [
        for (final id in ids)
          {
            'id': id,
            'translation': arabic,
            'final': arabic,
            'score': 9,
            'issues': [],
            'alternatives': ['مرحباً يا صديقي'],
            'options': [
              {'text': 'مرحباً يا صديقي', 'keeps_meaning': true, 'lost': ''}
            ],
          }
      ],
    });
    req.response
      ..statusCode = 200
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({
        'id': 'test',
        'object': 'chat.completion',
        'choices': [
          {
            'index': 0,
            'finish_reason': 'stop',
            'message': {'role': 'assistant', 'content': content}
          }
        ],
      }));
    await req.response.close();
  });
  return (server, seen);
}

int darkIn(Raster r, Rect a) {
  int n = 0;
  for (int y = a.top.floor(); y < a.bottom; y++) {
    for (int x = a.left.floor(); x < a.right; x++) {
      if (r.lumAt(x, y) < 100) n++;
    }
  }
  return n;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('COMICS STUDIO works on Windows end to end', (tester) async {
    expect(Platform.isWindows, isTrue, reason: 'run with -d windows');
    expect(PlatformCaps.hasMlKit, isFalse);
    final tmp = await Directory.systemTemp.createTemp('cs_win');
    final store = await ProjectStore.open(rootOverride: Directory('${tmp.path}\\projects'));
    final settings = AppSettings.at(File('${tmp.path}\\settings.json'));
    final memory = TranslationMemory.at(File('${tmp.path}\\memory.json'));
    expect(settings.translator, TranslatorKind.llm, reason: 'Windows uses the AI translator');

    final processor = PageProcessor(store, settings, memory);

    // 1. The app starts and shows the library (Arabic UI, RTL).
    settings.localeCode = 'ar';
    await tester.pumpWidget(ComicsStudioApp(settings: settings, store: store, memory: memory, processor: processor));
    await tester.pumpAndSettle(const Duration(milliseconds: 200));
    expect(find.text('مكتبتي'), findsWidgets);
    expect(Directionality.of(tester.element(find.text('مكتبتي').first)), TextDirection.rtl);

    // 2. Import: image, ZIP and PDF from normal Windows paths.
    final page = await comicPage();
    final pngFile = File('${tmp.path}\\in\\page 1.png')..createSync(recursive: true);
    pngFile.writeAsBytesSync(page);
    final zip = Archive()
      ..add(ArchiveFile('chapter/002.png', page.length, page))
      ..add(ArchiveFile('chapter/003.png', page.length, page));
    final zipFile = File('${tmp.path}\\in\\comic.zip')..writeAsBytesSync(ZipEncoder().encode(zip));
    final doc = pw.Document();
    for (int i = 0; i < 2; i++) {
      doc.addPage(pw.Page(
          pageFormat: PdfPageFormat.a5,
          build: (_) => pw.Center(child: pw.Image(pw.MemoryImage(Uint8List.fromList(page))))));
    }
    final pdfFile = File('${tmp.path}\\in\\comic.pdf')..writeAsBytesSync(await doc.save());

    final project = await store.create('Windows test');
    final ch = project.chapters.first;
    final res = await ImportService(store).importLocalFiles(project, ch, [pngFile, zipFile, pdfFile]);
    expect(res.skipped, isEmpty, reason: res.skipped.join(', '));
    expect(ch.pages.length, 5, reason: '1 image + 2 from ZIP + 2 from PDF');
    for (final pg in ch.pages) {
      expect(File(store.abs(project, pg.originalFile)).existsSync(), isTrue);
      expect(pg.width, greaterThan(100));
    }

    // 3. Windows OCR + balloon detection.
    final langs = await WindowsOcrEngine.languages();
    debugPrint('WINDOWS OCR LANGUAGES: $langs');
    final p1 = ch.pages.first;
    await processor.analyze(project, p1);
    debugPrint('REGIONS: ${p1.regions.map((r) => '${r.type.name} "${r.sourceText}" balloon=${r.fillColor != null}').join(' | ')}');
    final speech = p1.regions.firstWhere((r) => r.sourceText.toUpperCase().contains('HELLO'));
    expect(speech.sourceText.toUpperCase(), contains('FRIEND'));
    expect(speech.fillColor, isNotNull, reason: 'recognised as a speech balloon');
    expect(speech.letterRects, isNotEmpty, reason: 'word boxes from Windows OCR');

    // 4. AI translation over real HTTP (OpenAI-compatible endpoint).
    final (server, seen) = await fakeAi();
    settings
      ..translator = TranslatorKind.llm
      ..llmPreset = 'custom'
      ..llmBaseUrl = 'http://127.0.0.1:${server.port}/v1'
      ..llmModel = 'test-model';
    await processor.translate(project, p1);
    expect(seen, isNotEmpty);
    expect(seen.first, '/v1/chat/completions');
    expect(speech.translation, isNotEmpty);
    expect(RegExp(r'[ء-ي]').hasMatch(speech.translation), isTrue);
    await server.close(force: true);

    // 5. Text removal (Safe cleaning) on Windows.
    final before = Raster.decodeFile(store.abs(project, p1.originalFile));
    final darkBefore = darkIn(before, speech.textRect);
    final originalBefore = File(store.abs(project, p1.originalFile)).readAsBytesSync();
    final rep = await processor.autoClean(project, p1);
    debugPrint('CLEAN: ${p1.regions.map((r) => '${r.cleanKind} ${r.cleanStatus.name} ${r.cleanIssues}').join(' | ')} report=$rep');
    final cleaned = Raster.decodeFile(processor.displayPath(project, p1));
    expect(cleaned.width, before.width, reason: 'original size kept');
    expect(darkIn(cleaned, speech.textRect.deflate(2)), lessThan(darkBefore * 0.03), reason: 'English removed');
    expect(File(store.abs(project, p1.originalFile)).readAsBytesSync(), originalBefore, reason: 'original never modified');

    // 6. White cover + Arabic lettering + export.
    p1.covers.add(CoverOp(shape: CoverShape.rect, points: const [Offset(20, 20), Offset(220, 120)]));
    final out = '${tmp.path}\\out\\page1.png';
    Directory('${tmp.path}\\out').createSync();
    await ExportService(processor).renderPage(project, p1, out);
    final ex = Raster.decodeFile(out);
    expect(ex.width, before.width, reason: 'export keeps the page size');
    expect(ex.lumAt(120, 70), greaterThan(250), reason: 'white cover exported');
    final inkNow = darkIn(ex, speech.bubbleRect.deflate(30));
    expect(inkNow, greaterThan(500), reason: 'Arabic lettering drawn in the balloon');

    // Arabic shaping and right-to-left with the bundled font on Windows.
    double width(String t) {
      final tp = TextPainter(
          text: TextSpan(text: t, style: const TextStyle(fontFamily: 'Tajawal', fontSize: 40)),
          textDirection: TextDirection.rtl)
        ..layout();
      return tp.width;
    }

    expect(width('سلام'), lessThan(width('س') + width('ل') + width('ا') + width('م')));

    // 7. Export of the chapter as ZIP and PDF.
    final exp = ExportService(processor);
    final zipOut = await exp.buildExport(project, ch.pages.take(2).toList(), ExportOptions(format: ExportFormat.zip),
        baseName: 'test', workDir: Directory('${tmp.path}\\out'));
    expect(ZipDecoder().decodeBytes(zipOut.readAsBytesSync()).files.where((f) => f.isFile).length, 2);
    final pdfOut = await exp.buildExport(project, ch.pages.take(2).toList(), ExportOptions(format: ExportFormat.pdf),
        baseName: 'test', workDir: Directory('${tmp.path}\\out'));
    expect(pdfOut.lengthSync(), greaterThan(10000));

    // 8. Save, reopen, everything is there.
    await store.saveNow(project);
    final again = await ProjectStore.open(rootOverride: Directory('${tmp.path}\\projects'));
    final back = again.byId(project.id)!;
    final b1 = back.chapters.first.pages.first;
    expect(back.chapters.first.pages.length, 5);
    expect(b1.covers.length, 1);
    expect(b1.regions.firstWhere((r) => r.id == speech.id).translation, speech.translation);
    expect(b1.cleanIndex, greaterThanOrEqualTo(0));

    await tmp.delete(recursive: true);
  });
}
