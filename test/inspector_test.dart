import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:comics_studio/engine/cleaner.dart';
import 'package:comics_studio/engine/inspector.dart';
import 'package:comics_studio/engine/raster.dart';
import 'package:comics_studio/models/models.dart';
import 'package:comics_studio/services/page_doctor.dart';
import 'package:comics_studio/services/page_processor.dart';
import 'package:comics_studio/services/project_store.dart';
import 'package:comics_studio/services/settings.dart';
import 'package:comics_studio/services/translation_service.dart';
import 'package:flutter_test/flutter_test.dart';

/// Grey hatched artwork with a white balloon (black border) and two lines of
/// dark "lettering" — same geometry as the engine tests.
Raster page() {
  const w = 600, h = 400;
  final r = Raster.blank(w, h);
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      final i = (y * w + x) * 4;
      final v = ((x ~/ 6 + y ~/ 6) % 2 == 0) ? 90 : 140;
      r.px[i] = v;
      r.px[i + 1] = v;
      r.px[i + 2] = v;
      r.px[i + 3] = 255;
      final dx = (x - 300) / 200.0, dy = (y - 200) / 120.0;
      final d = math.sqrt(dx * dx + dy * dy);
      if (d <= 1.0) {
        final c = d > 0.97 ? 0 : 255;
        r.px[i] = c;
        r.px[i + 1] = c;
        r.px[i + 2] = c;
      }
    }
  }
  for (final top in [170, 205]) {
    for (int x = 220; x < 380; x++) {
      if ((x ~/ 7) % 3 == 2) continue;
      for (int y = top; y < top + 22; y++) {
        final i = (y * w + x) * 4;
        r.px[i] = 10;
        r.px[i + 1] = 10;
        r.px[i + 2] = 10;
      }
    }
  }
  return r;
}

const textRect = Rect.fromLTWH(216, 166, 168, 65);
const bubbleRect = Rect.fromLTWH(102, 82, 396, 236);
const target = CleanTarget(textRect, bubbleRect, true);
const geom = RegionGeom('r1', textRect, bubbleRect, true, true);

int darkIn(Raster r, Rect a) {
  int n = 0;
  for (int y = a.top.floor(); y < a.bottom; y++) {
    for (int x = a.left.floor(); x < a.right; x++) {
      if (r.lumAt(x, y) < 128) n++;
    }
  }
  return n;
}

void main() {
  late Directory tmp;
  setUp(() async => tmp = await Directory.systemTemp.createTemp('cs_insp_'));
  tearDown(() async => tmp.delete(recursive: true));

  String save(Raster r, String name) {
    final p = '${tmp.path}/$name.png';
    File(p).writeAsBytesSync(r.encodePng());
    return p;
  }

  test('a clean result has no findings', () {
    final orig = page();
    final cur = orig.clone();
    cleanRegion(cur, target);
    final f = runImageInspection(ImageInspectArgs(save(orig, 'o'), save(cur, 'c'), const [geom]));
    expect(f, isEmpty);
  });

  test('text remnants are found, repaired and the re-check is clean', () {
    final orig = page();
    final cur = orig.clone();
    cleanRegion(cur, target);
    // Simulate a bad clean: bring back part of the second line.
    for (int y = 205; y < 227; y++) {
      for (int x = 300; x < 360; x++) {
        final i = (y * 600 + x) * 4;
        for (int k = 0; k < 4; k++) {
          cur.px[i + k] = orig.px[i + k];
        }
      }
    }
    final o = save(orig, 'o'), c = save(cur, 'c');
    final f = runImageInspection(ImageInspectArgs(o, c, const [geom]));
    expect(f.map((e) => e.kind), contains(ImageFindingKind.textRemnant));
    final rem = f.firstWhere((e) => e.kind == ImageFindingKind.textRemnant);
    expect(rem.rect.overlaps(const Rect.fromLTWH(300, 205, 60, 22)), isTrue);

    final out = '${tmp.path}/fixed.png';
    runRepairs(RepairArgs(c, o, out,
        const [RepairOp(RepairKind.reclean, textRect, bubbleRect, true)], const [textRect]));
    final fixed = Raster.decodeFile(out);
    expect(darkIn(fixed, textRect.deflate(2)), 0);
    expect(fixed.lumAt(101, 200), orig.lumAt(101, 200), reason: 'balloon border kept');
    expect(runImageInspection(ImageInspectArgs(o, out, const [geom])), isEmpty);
  });

  test('stray marks inside a balloon are found and removed', () {
    final orig = page();
    final cur = orig.clone();
    cleanRegion(cur, target);
    // A small dot left far from the text, inside the balloon.
    for (int y = 120; y < 125; y++) {
      for (int x = 200; x < 205; x++) {
        final i = (y * 600 + x) * 4;
        cur.px[i] = 0;
        cur.px[i + 1] = 0;
        cur.px[i + 2] = 0;
      }
    }
    final o = save(orig, 'o'), c = save(cur, 'c');
    final marks = runImageInspection(ImageInspectArgs(o, c, const [geom]))
        .where((e) => e.kind == ImageFindingKind.strayMark)
        .toList();
    expect(marks, hasLength(1));
    final out = '${tmp.path}/fixed.png';
    runRepairs(RepairArgs(c, o, out, [RepairOp(RepairKind.removeMarks, marks.single.rect, bubbleRect, true)],
        const [textRect]));
    final fixed = Raster.decodeFile(out);
    expect(fixed.lumAt(202, 122), greaterThan(240));
    expect(fixed.lumAt(101, 200), orig.lumAt(101, 200));
  });

  test('a damaged balloon border is detected and restored from the original', () {
    final orig = page();
    final cur = orig.clone();
    cleanRegion(cur, target);
    // Erase part of the left border (as a careless brush stroke would).
    for (int y = 190; y < 210; y++) {
      for (int x = 98; x < 110; x++) {
        final i = (y * 600 + x) * 4;
        cur.px[i] = 255;
        cur.px[i + 1] = 255;
        cur.px[i + 2] = 255;
      }
    }
    final o = save(orig, 'o'), c = save(cur, 'c');
    final dmg = runImageInspection(ImageInspectArgs(o, c, const [geom]))
        .where((e) => e.kind == ImageFindingKind.borderDamage)
        .toList();
    expect(dmg, isNotEmpty);
    final out = '${tmp.path}/fixed.png';
    runRepairs(RepairArgs(c, o, out, [for (final d in dmg) RepairOp(RepairKind.restore, d.rect, bubbleRect, true)],
        const [textRect]));
    final fixed = Raster.decodeFile(out);
    expect(fixed.lumAt(101, 200), orig.lumAt(101, 200));
    expect(darkIn(fixed, textRect.deflate(2)), 0, reason: 'restoring never brings the text back');
  });

  test('artwork reaching into the text box is not erased', () {
    final orig = page();
    // A big dark blob (e.g. a hand) overlapping the text box corner.
    for (int y = 150; y < 240; y++) {
      for (int x = 160; x < 235; x++) {
        final i = (y * 600 + x) * 4;
        orig.px[i] = 30;
        orig.px[i + 1] = 20;
        orig.px[i + 2] = 20;
      }
    }
    final cur = orig.clone();
    cleanRegion(cur, const CleanTarget(Rect.fromLTWH(200, 166, 184, 65), bubbleRect, true));
    expect(cur.lumAt(220, 200), orig.lumAt(220, 200), reason: 'blob kept');
    expect(darkIn(cur, const Rect.fromLTWH(250, 172, 120, 50)), 0, reason: 'letters removed');
  });

  test('auto clean verify pass reports repaired areas', () {
    final orig = page();
    final o = save(orig, 'o');
    final out = '${tmp.path}/c.png';
    final rep = runAutoClean(AutoCleanArgs(o, out, const [target], verifyAgainst: o));
    expect(rep.cleaned, 1);
    expect(darkIn(Raster.decodeFile(out), textRect.deflate(2)), 0);
  });

  group('lettering inspection', () {
    late PageDoctor doctor;
    setUp(() async {
      final store = await ProjectStore.open(rootOverride: Directory('${tmp.path}/root'));
      final s = AppSettings.at(File('${tmp.path}/s.json'));
      final mem = TranslationMemory.at(File('${tmp.path}/tm.json'));
      doctor = PageDoctor(PageProcessor(store, s, mem));
    });

    TextRegion region(String id, Rect bubble, Rect layout, String tr) => TextRegion(
          id: id,
          bubbleRect: bubble,
          textRect: bubble.deflate(30),
          layoutRect: layout,
          sourceText: 'HELLO THERE MY FRIEND',
          translation: tr,
          fillColor: 0xFFFFFFFF,
        );

    testWidgets('finds overflow, overlap and text outside the balloon, and fixes them', (tester) async {
      final pg = ComicPage(originalFile: 'x.png', width: 1000, height: 1400);
      final a = region('a', const Rect.fromLTWH(100, 100, 300, 200), const Rect.fromLTWH(160, 150, 180, 100),
          'مرحباً يا صديقي، كيف حالك اليوم؟');
      // Manual tiny font -> overflow; box partly outside its balloon.
      final b = region('b', const Rect.fromLTWH(500, 100, 300, 200), const Rect.fromLTWH(700, 150, 200, 100),
          'هذه جملة طويلة جداً لا تتسع في هذا المربع الصغير أبداً مهما حاولنا')
        ..style.autoFit = false
        ..style.fontSize = 60;
      // Overlaps a.
      final c = region('c', const Rect.fromLTWH(150, 150, 300, 200), const Rect.fromLTWH(200, 180, 180, 100),
          'أنا هنا!');
      pg.regions.addAll([a, b, c]);
      final found = doctor.letteringIssues(pg);
      final kinds = found.map((i) => (i.kind, i.regionId)).toSet();
      expect(kinds, contains((IssueKind.overflow, 'b')));
      expect(kinds, contains((IssueKind.outsideBubble, 'b')));
      expect(found.any((i) => i.kind == IssueKind.overlap), isTrue);

      doctor.applyLayoutFixes(pg, found);
      final after = doctor.letteringIssues(pg);
      expect(after.where((i) => i.kind == IssueKind.overflow || i.kind == IssueKind.outsideBubble), isEmpty);
      expect(b.layoutRect.right, lessThanOrEqualTo(b.bubbleRect.right));
    });

    test('translation checks: missing, untranslated, rendering', () {
      final pg = ComicPage(originalFile: 'x.png', width: 1000, height: 1400);
      pg.regions.addAll([
        region('m', const Rect.fromLTWH(0, 0, 200, 100), const Rect.fromLTWH(20, 20, 160, 60), ''),
        region('u', const Rect.fromLTWH(0, 200, 200, 100), const Rect.fromLTWH(20, 220, 160, 60), 'Hello there'),
        region('p', const Rect.fromLTWH(0, 400, 200, 100), const Rect.fromLTWH(20, 420, 160, 60),
            'ﻣﺮﺣﺒﺎ'),
      ]);
      final kinds = doctor.translationIssues(pg).map((i) => (i.kind, i.regionId)).toSet();
      expect(kinds, contains((IssueKind.missingTranslation, 'm')));
      expect(kinds, contains((IssueKind.untranslatedText, 'u')));
      expect(kinds, contains((IssueKind.renderingProblem, 'p')));
      doctor.applyLayoutFixes(pg, doctor.translationIssues(pg).where((i) => i.kind == IssueKind.renderingProblem).toList());
      expect(pg.regions[2].translation, 'مرحبا');
    });
  });
}
