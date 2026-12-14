import 'dart:math' as math;
import 'dart:ui';

import 'package:comics_studio/engine/detector.dart' show layoutFor;
import 'package:comics_studio/engine/lettering.dart';
import 'package:comics_studio/models/models.dart';
import 'package:comics_studio/services/page_doctor.dart';
import 'package:flutter_test/flutter_test.dart';

/// A speech balloon (ellipse) with English text in the middle.
TextRegion balloon(Rect bubble, String english, String arabic) {
  // Tight box around the English lettering, as OCR returns it.
  final h = bubble.height * 0.18;
  final text = Rect.fromCenter(
      center: bubble.center, width: math.min(bubble.width * 0.7, english.length * h * 0.7), height: h);
  return TextRegion(
    bubbleRect: bubble,
    textRect: text,
    layoutRect: layoutFor(bubble, text, RegionType.speech, false),
    sourceText: english,
    translation: arabic,
    fillColor: 0xFFFFFFFF,
  );
}

/// True when every corner of every laid-out line lies inside the balloon
/// ellipse (the real outline of the bubble).
bool insideEllipse(TextRegion r, LetterLayout l) {
  final b = r.bubbleRect;
  final cx = b.center.dx, cy = b.center.dy, rx = b.width / 2, ry = b.height / 2;
  for (int i = 0; i < l.lines.length; i++) {
    final w = l.widths[i];
    final s = l.spans[i];
    final left = s.center.dx - w / 2, right = s.center.dx + w / 2;
    for (final p in [Offset(left, s.top), Offset(right, s.top), Offset(left, s.bottom), Offset(right, s.bottom)]) {
      final v = math.pow((p.dx - cx) / rx, 2) + math.pow((p.dy - cy) / ry, 2);
      if (v > 1.0001) return false;
    }
  }
  return true;
}

void main() {
  testWidgets('short line in a big balloon keeps a natural size and stays inside', (t) async {
    final r = balloon(const Rect.fromLTWH(0, 0, 600, 400), 'HI!', 'مرحباً!');
    final l = layoutOf(r);
    expect(l.fits, isTrue);
    expect(l.lines, hasLength(1));
    // Not blown up to fill the balloon: about the size of the English text.
    expect(l.fontSize, lessThanOrEqualTo(sourceFontPx(r) * 1.06));
    expect(insideEllipse(r, l), isTrue);
  });

  testWidgets('long dialogue wraps into balanced lines that follow the balloon shape', (t) async {
    final r = balloon(const Rect.fromLTWH(0, 0, 420, 300), 'WHERE HAVE YOU BEEN ALL THIS TIME, MY FRIEND?',
        'أين كنت طوال هذا الوقت يا صديقي؟ لقد بحثنا عنك في كل مكان');
    final l = layoutOf(r);
    expect(l.fits, isTrue);
    expect(l.lines.length, greaterThan(1));
    expect(l.fontSize, greaterThanOrEqualTo(l.minReadable));
    expect(insideEllipse(r, l), isTrue, reason: 'no line pokes out of the round balloon');
    for (int i = 0; i < l.lines.length; i++) {
      expect(l.widths[i], lessThanOrEqualTo(l.spans[i].width + 0.5));
    }
    // Every word is kept, in order.
    expect(l.lines.join(' '), 'أين كنت طوال هذا الوقت يا صديقي؟ لقد بحثنا عنك في كل مكان');
    // Lines in the middle may be wider than the top/bottom ones, never the reverse.
    final mid = l.spans[l.spans.length ~/ 2].width;
    expect(mid, greaterThanOrEqualTo(l.spans.first.width - 0.01));
  });

  testWidgets('text too long for a tiny balloon is flagged, never shrunk below readable', (t) async {
    const long = 'هذه جملة طويلة جداً لا يمكن أن تتسع أبداً داخل هذه الفقاعة الصغيرة جداً مهما حاولنا';
    final r = balloon(const Rect.fromLTWH(0, 0, 160, 90), 'NO WAY, I REFUSE!', '$long $long $long');
    final l = layoutOf(r);
    expect(l.fits, isFalse);
    expect(l.fontSize, closeTo(l.minReadable, 0.01));
    expect(letteringFits(r), isFalse);
    // The validator cannot make it fit without changing the words.
    expect(PageDoctor.fitRegion(r), isFalse);
  });

  testWidgets('manual oversized font is flagged and auto-fit repairs it', (t) async {
    final r = balloon(const Rect.fromLTWH(0, 0, 500, 320), 'LET\'S GO HOME NOW', 'هيا نعود إلى البيت الآن')
      ..style.autoFit = false
      ..style.fontSize = 140;
    expect(letteringFits(r), isFalse);
    expect(PageDoctor.fitRegion(r), isTrue);
    final l = layoutOf(r);
    expect(l.fits, isTrue);
    expect(insideEllipse(r, l), isTrue);
  });

  testWidgets('captions use their full rectangle', (t) async {
    final r = TextRegion(
      bubbleRect: const Rect.fromLTWH(0, 0, 500, 160),
      textRect: const Rect.fromLTWH(10, 50, 480, 60),
      layoutRect: const Rect.fromLTWH(10, 10, 480, 140),
      type: RegionType.caption,
      sourceText: 'MEANWHILE, IN THE CITY...',
      translation: 'في هذه الأثناء، في المدينة...',
      fillColor: 0xFFFFF4C2,
    );
    final l = layoutOf(r);
    expect(l.fits, isTrue);
    expect(l.block.left, greaterThanOrEqualTo(10));
    expect(l.block.right, lessThanOrEqualTo(490));
  });

  testWidgets('painting uses the laid-out lines', (t) async {
    final r = balloon(const Rect.fromLTWH(0, 0, 420, 300), 'HELLO', 'مرحباً يا صديقي');
    final rec = PictureRecorder();
    paintLettering(Canvas(rec), r);
    rec.endRecording().dispose();
    expect(effectiveFontSize(r), layoutOf(r).fontSize);
  });
}
