import 'dart:async';
import 'dart:io';

import 'package:cineisle_player/cineisle_player.dart';
import 'package:cineisle_ui/cineisle_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:window_manager/window_manager.dart';

import 'src/controller.dart';
import 'src/runtime_errors.dart';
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
  runApp(const CineIsleApp(captureErrors: true, checkUpdates: true));
}

class CineIsleApp extends StatefulWidget {
  const CineIsleApp({
    super.key,
    this.preview = false,
    this.bootstrap,
    this.captureErrors = false,
    this.checkUpdates = false,
  });
  final bool checkUpdates;
  final bool captureErrors;
  final bool preview;
  final Future<AppController> Function()? bootstrap;
  @override
  State<CineIsleApp> createState() => _CineIsleAppState();
}

class _CineIsleAppState extends State<CineIsleApp> with WidgetsBindingObserver {
  late Future<AppController> _future;
  AppController? _app;
  bool _scheduled = false;
  RuntimeErrors? _errors;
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
      if (widget.captureErrors && !widget.preview) {
        _errors = RuntimeErrors(app.activityLog)..install();
        unawaited(_buildInfo(app.activityLog));
      }
    }
    return app;
  }

  Future<void> _buildInfo(ActivityLog log) async {
    try {
      final info = await PackageInfo.fromPlatform();
      log.configureBuild(info.version, info.buildNumber);
    } catch (_) {
      /* Platform details are optional. */
    }
  }

  Future<void> _copyFailure(AsyncSnapshot<AppController> data) async {
    final report = ActivityLog();
    try {
      report.trace().record(
        RuntimeStage.startupFailed,
        level: LogLevel.error,
        error: data.error,
        stack: data.stackTrace,
      );
      await _buildInfo(report);
      await Clipboard.setData(
        ClipboardData(text: report.export(report.entries)),
      );
    } finally {
      report.dispose();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_app?.refreshNetwork());
    if (state == AppLifecycleState.paused || state == AppLifecycleState.hidden)
      unawaited(_app?.flush());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _errors?.dispose();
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
          if (snapshot.hasData) {
            final app = snapshot.requireData;
            if (widget.checkUpdates &&
                !widget.preview &&
                widget.bootstrap == null &&
                !_scheduled) {
              _scheduled = true;
              WidgetsBinding.instance.addPostFrameCallback((_) async {
                if (!context.mounted) return;
                await app.enableUpdates();
                if (context.mounted)
                  await app.updates?.check(context, onLaunch: true);
              });
            }
            return CineIsleShell(controller: app);
          }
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
                    TextButton(
                      onPressed: () async {
                        String message = '已复制诊断信息';
                        try {
                          await _copyFailure(snapshot);
                        } catch (_) {
                          message = '复制失败';
                        }
                        if (context.mounted)
                          ScaffoldMessenger.of(context)
                              .showSnackBar(SnackBar(content: Text(message)));
                      },
                      child: const Text('复制诊断信息'),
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
