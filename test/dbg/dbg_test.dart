import 'dart:io';
import 'package:comics_studio/engine/cleaner.dart';
import 'package:comics_studio/engine/restoration.dart';
import 'package:comics_studio/engine/smart_clean.dart';
import 'package:comics_studio/engine/text_mask.dart';
import 'package:comics_studio/engine/raster.dart';
import 'package:flutter_test/flutter_test.dart';
import '../removal_benchmark_test.dart' as b;
void main() {
  test('dbg', () {
    final f = b.loadFixture('text_over_character');
    final r = f.regions.firstWhere((r) => r.sourceText.contains('whisp'));
    final t = b.targetOf(r);
    print('type=${r.type} inB=${r.fillColor} letters=${r.letterRects.length} text=${r.textRect}');
    final tm = buildTextMask(f.page, lettersOf(t))!;
    print('ink=${tm.ink} bg=${tm.bg} around=${tm.around} px=${tm.pixels} problem=${tm.problem}');
    final mr = Raster.blank(f.page.width, f.page.height);
    final fm = withFringe(f.page, tm);
    for (int k = 0; k < fm.m.length; k++) {
      final x = k % fm.w + fm.x0, y = k ~/ fm.w + fm.y0;
      final i = (y * mr.width + x) * 4;
      mr.px[i] = fm.m[k] * 255; mr.px[i + 1] = tm.mask.m[k] * 255; mr.px[i + 2] = tm.letters.m[k] * 120; mr.px[i + 3] = 255;
    }
    File('build/dbg_mask.png').writeAsBytesSync(mr.encodePng());
    final ras = f.page.clone();
    final res = cleanTargetSmart(ras, f.page, t, RestoreStats(), avoid: avoidMapFor(f.page.width, f.page.height, [for (final x in f.regions) b.targetOf(x)]));
    print('${res.status} ${res.confidence} ${res.issues}');
    File('build/dbg_out.png').writeAsBytesSync(ras.encodePng());
    final st = RestoreStats();
    final ras2 = f.page.clone();
    restoreMasked(ras2, fm, stats: st, avoid: avoidMapFor(f.page.width, f.page.height, [t]));
    print('flat=${st.flat} grad=${st.gradient} tex=${st.texture} retries=${st.retries} defects=${st.defects.length}');
    File('build/dbg_out2.png').writeAsBytesSync(ras2.encodePng());
  });
}
