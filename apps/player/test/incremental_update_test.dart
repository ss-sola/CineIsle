import 'dart:async';
import 'dart:io';

import 'package:cineisle/src/app_updates.dart';
import 'package:cineisle/src/release_feed.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pub_semver/pub_semver.dart';

const _patch = 'CineIsle-Windows-x64-from-0.9.7.patch';
final _base = Version.parse('0.9.7');
Map<String, Object> _asset(String name, int size) => {
  'name': name,
  'size': size,
  'digest': 'sha256:${'a' * 64}',
  'state': 'uploaded',
  'browser_download_url':
      'https://github.com/$repository/releases/download/v0.9.8/$name',
};

AppRelease _parse(
  List<Map<String, Object>> files, {
  String name = windowsAsset,
  Version? installed,
}) => parseReleases(
  [
    {
      'tag_name': 'v0.9.8',
      'published_at': '2027-01-01T12:00:00Z',
      'draft': false,
      'prerelease': false,
      'body': '### 更新内容\n- **优化播放**',
      'assets': files,
    },
  ],
  name,
  previews: false,
  installed: installed ?? _base,
).single;

class _Folder extends Fake implements Directory {
  bool discarded = false;
  @override
  Future<Directory> delete({bool recursive = false}) async {
    discarded = true;
    return this;
  }
}

class _Package extends Fake implements File {
  _Package(this.parent, this.name);
  @override
  final Directory parent;
  final String name;
}

class _Platform extends UpdatePlatform {
  final folders = <_Folder>[];
  bool invalidBase = false;
  Completer<void>? checking;
  String? installedName;
  @override
  bool get portable => true;
  @override
  bool get acceptsUpdates => true;
  @override
  Future<Version> installed() async => _base;
  @override
  Future<Directory> staging() async {
    final folder = _Folder();
    folders.add(folder);
    return folder;
  }

  @override
  Future<File> preparePatch(
    File patch,
    AppRelease release,
    bool Function() cancelled,
  ) async {
    if (checking != null) await checking!.future;
    if (cancelled()) throw const UpdateFailure('下载已取消。');
    if (invalidBase) throw const UpdateFailure('基线不一致');
    return patch;
  }

  @override
  Future<void> launch(
    File? update,
    Version? version,
    Future<void> Function() close,
  ) async {
    installedName = (update as _Package).name;
  }
}

class _Feed extends ReleaseFeed {
  final names = <String>[];
  Completer<void>? pending;
  bool brokenPatch = false;
  @override
  Future<List<AppRelease>> fetch(
    String? name,
    bool previews, {
    Version? installed,
  }) async => [
    _parse([
      _asset(windowsAsset, 32 << 20),
      _asset(_patch, 5 << 20),
    ], installed: installed),
  ];
  @override
  Future<File> download(
    ReleaseAsset asset,
    Directory folder,
    void Function(int) progress,
  ) async {
    final name = asset.url.pathSegments.last;
    names.add(name);
    if (pending != null) await pending!.future;
    if (brokenPatch && name == _patch) throw const UpdateFailure('校验失败');
    progress(asset.bytes);
    return _Package(folder, name);
  }

  @override
  void cancel() {
    if (pending?.isCompleted == false) pending!.complete();
  }
}

void main() {
  test('selects only the installed version, SDK tier and ABI', () {
    final name = androidAsset(26, 'arm64-v8a')!;
    const selected = 'CineIsle-Android-7-8-arm64-v8a-from-0.9.7.patch';
    final assets = [
      _asset(name, 12000),
      _asset('CineIsle-Android-arm64-v8a-from-0.9.7.patch', 200),
      _asset('CineIsle-Android-7-8-x86_64-from-0.9.7.patch', 300),
      _asset(selected, 1000),
    ];
    expect(_parse(assets, name: name).patch?.url.pathSegments.last, selected);
    expect(
      _parse(assets, name: name, installed: Version.parse('0.9.6')).patch,
      isNull,
    );
    expect(
      _parse(assets, name: name, installed: Version.parse('0.9.8')).patch,
      isNull,
    );
    expect(_parse(assets.sublist(1), name: name).patch, isNull);
  });

  test('ambiguous, invalid, redirected or oversized patches keep the full installer', () {
    final good = _asset(_patch, 1000);
    for (final options in [
      [good, good],
      [_asset(_patch, 12000)],
      [_asset(_patch, 0)],
      [
        {...good, 'state': 'draft'},
      ],
      [
        {...good, 'browser_download_url': 'https://example.org/patch'},
      ],
      [
        {...good, 'digest': 'invalid'},
      ],
    ]) {
      final release = _parse([_asset(windowsAsset, 12000), ...options]);
      expect(release.patch, isNull);
      expect(release.asset?.bytes, 12000);
    }
  });

  late _Feed feed;
  late _Platform platform;
  Future<void> open(WidgetTester t, {bool automatic = false}) async {
    feed = _Feed();
    platform = _Platform();
    final service = AppUpdates(
      feed: feed,
      platform: platform,
      save: (_) {},
      close: () async {},
      available: () => true,
      saved: {'automatic': automatic},
    );
    addTearDown(service.dispose);
    await t.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: UpdateSettings(service)),
        ),
      ),
    );
    service.check(t.element(find.byType(UpdateSettings)));
    await t.pumpAndSettle();
  }

  testWidgets(
    'shows only selected size and waits for installation confirmation',
    (t) async {
      await open(t, automatic: true);
      expect(find.text('增量更新  ·  5.0 MB'), findsOneWidget);
      expect(find.textContaining('32.0 MB'), findsNothing);
      expect(find.textContaining('节省'), findsNothing);
      expect(find.textContaining('%'), findsNothing);
      expect(feed.names, [_patch]);
      expect(platform.installedName, isNull);
      await t.tap(find.text('重启并安装'));
      await t.pumpAndSettle();
      expect(platform.installedName, _patch);
    },
  );

  for (final badBase in [true, false]) {
    testWidgets('failed patch falls back just once, invalidBase=$badBase', (
      t,
    ) async {
      await open(t);
      platform.invalidBase = badBase;
      feed.brokenPatch = !badBase;
      await t.tap(find.text('立即更新'));
      await t.pumpAndSettle();
      expect(feed.names, [_patch, windowsAsset]);
      expect(platform.folders.first.discarded, isTrue);
      expect(find.text('完整更新  ·  32.0 MB'), findsOneWidget);
      expect(find.textContaining('5.0 MB'), findsNothing);
      expect(find.textContaining('节省'), findsNothing);
      await t.tap(find.text('重启并安装'));
      await t.pumpAndSettle();
      expect(platform.installedName, windowsAsset);
    });
  }

  testWidgets('cancelling a patch never starts a full download', (t) async {
    await open(t);
    feed.pending = Completer<void>();
    await t.tap(find.text('立即更新'));
    await t.pump();
    await t.tap(find.text('取消下载'));
    await t.pumpAndSettle();
    expect(find.text('下载已取消。'), findsOneWidget);
    expect(feed.names, [_patch]);
    expect(platform.folders.single.discarded, isTrue);
    expect(platform.installedName, isNull);
  });

  testWidgets(
    'cancel during preflight discards staging without full fallback',
    (t) async {
      await open(t);
      platform.checking = Completer<void>();
      await t.tap(find.text('立即更新'));
      await t.pump();
      expect(find.text('正在校验增量更新…'), findsOneWidget);
      await t.tap(find.text('取消下载'));
      platform.checking!.complete();
      await t.pumpAndSettle();
      expect(find.text('下载已取消。'), findsOneWidget);
      expect(feed.names, [_patch]);
      expect(platform.folders.single.discarded, isTrue);
      expect(platform.installedName, isNull);
    },
  );
}
