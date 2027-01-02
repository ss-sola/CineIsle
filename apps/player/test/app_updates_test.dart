import 'dart:io';

import 'package:cineisle/src/app_updates.dart';
import 'package:cineisle/src/release_feed.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pub_semver/pub_semver.dart';

Map<String, Object> _release(
  String tag, {
  bool draft = false,
  bool preview = false,
}) => {
  'tag_name': tag,
  'draft': draft,
  'prerelease': preview,
  'published_at': '2026-10-10T12:00:00Z',
  'body':
      '## 新增功能\n- **提升搜索速度**\n- `APK` [详情](https://example.org)\n\n'
      '![示例图片](https://example.org/image)\n<!-- internal -->',
  'assets': [
    {
      'name': windowsAsset,
      'size': 3,
      'state': 'uploaded',
      'digest': 'sha256:${sha256.convert([1, 2, 3])}',
      'browser_download_url':
          'https://github.com/$repository/releases/download/$tag/$windowsAsset',
    },
  ],
};

class _Feed extends ReleaseFeed {
  String tag = 'v0.10.0';
  String? body;
  int calls = 0;
  @override
  Future<List<AppRelease>> fetch(
    String? name,
    bool previews, {
    Version? installed,
  }) async {
    calls++;
    return parseReleases(
      [
        {..._release(tag), if (body != null) 'body': body!},
      ],
      name,
      previews: previews,
      installed: installed,
    );
  }
}

class _Desktop extends UpdatePlatform {
  @override
  bool get portable => true;
  @override
  bool get managed => true;
  @override
  bool get acceptsUpdates => true;
  @override
  Future<Version> installed() async => Version.parse('0.9.6');
}

void main() {
  test(
    'legacy announcements show the changes without installation appendices',
    () {
      String notes(String body) => parseReleases(
        [
          {..._release('v0.9.7'), 'body': body},
        ],
        windowsAsset,
        previews: false,
      ).single.notes;
      expect(
        notes(
          '### 映屿 0.9.7\n\n- 应用内更新。默认启动时检查。\n'
          '- Windows 正式版使用签名校验更新清单和程序文件。\n'
          '- **片源测速**。测速计算方式。\n- 可以边下边播。\n- 其他细节。\n'
          '\n### 安装与更新\n\n- 安装说明\n<!-- internal -->',
        ),
        '- 应用内更新。\n- **片源测速**。\n- 可以边下边播。',
      );
      expect(
        notes(
          '### 本版更新\r\n- 耳机断开时自动暂停。\r\n'
          '### 选择下载文件\r\n| 平台 | 安装包 |',
        ),
        '- 耳机断开时自动暂停。',
      );
      expect(
        notes('- 原画与增强可随时切换。\n\n<!-- cineisle-release:abc -->'),
        '- 原画与增强可随时切换。',
      );
    },
  );

  test('marker-only releases keep the empty announcement fallback', () {
    final release = {
      ..._release('1.0.0'),
      'body': '<!-- cineisle-release:abc -->',
    };
    expect(
      parseReleases([release], null, previews: false).single.notes,
      '此版本暂无更新说明。',
    );
  });

  testWidgets(
    'narrow history supports GFM tables, code and inert attachments',
    (t) async {
      t.view.physicalSize = const Size(340, 700);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.resetPhysicalSize);
      addTearDown(t.view.resetDevicePixelRatio);
      final feed = _Feed()
        ..body = '''
### 安装包

| 平台 | 类型 |
| --- | --- |
| Android | APK |

```text
CineIsle-Android-arm64-v8a.apk
```

![本地图片](file:///tmp/test.png)
''';
      final service = AppUpdates(
        feed: feed,
        platform: _Desktop(),
        save: (_) {},
        close: () async {},
        available: () => true,
      );
      addTearDown(service.dispose);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(child: UpdateSettings(service)),
          ),
        ),
      );
      service.check(t.element(find.byType(UpdateSettings)), history: true);
      await t.pumpAndSettle();
      expect(find.byType(Table), findsOneWidget);
      expect(
        find.textContaining('CineIsle-Android-', findRichText: true),
        findsOneWidget,
      );
      expect(find.text('本地图片'), findsOneWidget);
      expect(find.byType(Image), findsNothing);
      final list = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(ListView),
      );
      final oldHeight = t.getSize(list).height;
      t.view.physicalSize = const Size(480, 530);
      await t.pumpAndSettle();
      expect(t.getSize(list).height, lessThan(oldHeight));
      expect(t.takeException(), isNull);
      await t.tap(find.text('关闭'));
      await t.pumpAndSettle();
    },
  );

  test('release channels use SemVer and only exact official attachments', () {
    final input = [
      _release('0.9.2'),
      _release('v0.10.0'),
      _release('v2.0.0', draft: true),
      _release('v1.0.0-rc.1', preview: true),
      _release('v1/../test'),
    ];
    final stable = parseReleases(input, windowsAsset, previews: false);
    expect(stable.map((r) => r.version.toString()), ['0.10.0', '0.9.2']);
    expect(stable.first.notes, startsWith('## 新增功能\n- **提升搜索速度**'));
    expect(stable.first.notes, isNot(contains('internal')));
    expect(stable.first.asset!.bytes, 3);
    expect(
      parseReleases(
        input,
        windowsAsset,
        previews: true,
      ).first.version.isPreRelease,
      isTrue,
    );
    final files = input[1]['assets'] as List;
    (files.first as Map)['browser_download_url'] = 'https://evil.example/x';
    expect(
      parseReleases(input, windowsAsset, previews: false).first.asset,
      isNull,
    );
    for (final url in [
      'http://objects.githubusercontent.com/x',
      'https://objects.githubusercontent.com.example.org/x',
      'https://user@objects.githubusercontent.com/x',
      'file:///test',
    ]) {
      expect(allowedReleaseRedirect(Uri.parse(url)), isFalse);
    }
    expect(
      allowedReleaseRedirect(
        Uri.parse('https://release-assets.githubusercontent.com/download'),
      ),
      isTrue,
    );
  });
  test('select four distribution variants only', () {
    for (final abi in ['arm64-v8a', 'x86_64']) {
      expect(androidAsset(27, abi), 'CineIsle-Android-7-8-$abi.apk');
      expect(androidAsset(28, abi), 'CineIsle-Android-$abi.apk');
    }
    expect(androidAsset(35, 'x86'), isNull);
    expect(androidAsset(23, 'arm64-v8a'), isNull);
  });
  test(
    'only verified packages survive truncation, cancellation or corruption',
    () async {
      final folder = await Directory.systemTemp.createTemp('cine-update-');
      addTearDown(() => folder.delete(recursive: true));
      final asset = parseReleases(
        [_release('v1.0.0')],
        windowsAsset,
        previews: false,
      ).single.asset!;
      for (final chunk in [
        [1],
        [1, 2, 4],
        [1, 2, 3, 4],
      ]) {
        await expectLater(
          saveVerified(Stream.value(chunk), asset, folder, (_) {}),
          throwsA(isA<UpdateFailure>()),
        );
        expect(folder.listSync(), isEmpty);
      }
      await expectLater(
        saveVerified(
          Stream.error(const SocketException('cancel')),
          asset,
          folder,
          (_) {},
        ),
        throwsA(isA<SocketException>()),
      );
      expect(folder.listSync(), isEmpty);
      final file = await saveVerified(
        Stream.fromIterable([
          [1],
          [2, 3],
        ]),
        asset,
        folder,
        (_) {},
      );
      expect(await file.readAsBytes(), [1, 2, 3]);
    },
  );
  testWidgets(
    'announcement, skip, manual override, no downgrade, disabled startup',
    (t) async {
      final feed = _Feed();
      Map? saved;
      final service = AppUpdates(
        feed: feed,
        platform: _Desktop(),
        save: (v) => saved = v,
        close: () async {},
        available: () => true,
      );
      addTearDown(service.dispose);
      await t.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(child: UpdateSettings(service)),
          ),
        ),
      );
      final context = t.element(find.byType(UpdateSettings));
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      service.check(context, onLaunch: true);
      await t.pumpAndSettle();
      expect(find.text('发现新版本 v0.10.0'), findsOneWidget);
      expect(find.byType(MarkdownBody), findsOneWidget);
      expect(find.textContaining('提升搜索速度', findRichText: true), findsOneWidget);
      expect(find.text('示例图片'), findsOneWidget);
      expect(find.byType(Image), findsNothing);
      await t.tap(find.text('跳过此版本'));
      await t.pumpAndSettle();
      expect(saved?['skip'], '0.10.0');
      await service.check(context, onLaunch: true);
      await t.pumpAndSettle();
      expect(find.text('立即更新'), findsNothing);
      await t.tap(find.text('检查更新'));
      await t.pumpAndSettle();
      await t.tap(find.text('稍后提醒'));
      await t.pumpAndSettle();
      await t.tap(find.text('更新记录'));
      await t.pumpAndSettle();
      expect(find.byType(MarkdownBody), findsOneWidget);
      expect(find.text('新增功能', findRichText: true), findsOneWidget);
      expect(find.textContaining('**', findRichText: true), findsNothing);
      expect(find.textContaining('APK 详情', findRichText: true), findsOneWidget);
      expect(find.byType(Image), findsNothing);
      await t.tap(find.text('关闭'));
      await t.pumpAndSettle();
      feed.tag = 'v0.9.2';
      await service.check(context, onLaunch: true);
      await t.pumpAndSettle();
      expect(service.newer, isNull);
      await t.tap(find.text('启动时检查更新'));
      await t.pumpAndSettle();
      expect(saved?['startup'], false);
      final count = feed.calls;
      await service.check(context, onLaunch: true);
      expect(feed.calls, count);
      await t.tap(find.text('卸载映屿'));
      await t.pumpAndSettle();
      expect(find.textContaining('保留插件'), findsOneWidget);
      await t.tap(find.text('取消'));
      await t.pumpAndSettle();
    },
  );
}
