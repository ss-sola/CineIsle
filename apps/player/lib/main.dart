import 'dart:async';
import 'dart:io';

import 'package:cineisle_player/cineisle_player.dart';
import 'package:cineisle_ui/cineisle_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:window_manager/window_manager.dart';

import 'src/controller.dart';
import 'src/windows_frame.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  initializeCinePlayer();
  if (Platform.isWindows || Platform.isMacOS) {
    await windowManager.ensureInitialized();
    if (Platform.isWindows) await WindowsFrame.configure();
    await windowManager.setTitle('CineIsle · 映屿');
    await windowManager.setMinimumSize(const Size(640, 440));
  }
  runApp(const CineIsleApp());
}

class CineIsleApp extends StatefulWidget {
  const CineIsleApp({super.key, this.preview = false, this.bootstrap});
  final bool preview;
  final Future<AppController> Function()? bootstrap;
  @override
  State<CineIsleApp> createState() => _CineIsleAppState();
}

class _CineIsleAppState extends State<CineIsleApp> with WidgetsBindingObserver {
  late Future<AppController> _future;
  AppController? _app;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _future = _open();
  }

  Future<AppController> _open() async {
    final app = widget.bootstrap != null
        ? await widget.bootstrap!()
        : await AppController.open(
            await getApplicationSupportDirectory(),
            preview: widget.preview,
          );
    if (!mounted) {
      app.dispose();
    } else {
      _app = app;
    }
    return app;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_app?.refreshNetwork());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _app?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      builder: WindowsFrame.enabled
          ? (_, navigator) => WindowsFrame(child: navigator!)
          : null,
      title: '映屿',
      theme: cineIsleTheme(),
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
      locale: const Locale('zh', 'CN'),
      home: FutureBuilder<AppController>(
        future: _future,
        builder: (context, snapshot) {
          if (snapshot.hasData)
            return CineIsleShell(controller: snapshot.requireData);
          if (snapshot.hasError)
            return Scaffold(
              body: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text('无法打开本地资料库或片源清单'),
                    const SizedBox(height: 12),
                    FilledButton(
                      onPressed: () => setState(() => _future = _open()),
                      child: const Text('重试'),
                    ),
                  ],
                ),
              ),
            );
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        },
      ),
    );
  }
}
