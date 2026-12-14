/// Offline checks of Arabic translations: catches untranslated English,
/// leftover placeholder tokens, pre-shaped (presentation-form) characters
/// that break letter joining, wrong punctuation and lines that are far too
/// long for their balloon. Used by the on-device translator, the quality
/// check and the page inspector.
library;

/// Arabic presentation forms (U+FB50–U+FEFC) → normal letters.
/// Text copied from PDFs or old software often contains these "pre-shaped"
/// glyphs; they do not join correctly and break auto-fitting.
const _presentationForms = <(int, int, String)>[
  (0xFB50, 0xFB51, '\u0671'),
  (0xFB52, 0xFB55, '\u067B'),
  (0xFB56, 0xFB59, '\u067E'),
  (0xFB5A, 0xFB5D, '\u0680'),
  (0xFB5E, 0xFB61, '\u067A'),
  (0xFB62, 0xFB65, '\u067F'),
  (0xFB66, 0xFB69, '\u0679'),
  (0xFB6A, 0xFB6D, '\u06A4'),
  (0xFB6E, 0xFB71, '\u06A6'),
  (0xFB72, 0xFB75, '\u0684'),
  (0xFB76, 0xFB79, '\u0683'),
  (0xFB7A, 0xFB7D, '\u0686'),
  (0xFB7E, 0xFB81, '\u0687'),
  (0xFB82, 0xFB83, '\u068D'),
  (0xFB84, 0xFB85, '\u068C'),
  (0xFB86, 0xFB87, '\u068E'),
  (0xFB88, 0xFB89, '\u0688'),
  (0xFB8A, 0xFB8B, '\u0698'),
  (0xFB8C, 0xFB8D, '\u0691'),
  (0xFB8E, 0xFB91, '\u06A9'),
  (0xFB92, 0xFB95, '\u06AF'),
  (0xFB96, 0xFB99, '\u06B3'),
  (0xFB9A, 0xFB9D, '\u06B1'),
  (0xFB9E, 0xFB9F, '\u06BA'),
  (0xFBA0, 0xFBA3, '\u06BB'),
  (0xFBA4, 0xFBA5, '\u06C0'),
  (0xFBA6, 0xFBA9, '\u06C1'),
  (0xFBAA, 0xFBAD, '\u06BE'),
  (0xFBAE, 0xFBAF, '\u06D2'),
  (0xFBB0, 0xFBB1, '\u06D3'),
  (0xFBD3, 0xFBD6, '\u06AD'),
  (0xFBD7, 0xFBD8, '\u06C7'),
  (0xFBD9, 0xFBDA, '\u06C6'),
  (0xFBDB, 0xFBDC, '\u06C8'),
  (0xFBDD, 0xFBDD, '\u06C7\u0674'),
  (0xFBDE, 0xFBDF, '\u06CB'),
  (0xFBE0, 0xFBE1, '\u06C5'),
  (0xFBE2, 0xFBE3, '\u06C9'),
  (0xFBE4, 0xFBE7, '\u06D0'),
  (0xFBE8, 0xFBE9, '\u0649'),
  (0xFBEA, 0xFBEB, '\u0626\u0627'),
  (0xFBEC, 0xFBED, '\u0626\u06D5'),
  (0xFBEE, 0xFBEF, '\u0626\u0648'),
  (0xFBF0, 0xFBF1, '\u0626\u06C7'),
  (0xFBF2, 0xFBF3, '\u0626\u06C6'),
  (0xFBF4, 0xFBF5, '\u0626\u06C8'),
  (0xFBF6, 0xFBF8, '\u0626\u06D0'),
  (0xFBF9, 0xFBFB, '\u0626\u0649'),
  (0xFBFC, 0xFBFF, '\u06CC'),
  (0xFE70, 0xFE70, '\u0020\u064B'),
  (0xFE71, 0xFE71, '\u0640\u064B'),
  (0xFE72, 0xFE72, '\u0020\u064C'),
  (0xFE74, 0xFE74, '\u0020\u064D'),
  (0xFE76, 0xFE76, '\u0020\u064E'),
  (0xFE77, 0xFE77, '\u0640\u064E'),
  (0xFE78, 0xFE78, '\u0020\u064F'),
  (0xFE79, 0xFE79, '\u0640\u064F'),
  (0xFE7A, 0xFE7A, '\u0020\u0650'),
  (0xFE7B, 0xFE7B, '\u0640\u0650'),
  (0xFE7C, 0xFE7C, '\u0020\u0651'),
  (0xFE7D, 0xFE7D, '\u0640\u0651'),
  (0xFE7E, 0xFE7E, '\u0020\u0652'),
  (0xFE7F, 0xFE7F, '\u0640\u0652'),
  (0xFE80, 0xFE80, '\u0621'),
  (0xFE81, 0xFE82, '\u0622'),
  (0xFE83, 0xFE84, '\u0623'),
  (0xFE85, 0xFE86, '\u0624'),
  (0xFE87, 0xFE88, '\u0625'),
  (0xFE89, 0xFE8C, '\u0626'),
  (0xFE8D, 0xFE8E, '\u0627'),
  (0xFE8F, 0xFE92, '\u0628'),
  (0xFE93, 0xFE94, '\u0629'),
  (0xFE95, 0xFE98, '\u062A'),
  (0xFE99, 0xFE9C, '\u062B'),
  (0xFE9D, 0xFEA0, '\u062C'),
  (0xFEA1, 0xFEA4, '\u062D'),
  (0xFEA5, 0xFEA8, '\u062E'),
  (0xFEA9, 0xFEAA, '\u062F'),
  (0xFEAB, 0xFEAC, '\u0630'),
  (0xFEAD, 0xFEAE, '\u0631'),
  (0xFEAF, 0xFEB0, '\u0632'),
  (0xFEB1, 0xFEB4, '\u0633'),
  (0xFEB5, 0xFEB8, '\u0634'),
  (0xFEB9, 0xFEBC, '\u0635'),
  (0xFEBD, 0xFEC0, '\u0636'),
  (0xFEC1, 0xFEC4, '\u0637'),
  (0xFEC5, 0xFEC8, '\u0638'),
  (0xFEC9, 0xFECC, '\u0639'),
  (0xFECD, 0xFED0, '\u063A'),
  (0xFED1, 0xFED4, '\u0641'),
  (0xFED5, 0xFED8, '\u0642'),
  (0xFED9, 0xFEDC, '\u0643'),
  (0xFEDD, 0xFEE0, '\u0644'),
  (0xFEE1, 0xFEE4, '\u0645'),
  (0xFEE5, 0xFEE8, '\u0646'),
  (0xFEE9, 0xFEEC, '\u0647'),
  (0xFEED, 0xFEEE, '\u0648'),
  (0xFEEF, 0xFEF0, '\u0649'),
  (0xFEF1, 0xFEF4, '\u064A'),
  (0xFEF5, 0xFEF6, '\u0644\u0622'),
  (0xFEF7, 0xFEF8, '\u0644\u0623'),
  (0xFEF9, 0xFEFA, '\u0644\u0625'),
  (0xFEFB, 0xFEFC, '\u0644\u0627')
];

bool hasPresentationForms(String s) {
  for (final r in s.runes) {
    if ((r >= 0xFB50 && r <= 0xFDFF) || (r >= 0xFE70 && r <= 0xFEFF)) return true;
  }
  return false;
}

/// Converts presentation forms back to normal Arabic letters so the text
/// engine can shape them properly.
String normalizeArabic(String s) {
  if (!hasPresentationForms(s)) return s;
  final sb = StringBuffer();
  for (final r in s.runes) {
    String? rep;
    if (r >= 0xFB50 && r <= 0xFEFF) {
      for (final (a, b, t) in _presentationForms) {
        if (r >= a && r <= b) {
          rep = t;
          break;
        }
      }
      // Zero-width no-break space / unknown forms are dropped.
      if (rep == null && r == 0xFEFF) rep = '';
    }
    sb.write(rep ?? String.fromCharCode(r));
  }
  return sb.toString();
}

final _arabicLetter = RegExp(r'[ء-يٱ-ۓ]');
final _latinWord = RegExp(r'[A-Za-z]{3,}');

enum QaProblem {
  empty,
  noArabic,
  untranslatedEnglish,
  placeholderLeft,
  presentationForms,
  latinPunctuation,
  tooLong,
  sameAsSource,
  repeated,
}

class QaResult {
  final List<QaProblem> problems;
  final int score; // 0..10
  const QaResult(this.problems, this.score);
  bool get ok => problems.isEmpty;
}

/// Heuristic quality score of one translated line.
/// [maxChars] is the approximate capacity of the balloon (0 = unknown).
/// [allowedLatin] are words that may stay in Latin script (names in the
/// glossary the user chose to keep).
QaResult checkTranslation(String source, String arabic,
    {int maxChars = 0, Set<String> allowedLatin = const {}}) {
  final t = arabic.trim();
  final problems = <QaProblem>[];
  if (t.isEmpty) return const QaResult([QaProblem.empty], 0);
  if (!_arabicLetter.hasMatch(t)) problems.add(QaProblem.noArabic);
  if (t.contains(RegExp(r'ZQX\d+Q', caseSensitive: false))) problems.add(QaProblem.placeholderLeft);
  final latin = _latinWord
      .allMatches(t)
      .map((m) => m.group(0)!)
      .where((w) => !allowedLatin.contains(w.toLowerCase()) && !RegExp(r'^(OK|TV|DNA|CEO|FBI|CIA|NASA)$').hasMatch(w))
      .toList();
  if (latin.isNotEmpty && !problems.contains(QaProblem.noArabic)) {
    problems.add(QaProblem.untranslatedEnglish);
  }
  if (hasPresentationForms(t)) problems.add(QaProblem.presentationForms);
  if (_arabicLetter.hasMatch(t) && (t.contains('?') || RegExp(r',(?!\d)').hasMatch(t))) {
    problems.add(QaProblem.latinPunctuation);
  }
  if (maxChars > 0 && t.length > maxChars * 1.6 && t.length > 12) problems.add(QaProblem.tooLong);
  final s = source.trim().toLowerCase();
  if (s.isNotEmpty && s == t.toLowerCase()) problems.add(QaProblem.sameAsSource);
  final words = t.split(RegExp(r'\s+')).where((w) => w.length > 1).toList();
  for (int i = 2; i < words.length; i++) {
    if (words[i] == words[i - 1] && words[i] == words[i - 2]) {
      problems.add(QaProblem.repeated);
      break;
    }
  }
  int score = 10;
  for (final p in problems) {
    score -= switch (p) {
      QaProblem.empty || QaProblem.noArabic || QaProblem.sameAsSource => 10,
      QaProblem.placeholderLeft || QaProblem.presentationForms => 5,
      QaProblem.untranslatedEnglish || QaProblem.repeated => 4,
      QaProblem.tooLong => 3,
      QaProblem.latinPunctuation => 1,
    };
  }
  return QaResult(problems, score.clamp(0, 10));
}

/// Fixes problems that need no AI: presentation forms and Latin punctuation.
String autoCorrectArabic(String arabic, {bool arabicPunctuation = true}) {
  var t = normalizeArabic(arabic).trim();
  if (arabicPunctuation && _arabicLetter.hasMatch(t)) {
    t = t
        .replaceAll('?', '؟')
        .replaceAll(';', '؛')
        .replaceAllMapped(RegExp(r',(?!\d)'), (_) => '،');
  }
  return t.replaceAll(RegExp(r'[ \t]{2,}'), ' ');
}

/// Rough number of characters that fit in a balloon area of [w]×[h] image
/// pixels when the lettering is about [fontPx] pixels tall.
int balloonCapacity(double w, double h, double fontPx) {
  if (w <= 0 || h <= 0 || fontPx <= 0) return 0;
  final lines = (h / (fontPx * 1.35)).floor().clamp(1, 40);
  final perLine = (w / (fontPx * 0.52)).floor().clamp(1, 200);
  return lines * perLine;
}

String qaProblemLabel(QaProblem p, bool arabic) {
  if (arabic) {
    return switch (p) {
      QaProblem.empty => 'لا توجد ترجمة',
      QaProblem.noArabic => 'الترجمة لا تحتوي نصاً عربياً',
      QaProblem.untranslatedEnglish => 'بقيت كلمات إنجليزية بلا ترجمة',
      QaProblem.placeholderLeft => 'بقي رمز داخلي في النص',
      QaProblem.presentationForms => 'حروف عربية مشكّلة مسبقاً قد لا تتصل بشكل صحيح',
      QaProblem.latinPunctuation => 'علامات ترقيم لاتينية (? ,)',
      QaProblem.tooLong => 'الجملة أطول من مساحة الفقاعة',
      QaProblem.sameAsSource => 'النص لم يُترجم',
      QaProblem.repeated => 'تكرار غير طبيعي للكلمات',
    };
  }
  return switch (p) {
    QaProblem.empty => 'No translation',
    QaProblem.noArabic => 'Translation contains no Arabic',
    QaProblem.untranslatedEnglish => 'English words left untranslated',
    QaProblem.placeholderLeft => 'Internal placeholder left in the text',
    QaProblem.presentationForms => 'Pre-shaped Arabic characters may not join correctly',
    QaProblem.latinPunctuation => 'Latin punctuation (? ,) in Arabic text',
    QaProblem.tooLong => 'Line is too long for its balloon',
    QaProblem.sameAsSource => 'Text was not translated',
    QaProblem.repeated => 'Unnatural word repetition',
  };
}
