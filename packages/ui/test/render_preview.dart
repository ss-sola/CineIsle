// Local-only visual QA. Run on a Windows host with Microsoft YaHei:
// flutter test --no-pub test/render_preview.dart
import 'dart:io';
import 'dart:ui' as ui;

import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_ui/cineisle_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

class _Fixtures extends CineIsleController {
  _Fixtures({this.firstRun = false, this.tasks = false});
  final bool tasks;
  final bool firstRun;

  @override
  List<UiSource> get sources => const [
    UiSource(
      id: 'a',
      name: '次元城动画',
      domain: 'www.cycani.org',
      enabled: true,
      allowsDownload: true,
    ),
    UiSource(id: 'b', name: '樱花动漫', domain: 'www.yhdmtv.cc', enabled: true),
    UiSource(id: 'c', name: 'MuteFun', domain: 'www.mutedm.com', enabled: true),
  ];
  @override
  List<UiVideo> get history => firstRun
      ? const []
      : const [
          UiVideo(
            sourceId: 'a',
            videoId: '2964',
            title: '葬送的芙莉莲',
            episodeTitle: '第 3 集',
            positionMs: 1112000,
            durationMs: 1440000,
          ),
          UiVideo(
            sourceId: 'b',
            videoId: '906826/153',
            title: '葬送的芙莉莲 第二季',
            episodeTitle: '第 2 集',
            positionMs: 442000,
            durationMs: 1440000,
          ),
          UiVideo(
            sourceId: 'c',
            videoId: '3130',
            title: '黑色五叶草 第二季',
            episodeTitle: '第 5 集',
            positionMs: 730000,
            durationMs: 1440000,
          ),
          UiVideo(
            sourceId: 'a',
            videoId: '3931',
            title: '朱色假面',
            episodeTitle: '第 1 集',
            positionMs: 256000,
            durationMs: 1440000,
          ),
        ];
  @override
  List<UiVideo> get favorites => const [];
  @override
  List<UiDownload> get downloads => !tasks
      ? const []
      : [
          for (final state in [
            UiDownloadState.downloading,
            UiDownloadState.paused,
            UiDownloadState.failed,
          ])
            UiDownload(
              id: state.name,
              video: history.first,
              state: state,
              bytes: 144000000,
              totalBytes: 412000000,
              quality: '1080p',
              errorCode: state == UiDownloadState.failed ? 'TIMEOUT' : null,
            ),
        ];
  @override
  String get downloadPath =>
      '/storage/emulated/0/Android/data/example/files/download';
  @override
  String get pluginPath =>
      '/storage/emulated/0/Android/data/example/files/plugins';
  @override
  bool get canRemoveSource => true;
  @override
  bool get supportsLocalProxy => true;
  @override
  bool get canInstall => true;

  @override
  Stream<UiSearchGroup> search(String keyword, {String? sourceId}) =>
      const Stream.empty();
  @override
  Future<VideoDetail> detail(UiVideo video) async => VideoDetail(
    id: video.videoId,
    title: '海岸来信 第二季 特别篇与未公开影像',
    description: List.filled(8, '第一封信穿过夜色，在日出之前抵达了这座安静的小岛。').join(),
    lines: [
      for (int i = 0; i < 3; i++)
        PlayLine(
          id: 'line$i',
          name: 'test',
          episodes: List.generate(
            171,
            (i) => Episode(id: 'x$i', title: '第 ${i + 1} 集', number: i + 1),
          ),
        ),
    ],
  );
  @override
  Future<void> play(
    BuildContext context,
    UiVideo video, {
    VideoDetail? detail,
  }) => throw UnimplementedError();
  @override
  Future<void> setFavorite(UiVideo video, bool favorite) =>
      throw UnimplementedError();
  @override
  Future<void> setSourceEnabled(String sourceId, bool enabled) =>
      throw UnimplementedError();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final fonts = Directory('${Platform.environment['SystemRoot']}/Fonts');
    final yahei = FontLoader('Microsoft YaHei UI')
      ..addFont(
        File('${fonts.path}/msyh.ttc')
            .readAsBytes()
            .then((v) => ByteData.sublistView(v)),
      )
      ..addFont(
        File('${fonts.path}/msyhbd.ttc')
            .readAsBytes()
            .then((v) => ByteData.sublistView(v)),
      );
    await yahei.load();
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
  });
  for (final (name, size) in [
    ('desktop', const Size(1320, 900)),
    ('mobile', const Size(390, 844)),
    ('landing', const Size(1280, 720)),
    ('portrait-landing', const Size(390, 844)),
    ('compact-landing', const Size(640, 440)),
    ('mobile-sources', const Size(360, 760)),
    ('mobile-settings', const Size(360, 800)),
    ('mobile-network', const Size(360, 800)),
    ('desktop-settings', const Size(1280, 720)),
    ('tasks', const Size(390, 844)),
    ('detail', const Size(390, 844)),
    ('detail-small', const Size(320, 680)),
    ('detail-wide', const Size(1280, 720)),
    ('phone-downloads', const Size(360, 760)),
    ('library-empty', const Size(1100, 720)),
  ]) {
    testWidgets('capture $name', (t) async {
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final theme = cineIsleTheme();
      final key = GlobalKey();
      await t.pumpWidget(
        RepaintBoundary(
          key: key,
          child: MaterialApp(
            theme: theme.copyWith(
              textTheme: theme.textTheme.apply(
                fontFamily: 'Microsoft YaHei UI',
              ),
            ),
            debugShowCheckedModeBanner: false,
            home: CineIsleShell(
              controller: _Fixtures(
                firstRun:
                    !name.startsWith('detail') &&
                    !['tasks', 'mobile', 'desktop'].contains(name),
                tasks: name == 'tasks',
              ),
            ),
          ),
        ),
      );
      await t.runAsync(() async {
        final c = t.element(find.byType(CineIsleShell));
        for (final asset in ['assets/isle.webp']) {
          await precacheImage(AssetImage(asset, package: 'cineisle_ui'), c);
        }
      });
      await t.pumpAndSettle();
      final destination = const {
        'mobile-sources': 'sources',
        'phone-downloads': 'downloads',
        'tasks': 'downloads',
        'library-empty': 'library',
      }[name];
      if (destination != null) {
        await t.tap(find.byKey(ValueKey('nav-$destination')));
        await t.pumpAndSettle();
      }
      if (name.endsWith('-settings') || name.endsWith('-network')) {
        if (name.startsWith('mobile')) {
          final shell = t.widget<CineIsleShell>(find.byType(CineIsleShell));
          shell.controller.setProbeParallelism(2);
          await t.pump();
        }
        await t.tap(find.byKey(const Key('open-settings')));
        await t.pumpAndSettle();
        if (name.endsWith('-network')) {
          await t.ensureVisible(
            find.byKey(const Key('settings-plugin-location')),
          );
          await t.pumpAndSettle();
        }
      }
      if (name.startsWith('detail')) {
        final caption = find.byKey(const ValueKey('caption-a-2964'));
        await t.ensureVisible(caption);
        await t.pump();
        await t.tap(caption);
        await t.pumpAndSettle();
      }
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      await t.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 1);
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        await Directory('build/screenshots').create(recursive: true);
        await File('build/screenshots/$name.png')
            .writeAsBytes(bytes!.buffer.asUint8List());
        image.dispose();
      });
      expect(t.takeException(), isNull);
    });
  }
}
