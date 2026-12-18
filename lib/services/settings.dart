import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

import 'platform_caps.dart';

/// Which translation engine is active.
enum TranslatorKind { onDevice, llm }

/// Ready-made presets for OpenAI-compatible chat endpoints.
class LlmPreset {
  final String id;
  final String label;
  final String baseUrl;
  final String model;
  const LlmPreset(this.id, this.label, this.baseUrl, this.model);
}

const llmPresets = <LlmPreset>[
  LlmPreset('anthropic', 'Anthropic Claude', 'https://api.anthropic.com/v1',
      'claude-sonnet-5-5'),
  LlmPreset('gemini', 'Google Gemini',
      'https://generativelanguage.googleapis.com/v1beta/openai', 'gemini-2.5-flash'),
  LlmPreset('openai', 'OpenAI', 'https://api.openai.com/v1', 'gpt-4o-mini'),
  LlmPreset('openrouter', 'OpenRouter', 'https://openrouter.ai/api/v1',
      'google/gemini-2.5-flash'),
  LlmPreset('groq', 'Groq', 'https://api.groq.com/openai/v1',
      'llama-3.3-70b-versatile'),
  LlmPreset('ollama', 'Ollama on this PC (offline)', 'http://localhost:11434/v1', 'qwen2.5:7b'),
  LlmPreset('custom', 'Custom / Ollama / LM Studio',
      'http://192.168.1.10:11434/v1', 'qwen2.5:7b'),
];

/// App appearance.
enum ThemePref { system, dark, light }

/// Where removed text is rebuilt.
/// onDevice – the built-in restoration engine (offline);
/// stability – on-device first, then Stability AI "Erase" for any area that
///             still fails the quality check (online, needs an API key).
enum RestoreEngine { onDevice, stability, iopaint }

/// A saved translation style the user can re-apply.
class StylePreset {
  final String name;
  final ArabicRegister register;
  final ArabicDialect dialect;
  final String notes;
  const StylePreset(this.name, this.register, this.dialect, this.notes);
  Map<String, dynamic> toJson() =>
      {'n': name, 'r': register.name, 'd': dialect.name, 'o': notes};
  factory StylePreset.fromJson(Map<String, dynamic> j) => StylePreset(
        j['n'] as String? ?? '',
        ArabicRegister.values.firstWhere((e) => e.name == j['r'], orElse: () => ArabicRegister.natural),
        ArabicDialect.values.firstWhere((e) => e.name == j['d'], orElse: () => ArabicDialect.msaSimple),
        j['o'] as String? ?? '',
      );
}

enum ArabicDialect { msaSimple, egyptian, levantine, gulf, msaFormal }

/// Register of the Arabic dialogue.
/// natural  – easy, modern Arabic as in professional comic localisation;
/// casual   – everyday spoken Arabic in the chosen dialect;
/// standard – correct Modern Standard Arabic (فصحى) that still reads as speech.
enum ArabicRegister { natural, casual, standard }

/// Colloquial dialects available for the casual register.
const casualDialects = [ArabicDialect.levantine, ArabicDialect.egyptian, ArabicDialect.gulf];

enum ReadingOrder { leftToRight, rightToLeft }

/// App-wide preferences, persisted as JSON. API keys are kept separately in
/// the Android Keystore-backed secure storage and never written to disk.
class AppSettings extends ChangeNotifier {
  AppSettings._(this._file);
  final File _file;
  static const _secure = FlutterSecureStorage();
  static const _apiKeyName = 'llm_api_key';
  static const _restoreKeyName = 'restore_api_key';

  String localeCode = 'ar'; // 'ar', 'en' or 'system'
  /// Offline ML Kit translation exists only on Android / iOS; Windows uses
  /// the AI translator (online service or a local model with Ollama).
  TranslatorKind translator = PlatformCaps.hasOfflineTranslator ? TranslatorKind.onDevice : TranslatorKind.llm;
  String llmPreset = 'gemini';
  String llmBaseUrl = llmPresets.first.baseUrl;
  String llmModel = llmPresets.first.model;
  ArabicDialect dialect = ArabicDialect.msaSimple;
  ArabicRegister register = ArabicRegister.natural;
  ThemePref themePref = ThemePref.dark;
  RestoreEngine restoreEngine = RestoreEngine.onDevice;

  /// Address of an IOPaint server (LaMa / manga inpainting models).
  String iopaintUrl = '';

  /// AI translator: send a reduced copy of the page image with the text so
  /// the model can see speakers, expressions and the scene.
  bool useVision = true;
  List<StylePreset> stylePresets = [];

  /// AI translator: analyse the whole scene (speakers, tone, story so far)
  /// before translating.
  bool deepContext = true;

  /// AI translator: a second pass reviews and improves every line.
  bool aiReview = true;
  bool arabicPunctuation = true;
  bool arabicIndicDigits = false;
  bool sentenceCaseSource = true;
  bool translateSfx = false;
  bool askAlternatives = true;
  ReadingOrder readingOrder = ReadingOrder.leftToRight;
  String defaultFont = 'Tajawal';
  String translatorNotes = '';
  String? _apiKey;

  String? get apiKey => _apiKey;
  bool get hasApiKey => (_apiKey ?? '').isNotEmpty;

  /// Dialect used when the register is casual.
  ArabicDialect get casualDialect =>
      casualDialects.contains(dialect) ? dialect : ArabicDialect.levantine;

  bool get usesAnthropic =>
      llmPreset == 'anthropic' || llmBaseUrl.contains('anthropic.com');

  Locale? get locale => localeCode == 'system' ? null : Locale(localeCode);

  /// Settings stored in [file] (tests).
  @visibleForTesting
  factory AppSettings.at(File file) => AppSettings._(file);

  static Future<AppSettings> load() async {
    final dir = await getApplicationSupportDirectory();
    final s = AppSettings._(File('${dir.path}/settings.json'));
    try {
      if (await s._file.exists()) {
        s._fromJson(
            jsonDecode(await s._file.readAsString()) as Map<String, dynamic>);
      }
    } catch (_) {}
    try {
      s._apiKey = await _secure.read(key: _apiKeyName);
      s._restoreKey = await _secure.read(key: _restoreKeyName);
    } catch (_) {}
    return s;
  }

  void _fromJson(Map<String, dynamic> j) {
    localeCode = j['locale'] as String? ?? localeCode;
    translator = TranslatorKind.values.firstWhere(
        (e) => e.name == j['translator'],
        orElse: () => TranslatorKind.onDevice);
    if (!PlatformCaps.hasOfflineTranslator) translator = TranslatorKind.llm;
    llmPreset = j['preset'] as String? ?? llmPreset;
    llmBaseUrl = j['baseUrl'] as String? ?? llmBaseUrl;
    llmModel = j['model'] as String? ?? llmModel;
    dialect = ArabicDialect.values.firstWhere((e) => e.name == j['dialect'],
        orElse: () => ArabicDialect.msaSimple);
    final reg = j['register'] as String?;
    register = reg != null
        ? ArabicRegister.values.firstWhere((e) => e.name == reg,
            orElse: () => ArabicRegister.natural)
        // Settings from older versions only had a dialect.
        : casualDialects.contains(dialect)
            ? ArabicRegister.casual
            : dialect == ArabicDialect.msaFormal
                ? ArabicRegister.standard
                : ArabicRegister.natural;
    themePref = ThemePref.values.firstWhere((e) => e.name == j['theme'],
        orElse: () => ThemePref.dark);
    restoreEngine = RestoreEngine.values.firstWhere((e) => e.name == j['restore'],
        orElse: () => RestoreEngine.onDevice);
    iopaintUrl = j['iopaint'] as String? ?? '';
    useVision = j['vision'] as bool? ?? true;
    stylePresets = [
      for (final e in (j['presets'] as List? ?? const []))
        if (e is Map) StylePreset.fromJson(e.cast<String, dynamic>()),
    ];
    deepContext = j['deepContext'] as bool? ?? true;
    aiReview = j['aiReview'] as bool? ?? true;
    arabicPunctuation = j['arPunct'] as bool? ?? true;
    arabicIndicDigits = j['arDigits'] as bool? ?? false;
    sentenceCaseSource = j['sentenceCase'] as bool? ?? true;
    translateSfx = j['translateSfx'] as bool? ?? false;
    askAlternatives = j['alts'] as bool? ?? true;
    readingOrder = ReadingOrder.values.firstWhere(
        (e) => e.name == j['readingOrder'],
        orElse: () => ReadingOrder.leftToRight);
    defaultFont = j['defaultFont'] as String? ?? 'Tajawal';
    translatorNotes = j['notes'] as String? ?? '';
  }

  Map<String, dynamic> _toJson() => {
        'locale': localeCode,
        'translator': translator.name,
        'preset': llmPreset,
        'baseUrl': llmBaseUrl,
        'model': llmModel,
        'dialect': dialect.name,
        'register': register.name,
        'theme': themePref.name,
        'restore': restoreEngine.name,
        'iopaint': iopaintUrl,
        'vision': useVision,
        'presets': stylePresets.map((e) => e.toJson()).toList(),
        'deepContext': deepContext,
        'aiReview': aiReview,
        'arPunct': arabicPunctuation,
        'arDigits': arabicIndicDigits,
        'sentenceCase': sentenceCaseSource,
        'translateSfx': translateSfx,
        'alts': askAlternatives,
        'readingOrder': readingOrder.name,
        'defaultFont': defaultFont,
        'notes': translatorNotes,
      };

  Future<void> update(void Function(AppSettings s) change) async {
    change(this);
    notifyListeners();
    try {
      await _file.parent.create(recursive: true);
      await _file.writeAsString(jsonEncode(_toJson()));
    } catch (_) {}
  }

  String? _restoreKey;
  String? get restoreKey => _restoreKey;
  bool get hasRestoreKey => (_restoreKey ?? '').isNotEmpty;

  /// An online / server restoration model is configured and usable.
  bool get hasRestoreModel => switch (restoreEngine) {
        RestoreEngine.onDevice => false,
        RestoreEngine.stability => hasRestoreKey,
        RestoreEngine.iopaint => iopaintUrl.trim().isNotEmpty,
      };

  Future<void> setRestoreKey(String? key) async {
    final k = key?.trim() ?? '';
    _restoreKey = k.isEmpty ? null : k;
    if (k.isEmpty) {
      await _secure.delete(key: _restoreKeyName);
    } else {
      await _secure.write(key: _restoreKeyName, value: k);
    }
    notifyListeners();
  }

  /// Saves the current translation style under [name] (replaces same name).
  void savePreset(String name) => update((s) {
        s.stylePresets = [
          ...s.stylePresets.where((p) => p.name != name),
          StylePreset(name, s.register, s.dialect, s.translatorNotes),
        ];
      });

  void applyPreset(StylePreset p) => update((s) {
        s.register = p.register;
        s.dialect = p.dialect;
        s.translatorNotes = p.notes;
      });

  void deletePreset(StylePreset p) =>
      update((s) => s.stylePresets = s.stylePresets.where((x) => x.name != p.name).toList());

  Future<void> setApiKey(String? key) async {
    final k = key?.trim() ?? '';
    _apiKey = k.isEmpty ? null : k;
    if (k.isEmpty) {
      await _secure.delete(key: _apiKeyName);
    } else {
      await _secure.write(key: _apiKeyName, value: k);
    }
    notifyListeners();
  }
}
