import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'llm_client.dart' show AiException;

/// An online image-restoration service: removes what the mask marks and
/// reconstructs the artwork behind it.
abstract class RestorationProvider {
  String get name;

  /// [image] and [mask] are PNGs of the same size; white mask = remove.
  /// Returns the restored image (PNG/any decodable format, same size).
  Future<Uint8List> erase(Uint8List image, Uint8List mask);

  void close();
}

/// Stability AI "Erase" (Stable Image Edit API, v2beta).
/// Requires an API key from https://platform.stability.ai (paid credits).
class StabilityEraseProvider implements RestorationProvider {
  final String apiKey;
  final http.Client _http;
  StabilityEraseProvider(this.apiKey, {http.Client? httpClient}) : _http = httpClient ?? http.Client();

  static final endpoint = Uri.parse('https://api.stability.ai/v2beta/stable-image/edit/erase');

  @override
  String get name => 'Stability AI Erase';

  @override
  Future<Uint8List> erase(Uint8List image, Uint8List mask) async {
    if (apiKey.isEmpty) {
      throw AiException('No API key for the AI restoration service. Add it in Settings → Image restoration.');
    }
    final req = http.MultipartRequest('POST', endpoint)
      ..headers['authorization'] = 'Bearer $apiKey'
      ..headers['accept'] = 'image/*'
      ..fields['output_format'] = 'png'
      ..fields['grow_mask'] = '3'
      ..files.add(http.MultipartFile.fromBytes('image', image, filename: 'image.png'))
      ..files.add(http.MultipartFile.fromBytes('mask', mask, filename: 'mask.png'));
    http.StreamedResponse res;
    try {
      res = await _http.send(req).timeout(const Duration(seconds: 90));
    } on SocketException {
      throw AiException('No internet connection: the AI restoration service is online-only.');
    } on TimeoutException {
      throw AiException('The AI restoration service did not respond in time.');
    }
    final body = await res.stream.toBytes();
    if (res.statusCode == 200) return body;
    String msg = utf8.decode(body, allowMalformed: true);
    try {
      final j = jsonDecode(msg);
      final e = j['errors'] ?? j['message'] ?? j['name'];
      msg = e is List ? e.join('; ') : '$e';
    } catch (_) {}
    if (msg.length > 240) msg = '${msg.substring(0, 240)}…';
    throw AiException(switch (res.statusCode) {
      401 || 403 => 'The restoration API key was rejected: $msg',
      402 => 'Not enough credits on the restoration service account: $msg',
      429 => 'The restoration service is busy (rate limit). Try again shortly.',
      _ => 'Restoration service error ${res.statusCode}: $msg',
    });
  }

  @override
  void close() => _http.close();
}
