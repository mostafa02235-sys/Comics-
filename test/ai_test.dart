import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:comics_studio/ai/llm_client.dart';
import 'package:comics_studio/ai/project_memory.dart';
import 'package:comics_studio/ai/translation_qa.dart';
import 'package:comics_studio/services/settings.dart';
import 'package:comics_studio/services/translation_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Test double for an AI provider: returns scripted replies and records the
/// prompts it received.
class ScriptedLlm extends LlmClient {
  final List<String Function(String system, String user)> replies;
  final List<(String, String)> calls = [];
  final List<Uint8List?> images = [];
  ScriptedLlm(this.replies);
  @override
  String get label => 'scripted';
  @override
  Future<String> complete(
      {required String system,
      required String user,
      double temperature = 0.5,
      bool json = true,
      int maxTokens = 4096,
      Uint8List? image}) async {
    calls.add((system, user));
    images.add(image);
    if (calls.length > replies.length) throw AiException('no more replies');
    return replies[calls.length - 1](system, user);
  }

  @override
  void close() {}
}

void main() {
  late Directory tmp;
  setUp(() async => tmp = await Directory.systemTemp.createTemp('cs_ai_'));
  tearDown(() async => tmp.delete(recursive: true));

  AppSettings settings() => AppSettings.at(File('${tmp.path}/s.json'))..translator = TranslatorKind.llm;

  group('translation QA', () {
    test('presentation forms are converted to normal Arabic letters', () {
      const shaped = 'ﻣﺮﺣﺒﺎ'; // مرحبا in presentation forms
      expect(hasPresentationForms(shaped), isTrue);
      expect(normalizeArabic(shaped), 'مرحبا');
      expect(hasPresentationForms(normalizeArabic(shaped)), isFalse);
    });

    test('detects untranslated English, placeholders and Latin punctuation', () {
      final r = checkTranslation('Where is Max?', 'أين هو Batman? ZQX0Q');
      expect(r.problems, contains(QaProblem.untranslatedEnglish));
      expect(r.problems, contains(QaProblem.placeholderLeft));
      expect(r.problems, contains(QaProblem.latinPunctuation));
      expect(r.score, lessThan(6));
      expect(checkTranslation('Hello!', 'مرحباً!').ok, isTrue);
      expect(checkTranslation('Hi', '').problems, [QaProblem.empty]);
    });

    test('auto-correction fixes punctuation and shaping', () {
      expect(autoCorrectArabic('هل أنت بخير? نعم, شكراً'), 'هل أنت بخير؟ نعم، شكراً');
      expect(autoCorrectArabic('العدد 1,000'), 'العدد 1,000');
    });

    test('balloon capacity grows with the balloon', () {
      expect(balloonCapacity(400, 200, 20), greaterThan(balloonCapacity(200, 100, 20)));
    });
  });

  group('project memory', () {
    test('approved lines are never overwritten by machine drafts; persists', () async {
      final m = await ProjectMemory.load('${tmp.path}/memory.json');
      m.rememberLine('I CAN DO THIS!', 'أستطيع فعلها!', approved: true);
      m.rememberLine('I can do this!', 'يمكنني القيام بذلك!', approved: false);
      expect(m.lookup('i can do this')!.arabic, 'أستطيع فعلها!');
      m.upsertCharacter('Max', 'ماكس', 'brave kid', byUser: true);
      m.upsertCharacter('Max', 'ماكسيموس', 'shouts a lot');
      expect(m.character('max')!.arabic, 'ماكس', reason: 'locked by the user');
      m.upsertCharacter('Lena', 'لينا', 'Max\'s sister');
      m.upsertTerm('Shadow Gate', 'بوابة الظل');
      m.addScene('Max and Lena flee the city.');
      await m.save();
      final back = await ProjectMemory.load('${tmp.path}/memory.json');
      expect(back.lines.length, 1);
      expect(back.characters.map((c) => c.name), ['Max', 'Lena']);
      expect(back.terms.single.arabic, 'بوابة الظل');
      expect(back.story, contains('flee'));
    });

    test('a damaged memory file does not break loading', () async {
      await File('${tmp.path}/bad.json').writeAsString('{not json');
      final m = await ProjectMemory.load('${tmp.path}/bad.json');
      expect(m.lines, isEmpty);
    });
  });

  group('AI translation pipeline', () {
    test('analyses, translates, reviews and updates the project memory', () async {
      final llm = ScriptedLlm([
        (system, user) => jsonEncode({
              'scene': 'Max warns Lena about the gate.',
              'characters': [
                {'name': 'Max', 'arabic': 'ماكس', 'notes': 'impulsive, male'},
              ],
              'terms': [
                {'source': 'Shadow Gate', 'arabic': 'بوابة الظل'},
              ],
              'items': [
                {'id': 'a', 'speaker': 'Max', 'tone': 'urgent', 'translation': 'لينا, لا تقتربي من بوابة الظل!', 'alternatives': ['ابتعدي عن بوابة الظل يا لينا!']},
                {'id': 'b', 'speaker': 'Lena', 'tone': 'mocking', 'translation': 'أنت تقلق كثيراً', 'alternatives': []},
              ],
            }),
        (system, user) => '```json\n${jsonEncode({
              'items': [
                {'id': 'a', 'issues': ['punctuation'], 'final': 'لينا، لا تقتربي من بوابة الظل!', 'score': 9},
                {'id': 'b', 'issues': ['too literal'], 'final': 'يا لك من قلِق!', 'score': 8},
              ],
            })}\n```',
      ]);
      final s = settings()..register = ArabicRegister.natural;
      final mem = await ProjectMemory.load('${tmp.path}/m.json');
      final p = AiTranslationProvider(llm);
      final out = await p.translate(const [
        TranslationItem('a', "Lena, don't go near the Shadow Gate!", 'speech', maxChars: 40),
        TranslationItem('b', 'You worry too much.', 'speech', maxChars: 30),
      ], TranslationContext(const [], const [], s,
          memory: mem, history: const [ContextLine('We have to hurry.', 'يجب أن نسرع.', 'Max')]));

      expect(llm.calls.length, 2, reason: 'translation pass + review pass');
      final (sys1, user1) = llm.calls.first;
      expect(sys1, contains('Natural Arabic'));
      expect(user1, contains('We have to hurry.'), reason: 'previous dialogue is sent');
      expect(user1, contains('max_chars'));
      expect(out['a']!.translation, 'لينا، لا تقتربي من بوابة الظل!');
      expect(out['b']!.translation, 'يا لك من قلِق!');
      expect(out['b']!.alternatives, contains('أنت تقلق كثيراً'), reason: 'draft kept as alternative');
      expect(out['a']!.score, 9);
      expect(out['b']!.notes, ['too literal']);
      expect(out['a']!.speaker, 'Max');
      expect(mem.character('Max')!.arabic, 'ماكس');
      expect(mem.terms.single.source, 'Shadow Gate');
      expect(mem.story, contains('gate'));

      // The second page gets the memory in its prompt.
      final llm2 = ScriptedLlm([
        (system, user) => jsonEncode({
              'items': [
                {'id': 'c', 'translation': 'ماكس!', 'alternatives': []},
              ],
            }),
        (system, user) => throw AiException('review offline'),
      ]);
      final out2 = await AiTranslationProvider(llm2)
          .translate(const [TranslationItem('c', 'MAX!', 'speech')], TranslationContext(const [], const [], s, memory: mem));
      expect(llm2.calls.first.$1, contains('Max → ماكس'));
      expect(llm2.calls.first.$1, contains('Shadow Gate → بوابة الظل'));
      expect(out2['c']!.translation, 'ماكس!', reason: 'a failed review keeps the draft');
    });

    test('casual register names the chosen dialect', () {
      final s = settings()
        ..register = ArabicRegister.casual
        ..dialect = ArabicDialect.egyptian;
      expect(registerInstruction(s), contains('Egyptian'));
      s.register = ArabicRegister.standard;
      expect(registerInstruction(s), contains('Standard'));
    });

    test('unknown ids from the model are ignored, empty answers fail clearly', () async {
      final llm = ScriptedLlm([
        (s, u) => jsonEncode({
              'items': [
                {'id': 'zzz', 'translation': 'شيء'},
              ],
            }),
      ]);
      final s = settings()..aiReview = false;
      expect(
          () => AiTranslationProvider(llm)
              .translate(const [TranslationItem('a', 'Hi', 'speech')], TranslationContext(const [], const [], s)),
          throwsA(isA<AiException>()));
    });
  });

  group('AI provider clients', () {
    test('OpenAI-compatible: auth header, JSON mode, retries on 500', () async {
      int n = 0;
      final mock = MockClient((req) async {
        n++;
        expect(req.url.toString(), 'https://api.example.com/v1/chat/completions');
        expect(req.headers['Authorization'], 'Bearer sk-test');
        final body = jsonDecode(req.body) as Map;
        expect(body['response_format'], {'type': 'json_object'});
        if (n == 1) return http.Response('{"error":{"message":"overloaded"}}', 500);
        return http.Response.bytes(
            utf8.encode(jsonEncode({
              'choices': [
                {'message': {'content': '{"items":[]}'}},
              ],
            })),
            200);
      });
      final c = OpenAiCompatibleClient(
          baseUrl: 'https://api.example.com/v1/', model: 'm', apiKey: 'sk-test', httpClient: mock);
      expect(await c.complete(system: 's', user: 'u'), '{"items":[]}');
      expect(n, 2);
    });

    test('rejected key gives a clear error without retrying', () async {
      int n = 0;
      final mock = MockClient((req) async {
        n++;
        return http.Response('{"error":{"message":"invalid key"}}', 401);
      });
      final c = OpenAiCompatibleClient(baseUrl: 'https://x.io/v1', model: 'm', apiKey: 'k', httpClient: mock);
      await expectLater(c.complete(system: 's', user: 'u'),
          throwsA(isA<AiException>().having((e) => e.message, 'message', contains('invalid key'))));
      expect(n, 1);
    });

    test('Anthropic: x-api-key header and text blocks', () async {
      final mock = MockClient((req) async {
        expect(req.url.path, '/v1/messages');
        expect(req.headers['x-api-key'], 'ak');
        expect(req.headers['anthropic-version'], isNotEmpty);
        final body = jsonDecode(req.body) as Map;
        expect(body['system'], 'sys');
        return http.Response.bytes(
            utf8.encode(jsonEncode({
              'content': [
                {'type': 'text', 'text': '{"items":'},
                {'type': 'text', 'text': '[]}'},
              ],
            })),
            200);
      });
      final c = AnthropicClient(baseUrl: 'https://api.anthropic.com/v1', model: 'claude', apiKey: 'ak', httpClient: mock);
      expect(await c.complete(system: 'sys', user: 'u'), '{"items":[]}');
    });

    test('missing key is reported before any request', () async {
      final c = OpenAiCompatibleClient(
          baseUrl: 'https://api.openai.com/v1',
          model: 'm',
          apiKey: '',
          httpClient: MockClient((_) async => fail('no request expected')));
      expect(() => c.complete(system: 's', user: 'u'), throwsA(isA<AiException>()));
    });

    test('JSON extraction tolerates prose and fences', () {
      expect(extractJsonObject('Sure! ```json\n{"a":1}\n``` done')['a'], 1);
      expect(extractJsonObject('Here: {"b":[1,2]} ok')['b'], [1, 2]);
      expect(() => extractJsonObject('no json'), throwsA(isA<AiException>()));
    });
  });
}
