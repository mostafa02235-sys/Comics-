import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:provider/provider.dart';

import 'services/batch_controller.dart';
import 'services/export_service.dart';
import 'services/import_service.dart';
import 'services/page_processor.dart';
import 'services/project_store.dart';
import 'services/settings.dart';
import 'services/translation_service.dart';
import 'ui/library_screen.dart';
import 'ui/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    systemNavigationBarColor: Colors.black,
    statusBarIconBrightness: Brightness.light,
  ));
  // Large comic pages: allow a bigger decoded-image cache.
  PaintingBinding.instance.imageCache.maximumSizeBytes = 300 << 20;

  final settings = await AppSettings.load();
  final store = await ProjectStore.open();
  final memory = await TranslationMemory.load();
  final processor = PageProcessor(store, settings, memory);
  runApp(ComicsStudioApp(
    settings: settings,
    store: store,
    memory: memory,
    processor: processor,
  ));
}

class ComicsStudioApp extends StatefulWidget {
  final AppSettings settings;
  final ProjectStore store;
  final TranslationMemory memory;
  final PageProcessor processor;
  const ComicsStudioApp({
    super.key,
    required this.settings,
    required this.store,
    required this.memory,
    required this.processor,
  });

  @override
  State<ComicsStudioApp> createState() => _ComicsStudioAppState();
}

class _ComicsStudioAppState extends State<ComicsStudioApp>
    with WidgetsBindingObserver {
  late final BatchController batch = BatchController(widget.processor);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Make sure every pending edit hits the disk before Android may kill us.
    if (state == AppLifecycleState.paused || state == AppLifecycleState.detached) {
      widget.store.flushAll();
      widget.processor.projectMemories.flushAll();
    }
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: widget.settings),
        ChangeNotifierProvider.value(value: widget.store),
        ChangeNotifierProvider.value(value: widget.memory),
        ChangeNotifierProvider.value(value: batch),
        Provider.value(value: widget.processor),
        Provider(create: (_) => ImportService(widget.store)),
        Provider(create: (_) => ExportService(widget.processor)),
      ],
      child: Consumer<AppSettings>(
        builder: (context, s, _) => MaterialApp(
          title: 'COMICS STUDIO',
          debugShowCheckedModeBanner: false,
          theme: buildTheme(),
          darkTheme: buildTheme(),
          themeMode: ThemeMode.dark,
          locale: s.locale,
          supportedLocales: const [Locale('ar'), Locale('en')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          localeResolutionCallback: (locale, supported) {
            if (locale != null && locale.languageCode == 'ar') return const Locale('ar');
            if (locale != null && locale.languageCode == 'en') return const Locale('en');
            return const Locale('en');
          },
          home: const LibraryScreen(),
        ),
      ),
    );
  }
}
