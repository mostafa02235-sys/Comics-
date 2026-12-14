import 'dart:io';

import 'package:comics_studio/models/models.dart';
import 'package:comics_studio/services/project_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('autosave + flush persists the latest state, even mid-save', () async {
    final dir = await Directory.systemTemp.createTemp('store_test');
    try {
      final store = await ProjectStore.open(rootOverride: dir);
      final p = await store.create('Persist me');
      final page = ComicPage(originalFile: 'pages/a/original.png', width: 10, height: 10);
      p.chapters.first.pages.add(page);
      for (final s in PageStage.values) {
        page.stage = s;
        store.touch(p, delay: Duration.zero);
        await Future<void>.delayed(const Duration(milliseconds: 1));
        store.saveNow(p).ignore(); // overlapping saves must not corrupt
      }
      await store.flushAll();
      final again = await ProjectStore.open(rootOverride: dir);
      final q = again.byId(p.id)!;
      expect(q.name, 'Persist me');
      expect(q.chapters.first.pages.single.stage, PageStage.lettered);

      await again.rename(q, 'Renamed');
      final third = await ProjectStore.open(rootOverride: dir);
      expect(third.byId(p.id)!.name, 'Renamed');

      await third.delete(third.byId(p.id)!);
      final fourth = await ProjectStore.open(rootOverride: dir);
      expect(fourth.projects, isEmpty);
    } finally {
      await dir.delete(recursive: true);
    }
  });
}
