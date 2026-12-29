part of '../cineisle_plugin_engine.dart';

/// Parses only ordinary, public HTML. No JavaScript execution, secondary page
/// loads, media requests, credentials, or persistence take place here.
JsonMap parsePublicDocument(PageRequest request, String body) {
  if (request.rules.documentPlayback == null ||
      request.url.origin != request.manifest.baseUrl.origin ||
      !request.manifest.allowsNavigation(request.url)) {
    throw const SourceException('POLICY_DENIED');
  }
  if (request.isCancelled) throw const SourceException('CANCELLED');
  if (body.length > 2 * 1024 * 1024) {
    throw const SourceException('INVALID_RESPONSE');
  }
  try {
    final page = _PublicPage(request, parser.parse(body));
    page.checkAccess();
    final data = switch (request.operation) {
      'search' => page.search(),
      'detail' => page.detail(),
      'play' => page.play(),
      _ => throw const SourceException('INVALID_ARGUMENT'),
    };
    return {'ok': true, 'data': data};
  } on SourceException {
    rethrow;
  } catch (_) {
    // DOM/selector and JSON exceptions may embed the original document.
    throw const SourceException('PAGE_CHANGED');
  }
}

class _PublicPage {
  _PublicPage(this.request, this.dom);
  final PageRequest request;
  final html.Document dom;
  Uri get page => request.url;
  SourceManifest get source => request.manifest;
  WebRules get rules => request.rules;
  JsonMap get opts => rules.values;

  Never _changed() => throw const SourceException('PAGE_CHANGED');

  String _clean(String? value, [int limit = 200]) {
    final text = (value ?? '')
        .replaceAll(RegExp(r'[\x00-\x1f\x7f-\x9f\s]+'), ' ')
        .trim();
    return text.length <= limit
        ? text
        : String.fromCharCodes(text.runes.take(limit));
  }

  late final visibleText = _visibleText();
  String _visibleText() {
    final root = dom.body;
    if (root == null) return '';
    final parts = StringBuffer();
    void visit(html.Node node, int depth) {
      if (depth > 48 || parts.length > 128000) return;
      if (node is html.Text) {
        parts
          ..write(' ')
          ..write(node.data);
      } else if (node is html.Element &&
          !const {'script', 'style', 'template', 'noscript'}
              .contains(node.localName)) {
        for (final child in node.nodes) {
          visit(child, depth + 1);
        }
      }
    }

    visit(root, 0);
    return _clean(parts.toString(), 128000);
  }

  void checkAccess() {
    final title = _clean(dom.querySelector('title')?.text);
    if (RegExp(r'安全验证|安全检测|人机验证|Just a moment', caseSensitive: false)
            .hasMatch(title) ||
        RegExp('请输入图片中的|完成验证，继续搜索|请完成人机验证').hasMatch(visibleText) ||
        dom.querySelector('#challenge-form, form[action*="captcha"]') != null) {
      throw SourceException('VERIFICATION_REQUIRED', pageUrl: page);
    }
    if (RegExp('请先登录账户|请先登录后观看|登录后观看|请登录后播放|登录后才可播放').hasMatch(visibleText) ||
        dom.querySelector('form input[type="password"]') != null &&
            RegExp('用户登录|会员登录').hasMatch(title)) {
      throw SourceException('LOGIN_REQUIRED', pageUrl: page);
    }
    if (RegExp('访问太频繁|操作过于频繁|请求过于频繁').hasMatch(visibleText)) {
      throw const SourceException('RATE_LIMITED');
    }
    if (RegExp('^403|Access Denied').hasMatch(title))
      throw const SourceException('ACCESS_DENIED');
    if (RegExp('^404|页面不存在').hasMatch(title))
      throw const SourceException('NOT_FOUND');
    if (dom.body == null) _changed();
  }

  html.Element? _pick(html.Element? el, String key) =>
      el == null || opts[key] == null
          ? null
          : el.querySelector(opts[key] as String);

  Uri? _url(String? raw) {
    if (raw == null ||
        raw.isEmpty ||
        raw.length > 8192 ||
        raw.contains(RegExp(r'[\s\\\x00-\x1f]'))) return null;
    try {
      final u = source.baseUrl.resolve(raw);
      if (u.scheme != 'https' ||
          u.port != 443 ||
          u.userInfo.isNotEmpty ||
          u.hasFragment ||
          !u.hasAuthority) return null;
      return u;
    } on FormatException {
      return null;
    }
  }

  Uri? _anchor(html.Element node) {
    final uri = _url(node.attributes['href']);
    return uri != null &&
            uri.origin == page.origin &&
            !uri.hasQuery &&
            source.allowsNavigation(uri)
        ? uri
        : null;
  }

  String? _id(Uri? uri) {
    final prefix = source.detail['prefix'] as String;
    final suffix = opts['detailSuffix'] as String? ?? '';
    if (uri == null ||
        !uri.path.startsWith(prefix) ||
        !uri.path.endsWith(suffix) ||
        uri.path.length <= prefix.length + suffix.length) return null;
    final value =
        uri.path.substring(prefix.length, uri.path.length - suffix.length);
    return rules.validId(value) ? value : null;
  }

  JsonMap _image(html.Element? image, {bool detail = false}) {
    for (final value in [
      for (final k in ['data-original', 'data-src', 'data-lazy-src', 'src'])
        image?.attributes[k],
      if (detail)
        dom.querySelector('meta[property="og:image"]')?.attributes['content'],
    ]) {
      final url = _url(value);
      if (url != null &&
          source.allowsImage(url) &&
          !RegExp(r'(?:^|/)(?:loading(?:pic)?|placeholder|lazyload|default|nopic)(?:[-_.]|$)|\.gif$',
                  caseSensitive: false)
              .hasMatch(url.path)) {
        return {'cover': url.toString()};
      }
    }
    return const {};
  }

  JsonMap search() {
    final records = <String, JsonMap>{};
    final roots = opts['link'] == null
        ? null
        : dom.querySelectorAll(opts['link'] as String).toSet();
    for (final a in dom.querySelectorAll(opts['card'] as String)) {
      final link = _anchor(a);
      final id = _id(link);
      if (id == null || link == null || records.containsKey(id)) continue;
      html.Element? root = a;
      while (root != null && roots != null && !roots.contains(root)) {
        root = root.parent;
      }
      if (root == null) continue;
      final image = _pick(root, 'cover');
      final name = _clean(
          _pick(root, 'name')?.text ?? image?.attributes['alt'] ?? a.text);
      if (name.isEmpty) continue;
      final note = _clean(_pick(root, 'remark')?.text);
      records[id] = {
        'id': id,
        'title': name,
        'detailUrl': link.toString(),
        if (note.isNotEmpty) 'remark': note,
        ..._image(image)
      };
      if (records.length >= 50) break;
    }
    if (records.isEmpty &&
        !RegExp('找到\\s*0\\s*部|暂无相关|没有找到|没有搜索到|没有相关结果|未找到相关')
            .hasMatch(visibleText)) _changed();
    return {
      'page': 1,
      'items': records.values.toList(),
      'hasMore': records.isEmpty ? false : null
    };
  }

  // The rule consists of literal path pieces and exactly three numeric slots.
  // An installed plugin never supplies a regular expression.
  late final _route = RegExp('^' +
      (opts['episodePath'] as String).splitMapJoin(
          RegExp(r'\{(video|line|episode)\}'),
          onMatch: (m) => '(?<${m[1]}>[0-9]{1,20})',
          onNonMatch: RegExp.escape) +
      r'$');

  JsonMap detail() {
    final id = _id(page);
    final heading = _clean(dom.querySelector(opts['heading'] as String)?.text);
    if (id == null || heading.isEmpty) _changed();
    final groups = <String, Map<String, JsonMap>>{};
    var valid = true;
    for (final a in dom.querySelectorAll(opts['episode'] as String)) {
      final uri = _anchor(a);
      final match = uri == null ? null : _route.firstMatch(uri.path);
      if (match == null || uri == null || match.namedGroup('video') != id) {
        valid = false;
        continue;
      }
      final route = match.namedGroup('line')!,
          rawId = match.namedGroup('episode')!;
      // Some sites publish one list, with different providers per episode.
      // Preserve both opaque route fields in the saved episode ID.
      final line = rules.singleList ? 'main' : route;
      final ep = rules.singleList ? '$route-$rawId' : rawId;
      if (rawId == opts['skipEpisode']) continue;
      final title = _clean(opts['labelFromText'] == true
          ? a.text
          : a.attributes['title'] ?? a.text);
      if (title.isEmpty || RegExp('立即播放|开始观看').hasMatch(title)) continue;
      final number = int.tryParse(
          RegExp(r'^(?:第\s*)?(\d{1,6})(?:\s*[集话話](?:完结)?)?(?:\s.*)?$')
                  .firstMatch(title)?[1] ??
              '');
      final list = groups.putIfAbsent(line, () => {});
      list.putIfAbsent(
          ep,
          () => {
                'id': ep,
                'title': title,
                'pageUrl': uri.toString(),
                if (number != null && number > 0) 'number': number
              });
    }
    if (groups.isEmpty) _changed();
    final ordered = groups.keys.toList();
    final preferred = opts['preferredLine'];
    if (preferred is String && ordered.remove(preferred))
      ordered.insert(0, preferred);
    final image = _pick(dom.body, 'poster') ??
        dom
            .querySelectorAll('img[alt]')
            .where((a) => _clean(a.attributes['alt']) == heading)
            .firstOrNull;
    final summary = _clean(_pick(dom.body, 'description')?.text, 500);
    final n = RegExp(r'(?:共|全)\s*(\d+)\s*[集话]|(\d+)集全').firstMatch(visibleText);
    final count = int.tryParse(n?[1] ?? n?[2] ?? '');
    return {
      'id': id,
      'title': heading,
      'detailUrl': page.toString(),
      ..._image(image, detail: true),
      if (summary.isNotEmpty) 'description': summary,
      'complete': valid &&
          (count == null ||
              groups.values.every((list) => list.length == count)),
      'lines': [
        for (final key in ordered)
          {'id': key, 'name': key, 'episodes': groups[key]!.values.toList()}
      ]
    };
  }

  JsonMap play() {
    final route = _route.firstMatch(page.path);
    if (route == null || page.hasQuery) _changed();
    final raw = rules.documentPlayback == 'playerJson'
        ? _publicVideo(route)
        : _frameVideo();
    final url = _url(raw);
    if (url == null ||
        !raw.startsWith('https://') ||
        !source.allowsMedia(url)) {
      throw const SourceException('POLICY_DENIED');
    }
    final ext = url.path.toLowerCase();
    final type = ext.endsWith('.m3u8')
        ? 'hls'
        : ext.endsWith('.mp4')
            ? 'mp4'
            : null;
    if (type == null) throw const SourceException('UNSUPPORTED_MEDIA');
    return {'kind': 'media', 'url': url.toString(), 'type': type};
  }

  String _publicVideo(RegExpMatch route) {
    final start = RegExp(r'^\s*(?:var\s+|window\.)?player_aaaa\s*=\s*');
    final definitions = dom.querySelectorAll('script').where((node) =>
        !node.attributes.containsKey('src') && start.hasMatch(node.text));
    if (definitions.length != 1) _changed();
    var data = definitions.single.text.replaceFirst(start, '').trim();
    if (data.endsWith(';')) data = data.substring(0, data.length - 1);
    if (data.length > 65536) _changed();
    final object = decodeSourceJson(data, maxBytes: 65536);
    if (object['flag'] != 'play' ||
        object['encrypt'] != 0 ||
        object['trysee'] != 0 ||
        object['points'] != 0) {
      throw const SourceException('ACCESS_DENIED');
    }
    if (object['id'].toString() != route.namedGroup('video') ||
        object['sid'].toString() != route.namedGroup('line') ||
        object['nid'].toString() != route.namedGroup('episode')) _changed();
    final url = object['url'];
    if (url is! String || url.isEmpty) throw const SourceException('NO_MEDIA');
    return url;
  }

  String _frameVideo() {
    final urls = <String>[];
    for (final frame in dom.querySelectorAll('iframe[src]')) {
      final uri = _url(frame.attributes['src']);
      if (uri == null ||
          uri.origin != page.origin ||
          uri.path != rules.framePath ||
          !source.allowsNavigation(uri)) continue;
      final values = uri.queryParametersAll['url'];
      if (values == null || values.length != 1) _changed();
      urls.add(values.single);
    }
    if (urls.length != 1) _changed();
    return urls.single;
  }
}
