import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_inappwebview_windows/flutter_inappwebview_windows.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:cineisle/src/web_reader.dart';
import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_plugin_engine/cineisle_plugin_engine.dart';

WebRules fixtureRules(String name) => InstalledPlugin.parse(
  File('../../plugins/$name/plugin.json').readAsStringSync(),
).rules!;
void main() {
  SourceManifest load(String plugin) => SourceManifest.parse(
    File('../../plugins/$plugin/manifest.json').readAsStringSync(),
  );

  test('foreground and headless use the first-party store without cross-site cookies', () {
    for (final playing in [true, false]) {
      final s = siteSettings(playing: playing);
      expect(s.incognito, isFalse);
      expect(s.thirdPartyCookiesEnabled, isFalse);
      expect(s.allowFileAccess, isFalse);
      expect(s.saveFormData, isFalse);
      expect(s.allowContentAccess, isFalse);
      expect(s.javaScriptCanOpenWindowsAutomatically, isFalse);
      expect(s.isInspectable, isFalse);
      expect(s.mediaPlaybackRequiresUserGesture, !playing);
    }
  });
  test('known challenge redirects are scoped to the original operation', () {
    final cyc = load('cycani'), mute = load('mutedm');
    final original = cyc.baseUrl.resolve('/anime/2964/play/1?from=cychub');
    final loggedOut = siteRedirect(
      cyc,
      original,
      cyc.baseUrl.resolve('/login?next=123'),
      rules: fixtureRules('cycani'),
    );
    expect(loggedOut?.code, 'LOGIN_REQUIRED');
    expect(loggedOut?.pageUrl, original);
    final search = mute.baseUrl.resolve('/search?q=a+b');
    expect(
      siteRedirect(
        mute,
        search,
        mute.baseUrl.resolve('/captcha/verify'),
        rules: fixtureRules('mutedm'),
      )?.code,
      'VERIFICATION_REQUIRED',
    );
    expect(
      siteRedirect(
        mute,
        search,
        mute.baseUrl.resolve('/other'),
        rules: fixtureRules('mutedm'),
      ),
      isNull,
    );
    expect(
      sameRequestPage(search, mute.baseUrl.resolve('/search?q=a%20b')),
      isTrue,
    );
    expect(
      sameRequestPage(search, mute.baseUrl.resolve('/search?q=a+b&q=a+b')),
      isFalse,
    );
    expect(
      sameRequestPage(search, mute.baseUrl.resolve('/search?q=a+b#different')),
      isFalse,
    );
    expect(
      sameRequestPage(search, mute.baseUrl.resolve('/search?q=another')),
      isFalse,
    );
    for (final bad in [
      'http://www.mutedm.com/login',
      'javascript:void(0)',
      'file:///page',
      'https://www.mutedm.com:8443/login',
      'https://www.mutedm.com.example.org/',
      'https://a@www.mutedm.com/login',
      'https://www.cycani.org/login',
    ]) {
      final uri = Uri.parse(bad);
      expect(allowsSitePage(mute, uri), isFalse);
      expect(
        siteRedirect(mute, search, uri, rules: fixtureRules('mutedm'))?.code,
        'POLICY_DENIED',
      );
    }
  });

  testWidgets(
    'cancel startup without launching any network or native browser',
    (tester) async {
      WindowsInAppWebViewPlatform.registerWith();
      const prefix = 'com.pichillilorenzo/flutter_';
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(
        const MethodChannel(prefix + 'webview_environment'),
        (call) async => true,
      );
      final startup = Completer<void>();
      var started = 0, disposed = 0;
      messenger.setMockMethodCallHandler(
        const MethodChannel(prefix + 'headless_inappwebview'),
        (call) async {
          if (call.method == 'run') {
            started++;
            messenger.setMockMethodCallHandler(
              MethodChannel(
                prefix + 'headless_inappwebview_' + call.arguments['id'],
              ),
              (next) async {
                if (next.method == 'dispose') disposed++;
                return true;
              },
            );
            await startup.future;
          }
          return true;
        },
      );
      final reader = BrowserReader(Directory.current);
      final m = SourceManifest.fromJson(
        jsonDecode(
          File('../../plugins/cycani/manifest.json').readAsStringSync(),
        ),
      );
      final registry = SourceRegistry(
        providers: [
          WebSourceProvider(
            manifest: m,
            rules: fixtureRules("cycani"),
            readPage: reader.read,
          ),
        ],
      );
      final stream = registry.search('demo').toList();
      await tester.pump();
      expect(
        PlatformInAppWebViewController.debugLoggingSettings.enabled,
        isFalse,
      );
      expect(PlatformWebViewEnvironment.debugLoggingSettings.enabled, isFalse);
      registry.cancelSearch();
      await tester.pump();
      startup.complete();
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      expect(await stream, isEmpty);
      registry.dispose();
      expect(started, 1);
      expect(disposed, 1);
    },
    skip: !Platform.isWindows,
  );
}
