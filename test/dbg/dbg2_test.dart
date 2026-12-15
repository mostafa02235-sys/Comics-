import 'dart:ui';
import 'package:comics_studio/engine/text_mask.dart';
import 'package:flutter_test/flutter_test.dart';
import '../bubble_test.dart' as bt;
void main() {
  test('dbg2', () {
    bool outer(int x, int y) => bt.ellipse(x, y, 200, 140, 120, 70) || bt.tail(x, y, 170, 200, 50, 18);
    bool inner(int x, int y) => bt.ellipse(x, y, 200, 140, 115, 65) || bt.tail(x, y, 170, 196, 44, 13);
    final s = bt.scene(400, 300, outer, inner);
    const text = Rect.fromLTWH(130, 112, 140, 56);
    bt.letters(s.ras, text);
    final tm = buildTextMask(s.ras, [text]);
    print('ink=${tm?.ink} bg=${tm?.bg} around=${tm?.around} px=${tm?.pixels} box=${tm?.boxPixels} ${tm?.problem}');
  });
}
