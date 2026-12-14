import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../services/settings.dart';

/// Error from an AI provider, with a message that can be shown to the user.
class AiException implements Exception {
  final String message;
  final bool retryable;
  AiException(this.message, {this.retryable = false});
  @override
  String toString() => message;
}

/// One chat-style completion call to a large language model.
/// Implementations exist for OpenAI-compatible endpoints (OpenAI, Gemini,
/// OpenRouter, Groq, Ollama, LM Studio…) and for Anthropic's Messages API.
abstract class LlmClient {
  String get label;

  /// Returns the model's text reply.
  /// [image] (JPEG) is attached for vision-capable models; a model that
  /// cannot read images gets the text alone.
  Future<String> complete({
    required String system,
    required String user,
    double temperature = 0.5,
    bool json = true,
    int maxTokens = 4096,
    Uint8List? image,
  });

  void close();

  /// Builds the client configured in [s]. The API key comes from secure
  /// storage on the device; it is never part of the app package.
  static LlmClient fromSettings(AppSettings s, {http.Client? httpClient}) {
    final key = s.apiKey ?? '';
    if (s.usesAnthropic) {
      return AnthropicClient(
          baseUrl: s.llmBaseUrl, model: s.llmModel, apiKey: key, httpClient: httpClient);
    }
    return OpenAiCompatibleClient(
        baseUrl: s.llmBaseUrl, model: s.llmModel, apiKey: key, httpClient: httpClient);
  }
}

abstract class _HttpLlmClient extends LlmClient {
  final String baseUrl;
  final String model;
  final String apiKey;
  final http.Client _http;
  static const timeout = Duration(seconds: 150);

  _HttpLlmClient(
      {required this.baseUrl, required this.model, required this.apiKey, http.Client? httpClient})
      : _http = httpClient ?? http.Client();

  @override
  String get label => model;

  String get _base => baseUrl.trim().replaceAll(RegExp(r'/+$'), '');

  void _requireKey() {
    final local = _base.startsWith('http://');
    if (apiKey.isEmpty && !local) {
      throw AiException(
          'No API key configured for the AI translator. Add one in Settings → Translation engine.');
    }
  }

  /// POSTs [body] with retries for rate limits, server errors and timeouts.
  Future<Map<String, dynamic>> _post(
      Uri uri, Map<String, String> headers, Map<String, dynamic> body) async {
    AiException? last;
    for (int attempt = 0; attempt < 3; attempt++) {
      if (attempt > 0) {
        await Future<void>.delayed(Duration(milliseconds: 1500 * attempt * attempt));
      }
      http.Response res;
      try {
        res = await _http
            .post(uri, headers: {'Content-Type': 'application/json', ...headers}, body: jsonEncode(body))
            .timeout(timeout);
      } on SocketException {
        throw AiException(
            'No internet connection. The AI translator needs internet; the on-device translator works offline.');
      } on TimeoutException {
        last = AiException('The AI service did not respond in time.', retryable: true);
        continue;
      } on http.ClientException catch (e) {
        last = AiException('Network error: ${e.message}', retryable: true);
        continue;
      }
      if (res.statusCode == 200) {
        try {
          return jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
        } catch (_) {
          throw AiException('The AI service returned an unreadable response.');
        }
      }
      final msg = _errorMessage(res);
      if (res.statusCode == 401 || res.statusCode == 403) {
        throw AiException('The API key was rejected (${res.statusCode}): $msg');
      }
      if (res.statusCode == 404) {
        throw AiException('Model or address not found (404). Check the model name and base URL. $msg');
      }
      final retry = res.statusCode == 429 || res.statusCode >= 500;
      last = AiException('AI service error ${res.statusCode}: $msg', retryable: retry);
      if (!retry) throw last;
    }
    throw last ?? AiException('The AI service failed.');
  }

  static String _errorMessage(http.Response res) {
    String msg = utf8.decode(res.bodyBytes, allowMalformed: true);
    try {
      final j = jsonDecode(msg);
      final e = (j is List ? j.first : j)['error'];
      msg = (e is Map ? e['message'] : e)?.toString() ?? msg;
    } catch (_) {}
    return msg.length > 300 ? '${msg.substring(0, 300)}…' : msg;
  }

  @override
  void close() => _http.close();
}

class OpenAiCompatibleClient extends _HttpLlmClient {
  OpenAiCompatibleClient(
      {required super.baseUrl, required super.model, required super.apiKey, super.httpClient});

  bool _jsonModeUnsupported = false;
  bool _visionUnsupported = false;

  @override
  Future<String> complete({
    required String system,
    required String user,
    double temperature = 0.5,
    bool json = true,
    int maxTokens = 4096,
    Uint8List? image,
  }) async {
    _requireKey();
    final uri = Uri.parse('$_base/chat/completions');
    Map<String, dynamic> body(bool jsonMode, bool withImage) => {
          'model': model,
          'temperature': temperature,
          'max_tokens': maxTokens,
          if (jsonMode) 'response_format': {'type': 'json_object'},
          'messages': [
            {'role': 'system', 'content': system},
            {
              'role': 'user',
              'content': withImage
                  ? [
                      {'type': 'text', 'text': user},
                      {
                        'type': 'image_url',
                        'image_url': {'url': 'data:image/jpeg;base64,${base64Encode(image!)}'},
                      },
                    ]
                  : user,
            },
          ],
        };
    final headers = {if (apiKey.isNotEmpty) 'Authorization': 'Bearer $apiKey'};
    var useJson = json && !_jsonModeUnsupported;
    var useImage = image != null && !_visionUnsupported;
    Map<String, dynamic>? res;
    for (int attempt = 0; attempt < 3 && res == null; attempt++) {
      try {
        res = await _post(uri, headers, body(useJson, useImage));
      } on AiException catch (e) {
        if (!e.message.contains(' 400')) rethrow;
        // Some servers/models know neither response_format nor images.
        final m = e.message.toLowerCase();
        if (useImage && (m.contains('image') || m.contains('vision') || m.contains('multimodal') || !useJson)) {
          _visionUnsupported = true;
          useImage = false;
        } else if (useJson) {
          _jsonModeUnsupported = true;
          useJson = false;
        } else {
          rethrow;
        }
      }
    }
    if (res == null) throw AiException('The AI service rejected the request.');
    try {
      final choice = (res['choices'] as List).first as Map;
      return (choice['message'] as Map)['content'].toString();
    } catch (_) {
      throw AiException('The AI service returned no answer.');
    }
  }
}

class AnthropicClient extends _HttpLlmClient {
  AnthropicClient(
      {required super.baseUrl, required super.model, required super.apiKey, super.httpClient});

  @override
  Future<String> complete({
    required String system,
    required String user,
    double temperature = 0.5,
    bool json = true,
    int maxTokens = 4096,
    Uint8List? image,
  }) async {
    _requireKey();
    final res = await _post(
      Uri.parse('$_base/messages'),
      {'x-api-key': apiKey, 'anthropic-version': '2023-06-01'},
      {
        'model': model,
        'max_tokens': maxTokens,
        'temperature': temperature,
        'system': system,
        'messages': [
          {
            'role': 'user',
            'content': [
              if (image != null)
                {
                  'type': 'image',
                  'source': {'type': 'base64', 'media_type': 'image/jpeg', 'data': base64Encode(image)},
                },
              {'type': 'text', 'text': user},
            ],
          },
        ],
      },
    );
    try {
      final parts = (res['content'] as List)
          .whereType<Map>()
          .where((p) => p['type'] == 'text')
          .map((p) => p['text'].toString());
      final text = parts.join();
      if (text.trim().isEmpty) throw AiException('The AI service returned no answer.');
      return text;
    } on AiException {
      rethrow;
    } catch (_) {
      throw AiException('The AI service returned no answer.');
    }
  }
}

/// Extracts the first JSON object from a model reply (which may be wrapped in
/// a markdown fence or surrounded by prose).
Map<String, dynamic> extractJsonObject(String content) {
  var c = content.trim();
  final fence = RegExp(r'```(?:json)?\s*([\s\S]*?)```').firstMatch(c);
  if (fence != null) c = fence.group(1)!.trim();
  final start = c.indexOf('{');
  final end = c.lastIndexOf('}');
  if (start < 0 || end <= start) {
    throw AiException('The AI returned an unreadable answer.');
  }
  try {
    final j = jsonDecode(c.substring(start, end + 1));
    if (j is Map<String, dynamic>) return j;
    if (j is Map) return j.cast<String, dynamic>();
  } catch (_) {}
  throw AiException('The AI returned an unreadable answer.');
}
