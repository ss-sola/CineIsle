import 'dart:math';
import 'package:xml/xml.dart';
import 'package:cineisle_core/cineisle_core.dart';

Never _invalid() => throw const SourceException('UNSUPPORTED_MEDIA');
Never _denied() => throw const SourceException('POLICY_DENIED');

/// A small VOD-only DASH profile. The host turns fixed-duration AVC/AAC
/// segments into local fMP4 HLS, so the decoder never parses an external MPD.
/// No dynamic manifests, BaseURL, XLink or variable template expressions.
/// The player rejects protected manifests. Only an explicit download may
/// enumerate their opaque segments. Protection metadata is never forwarded.
String staticDashToHls(
  String source,
  Uri base,
  Uri Function(Uri) register,
  Uri Function(String) storeList, {
  void Function()? onProtectedDownload,
}) {
  final archive = onProtectedDownload != null &&
      source.length <= 65536 &&
      source.contains('<ContentProtection');
  if (source.length > 65536 ||
      base.hasQuery ||
      base.hasFragment ||
      source.contains('&') ||
      source.contains('\x00') ||
      RegExp(
        archive
            ? r'<!\s*(?:DOCTYPE|ENTITY|\[)|xlink:|xmlns:(?!cenc\s*=)'
            : r'<!\s*(?:DOCTYPE|ENTITY|\[)|xlink:|ContentProtection|pssh|xmlns:',
        caseSensitive: false,
      ).hasMatch(source) ||
      '<'.allMatches(source).length > 256) _invalid();
  try {
    final root = XmlDocument.parse(source).rootElement;
    if (archive) onProtectedDownload();
    void checkChildren(XmlElement e, Set<String> allowed) {
      if (e.childElements.any((n) => !allowed.contains(n.name.qualified)))
        _invalid();
    }

    String need(XmlElement e, String key) => e.getAttribute(key) ?? _invalid();
    int positive(XmlElement e, String key, int max) {
      final v = int.tryParse(need(e, key));
      if (v == null || v <= 0 || v > max) _invalid();
      return v;
    }

    if (root.name.qualified != 'MPD' ||
        need(root, 'type') != 'static' ||
        root.getAttribute('xmlns') != 'urn:mpeg:dash:schema:mpd:2011')
      _invalid();
    checkChildren(root, {'Period'});
    final duration = RegExp(
      r'^PT(?:(\d{1,2})H)?(?:(\d{1,3})M)?(?:(\d{1,5}(?:\.\d{1,6})?)S)?$',
    ).firstMatch(need(root, 'mediaPresentationDuration'));
    if (duration == null) _invalid();
    final seconds = int.parse(duration[1] ?? '0') * 3600 +
        int.parse(duration[2] ?? '0') * 60 +
        double.parse(duration[3] ?? '0');
    if (seconds <= 0 || seconds > 14400) _invalid();
    final period = root.childElements.single;
    if (!const {null, 'PT0S', 'PT0.0S'}.contains(period.getAttribute('start')))
      _invalid();
    checkChildren(period, {'AdaptationSet'});
    final tracks = <String, String>{};
    int bandwidth = 0;
    for (final set in period.childElements) {
      checkChildren(set, {
        'SegmentTemplate',
        'Representation',
        if (archive) 'ContentProtection'
      });
      final kind = switch (need(set, 'mimeType')) {
        'video/mp4' => 'video',
        'audio/mp4' => 'audio',
        _ => _invalid(),
      };
      if (tracks.containsKey(kind)) _invalid();
      final template = set.findElements('SegmentTemplate').single;
      if (template.childElements.isNotEmpty ||
          need(template, 'initialization') != r'$RepresentationID$/init.mp4' ||
          need(template, 'media') != r'$RepresentationID$/seg-$Number$.m4s' ||
          need(template, 'startNumber') != '1' ||
          template.getAttribute('presentationTimeOffset') != null) _invalid();
      final step = positive(template, 'duration', 1800000000) /
          positive(template, 'timescale', 10000000);
      if (step < 1 || step > 60) _invalid();
      final count = (seconds / step - 1e-8).ceil();
      if (count < 1 || count > 4096) _invalid();
      var lowest = 100000001;
      String? path;
      for (final rep in set.findElements('Representation')) {
        checkChildren(rep,
            {'AudioChannelConfiguration', if (archive) 'ContentProtection'});
        final id = need(rep, 'id');
        final codec = need(rep, 'codecs');
        if (!RegExp(r'^[a-zA-Z0-9_-]{1,32}(?:/[a-zA-Z0-9_-]{1,32}){0,3}$')
            .hasMatch(id)) {
          _denied();
        }
        final playable = kind == 'video'
            ? RegExp(r'^avc1\.[0-9a-fA-F]{6}$').hasMatch(codec)
            : codec == 'mp4a.40.2';
        final rate = positive(rep, 'bandwidth', 100000000);
        if (playable && rate < lowest) {
          path = id;
          lowest = rate;
        }
      }
      if (path == null) _invalid();
      bandwidth += lowest;
      Uri media(String part) => register(base.resolve('$path/$part'));
      final list = StringBuffer('#EXTM3U\n#EXT-X-VERSION:7\n')
        ..writeln('#EXT-X-PLAYLIST-TYPE:VOD')
        ..writeln('#EXT-X-TARGETDURATION:${step.ceil()}')
        ..writeln('#EXT-X-MEDIA-SEQUENCE:1')
        ..writeln('#EXT-X-MAP:URI="${media('init.mp4')}"');
      for (var i = 0; i < count; i++) {
        final length = min(step, seconds - i * step);
        list
          ..writeln('#EXTINF:${length.toStringAsFixed(6)},')
          ..writeln(media('seg-${i + 1}.m4s'));
      }
      list.writeln('#EXT-X-ENDLIST');
      tracks[kind] = list.toString();
    }
    final video = tracks['video'] ?? _invalid();
    final audio = tracks['audio'];
    if (audio == null) return video;
    return '#EXTM3U\n#EXT-X-VERSION:7\n'
        '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="main",NAME="Original",'
        'DEFAULT=YES,AUTOSELECT=YES,URI="${storeList(audio)}"\n'
        '#EXT-X-STREAM-INF:BANDWIDTH=$bandwidth,AUDIO="main"\n'
        '${storeList(video)}\n';
  } on SourceException {
    rethrow;
  } catch (_) {
    _invalid();
  }
}
