import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'settings.dart';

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

// ---------------------------------------------------------------------------
// Providers

class TranslationItem {
  final String id;
  final String text;
  final String kind; // speech, caption, sfx, other
  const TranslationItem(this.id, this.text, this.kind);
}

class TranslationOutput {
  final String translation;
  final List<String> alternatives;
  const TranslationOutput(this.translation, this.alternatives);
}

class TranslationContext {
  final List<GlossaryEntry> glossary;
  final List<String> previousLines;
  final AppSettings settings;
  const TranslationContext(this.glossary, this.previousLines, this.settings);
}

class TranslationException implements Exception {
  final String message;
  TranslationException(this.message);
  @override
  String toString() => message;
}

abstract class TranslationProvider {
  String get name;
  bool get requiresInternet;
  Future<Map<String, TranslationOutput>> translate(
      List<TranslationItem> items, TranslationContext ctx);
  Future<void> dispose() async {}
}

/// Google ML Kit on-device translation. Needs internet once to download the
/// English→Arabic model (~30 MB); afterwards it works fully offline.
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
    final out = <String, TranslationOutput>{};
    for (final it in items) {
      // Protect glossary terms with placeholder tokens the model copies as-is.
      var text = it.text;
      final restore = <String, String>{};
      int n = 0;
      for (final g in ctx.glossary) {
        final re = RegExp('\\b${RegExp.escape(g.source)}\\b', caseSensitive: false);
        if (re.hasMatch(text)) {
          final token = 'ZQX${n++}Q';
          text = text.replaceAll(re, token);
          restore[token] = g.target;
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
      out[it.id] = TranslationOutput(tr, const []);
    }
    return out;
  }

  @override
  Future<void> dispose() async {
    await _translator?.close();
    _translator = null;
  }
}

/// Any OpenAI-compatible chat-completions endpoint (Gemini, OpenAI,
/// OpenRouter, Groq, Ollama, LM Studio…). Gives natural, context-aware
/// dialogue and alternative phrasings.
class LlmTranslationProvider extends TranslationProvider {
  final String baseUrl;
  final String model;
  final String apiKey;
  final http.Client _client = http.Client();

  LlmTranslationProvider(
      {required this.baseUrl, required this.model, required this.apiKey});

  @override
  String get name => 'LLM ($model)';
  @override
  bool get requiresInternet => true;

  static String dialectInstruction(ArabicDialect d) {
    switch (d) {
      case ArabicDialect.msaSimple:
        return 'Use simple, modern, conversational Modern Standard Arabic (فصحى مبسطة) as used in professional Arabic comic and anime localisation. Never stiff or old-fashioned.';
      case ArabicDialect.egyptian:
        return 'Use natural Egyptian colloquial Arabic (العامية المصرية).';
      case ArabicDialect.levantine:
        return 'Use natural Levantine colloquial Arabic (الشامية / الفلسطينية).';
      case ArabicDialect.gulf:
        return 'Use natural Gulf colloquial Arabic (الخليجية).';
      case ArabicDialect.msaFormal:
        return 'Use correct, polished Modern Standard Arabic while keeping dialogue natural.';
    }
  }

  String _systemPrompt(TranslationContext ctx) {
    final s = ctx.settings;
    final b = StringBuffer()
      ..writeln(
          'You are a senior comic and manga localiser translating English comic dialogue into Arabic.')
      ..writeln(dialectInstruction(s.dialect))
      ..writeln('Rules:')
      ..writeln(
          '- Sound like real people talking. Preserve each character\'s personality, tone and emotion (anger, sarcasm, fear, humour).')
      ..writeln(
          '- Adapt jokes, idioms, slang and wordplay to natural Arabic equivalents instead of translating literally.')
      ..writeln(
          '- Keep lines short enough to fit in speech balloons; do not add explanations.')
      ..writeln(
          '- Keep character and place names consistent; follow the glossary exactly.')
      ..writeln(
          '- Items of kind "sfx" are sound effects: give a short Arabic onomatopoeia.')
      ..writeln(
          '- Keep "..." and "!" for emphasis. Do not add quotation marks.')
      ..writeln(
          '- The input text may be ALL CAPS because of comic lettering; ignore the casing.');
    if (s.translatorNotes.trim().isNotEmpty) {
      b.writeln('Extra instructions from the user: ${s.translatorNotes.trim()}');
    }
    if (ctx.glossary.isNotEmpty) {
      b.writeln('Glossary (English => Arabic):');
      for (final g in ctx.glossary) {
        b.writeln('- ${g.source} => ${g.target}${g.note.isNotEmpty ? ' (${g.note})' : ''}');
      }
    }
    b.writeln(s.askAlternatives
        ? 'Reply ONLY with JSON: {"items":[{"id":"<id>","translation":"<best Arabic>","alternatives":["<alt 1>","<alt 2>"]}]}'
        : 'Reply ONLY with JSON: {"items":[{"id":"<id>","translation":"<best Arabic>","alternatives":[]}]}');
    return b.toString();
  }

  @override
  Future<Map<String, TranslationOutput>> translate(
      List<TranslationItem> items, TranslationContext ctx) async {
    if (apiKey.isEmpty && !baseUrl.startsWith('http://')) {
      throw TranslationException(
          'No API key configured for the online translator. Add one in Settings → Translation.');
    }
    final user = StringBuffer();
    if (ctx.previousLines.isNotEmpty) {
      user.writeln('Previous dialogue for context (do not translate):');
      for (final l in ctx.previousLines) {
        user.writeln('> $l');
      }
    }
    user.writeln('Translate these items, in reading order:');
    user.writeln(jsonEncode(items
        .map((e) => {'id': e.id, 'kind': e.kind, 'text': e.text})
        .toList()));

    final uri = Uri.parse(
        '${baseUrl.replaceAll(RegExp(r'/+$'), '')}/chat/completions');
    final body = jsonEncode({
      'model': model,
      'temperature': 0.6,
      'messages': [
        {'role': 'system', 'content': _systemPrompt(ctx)},
        {'role': 'user', 'content': user.toString()},
      ],
    });
    final http.Response res;
    try {
      res = await _client
          .post(uri,
              headers: {
                'Content-Type': 'application/json',
                if (apiKey.isNotEmpty) 'Authorization': 'Bearer $apiKey',
              },
              body: body)
          .timeout(const Duration(seconds: 120));
    } on SocketException {
      throw TranslationException(
          'No internet connection. The online translator needs internet; switch to the on-device translator to work offline.');
    } on TimeoutException {
      throw TranslationException('The translation service did not respond in time.');
    }
    if (res.statusCode != 200) {
      String msg = res.body;
      try {
        final j = jsonDecode(res.body);
        msg = (j is List ? j.first : j)['error']?['message']?.toString() ?? msg;
      } catch (_) {}
      throw TranslationException(
          'Translation service error ${res.statusCode}: ${msg.length > 300 ? msg.substring(0, 300) : msg}');
    }
    final decoded = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    final content =
        ((decoded['choices'] as List).first as Map)['message']['content'].toString();
    return parseLlmJson(content);
  }

  @override
  Future<void> dispose() async => _client.close();
}

/// Robustly extracts {"items":[...]} from a model reply (may be fenced).
Map<String, TranslationOutput> parseLlmJson(String content) {
  var c = content.trim();
  final fence = RegExp(r'```(?:json)?\s*([\s\S]*?)```').firstMatch(c);
  if (fence != null) c = fence.group(1)!.trim();
  final start = c.indexOf('{');
  final end = c.lastIndexOf('}');
  if (start < 0 || end <= start) {
    throw TranslationException('The translator returned an unreadable answer.');
  }
  final j = jsonDecode(c.substring(start, end + 1));
  final items = (j is Map ? j['items'] : j) as List;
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
    return LlmTranslationProvider(
        baseUrl: s.llmBaseUrl, model: s.llmModel, apiKey: s.apiKey ?? '');
  }
  return MlKitTranslationProvider();
}
