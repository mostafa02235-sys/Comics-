import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../engine/lettering.dart';
import '../l10n.dart';
import '../services/settings.dart';
import '../services/translation_service.dart';
import 'dialogs.dart';
import 'glossary_screen.dart';
import 'theme.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool? _modelReady;
  bool _downloading = false;
  bool _testing = false;
  late final TextEditingController _url;
  late final TextEditingController _model;
  late final TextEditingController _key;
  late final TextEditingController _notes;
  bool _showKey = false;

  @override
  void initState() {
    super.initState();
    final s = context.read<AppSettings>();
    _url = TextEditingController(text: s.llmBaseUrl);
    _model = TextEditingController(text: s.llmModel);
    _key = TextEditingController(text: s.apiKey ?? '');
    _notes = TextEditingController(text: s.translatorNotes);
    _checkModel();
  }

  @override
  void dispose() {
    _url.dispose();
    _model.dispose();
    _key.dispose();
    _notes.dispose();
    super.dispose();
  }

  Future<void> _checkModel() async {
    try {
      final r = await MlKitTranslationProvider.isModelReady();
      if (mounted) setState(() => _modelReady = r);
    } catch (_) {
      if (mounted) setState(() => _modelReady = false);
    }
  }

  Future<void> _download() async {
    setState(() => _downloading = true);
    try {
      final ok = await MlKitTranslationProvider.downloadModel();
      if (mounted) {
        showMessage(context, ok ? context.tr('modelReady') : context.tr('modelFailed'), error: !ok);
      }
    } catch (e) {
      if (mounted) showMessage(context, '${context.tr('modelFailed')}: $e', error: true);
    } finally {
      if (mounted) setState(() => _downloading = false);
      await _checkModel();
    }
  }

  Future<void> _saveLlm() async {
    final s = context.read<AppSettings>();
    await s.update((s) {
      s.llmBaseUrl = _url.text.trim();
      s.llmModel = _model.text.trim();
      s.translatorNotes = _notes.text.trim();
    });
    await s.setApiKey(_key.text);
  }

  Future<void> _test() async {
    await _saveLlm();
    if (!mounted) return;
    final s = context.read<AppSettings>();
    setState(() => _testing = true);
    final p = LlmTranslationProvider(
        baseUrl: s.llmBaseUrl, model: s.llmModel, apiKey: s.apiKey ?? '');
    try {
      final r = await p.translate(const [TranslationItem('1', "Hey! What's up, buddy?", 'speech')],
          TranslationContext(const [], const [], s));
      if (mounted) {
        showMessage(context, '${context.tr('testOk')}: ${r['1']?.translation ?? ''}');
      }
    } catch (e) {
      if (mounted) showMessage(context, '$e', error: true);
    } finally {
      await p.dispose();
      if (mounted) setState(() => _testing = false);
    }
  }

  Widget _section(String title, List<Widget> children) => Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: Glass(
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title,
                style: const TextStyle(
                    fontWeight: FontWeight.w800, fontSize: 15, color: AppColors.accent2)),
            const SizedBox(height: 6),
            ...children,
          ]),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppSettings>();
    return Scaffold(
      appBar: AppBar(title: Text(context.tr('settings'))),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 40),
        children: [
          _section(context.tr('interface'), [
            Text(context.tr('language')),
            const SizedBox(height: 6),
            SegmentedButton<String>(
              segments: [
                const ButtonSegment(value: 'ar', label: Text('العربية')),
                const ButtonSegment(value: 'en', label: Text('English')),
                ButtonSegment(value: 'system', label: Text(context.tr('system'))),
              ],
              selected: {s.localeCode},
              onSelectionChanged: (v) => s.update((s) => s.localeCode = v.first),
            ),
            const SizedBox(height: 12),
            Text(context.tr('readingOrder')),
            const SizedBox(height: 6),
            SegmentedButton<ReadingOrder>(
              segments: [
                ButtonSegment(
                    value: ReadingOrder.leftToRight, label: Text(context.tr('orderComics'))),
                ButtonSegment(
                    value: ReadingOrder.rightToLeft, label: Text(context.tr('orderManga'))),
              ],
              selected: {s.readingOrder},
              onSelectionChanged: (v) => s.update((s) => s.readingOrder = v.first),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: s.defaultFont,
              decoration: InputDecoration(labelText: context.tr('defaultFont')),
              items: [
                for (final f in fontCatalog)
                  DropdownMenuItem(
                      value: f.family,
                      child: Text(f.label, style: TextStyle(fontFamily: f.family))),
              ],
              onChanged: (v) => s.update((s) => s.defaultFont = v ?? 'Tajawal'),
            ),
          ]),
          _section(context.tr('translationEngine'), [
            RadioGroup<TranslatorKind>(
              groupValue: s.translator,
              onChanged: (v) => s.update((s) => s.translator = v ?? TranslatorKind.onDevice),
              child: Column(children: [
                RadioListTile<TranslatorKind>(
                  contentPadding: EdgeInsets.zero,
                  value: TranslatorKind.onDevice,
                  title: Text(context.tr('engineOffline')),
                  subtitle: Text(context.tr('engineOfflineHint'),
                      style: const TextStyle(color: AppColors.textDim, fontSize: 12)),
                ),
                RadioListTile<TranslatorKind>(
                  contentPadding: EdgeInsets.zero,
                  value: TranslatorKind.llm,
                  title: Text(context.tr('engineOnline')),
                  subtitle: Text(context.tr('engineOnlineHint'),
                      style: const TextStyle(color: AppColors.textDim, fontSize: 12)),
                ),
              ]),
            ),
            const Divider(color: AppColors.glassBorder),
            Row(children: [
              Icon(
                _modelReady == true ? Icons.check_circle_rounded : Icons.download_for_offline_rounded,
                color: _modelReady == true ? AppColors.success : AppColors.warning,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(_modelReady == null
                    ? context.tr('checking')
                    : _modelReady!
                        ? context.tr('modelReady')
                        : context.tr('modelMissing')),
              ),
              if (_modelReady == false)
                _downloading
                    ? const SizedBox(
                        width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2.5))
                    : TextButton(onPressed: _download, child: Text(context.tr('download'))),
            ]),
          ]),
          if (s.translator == TranslatorKind.llm)
            _section(context.tr('onlineSetup'), [
              DropdownButtonFormField<String>(
                initialValue: llmPresets.any((p) => p.id == s.llmPreset) ? s.llmPreset : 'custom',
                decoration: InputDecoration(labelText: context.tr('provider')),
                items: [
                  for (final p in llmPresets) DropdownMenuItem(value: p.id, child: Text(p.label)),
                ],
                onChanged: (v) {
                  final p = llmPresets.firstWhere((e) => e.id == v);
                  _url.text = p.baseUrl;
                  _model.text = p.model;
                  s.update((s) {
                    s.llmPreset = p.id;
                    s.llmBaseUrl = p.baseUrl;
                    s.llmModel = p.model;
                  });
                },
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _url,
                decoration: InputDecoration(labelText: context.tr('baseUrl')),
                keyboardType: TextInputType.url,
                onEditingComplete: _saveLlm,
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _model,
                decoration: InputDecoration(labelText: context.tr('model')),
                onEditingComplete: _saveLlm,
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _key,
                obscureText: !_showKey,
                decoration: InputDecoration(
                  labelText: context.tr('apiKey'),
                  suffixIcon: IconButton(
                    icon: Icon(_showKey ? Icons.visibility_off_rounded : Icons.visibility_rounded),
                    onPressed: () => setState(() => _showKey = !_showKey),
                  ),
                ),
                onEditingComplete: _saveLlm,
              ),
              const SizedBox(height: 6),
              Text(context.tr('apiKeyHint'),
                  style: const TextStyle(color: AppColors.textDim, fontSize: 12)),
              const SizedBox(height: 10),
              Row(children: [
                Expanded(
                  child: OutlinedButton(
                      onPressed: () async {
                        await _saveLlm();
                        if (context.mounted) showMessage(context, context.tr('saved'));
                      },
                      child: Text(context.tr('save'))),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: FilledButton(
                    onPressed: _testing ? null : _test,
                    child: _testing
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                        : Text(context.tr('testConnection')),
                  ),
                ),
              ]),
            ]),
          _section(context.tr('translationStyle'), [
            DropdownButtonFormField<ArabicDialect>(
              initialValue: s.dialect,
              decoration: InputDecoration(labelText: context.tr('dialect')),
              items: [
                for (final d in ArabicDialect.values)
                  DropdownMenuItem(value: d, child: Text(context.tr('dialect_${d.name}'))),
              ],
              onChanged: (v) => s.update((s) => s.dialect = v ?? ArabicDialect.msaSimple),
            ),
            if (s.translator == TranslatorKind.onDevice)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(context.tr('dialectOnlineOnly'),
                    style: const TextStyle(color: AppColors.textDim, fontSize: 12)),
              ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(context.tr('altTranslations')),
              value: s.askAlternatives,
              onChanged: (v) => s.update((s) => s.askAlternatives = v),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(context.tr('arabicPunct')),
              value: s.arabicPunctuation,
              onChanged: (v) => s.update((s) => s.arabicPunctuation = v),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(context.tr('arabicDigits')),
              value: s.arabicIndicDigits,
              onChanged: (v) => s.update((s) => s.arabicIndicDigits = v),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(context.tr('sentenceCase')),
              subtitle: Text(context.tr('sentenceCaseHint'),
                  style: const TextStyle(color: AppColors.textDim, fontSize: 12)),
              value: s.sentenceCaseSource,
              onChanged: (v) => s.update((s) => s.sentenceCaseSource = v),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(context.tr('translateSfx')),
              value: s.translateSfx,
              onChanged: (v) => s.update((s) => s.translateSfx = v),
            ),
            const SizedBox(height: 6),
            TextField(
              controller: _notes,
              maxLines: 3,
              minLines: 2,
              decoration: InputDecoration(
                  labelText: context.tr('translatorNotes'),
                  hintText: context.tr('translatorNotesHint')),
              onChanged: (v) => s.update((s) => s.translatorNotes = v),
            ),
            const SizedBox(height: 10),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.menu_book_rounded),
              title: Text(context.tr('glossaryAndMemory')),
              trailing: const Icon(Icons.chevron_right_rounded),
              onTap: () => Navigator.of(context)
                  .push(MaterialPageRoute(builder: (_) => const GlossaryScreen())),
            ),
          ]),
          _section(context.tr('aboutFeatures'), [
            _feature(context, Icons.wifi_off_rounded, AppColors.success, 'featOffline'),
            _feature(context, Icons.wifi_rounded, AppColors.warning, 'featOnline'),
            _feature(context, Icons.lock_rounded, AppColors.accent2, 'featPrivacy'),
          ]),
          Center(
            child: Text('COMICS STUDIO 1.0.0',
                style: TextStyle(color: AppColors.textDim.withValues(alpha: 0.6), fontSize: 12)),
          ),
        ],
      ),
    );
  }

  Widget _feature(BuildContext c, IconData i, Color color, String key) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(i, color: color, size: 20),
          const SizedBox(width: 10),
          Expanded(child: Text(c.tr(key), style: const TextStyle(height: 1.5))),
        ]),
      );
}
