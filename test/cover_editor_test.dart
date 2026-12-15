import 'dart:io';
import 'dart:ui';

import 'package:comics_studio/models/models.dart';
import 'package:comics_studio/services/page_processor.dart';
import 'package:comics_studio/services/project_store.dart';
import 'package:comics_studio/services/settings.dart';
import 'package:comics_studio/services/translation_service.dart' show TranslationMemory;
import 'package:comics_studio/ui/editor/editor_controller.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory tmp;
  late EditorController c;
  late ProjectStore store;
  late Project project;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('cov');
    store = await ProjectStore.open(rootOverride: Directory('${tmp.path}/root'));
    final s = AppSettings.at(File('${tmp.path}/s.json'));
    final mem = TranslationMemory.at(File('${tmp.path}/tm.json'));
    final page = ComicPage(originalFile: 'x.png', width: 800, height: 600);
    final ch = Chapter(name: 'c', pages: [page]);
    project = Project(name: 'p', chapters: [ch]);
    c = EditorController(
        project: project, chapter: ch, processor: PageProcessor(store, s, mem), memory: mem, pageIndex: 0);
  });
  tearDown(() => tmp.delete(recursive: true));

  test('brush and eraser strokes become covers; undo / redo', () {
    c.setMode(EditorMode.cover);
    c.setCoverTool(CoverTool.brush);
    c.coverBrush = 9;
    c.coverStroke.addAll(const [Offset(10, 10), Offset(90, 10)]);
    c.commitCoverStroke();
    c.setCoverTool(CoverTool.eraser);
    c.coverStroke.addAll(const [Offset(50, 0), Offset(50, 20)]);
    c.commitCoverStroke();
    expect(c.page.covers, hasLength(2));
    expect(c.page.covers[0].radius, 9);
    expect(c.page.covers[1].erase, isTrue);
    c.undo();
    expect(c.page.covers, hasLength(1));
    c.undo();
    expect(c.page.covers, isEmpty);
    c.redo();
    c.redo();
    expect(c.page.covers, hasLength(2));
  });

  test('shapes are adjusted before APPLY WHITE COVER, then edited', () {
    c.setMode(EditorMode.cover);
    c.setCoverTool(CoverTool.rect);
    c.dragDraft(const Offset(100, 100), const Offset(200, 160));
    expect(c.page.covers, isEmpty, reason: 'nothing applied while drawing');
    c.moveDraft(const Offset(10, 0));
    expect(c.coverDraft!.bounds, const Rect.fromLTRB(110, 100, 210, 160));
    expect(c.applyCoverDraft(), isTrue);
    expect(c.page.covers.single.shape, CoverShape.rect);

    c.setCoverTool(CoverTool.polygon);
    for (final p in const [Offset(300, 300), Offset(400, 300), Offset(350, 380)]) {
      c.addPolygonPoint(p);
    }
    c.moveDraftPoint(2, const Offset(0, 10));
    expect(c.coverDraft!.points.last, const Offset(350, 390));
    c.applyCoverDraft();

    c.setCoverTool(CoverTool.freehand);
    c.freehandDraft(const [Offset(500, 100), Offset(560, 110), Offset(540, 170), Offset(490, 150)]);
    c.cancelCoverDraft();
    expect(c.page.covers, hasLength(2), reason: 'cancelled draft not applied');

    // Select, move, resize, opacity, delete.
    c.setCoverTool(CoverTool.select);
    c.selectCoverAt(const Offset(150, 130));
    expect(c.selectedCover?.shape, CoverShape.rect);
    c.checkpoint();
    c.moveSelectedCover(const Offset(0, 20));
    c.endCoverEdit();
    expect(c.selectedCover!.bounds.top, 120);
    c.resizeSelectedCover(const Rect.fromLTRB(110, 120, 260, 220));
    expect(c.selectedCover!.bounds.width, closeTo(150, 1e-9));
    c.setSelectedCoverOpacity(0.5);
    expect(c.selectedCover!.opacity, 0.5);
    c.deleteSelectedCover();
    expect(c.page.covers, hasLength(1));
    c.undo();
    expect(c.page.covers, hasLength(2));
  });

  test('covers are saved with the project and the original stays', () async {
    c.setMode(EditorMode.cover);
    c.setCoverTool(CoverTool.ellipse);
    c.dragDraft(const Offset(10, 10), const Offset(60, 40));
    c.applyCoverDraft();
    final json = project.toJson();
    final back = Project.fromJson(json);
    final pg = back.chapters.single.pages.single;
    expect(pg.covers.single.shape, CoverShape.ellipse);
    expect(pg.originalFile, 'x.png');
    expect(pg.cleanIndex, -1, reason: 'covers never create image versions');
    c.clearCovers();
    expect(c.page.covers, isEmpty);
    c.undo();
    expect(c.page.covers, hasLength(1));
  });
}
