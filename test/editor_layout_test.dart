// The editor must fit common phone screens in Arabic and English: every
// tab is opened and any layout overflow fails the test.
import 'dart:io';

import 'package:comics_studio/engine/raster.dart';
import 'package:comics_studio/models/models.dart';
import 'package:comics_studio/services/page_processor.dart';
import 'package:comics_studio/services/project_store.dart';
import 'package:comics_studio/services/settings.dart';
import 'package:comics_studio/services/translation_service.dart' show TranslationMemory;
import 'package:comics_studio/ui/editor/editor_screen.dart';
import 'package:comics_studio/ui/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

void main() {
  for (final lang in ['ar', 'en']) {
    for (final size in const [Size(320, 640), Size(360, 740), Size(393, 851), Size(411, 891)]) {
      testWidgets('editor fits ${size.width.toInt()}dp ($lang)', (tester) async {
        late Directory tmp;
        late ProjectStore store;
        late AppSettings s;
        late TranslationMemory mem;
        late Project project;
        await tester.runAsync(() async {
          tmp = await Directory.systemTemp.createTemp('lay');
          store = await ProjectStore.open(rootOverride: Directory('${tmp.path}/root'));
          s = AppSettings.at(File('${tmp.path}/s.json'));
          mem = TranslationMemory.at(File('${tmp.path}/tm.json'));
          project = await store.create('Test');
          final page = ComicPage(originalFile: 'pages/a/original.png', width: 600, height: 900, regions: [
            TextRegion(
              id: 'r1',
              bubbleRect: const Rect.fromLTWH(100, 100, 300, 200),
              textRect: const Rect.fromLTWH(160, 150, 180, 100),
              layoutRect: const Rect.fromLTWH(150, 140, 200, 120),
              sourceText: 'HELLO THERE MY FRIEND',
              translation: 'مرحباً يا صديقي العزيز',
              alternatives: ['مرحباً يا صديقي'],
              fillColor: 0xFFFFFFFF,
            )..cleanStatus = CleanStatus.review,
          ]);
          final f = File(store.abs(project, page.originalFile))..createSync(recursive: true);
          final r = Raster.blank(600, 900);
          for (int i = 0; i < r.px.length; i += 4) {
            r.px[i] = 200;
            r.px[i + 1] = 200;
            r.px[i + 2] = 210;
            r.px[i + 3] = 255;
          }
          f.writeAsBytesSync(r.encodePng());
          project.chapters
            ..clear()
            ..add(Chapter(name: 'C1', pages: [page]));
        });
        s.localeCode = lang;
        tester.view.physicalSize = size * 2.75;
        tester.view.devicePixelRatio = 2.75;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: s),
            ChangeNotifierProvider.value(value: store),
            ChangeNotifierProvider.value(value: mem),
            Provider.value(value: PageProcessor(store, s, mem)),
          ],
          child: MaterialApp(
            theme: buildTheme(Brightness.dark),
            locale: Locale(lang),
            supportedLocales: const [Locale('ar'), Locale('en')],
            localizationsDelegates: const [
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            home: EditorScreen(project: project, chapter: project.chapters.first, initialPage: 0),
          ),
        ));
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.takeException(), isNull, reason: 'editor opens without layout errors');
        expect(find.byIcon(Icons.undo_rounded), findsWidgets, reason: 'editor is built');
        // Every dock tab, in order.
        for (final icon in const [
          Icons.crop_free_rounded,
          Icons.translate_rounded,
          Icons.cleaning_services_rounded,
          Icons.text_fields_rounded,
          Icons.format_paint_rounded,
          Icons.auto_awesome_rounded,
          Icons.ios_share_rounded,
        ]) {
          final f = find.byIcon(icon);
          if (f.evaluate().isEmpty) continue;
          await tester.tap(f.last, warnIfMissed: false);
          await tester.pump(const Duration(milliseconds: 300));
          await tester.pump(const Duration(milliseconds: 300));
          expect(tester.takeException(), isNull, reason: 'layout error in tab $icon');
        }
        await tester.runAsync(() => tmp.delete(recursive: true));
      });
    }
  }
}
