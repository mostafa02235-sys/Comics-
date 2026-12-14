import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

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
  LlmPreset('gemini', 'Google Gemini',
      'https://generativelanguage.googleapis.com/v1beta/openai', 'gemini-2.5-flash'),
  LlmPreset('openai', 'OpenAI', 'https://api.openai.com/v1', 'gpt-4o-mini'),
  LlmPreset('openrouter', 'OpenRouter', 'https://openrouter.ai/api/v1',
      'google/gemini-2.5-flash'),
  LlmPreset('groq', 'Groq', 'https://api.groq.com/openai/v1',
      'llama-3.3-70b-versatile'),
  LlmPreset('custom', 'Custom / Ollama / LM Studio',
      'http://192.168.1.10:11434/v1', 'qwen2.5:7b'),
];

enum ArabicDialect { msaSimple, egyptian, levantine, gulf, msaFormal }

enum ReadingOrder { leftToRight, rightToLeft }

/// App-wide preferences, persisted as JSON. API keys are kept separately in
/// the Android Keystore-backed secure storage and never written to disk.
class AppSettings extends ChangeNotifier {
  AppSettings._(this._file);
  final File _file;
  static const _secure = FlutterSecureStorage();
  static const _apiKeyName = 'llm_api_key';

  String localeCode = 'ar'; // 'ar', 'en' or 'system'
  TranslatorKind translator = TranslatorKind.onDevice;
  String llmPreset = 'gemini';
  String llmBaseUrl = llmPresets.first.baseUrl;
  String llmModel = llmPresets.first.model;
  ArabicDialect dialect = ArabicDialect.msaSimple;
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

  Locale? get locale => localeCode == 'system' ? null : Locale(localeCode);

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
    } catch (_) {}
    return s;
  }

  void _fromJson(Map<String, dynamic> j) {
    localeCode = j['locale'] as String? ?? localeCode;
    translator = TranslatorKind.values.firstWhere(
        (e) => e.name == j['translator'],
        orElse: () => TranslatorKind.onDevice);
    llmPreset = j['preset'] as String? ?? llmPreset;
    llmBaseUrl = j['baseUrl'] as String? ?? llmBaseUrl;
    llmModel = j['model'] as String? ?? llmModel;
    dialect = ArabicDialect.values.firstWhere((e) => e.name == j['dialect'],
        orElse: () => ArabicDialect.msaSimple);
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
