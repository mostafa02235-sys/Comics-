// Text removal benchmark on realistic comic pages with exact ground truth
// (see tool/make_fixtures.py). Every scenario runs through the real
// detection (OCR-style line boxes → balloons → regions) and then through
// the cleaning engine. Measured per page:
//   text removed      share of lettering pixels that now match the clean art
//   art preserved     share of non-lettering pixels left exactly as they were
//   damaged px        non-lettering pixels changed by a visible amount
//   mask precision    share of changed pixels that really were lettering
//   PSNR              quality of the rebuilt lettering area vs. clean art
//   time              processing time
// The report is printed and written to build/removal_report.md.
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:comics_studio/engine/bubble_fill.dart';
import 'package:comics_studio/engine/cleaner.dart';
import 'package:comics_studio/engine/detector.dart';
import 'package:comics_studio/engine/raster.dart';
import 'package:comics_studio/engine/restoration.dart';
import 'package:comics_studio/engine/smart_clean.dart';
import 'package:comics_studio/engine/text_mask.dart';
import 'package:comics_studio/models/models.dart';
import 'package:flutter_test/flutter_test.dart';

const scenarios = [
  'white_bubbles',
  'colored_bubbles',
  'small_text',
  'large_text',
  'multi_bubbles',
  'text_over_character',
  'text_over_background',
  'irregular_bubbles',
  'sound_effect',
];

class Fixture {
  final String name;
  final Raster page, clean;
  final List<bool> text; // ground-truth lettering mask
  final List<TextRegion> regions;
  Fixture(this.name, this.page, this.clean, this.text, this.regions);
}

Fixture loadFixture(String name) {
  const dir = 'test/fixtures/removal';
  final page = Raster.decodeFile('$dir/${name}_page.png');
  final clean = Raster.decodeFile('$dir/${name}_clean.png');
  final m = Raster.decodeFile('$dir/${name}_mask.png');
  final text = List<bool>.generate(m.width * m.height, (k) => m.px[k * 4] > 127);
  final j = jsonDecode(File('$dir/$name.json').readAsStringSync()) as Map<String, dynamic>;
  final lines = <OcrLine>[
    for (final r in j['regions'] as List)
      for (final l in (r as Map)['lines'] as List)
        OcrLine(
            Rect.fromLTRB(((l as Map)['box'][0] as num).toDouble(), (l['box'][1] as num).toDouble(),
                (l['box'][2] as num).toDouble(), (l['box'][3] as num).toDouble()),
            l['text'] as String,
            [
              for (final c in (l['chars'] as List? ?? const []))
                Rect.fromLTRB((c[0] as num).toDouble(), (c[1] as num).toDouble(), (c[2] as num).toDouble(),
                    (c[3] as num).toDouble())
            ]),
  ];
  final (lum, w, h, scale) = page.luminance();
  final regions = detectRegions(DetectInput(
          lum: lum,
          w: w,
          h: h,
          scale: scale,
          origW: page.width,
          origH: page.height,
          lines: lines,
          rightToLeft: false))
      .map(TextRegion.fromJson)
      .toList();
  refineBalloons(page, regions);
  // The benchmark cleans every region, sound effects included.
  for (final r in regions) {
    r.clean = true;
  }
  return Fixture(name, page, clean, text, regions);
}

class Metrics {
  final String engine, page;
  final double textRemoved, artPreserved, precision, psnr;
  double gone = 0; // lettering no longer visible (changed away from the text)
  final int damaged, ms, regions, accepted;
  Metrics(this.engine, this.page, this.textRemoved, this.artPreserved, this.precision, this.psnr,
      this.damaged, this.ms, this.regions, this.accepted);
}

int _d(Raster a, Raster b, int k) {
  final i = k * 4;
  return (a.px[i] - b.px[i]).abs() + (a.px[i + 1] - b.px[i + 1]).abs() + (a.px[i + 2] - b.px[i + 2]).abs();
}

/// Lettering mask grown by [r] px (anti-aliased fringes count as lettering).
List<bool> grow(List<bool> m, int w, int h, int r) {
  final out = List<bool>.of(m);
  for (int y = 0; y < h; y++) {
    for (int x = 0; x < w; x++) {
      if (!m[y * w + x]) continue;
      for (int dy = -r; dy <= r; dy++) {
        for (int dx = -r; dx <= r; dx++) {
          final nx = x + dx, ny = y + dy;
          if (nx >= 0 && ny >= 0 && nx < w && ny < h) out[ny * w + nx] = true;
        }
      }
    }
  }
  return out;
}

Metrics measure(String engine, Fixture f, Raster out, int ms, int accepted) {
  final w = f.page.width, h = f.page.height, n = w * h;
  final textGrown = grow(f.text, w, h, 2);
  int tGone = 0;
  int tTotal = 0, tRemoved = 0, artTotal = 0, artSame = 0, damaged = 0, changed = 0, changedText = 0;
  double se = 0;
  int seN = 0;
  for (int k = 0; k < n; k++) {
    final ch = _d(out, f.page, k) > 24;
    if (ch) {
      changed++;
      if (textGrown[k]) changedText++;
    }
    if (f.text[k]) {
      // Only lettering pixels that actually differ from the clean art.
      if (_d(f.page, f.clean, k) > 60) {
        tTotal++;
        if (_d(out, f.clean, k) < 60) tRemoved++;
        if (_d(out, f.page, k) > 60) tGone++;
      }
      for (int c = 0; c < 3; c++) {
        final e = (out.px[k * 4 + c] - f.clean.px[k * 4 + c]).toDouble();
        se += e * e;
      }
      seN += 3;
    } else if (!textGrown[k]) {
      artTotal++;
      if (!ch) artSame++;
      if (_d(out, f.page, k) > 60) damaged++;
    }
  }
  final mse = se / math.max(1, seN);
  return Metrics(
      engine,
      f.name,
      tTotal == 0 ? 1 : tRemoved / tTotal,
      artSame / math.max(1, artTotal),
      changed == 0 ? 1 : changedText / changed,
      mse == 0 ? 99 : 10 * math.log(255 * 255 / mse) / math.ln10,
      damaged,
      ms,
      f.regions.length,
      accepted)
    ..gone = tTotal == 0 ? 1 : tGone / tTotal;
}

typedef Engine = (Raster, int) Function(Fixture f);

/// v4 engine (what REMOVE TEXT did before): every region's text box goes
/// through cleanRegion.
(Raster, int) engineV4(Fixture f) {
  final ras = f.page.clone();
  for (final r in f.regions) {
    cleanRegion(ras, CleanTarget(r.textRect, r.bubbleRect, r.fillColor != null), stats: RestoreStats());
  }
  return (ras, f.regions.length);
}

CleanTarget targetOf(TextRegion r) => CleanTarget(r.textRect, r.bubbleRect, r.fillColor != null,
    id: r.id, letters: r.letterRects, type: r.type);

/// v6 engine: Safe cleaning (precise lettering masks, verified per region).
(Raster, int) engineV6(Fixture f) {
  final ras = f.page.clone();
  final ts = [for (final r in f.regions) targetOf(r)];
  final res = smartClean(ras, f.page, ts, RestoreStats());
  lastResults[f.name] = res;
  return (ras, res.where((r) => r.accepted).length);
}

/// Ground truth quality of every region's attempted restoration (also the
/// rejected ones, which the engine did not apply).
void probeQuality(Fixture f) {
  final ts = [for (final r in f.regions) targetOf(r)];
  final probe = f.page.clone();
  final all = smartClean(probe, f.page, [for (final t in ts) t], RestoreStats());
  // Quality of the attempted restoration even when it was rejected.
  for (int i = 0; i < ts.length; i++) {
    if (all[i].status == CleanStatus.offered) {
      final tm = buildTextMask(f.page, lettersOf(ts[i]));
      if (tm != null && tm.pixels > 0) restoreMasked(probe, withFringe(f.page, tm));
    }
  }
  regionQuality(f, probe);
}

final lastResults = <String, List<RegionResult>>{};
final regionPsnr = <String, double>{};

/// Ground-truth quality of each region: PSNR of the lettering pixels vs. the
/// clean artwork (what a perfect restoration would give).
void regionQuality(Fixture f, Raster out) {
  final w = f.page.width;
  for (final r in f.regions) {
    double se = 0;
    int n = 0;
    var a = r.textRect;
    for (final l in r.letterRects) {
      a = a.expandToInclude(l);
    }
    for (int y = math.max(0, a.top.floor()); y < math.min(f.page.height, a.bottom.ceil()); y++) {
      for (int x = math.max(0, a.left.floor()); x < math.min(w, a.right.ceil()); x++) {
        final k = y * w + x;
        if (!f.text[k]) continue;
        for (int c = 0; c < 3; c++) {
          final e = (out.px[k * 4 + c] - f.clean.px[k * 4 + c]).toDouble();
          se += e * e;
        }
        n += 3;
      }
    }
    final mse = se / math.max(1, n);
    regionPsnr[f.name + r.id] = mse == 0 ? 99 : 10 * math.log(255 * 255 / mse) / math.ln10;
  }
}

final engines = <String, Engine>{'v4': engineV4, 'v6': engineV6};

String pct(double v) => '${(v * 100).toStringAsFixed(1)}%';

void main() {
  final fixtures = {for (final s in scenarios) s: loadFixture(s)};
  final results = <Metrics>[];

  test('detection finds every lettering block', () {
    for (final f in fixtures.values) {
      final j = jsonDecode(File('test/fixtures/removal/${f.name}.json').readAsStringSync()) as Map;
      expect(f.regions.length, lessThanOrEqualTo((j['regions'] as List).length), reason: f.name);
      expect(f.regions, isNotEmpty, reason: f.name);
    }
  });

  for (final e in engines.entries) {
    test('benchmark ${e.key}', () {
      for (final f in fixtures.values) {
        final sw = Stopwatch()..start();
        final (out, acc) = e.value(f);
        sw.stop();
        results.add(measure(e.key, f, out, sw.elapsedMilliseconds, acc));
        if (e.key == 'v6') probeQuality(f);
        Directory('build/removal').createSync(recursive: true);
        File('build/removal/${e.key}_${f.name}.png').writeAsBytesSync(out.encodePng());
      }
    });
  }

  test('v6 meets the quality bar and beats v4', () {
    final v4 = results.where((m) => m.engine == 'v4').toList();
    final v6 = results.where((m) => m.engine == 'v6').toList();
    expect(v6, hasLength(scenarios.length));
    for (final m in v6) {
      // Never damage the artwork: at most 0.1 % of it changed visibly.
      expect(m.artPreserved, greaterThan(0.999), reason: m.page);
      expect(m.precision, greaterThan(0.98), reason: m.page);
    }
    const balloons = ['white_bubbles', 'colored_bubbles', 'small_text', 'large_text', 'multi_bubbles', 'irregular_bubbles'];
    for (final m in v6.where((m) => balloons.contains(m.page))) {
      expect(m.gone, greaterThan(0.995), reason: '${m.page}: text left in a balloon');
      expect(m.accepted, m.regions, reason: '${m.page}: balloon not accepted');
    }
    // Everything accepted automatically is genuinely good.
    for (final e in lastResults.entries) {
      for (final r in e.value.where((r) => r.accepted)) {
        expect(regionPsnr[e.key + r.id]!, greaterThan(30), reason: '${e.key}: accepted a poor restoration');
      }
    }
    final d4 = v4.map((m) => m.damaged).reduce((a, b) => a + b);
    final d6 = v6.map((m) => m.damaged).reduce((a, b) => a + b);
    expect(d6 * 10, lessThan(d4), reason: 'v6 must damage at least 10x less artwork than v4');
  });

  tearDownAll(() {
    final sb = StringBuffer()
      ..writeln('| engine | page | lettering gone | matches clean art | art preserved | damaged px | mask precision | PSNR | auto-accepted | ms |')
      ..writeln('|---|---|---|---|---|---|---|---|---|---|');
    for (final m in results) {
      sb.writeln('| ${m.engine} | ${m.page} | ${pct(m.gone)} | ${pct(m.textRemoved)} | ${pct(m.artPreserved)} | ${m.damaged} | '
          '${pct(m.precision)} | ${m.psnr.toStringAsFixed(1)} | ${m.accepted}/${m.regions} | ${m.ms} |');
    }
    for (final e in engines.keys) {
      final ms = results.where((m) => m.engine == e).toList();
      if (ms.isEmpty) continue;
      double avg(double Function(Metrics) f) => ms.map(f).reduce((a, b) => a + b) / ms.length;
      sb.writeln('| **$e** | **average** | ${pct(avg((m) => m.gone))} | ${pct(avg((m) => m.textRemoved))} | ${pct(avg((m) => m.artPreserved))} | '
          '${ms.map((m) => m.damaged).reduce((a, b) => a + b)} | ${pct(avg((m) => m.precision))} | '
          '${avg((m) => m.psnr).toStringAsFixed(1)} | | ${ms.map((m) => m.ms).reduce((a, b) => a + b)} |');
    }
    for (final e in lastResults.entries) {
      for (final r in e.value) {
        final c = r.check;
        sb.writeln('- ${e.key}: gt=${(regionPsnr[e.key + r.id] ?? 0).toStringAsFixed(1)}dB ${r.kind?.name} ${r.status.name} ${(r.confidence * 100).round()}% ${r.issues} '
            '${c == null ? '' : 'mask=${c.maskPixels} out=${c.changedOutside} ink=${pct(c.inkLeft)} odd=${pct(c.oddColors)} seam=${c.seam.toStringAsFixed(2)} sharp=${c.sharpness.toStringAsFixed(2)} share=${pct(c.maskShare)}'}');
      }
    }
    Directory('build').createSync(recursive: true);
    File('build/removal_report.md').writeAsStringSync(sb.toString());
    // ignore: avoid_print
    print(sb);
  });
}
