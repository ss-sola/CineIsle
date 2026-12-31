import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_plugin_engine/cineisle_plugin_engine.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import 'windows_frame.dart';
import 'public_reader.dart';

enum SiteVisit {
  verification('原站验证', retry: true),
  loginRequired('原站登录', retry: true),
  login('原站登录'),
  playback('原站播放');

  const SiteVisit(this.title, {this.retry = false});
  final String title;
  final bool retry;
}

/// Only validated plugin rules may request a page. The browser never executes
/// plugin-supplied code and only navigates to the declared HTTPS origin.
class BrowserReader {
  BrowserReader(this.appDirectory) {
    PlatformInAppWebViewController.debugLoggingSettings.enabled = false;
    PlatformWebViewEnvironment.debugLoggingSettings.enabled = false;
  }
  final Directory appDirectory;
  final _documents = PublicDocumentReader();
  void close() => _documents.close();
  void dropIdleConnections() => _documents.dropIdleConnections();
  final _profiles = <String, Future<WebViewEnvironment?>>{};
  bool _presenting = false, _clearing = false;
  int _reading = 0;

  Future<WebViewEnvironment?> _environment(SourceManifest m) async {
    if (!Platform.isWindows) return null;
    if (!RegExp(r'^[a-z][a-z0-9.-]+$').hasMatch(m.id)) {
      throw const SourceException('POLICY_DENIED');
    }
    final result = _profiles.putIfAbsent(
      m.id,
      () => WebViewEnvironment.create(
        settings: WebViewEnvironmentSettings(
          userDataFolder: '${appDirectory.path}/site-sessions/${m.id}',
        ),
      ),
    );
    try {
      return await result;
    } catch (_) {
      if (identical(_profiles[m.id], result)) _profiles.remove(m.id);
      throw const SourceException('UNAVAILABLE');
    }
  }

  /// This only affects WebViews owned by CineIsle. No cookie value is ever
  /// requested from the browser or supplied to the media gateway.
  Future<void> clearCookies(Iterable<SourceManifest> sites) async {
    if (_presenting || _clearing || _reading != 0) {
      throw const SourceException('UNAVAILABLE');
    }
    _clearing = true;
    try {
      if (Platform.isWindows) {
        for (final m in sites) {
          if (m.type != 'web') continue;
          final env = await _environment(m);
          if (env == null ||
              !await CookieManager.instance(webViewEnvironment: env)
                  .deleteAllCookies()) {
            throw const SourceException('UNAVAILABLE');
          }
        }
      } else {
        // Android returns false when there were no cookies to remove.
        await CookieManager.instance().deleteAllCookies();
      }
    } finally {
      _clearing = false;
    }
  }

  Future<bool> present(
    BuildContext context,
    SourceManifest site,
    Uri entry, {
    required SiteVisit visit,
  }) async {
    if (_presenting || _clearing || !allowsSitePage(site, entry)) return false;
    _presenting = true;
    try {
      final env = await _environment(site);
      if (!context.mounted) return false;
      return await Navigator.of(context).push<bool>(
            MaterialPageRoute<bool>(
              fullscreenDialog: true,
              builder: (_) => _OriginalSitePage(
                site: site,
                entry: entry,
                environment: env,
                visit: visit,
              ),
            ),
          ) ??
          false;
    } finally {
      _presenting = false;
    }
  }

  Future<Map<String, dynamic>> read(PageRequest request) async {
    if (_clearing) throw const SourceException('CANCELLED');
    _reading++;
    try {
      if (request.rules.documentPlayback != null) {
        return await _documents.read(request);
      }
      return await _read(request);
    } finally {
      _reading--;
    }
  }

  Future<Map<String, dynamic>> _read(PageRequest request) async {
    final uri = request.url;
    if (!allowsSitePage(request.manifest, uri))
      throw const SourceException('POLICY_DENIED');
    final env = await _environment(request.manifest);
    if (request.isCancelled) throw const SourceException('CANCELLED');
    final ready = Completer<InAppWebViewController>();
    bool finished = false, mainDocumentFailed = false;
    void check() {
      if (request.isCancelled || finished)
        throw const SourceException('CANCELLED');
      if (mainDocumentFailed) throw const SourceException('UNAVAILABLE');
    }

    Future<T> guarded<T>(Future<T> action) async {
      check();
      return Future.any<T>([
        action,
        request.cancelled.then<T>(
          (_) => throw const SourceException('CANCELLED'),
        ),
      ]);
    }

    final view = HeadlessInAppWebView(
      webViewEnvironment: env,
      initialUrlRequest: URLRequest(url: WebUri(uri.toString())),
      initialSettings: siteSettings(playing: request.operation == 'play'),
      initialUserScripts: UnmodifiableListView<UserScript>([
        UserScript(
          injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
          source: "document.addEventListener('play',e=>{if(e.target instanceof HTMLMediaElement){e.target.muted=true}},true);",
        ),
      ]),
      // Do not treat the OS network error document as content from a
      // plugin. Subresource failures and real HTTP responses (including
      // first-party login or verification pages) keep their usual handling.
      onReceivedError: (c, resource, error) {
        if (!finished &&
            resource.isForMainFrame == true &&
            error.type != WebResourceErrorType.CANCELLED) {
          mainDocumentFailed = true;
        }
      },
      onWebViewCreated: (c) {
        if (!ready.isCompleted) ready.complete(c);
      },
      onPermissionRequest: (c, r) async => PermissionResponse(
        resources: r.resources,
        action: PermissionResponseAction.DENY,
      ),
      onCreateWindow: (c, r) async => false,
      shouldOverrideUrlLoading: (c, a) async {
        final target = Uri.tryParse(a.request.url?.toString() ?? '');
        if (finished ||
            request.isCancelled ||
            target == null ||
            !allowsSitePage(request.manifest, target)) {
          return NavigationActionPolicy.CANCEL;
        }
        return NavigationActionPolicy.ALLOW;
      },
    );
    try {
      // Disposal must follow run(), even if the outer registry has already
      // returned CANCELLED. A just-created view ignores disposal until it runs.
      check();
      await view.run();
      check();
      final c = await guarded(ready.future);
      for (int i = 0; ; i++) {
        check();
        final current = await guarded(c.getUrl());
        if (current != null && current.scheme == 'https') {
          final actual = Uri.parse(current.toString());
          if (!allowsSitePage(request.manifest, actual)) {
            throw const SourceException('POLICY_DENIED');
          }
          final redirect = siteRedirect(
            request.manifest,
            uri,
            actual,
            rules: request.rules,
          );
          if (redirect != null) throw redirect;
          if (sameRequestPage(uri, actual)) {
            Object? raw;
            try {
              check();
              raw = await guarded(c.evaluateJavascript(source: request.script));
            } on SourceException {
              rethrow;
            } catch (_) {
              check();
            }
            check();
            if (raw != null && raw != 'null' && raw != '') {
              final r = decodePageResponse(raw);
              if (!PageRequest.pending(r)) return r;
            }
          }
        }
        await guarded(
          Future<void>.delayed(Duration(milliseconds: i < 12 ? 130 : 320)),
        );
      }
    } on SourceException {
      rethrow;
    } catch (_) {
      throw const SourceException('UNAVAILABLE');
    } finally {
      finished = true;
      try {
        await view.dispose().timeout(const Duration(seconds: 2));
      } catch (_) {}
    }
  }
}

/// Both foreground and background WebViews use the same first-party store.
/// Android's incognito implementation deletes *all* application WebView
/// cookies, including challenges that a different source is currently solving.
InAppWebViewSettings siteSettings({bool playing = false}) =>
    InAppWebViewSettings(
      javaScriptEnabled: true,
      javaScriptCanOpenWindowsAutomatically: false,
      supportMultipleWindows: true,
      mediaPlaybackRequiresUserGesture: !playing,
      allowsInlineMediaPlayback: true,
      allowFileAccess: false,
      allowContentAccess: false,
      allowFileAccessFromFileURLs: false,
      allowUniversalAccessFromFileURLs: false,
      thirdPartyCookiesEnabled: false,
      useShouldOverrideUrlLoading: true,
      disableContextMenu: true,
      isInspectable: false,
      saveFormData: false,
      allowsLinkPreview: false,
      geolocationEnabled: false,
      cacheEnabled: false,
      incognito: false,
    );

bool allowsSitePage(SourceManifest m, Uri? page) =>
    m.type == 'web' &&
    page != null &&
    page.scheme == 'https' &&
    page.host == m.baseUrl.host &&
    m.allowsNavigation(page.removeFragment());

bool sameRequestPage(Uri expected, Uri actual) {
  if (actual.path != expected.path ||
      actual.origin != expected.origin ||
      actual.hasFragment)
    return false;
  if (actual.query == expected.query) return true;
  // A form can encode a space as "+" or "%20". Do not accept extra keys
  // or repeated parameters; they may change the effective destination.
  try {
    final a = actual.queryParametersAll, e = expected.queryParametersAll;
    return a.length == e.length &&
        e.keys.every(
          (key) =>
              e[key]!.length == 1 &&
              a[key]?.length == 1 &&
              e[key]!.single == a[key]!.single,
        );
  } on FormatException {
    return false;
  }
}

SourceException? siteRedirect(
  SourceManifest m,
  Uri original,
  Uri current, {
  required WebRules rules,
}) {
  if (!allowsSitePage(m, original) || !allowsSitePage(m, current)) {
    return const SourceException('POLICY_DENIED');
  }
  if (rules.loginPath != null && current.path == rules.loginPath) {
    return SourceException('LOGIN_REQUIRED', pageUrl: original);
  }
  if (rules.captchaPaths.contains(current.path)) {
    return SourceException('VERIFICATION_REQUIRED', pageUrl: original);
  }
  return null;
}

/// Native original-site interaction only. No inspector, JS bridge handlers,
/// DOM reads, URL logging, cookie export or background form submission here.
/// Returning true means "perform one retry", never "login succeeded".
class _OriginalSitePage extends StatefulWidget {
  const _OriginalSitePage({
    required this.site,
    required this.entry,
    required this.environment,
    required this.visit,
  });
  final SourceManifest site;
  final Uri entry;
  final WebViewEnvironment? environment;
  final SiteVisit visit;
  @override
  State<_OriginalSitePage> createState() => _OriginalSitePageState();
}

class _OriginalSitePageState extends State<_OriginalSitePage> {
  bool _loading = true, _blocked = false;
  bool _navigated = false;
  int _revision = 0;
  String? _error;

  bool _accept(WebUri? url) =>
      url != null &&
      url.isValidUri &&
      allowsSitePage(widget.site, Uri.tryParse(url.toString()));
  void _fail(String message) {
    if (mounted && !_blocked) {
      setState(() {
        _error = message;
        _blocked = true;
        _loading = false;
      });
    }
  }

  void _restart() {
    setState(() {
      _revision++;
      _loading = true;
      _error = null;
      _blocked = false;
      _navigated = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.visit.title;
    final site = widget.site;
    final revision = _revision;
    bool active() => mounted && revision == _revision && !_blocked;
    return Scaffold(
      appBar: AppBar(
        leading: CloseButton(onPressed: () => Navigator.pop(context, false)),
        titleSpacing: 0,
        title: WindowsFrame.dragRegion(
          SizedBox(
            height: kToolbarHeight,
            width: double.infinity,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '$title · ${site.name}',
                  style: const TextStyle(fontSize: 16),
                ),
                Text(
                  site.baseUrl.host,
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ),
              ],
            ),
          ),
        ),
        actions: [
          IconButton(
            onPressed: _restart,
            icon: const Icon(Icons.refresh),
            tooltip: '重新打开原站',
          ),
          TextButton(
            onPressed: _blocked ? null : () => Navigator.pop(context, true),
            child: Text(widget.visit.retry ? '完成并重试' : '完成'),
          ),
          if (WindowsFrame.enabled) const SizedBox(width: WindowsFrame.width),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(2),
          child: _loading
              ? const LinearProgressIndicator(minHeight: 2)
              : const SizedBox(height: 2),
        ),
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (widget.visit != SiteVisit.playback &&
                MediaQuery.sizeOf(context).height > 480 &&
                MediaQuery.viewInsetsOf(context).bottom == 0)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 10,
                ),
                child: Text(
                  widget.visit.retry
                      ? '请在原站完成操作，再点右上角重试。映屿不读取密码和验证码。'
                      : '仅在原站输入账号信息。登录状态由应用内浏览器保留。',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            Expanded(
              child: _blocked
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(18),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(_error!, textAlign: TextAlign.center),
                            const SizedBox(height: 12),
                            OutlinedButton(
                              onPressed: _restart,
                              child: const Text('重新打开原站'),
                            ),
                          ],
                        ),
                      ),
                    )
                  : InAppWebView(
                      key: ValueKey(_revision),
                      webViewEnvironment: widget.environment,
                      // Register navigation and error callbacks before the
                      // first request, including on WebView2.
                      onWebViewCreated: (c) async {
                        if (!active()) return;
                        try {
                          await c.loadUrl(
                            urlRequest: URLRequest(
                              url: WebUri(widget.entry.toString()),
                            ),
                          );
                        } catch (_) {
                          if (active()) _fail('无法打开原站，请重新加载。');
                        }
                      },
                      initialSettings: siteSettings(),
                      onPermissionRequest: (c, r) async => PermissionResponse(
                        resources: r.resources,
                        action: PermissionResponseAction.DENY,
                      ),
                      onCreateWindow: (c, r) async => false,
                      shouldOverrideUrlLoading: (c, action) async {
                        if (!active() || !_accept(action.request.url)) {
                          if (active() && action.isForMainFrame) {
                            _fail('已阻止跳转到片源以外的网站。');
                          }
                          return NavigationActionPolicy.CANCEL;
                        }
                        return NavigationActionPolicy.ALLOW;
                      },
                      onLoadStart: (c, url) async {
                        if (!active() ||
                            !_navigated &&
                                (url == null ||
                                    url.toString() == 'about:blank'))
                          return;
                        _navigated = true;
                        if (!_accept(url)) {
                          _fail('只允许在此片源的 HTTPS 页面操作。');
                          try {
                            await c.stopLoading();
                          } catch (_) {}
                        } else if (!_loading) {
                          setState(() => _loading = true);
                        }
                      },
                      onLoadStop: (c, url) async {
                        if (!active() ||
                            !_navigated &&
                                (url == null ||
                                    url.toString() == 'about:blank'))
                          return;
                        if (!_accept(url)) {
                          _fail('未能确认原站地址，请重新打开。');
                          return;
                        }
                        setState(() => _loading = false);
                      },
                      onReceivedError: (c, r, e) {
                        // HTTP 403 can itself be the real challenge form. Do not
                        // replace it with an HTTP status error screen.
                        if (active() &&
                            r.isForMainFrame == true &&
                            e.type != WebResourceErrorType.CANCELLED) {
                          _fail('无法载入原站，请检查网络后重试。');
                        }
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
