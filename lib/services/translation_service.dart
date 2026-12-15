import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';
import 'package:path_provider/path_provider.dart';

import '../ai/llm_client.dart';
import '../ai/project_memory.dart';
import '../ai/translation_qa.dart';
import 'settings.dart';

export '../ai/llm_client.dart' show AiException;

// ---------------------------------------------------------------------------
// Glossary + translation memory

class GlossaryEntry {
  String source;
  String target;
  String note;
  GlossaryEntry(this.source, this.target, [this.note = '']);
  Map<String, dynamic> toJson() => {'s': source, 't': target, 'n': note};
  factory GlossaryEntry.fromJson(Map<String, dynamic> j) => GlossaryEntry(
      j['s'] as String? ?? '', j['t'] as String? ?? '', j['n'] as String? ?? '');
}

/// Keeps character names / terms consistent and remembers approved
/// translations so recurring lines are reused.
class TranslationMemory extends ChangeNotifier {
  TranslationMemory._(this._file);
  final File _file;
  final List<GlossaryEntry> glossary = [];
  final Map<String, String> memory = {};

  @visibleForTesting
  factory TranslationMemory.at(File file) => TranslationMemory._(file);

  static Future<TranslationMemory> load() async {
    final dir = await getApplicationSupportDirectory();
    final tm = TranslationMemory._(File('${dir.path}/translation_memory.json'));
    try {
      if (await tm._file.exists()) {
        final j = jsonDecode(await tm._file.readAsString()) as Map<String, dynamic>;
        for (final e in (j['glossary'] as List? ?? [])) {
          tm.glossary
              .add(GlossaryEntry.fromJson((e as Map).cast<String, dynamic>()));
        }
        (j['memory'] as Map? ?? {}).forEach((k, v) {
          tm.memory[k.toString()] = v.toString();
        });
      }
    } catch (_) {}
    return tm;
  }

  Timer? _saveTimer;
  void _save() {
    notifyListeners();
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(milliseconds: 500), () async {
      try {
        await _file.parent.create(recursive: true);
        await _file.writeAsString(jsonEncode({
          'glossary': glossary.map((g) => g.toJson()).toList(),
          'memory': memory,
        }));
      } catch (_) {}
    });
  }

  static String key(String source) => source
      .toLowerCase()
      .replaceAll(RegExp(r'[^a-z0-9 ]'), ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  String? lookup(String source) {
    final k = key(source);
    if (k.isEmpty) return null;
    return memory[k];
  }

  void remember(String source, String target) {
    final k = key(source);
    if (k.isEmpty || target.trim().isEmpty) return;
    if (memory[k] == target.trim()) return;
    memory[k] = target.trim();
    // Keep the memory bounded.
    if (memory.length > 20000) memory.remove(memory.keys.first);
    _save();
  }

  void forget(String key) {
    memory.remove(key);
    _save();
  }

  void clearMemory() {
    memory.clear();
    _save();
  }

  void upsertTerm(GlossaryEntry e, {GlossaryEntry? replacing}) {
    if (replacing != null) glossary.remove(replacing);
    glossary.removeWhere(
        (g) => g.source.toLowerCase() == e.source.trim().toLowerCase());
    e.source = e.source.trim();
    e.target = e.target.trim();
    if (e.source.isEmpty || e.target.isEmpty) return;
    glossary.add(e);
    glossary.sort((a, b) => a.source.toLowerCase().compareTo(b.source.toLowerCase()));
    _save();
  }

  void removeTerm(GlossaryEntry e) {
    glossary.remove(e);
    _save();
  }

  /// Terms that occur in [text] (whole-word, case-insensitive).
  List<GlossaryEntry> termsIn(String text) {
    final out = <GlossaryEntry>[];
    for (final g in glossary) {
      final re = RegExp('\\b${RegExp.escape(g.source)}\\b', caseSensitive: false);
      if (re.hasMatch(text)) out.add(g);
    }
    return out;
  }
}

// ---------------------------------------------------------------------------
// Text helpers

/// Comic lettering is usually ALL CAPS; machine translation works better on
/// normal sentence case.
String toSentenceCase(String s) {
  final letters = s.replaceAll(RegExp(r'[^A-Za-z]'), '');
  if (letters.isEmpty) return s;
  final upper = letters.replaceAll(RegExp(r'[^A-Z]'), '').length;
  if (upper / letters.length < 0.7) return s;
  final lower = s.toLowerCase();
  final sb = StringBuffer();
  bool capNext = true;
  for (int i = 0; i < lower.length; i++) {
    final c = lower[i];
    if (capNext && RegExp(r'[a-z]').hasMatch(c)) {
      sb.write(c.toUpperCase());
      capNext = false;
    } else {
      sb.write(c);
    }
    if ('.!?'.contains(c)) capNext = true;
  }
  return sb
      .toString()
      .replaceAllMapped(RegExp(r"\bi\b(?=['\s,.!?]|$)"), (_) => 'I');
}

String postProcessArabic(String s, AppSettings st) {
  var out = s.trim();
  if (st.arabicPunctuation) {
    out = out
        .replaceAll('?', '؟')
        .replaceAll(';', '؛')
        .replaceAllMapped(RegExp(r',(?!\d)'), (_) => '،');
  }
  if (st.arabicIndicDigits) {
    const w = '0123456789';
    const a = '٠١٢٣٤٥٦٧٨٩';
    final sb = StringBuffer();
    for (final ch in out.split('')) {
      final i = w.indexOf(ch);
      sb.write(i >= 0 ? a[i] : ch);
    }
    out = sb.toString();
  }
  return out;
}

// Providers

class TranslationItem {
  final String id;
  final String text;
  final String kind; // speech, caption, sfx, other

  /// Approximate number of characters that fit in the balloon (0 = unknown).
  final int maxChars;

  /// Where the balloon is on the page ("top left", "middle right"…), which
  /// helps the AI tell speakers apart.
  final String position;

  /// Existing draft (used when reviewing).
  final String draft;

  const TranslationItem(this.id, this.text, this.kind,
      {this.maxChars = 0, this.position = '', this.draft = ''});

  Map<String, dynamic> toPrompt({bool withDraft = false}) => {
        'id': id,
        'kind': kind,
        if (position.isNotEmpty) 'position': position,
        if (maxChars > 0) 'max_chars': maxChars,
        'english': text,
        if (withDraft) 'draft': draft,
      };
}

class TranslationOutput {
  final String translation;
  final List<String> alternatives;
  final String speaker;

  /// Quality score 0–10 from the review pass (null = not reviewed).
  final int? score;

  /// Problems found by the review (already fixed in [translation]).
  final List<String> notes;

  /// The vision model judged this text to be part of the artwork (a sign,
  /// logo or background writing) rather than dialogue.
  final bool artwork;

  const TranslationOutput(this.translation, this.alternatives,
      {this.speaker = '', this.score, this.notes = const [], this.artwork = false});
}

/// A line of earlier dialogue, given to the translator as context.
class ContextLine {
  final String source;
  final String arabic;
  final String speaker;
  const ContextLine(this.source, this.arabic, [this.speaker = '']);
}

class TranslationContext {
  final List<GlossaryEntry> glossary;
  final List<String> previousLines;
  final AppSettings settings;

  /// Persistent memory of the project (characters, terms, story, lines).
  final ProjectMemory? memory;

  /// Dialogue of the previous pages with the Arabic chosen for it.
  final List<ContextLine> history;

  /// Reduced JPEG of the page for vision-capable AI models (optional).
  final Uint8List? pageImage;

  const TranslationContext(this.glossary, this.previousLines, this.settings,
      {this.memory, this.history = const [], this.pageImage});

  bool get notesInArabic => settings.localeCode != 'en';
}

/// Kept for compatibility: all translation errors are [AiException]s.
class TranslationException extends AiException {
  TranslationException(super.message);
}

abstract class TranslationProvider {
  String get name;
  bool get requiresInternet;

  /// Translates [items] (one page, in reading order).
  Future<Map<String, TranslationOutput>> translate(
      List<TranslationItem> items, TranslationContext ctx);

  /// Reviews existing translations (items carry their [TranslationItem.draft])
  /// and returns scored, corrected versions.
  Future<Map<String, TranslationOutput>> review(
      List<TranslationItem> items, TranslationContext ctx) async {
    final allowed = _allowedLatin(ctx);
    return {
      for (final it in items)
        it.id: () {
          final fixed = autoCorrectArabic(it.draft,
              arabicPunctuation: ctx.settings.arabicPunctuation);
          final qa = checkTranslation(it.text, fixed, maxChars: it.maxChars, allowedLatin: allowed);
          return TranslationOutput(fixed, const [],
              score: qa.score,
              notes: qa.problems.map((p) => qaProblemLabel(p, ctx.notesInArabic)).toList());
        }(),
    };
  }

  Future<void> dispose() async {}
}

Set<String> _allowedLatin(TranslationContext ctx) => {
      for (final g in ctx.glossary)
        if (RegExp(r'[A-Za-z]').hasMatch(g.target)) ...g.target.toLowerCase().split(RegExp(r'\s+')),
      for (final t in ctx.memory?.terms ?? const <TermEntry>[])
        if (RegExp(r'[A-Za-z]').hasMatch(t.arabic)) ...t.arabic.toLowerCase().split(RegExp(r'\s+')),
    };

/// Google ML Kit on-device translation. Needs internet once to download the
/// English→Arabic model (~30 MB); afterwards it works fully offline. Every
/// line is checked with the offline quality rules afterwards.
class MlKitTranslationProvider extends TranslationProvider {
  OnDeviceTranslator? _translator;

  @override
  String get name => 'ML Kit (on-device)';
  @override
  bool get requiresInternet => false;

  static final _manager = OnDeviceTranslatorModelManager();

  static Future<bool> isModelReady() async {
    final en = await _manager.isModelDownloaded(TranslateLanguage.english.bcpCode);
    final ar = await _manager.isModelDownloaded(TranslateLanguage.arabic.bcpCode);
    return en && ar;
  }

  /// Downloads the English and Arabic models. A slow or dropped connection
  /// must not freeze the app, so each step is bounded; ML Kit keeps any
  /// partial download and the next attempt continues from there.
  static Future<bool> downloadModel(
      {Duration timeout = const Duration(minutes: 4)}) async {
    try {
      final en = await _manager
          .downloadModel(TranslateLanguage.english.bcpCode, isWifiRequired: false)
          .timeout(timeout);
      final ar = await _manager
          .downloadModel(TranslateLanguage.arabic.bcpCode, isWifiRequired: false)
          .timeout(timeout);
      return en && ar;
    } on TimeoutException {
      throw TranslationException(
          'Downloading the Arabic translation model is taking too long. Check the internet connection and try again.');
    }
  }

  static Future<bool> deleteModel() =>
      _manager.deleteModel(TranslateLanguage.arabic.bcpCode);

  @override
  Future<Map<String, TranslationOutput>> translate(
      List<TranslationItem> items, TranslationContext ctx) async {
    if (!await isModelReady()) {
      final ok = await downloadModel();
      if (!ok) {
        throw TranslationException(
            'The Arabic translation model is not downloaded. Connect to the internet once and download it from Settings.');
      }
    }
    _translator ??= OnDeviceTranslator(
        sourceLanguage: TranslateLanguage.english,
        targetLanguage: TranslateLanguage.arabic);
    // Glossary + project terms + character names are protected with tokens
    // that the model copies unchanged, then replaced by the chosen Arabic.
    final protect = <(String, String)>[
      for (final g in ctx.glossary) (g.source, g.target),
      for (final t in ctx.memory?.terms ?? const <TermEntry>[]) (t.source, t.arabic),
      for (final c in ctx.memory?.characters ?? const <CharacterEntry>[])
        if (c.arabic.isNotEmpty) (c.name, c.arabic),
    ]..sort((a, b) => b.$1.length.compareTo(a.$1.length));
    final allowed = _allowedLatin(ctx);
    final out = <String, TranslationOutput>{};
    for (final it in items) {
      var text = it.text;
      final restore = <String, String>{};
      int n = 0;
      for (final (src, target) in protect) {
        if (src.trim().isEmpty) continue;
        final re = RegExp('\\b${RegExp.escape(src)}\\b', caseSensitive: false);
        if (re.hasMatch(text)) {
          final token = 'ZQX${n++}Q';
          text = text.replaceAll(re, token);
          restore[token] = target;
        }
      }
      String tr;
      try {
        tr = await _translator!
            .translateText(text)
            .timeout(const Duration(seconds: 60));
      } on TimeoutException {
        throw TranslationException('On-device translation did not respond. Please try again.');
      }
      restore.forEach((token, target) {
        tr = tr.replaceAll(RegExp(token, caseSensitive: false), target);
      });
      tr = autoCorrectArabic(tr, arabicPunctuation: ctx.settings.arabicPunctuation);
      final qa = checkTranslation(it.text, tr, maxChars: it.maxChars, allowedLatin: allowed);
      out[it.id] = TranslationOutput(tr, const [],
          score: qa.score,
          notes: qa.problems.map((p) => qaProblemLabel(p, ctx.notesInArabic)).toList());
    }
    return out;
  }

  @override
  Future<void> dispose() async {
    await _translator?.close();
    _translator = null;
  }
}

// ---------------------------------------------------------------------------
// AI translator: scene analysis → translation → self-review.

String registerInstruction(AppSettings s) {
  switch (s.register) {
    case ArabicRegister.natural:
      return 'REGISTER — Natural Arabic: the easy, modern Arabic used by professional Arabic comic, manga and anime localisation teams. '
          'Simplified Modern Standard Arabic (فصحى مبسطة) with the rhythm of real speech: short sentences, everyday words, direct phrasing. '
          'Never bookish or archaic (avoid fillers like «إنني», «لسوف», «حيث أن», «قام بـ», «يا هذا»).';
    case ArabicRegister.casual:
      final d = switch (s.casualDialect) {
        ArabicDialect.egyptian => 'Egyptian (العامية المصرية)',
        ArabicDialect.gulf => 'Gulf (اللهجة الخليجية)',
        _ => 'Levantine / Palestinian (اللهجة الشامية الفلسطينية)',
      };
      return 'REGISTER — Casual Arabic: everyday spoken $d Arabic, exactly as people really talk to each other. '
          'Use colloquial vocabulary, grammar and exclamations; spell colloquial words the common readable way people write them online.';
    case ArabicRegister.standard:
      return 'REGISTER — Standard Arabic: correct Modern Standard Arabic (فصحى) with proper grammar, but it is still dialogue: '
          'clear, vivid and expressive, never stiff, ceremonial or archaic.';
  }
}

const _rules = '''
HOW TO TRANSLATE
1. Read the whole page and the story so far first. Work out who is speaking to whom, their relationship, mood and intention, and what just happened. Translate meaning, intention and emotion — never word by word.
2. Keep every character's voice consistent with the character notes (a rough fighter, a shy kid, a cold villain, a sarcastic friend…).
3. Jokes, sarcasm, puns, idioms, slang and cultural references must keep their effect in Arabic: use an Arabic equivalent; if a pun cannot survive, write a different joke that works at the same moment. Never explain a joke and never add translator notes.
4. Balloons are small: keep lines short and punchy. Respect "max_chars" when given (it is the balloon capacity). Never merge or split items; one item = one balloon. When a sentence continues in the next balloon, keep the continuation natural ("..." is fine).
5. Arabic needs gender: infer the gender of speaker and listener from names, notes and context, and keep agreement consistent across the scene.
6. Names: use the Arabic spelling from the character list. New names are transliterated (not translated) unless they are meaningful nicknames. Glossary and term spellings must be used exactly.
7. kind "sfx" = sound effect: a short expressive Arabic onomatopoeia (e.g. بوم! طاخ! ززز). kind "caption" = narration box.
8. Keep emphasis (!, ..., ?!) and use Arabic punctuation (؟ ، ؛). No quotation marks, no Latin letters, no English left in the Arabic.
9. The English comes from OCR of ALL-CAPS lettering: it may contain recognition errors (l/I, missing letters, broken words). Infer the intended words from context.''';

String _memoryBlock(TranslationContext ctx) {
  final b = StringBuffer();
  final m = ctx.memory;
  if (m != null && m.characters.isNotEmpty) {
    b.writeln('CHARACTERS (English name → Arabic name — personality / relationships):');
    for (final c in m.characters.take(60)) {
      b.writeln('- ${c.name} → ${c.arabic.isEmpty ? '?' : c.arabic}${c.notes.isNotEmpty ? ' — ${c.notes}' : ''}');
    }
  }
  final terms = <String, String>{
    for (final t in m?.terms ?? const <TermEntry>[]) t.source: t.arabic,
    for (final g in ctx.glossary) g.source: g.target,
  };
  if (terms.isNotEmpty) {
    b.writeln('TERMS (must be used exactly):');
    terms.forEach((k, v) => b.writeln('- $k → $v'));
  }
  if (m != null && m.corrections.isNotEmpty) {
    b.writeln("EDITOR'S CORRECTIONS (the human editor changed earlier machine lines like this — follow the same preferences):");
    for (final c in m.corrections.reversed.take(12)) {
      b.writeln('- ${c.source} :: ${c.machine}  →  ${c.corrected}');
    }
  }
  if (m != null && m.story.trim().isNotEmpty) {
    b.writeln('STORY SO FAR:');
    b.writeln(m.story.trim());
  }
  return b.toString();
}

String _historyBlock(TranslationContext ctx) {
  if (ctx.history.isEmpty && ctx.previousLines.isEmpty) return '';
  final b = StringBuffer('PREVIOUS DIALOGUE (context only, already translated — keep consistent with it):\n');
  if (ctx.history.isNotEmpty) {
    for (final l in ctx.history) {
      final who = l.speaker.isNotEmpty ? '${l.speaker}: ' : '';
      b.writeln('- $who${l.source}${l.arabic.isNotEmpty ? '  ⇒  ${l.arabic}' : ''}');
    }
  } else {
    for (final l in ctx.previousLines) {
      b.writeln('- $l');
    }
  }
  return b.toString();
}

class AiTranslationProvider extends TranslationProvider {
  final LlmClient client;
  AiTranslationProvider(this.client);

  static const _chunk = 24;

  @override
  String get name => 'AI (${client.label})';
  @override
  bool get requiresInternet => true;

  String _translatorSystem(TranslationContext ctx) {
    final s = ctx.settings;
    final b = StringBuffer()
      ..writeln('You are the lead translator of a professional comic and manga localisation studio, translating English comics into Arabic for Arabic readers.')
      ..writeln(registerInstruction(s))
      ..writeln(_rules);
    if (s.translatorNotes.trim().isNotEmpty) {
      b.writeln('EXTRA INSTRUCTIONS FROM THE USER: ${s.translatorNotes.trim()}');
    }
    b.write(_memoryBlock(ctx));
    if (ctx.pageImage != null) {
      b.writeln('PAGE IMAGE: the comic page is attached. Look at it to see who says each balloon (balloon tails, faces), their expressions and gender, the setting and important objects. Use positions to match items to balloons. Set "artwork": true for an item whose text is part of the drawing (a sign, logo, label, background writing) and should stay untranslated; otherwise omit it.');
    }
    final deep = s.deepContext;
    b.writeln('OUTPUT: reply with one JSON object only, no prose:');
    b.writeln('{');
    if (deep) {
      b.writeln('  "scene": "<one or two English sentences: what happens on this page, who talks to whom, mood>",');
      b.writeln('  "characters": [{"name": "<English name>", "arabic": "<Arabic name>", "notes": "<short: personality, way of speaking, gender, relationships>"}],');
      b.writeln('  "terms": [{"source": "<recurring English term>", "arabic": "<Arabic>"}],');
    }
    b.writeln('  "items": [{"id": "<id>", ${deep ? '"speaker": "<name or role>", "tone": "<emotion/intent>", ' : ''}"translation": "<best Arabic>", "alternatives": [${s.askAlternatives ? '"<different natural option>", "<another option>"' : ''}]${ctx.pageImage != null ? ', "artwork": false' : ''}}]');
    b.writeln('Also give, as the LAST alternative, a noticeably shorter version for small balloons when the best translation is long.');
    b.writeln('}');
    if (deep) {
      b.writeln('List in "characters" only people who appear or are named on this page (new ones, or new facts about known ones). "terms" only for names of places, groups, items, techniques or catch-phrases that will recur.');
    }
    b.writeln('Return every id exactly once.');
    return b.toString();
  }

  String _reviewerSystem(TranslationContext ctx) {
    final b = StringBuffer()
      ..writeln('You are the chief Arabic editor of a professional comic localisation studio. You review draft Arabic translations of English comic dialogue and fix them before publication.')
      ..writeln(registerInstruction(ctx.settings))
      ..writeln('CHECK EVERY LINE FOR:')
      ..writeln('- Accuracy: meaning, who does what to whom, negation, questions vs statements, numbers. Nothing important missing or invented.')
      ..writeln('- Naturalness: would a native Arabic reader say it this way? Remove literal calques and stiff, bookish wording.')
      ..writeln('- Tone, emotion and character voice; jokes, sarcasm and slang must still land.')
      ..writeln('- Clarity: easy to understand at first read.')
      ..writeln('- Consistency with the character names, terms and previous dialogue below; gender agreement.')
      ..writeln('- Fit: respect max_chars (balloon capacity) — shorten without losing meaning.')
      ..writeln('- Arabic spelling and punctuation (hamza, ta marbuta, ؟ ، ؛), no Latin letters, no quotation marks.')
      ..write(_memoryBlock(ctx))
      ..writeln('OUTPUT: one JSON object only:')
      ..writeln('{"items": [{"id": "<id>", "issues": ["<short problem found in the draft>"], "final": "<corrected Arabic — the draft itself if it is already excellent>", "score": <1-10 quality of the FINAL line>}]}')
      ..writeln('Write the "issues" in ${ctx.notesInArabic ? 'Arabic' : 'English'}, at most 2 short items per line; [] when the draft is already excellent. Return every id exactly once.');
    return b.toString();
  }

  String _userMessage(List<TranslationItem> items, TranslationContext ctx, {required bool review}) {
    final b = StringBuffer();
    final h = _historyBlock(ctx);
    if (h.isNotEmpty) b.writeln(h);
    b.writeln(review
        ? 'DRAFTS TO REVIEW (reading order):'
        : 'THIS PAGE — translate these balloons (reading order):');
    b.writeln(const JsonEncoder.withIndent(' ')
        .convert(items.map((e) => e.toPrompt(withDraft: review)).toList()));
    return b.toString();
  }

  @override
  Future<Map<String, TranslationOutput>> translate(
      List<TranslationItem> items, TranslationContext ctx) async {
    final out = <String, TranslationOutput>{};
    for (int i = 0; i < items.length; i += _chunk) {
      final part = items.sublist(i, (i + _chunk).clamp(0, items.length));
      out.addAll(await _translateChunk(part, ctx));
    }
    return out;
  }

  Future<Map<String, TranslationOutput>> _translateChunk(
      List<TranslationItem> items, TranslationContext ctx) async {
    final s = ctx.settings;
    // Pass 1: analyse the scene and translate with full context.
    var drafts = await _draft(items, ctx);
    final missing = items.where((e) => (drafts[e.id]?.translation ?? '').trim().isEmpty).toList();
    if (missing.isNotEmpty && missing.length < items.length) {
      drafts = {...drafts, ...await _draft(missing, ctx)};
    }
    if (items.every((e) => (drafts[e.id]?.translation ?? '').trim().isEmpty)) {
      throw AiException('The AI returned no translations. Try again or check the model name.');
    }
    if (!s.aiReview) {
      return {
        for (final it in items)
          if (drafts[it.id] != null && drafts[it.id]!.translation.trim().isNotEmpty)
            it.id: _finish(drafts[it.id]!, it, ctx),
      };
    }
    // Pass 2: the reviewer checks and improves every line.
    final toReview = [
      for (final it in items)
        if ((drafts[it.id]?.translation ?? '').trim().isNotEmpty)
          TranslationItem(it.id, it.text, it.kind,
              maxChars: it.maxChars, position: it.position, draft: drafts[it.id]!.translation),
    ];
    Map<String, TranslationOutput> reviewed = {};
    try {
      reviewed = await _review(toReview, ctx);
    } on AiException {
      // The drafts are still good translations; keep them rather than fail.
      reviewed = {};
    }
    final result = <String, TranslationOutput>{};
    for (final it in items) {
      final d = drafts[it.id];
      if (d == null) continue;
      final r = reviewed[it.id];
      final finalText = (r != null && _hasArabic(r.translation)) ? r.translation : d.translation;
      // The draft becomes an alternative when the reviewer rewrote it.
      final alts = <String>[
        if (r != null && finalText != d.translation) d.translation,
        ...d.alternatives,
      ].where((a) => a.trim().isNotEmpty && a != finalText).toSet().take(3).toList();
      result[it.id] = _finish(
          TranslationOutput(finalText, alts,
              speaker: d.speaker, score: r?.score, notes: r?.notes ?? const [], artwork: d.artwork),
          it,
          ctx);
    }
    return result;
  }

  TranslationOutput _finish(TranslationOutput o, TranslationItem it, TranslationContext ctx) {
    final text = autoCorrectArabic(o.translation, arabicPunctuation: ctx.settings.arabicPunctuation);
    final alts = o.alternatives
        .map((a) => autoCorrectArabic(a, arabicPunctuation: ctx.settings.arabicPunctuation))
        .toList();
    int? score = o.score;
    final notes = [...o.notes];
    // Offline rules still apply on top of the AI review.
    final qa = checkTranslation(it.text, text, maxChars: it.maxChars, allowedLatin: _allowedLatin(ctx));
    if (!qa.ok) {
      score = score == null ? qa.score : (score < qa.score ? score : qa.score);
      notes.addAll(qa.problems.map((p) => qaProblemLabel(p, ctx.notesInArabic)));
    }
    return TranslationOutput(text, alts, speaker: o.speaker, score: score, notes: notes, artwork: o.artwork);
  }

  static bool _hasArabic(String s) => RegExp(r'[ء-ي]').hasMatch(s);

  Future<Map<String, TranslationOutput>> _draft(
      List<TranslationItem> items, TranslationContext ctx) async {
    final reply = await client.complete(
      system: _translatorSystem(ctx),
      user: _userMessage(items, ctx, review: false),
      temperature: 0.55,
      maxTokens: 8000,
      image: ctx.pageImage,
    );
    final j = extractJsonObject(reply);
    final mem = ctx.memory;
    if (mem != null && ctx.settings.deepContext) {
      for (final c in (j['characters'] as List? ?? const []).whereType<Map>()) {
        mem.upsertCharacter(c['name']?.toString() ?? '', c['arabic']?.toString() ?? '',
            c['notes']?.toString() ?? '');
      }
      for (final t in (j['terms'] as List? ?? const []).whereType<Map>()) {
        mem.upsertTerm(t['source']?.toString() ?? '', t['arabic']?.toString() ?? '');
      }
      final scene = j['scene']?.toString() ?? '';
      if (scene.isNotEmpty) mem.addScene(scene);
    }
    final out = <String, TranslationOutput>{};
    for (final it in (j['items'] as List? ?? const []).whereType<Map>()) {
      final id = it['id']?.toString();
      if (id == null) continue;
      out[id] = TranslationOutput(
        it['translation']?.toString().trim() ?? '',
        (it['alternatives'] as List? ?? const [])
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .toList(),
        speaker: it['speaker']?.toString() ?? '',
        artwork: it['artwork'] == true,
      );
    }
    return out;
  }

  Future<Map<String, TranslationOutput>> _review(
      List<TranslationItem> items, TranslationContext ctx) async {
    if (items.isEmpty) return {};
    final reply = await client.complete(
      system: _reviewerSystem(ctx),
      user: _userMessage(items, ctx, review: true),
      temperature: 0.3,
      maxTokens: 8000,
    );
    final j = extractJsonObject(reply);
    final out = <String, TranslationOutput>{};
    for (final it in (j['items'] as List? ?? const []).whereType<Map>()) {
      final id = it['id']?.toString();
      if (id == null) continue;
      final rawScore = it['score'];
      final score = rawScore is num ? rawScore.round().clamp(0, 10) : int.tryParse('$rawScore');
      out[id] = TranslationOutput(
        it['final']?.toString().trim() ?? '',
        const [],
        score: score,
        notes: (it['issues'] as List? ?? const [])
            .map((e) => e.toString().trim())
            .where((e) => e.isNotEmpty)
            .take(3)
            .toList(),
      );
    }
    return out;
  }

  /// Shorter versions of the drafts that keep meaning, tone and voice but
  /// fit "max_chars" (the balloon is too small for the current wording).
  Future<Map<String, List<ShortOption>>> shorten(List<TranslationItem> items, TranslationContext ctx) async {
    final sys = StringBuffer()
      ..writeln('You are the chief Arabic editor of a comic localisation studio. These Arabic lines do not fit their speech balloons.')
      ..writeln('For each item give up to 2 shorter Arabic versions of the "draft", each at most "max_chars" characters: first the closest to the full meaning, then a more compact one.')
      ..writeln('Keep the meaning of the English, the emotion, the intention and the character voice and register. Prefer shorter synonyms and natural ellipsis; never add English or quotation marks.')
      ..writeln('Be honest about each version: "keeps_meaning" is true only if nothing important of the English is lost; otherwise false and say in "lost" (Arabic, a few words) what is missing.')
      ..writeln(registerInstruction(ctx.settings))
      ..write(_memoryBlock(ctx))
      ..writeln('OUTPUT: one JSON object only: {"items": [{"id": "<id>", "options": [{"text": "<shorter Arabic>", "keeps_meaning": true, "lost": ""}]}]}');
    final reply = await client.complete(
        system: sys.toString(), user: _userMessage(items, ctx, review: true), temperature: 0.4, maxTokens: 4000);
    final j = extractJsonObject(reply);
    final out = <String, List<ShortOption>>{};
    for (final it in (j['items'] as List? ?? const []).whereType<Map>()) {
      final id = it['id']?.toString();
      if (id == null) continue;
      final opts = <ShortOption>[];
      final raw = it['options'] is List ? it['options'] as List : [if (it['short'] != null) {'text': it['short'], 'keeps_meaning': true}];
      for (final o in raw.whereType<Map>()) {
        final t = '${o['text'] ?? ''}'.trim();
        if (!_hasArabic(t)) continue;
        opts.add(ShortOption(autoCorrectArabic(t, arabicPunctuation: ctx.settings.arabicPunctuation),
            keepsMeaning: o['keeps_meaning'] != false, lost: '${o['lost'] ?? ''}'.trim()));
      }
      if (opts.isNotEmpty) out[id] = opts;
    }
    return out;
  }

  @override
  Future<Map<String, TranslationOutput>> review(
      List<TranslationItem> items, TranslationContext ctx) async {
    final out = <String, TranslationOutput>{};
    for (int i = 0; i < items.length; i += _chunk) {
      final part = items.sublist(i, (i + _chunk).clamp(0, items.length));
      final r = await _review(part, ctx);
      for (final it in part) {
        final o = r[it.id];
        final text = o != null && _hasArabic(o.translation) ? o.translation : it.draft;
        out[it.id] = _finish(
            TranslationOutput(text, [if (text != it.draft) it.draft],
                score: o?.score, notes: o?.notes ?? const []),
            it,
            ctx);
      }
    }
    return out;
  }

  @override
  Future<void> dispose() async => client.close();
}

/// A shorter version of a translation proposed by the AI editor.
class ShortOption {
  final String text;

  /// The editor says nothing important of the original is lost.
  final bool keepsMeaning;

  /// What is missing when [keepsMeaning] is false.
  final String lost;
  const ShortOption(this.text, {this.keepsMeaning = true, this.lost = ''});
}

/// Robustly extracts {"items":[...]} from a model reply (may be fenced).
Map<String, TranslationOutput> parseLlmJson(String content) {
  final j = extractJsonObject(content);
  final items = j['items'] as List? ?? const [];
  final out = <String, TranslationOutput>{};
  for (final it in items) {
    final m = (it as Map).cast<String, dynamic>();
    final alts = (m['alternatives'] as List? ?? [])
        .map((e) => e.toString().trim())
        .where((e) => e.isNotEmpty)
        .toList();
    out[m['id'].toString()] =
        TranslationOutput(m['translation']?.toString().trim() ?? '', alts);
  }
  return out;
}

TranslationProvider buildProvider(AppSettings s) {
  if (s.translator == TranslatorKind.llm) {
    return AiTranslationProvider(LlmClient.fromSettings(s));
  }
  return MlKitTranslationProvider();
}
