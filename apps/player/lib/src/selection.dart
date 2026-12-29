import 'dart:async';

import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_downloads/cineisle_downloads.dart';
import 'package:cineisle_plugin_engine/cineisle_plugin_engine.dart';

typedef _Selection = (String, String, String, String);
typedef _Prepared = ({MediaTarget? media, SourceException? error});

/// The selected episode or the next verified alternative. Holds one public,
/// short-lived metadata response. It never requests an HLS list or video.
final class SelectedEpisodeResolver {
  SelectedEpisodeResolver(this.registry);
  final SourceRegistry registry;
  _Selection? _key;
  SourceProvider? _provider;
  Future<_Prepared>? _pending;
  Timer? _expiry;
  ({_Selection key, SourceProvider provider, MediaTarget media, Stopwatch age})?
  _playing;

  void released() {
    _playing = null;
  }

  void promoted(
    String source,
    String video,
    String line,
    String episode,
    MediaTarget? media,
  ) {
    _playing = null;
    if (media == null || !registry.isEnabled(source)) return;
    _playing = (
      key: (source, video, line, episode),
      provider: registry.provider(source),
      media: media,
      age: Stopwatch()..start(),
    );
  }

  MediaTarget? takeForDownload(
    String source,
    String video,
    String line,
    String episode,
  ) {
    final current = _playing;
    if (current == null || current.key != (source, video, line, episode))
      return null;
    // Single-use. A failed or expired address must be resolved again on retry.
    _playing = null;
    if (current.age.elapsed >= const Duration(minutes: 8) ||
        !registry.isEnabled(source) ||
        !identical(current.provider, registry.provider(source)) ||
        current.media.isExpired(margin: const Duration(seconds: 15)))
      return null;
    current.media.validateFor(current.provider.manifest);
    return current.media;
  }

  void clear() {
    if (_pending != null) registry.cancelPlayback();
    _forget();
  }

  void _forget() {
    _expiry?.cancel();
    _expiry = null;
    _pending = null;
    _key = null;
    _provider = null;
  }

  void prepare(String source, String video, String line, String episode) {
    final key = (source, video, line, episode);
    if (_key == key &&
        registry.isEnabled(source) &&
        identical(_provider, registry.provider(source)))
      return;
    clear();
    if (!registry.isEnabled(source)) return;
    final provider = registry.provider(source);
    if (provider is! WebSourceProvider ||
        provider.rules.documentPlayback == null ||
        !provider.autoSearch ||
        !provider.manifest.supportsPlayback)
      return;
    _key = key;
    _provider = provider;
    PublicHttp.mark('prepare-selected');
    _pending = registry
        .play(source, videoId: video, lineId: line, episodeId: episode)
        .then<_Prepared>(
          (media) {
            PublicHttp.mark('selected-ready');
            return (media: media, error: null);
          },
          onError: (Object error) {
            return (
              media: null,
              error: error is SourceException
                  ? error
                  : const SourceException('UNAVAILABLE'),
            );
          },
        );
    _expiry = Timer(const Duration(seconds: 25), clear);
  }

  /// Borrow only the pending result for the exact episode. Consumption by
  /// normal playback, expiry and a provider change invalidate this request.
  Future<MediaTarget?> peek(
    String source,
    String video,
    String line,
    String episode,
  ) async {
    final pending = _pending;
    if (pending == null || _key != (source, video, line, episode)) return null;
    final result = await pending;
    if (!identical(pending, _pending) ||
        !registry.isEnabled(source) ||
        !identical(_provider, registry.provider(source)))
      return null;
    final target = result.media;
    if (target == null || target.isExpired(margin: const Duration(seconds: 12)))
      return null;
    target.validateFor(registry.provider(source).manifest);
    return target;
  }

  Future<MediaTarget> resolve(
    String source,
    String video,
    String line,
    String episode,
  ) async {
    final key = (source, video, line, episode);
    final pending = _pending;
    if (pending != null &&
        _key == key &&
        registry.isEnabled(source) &&
        identical(_provider, registry.provider(source))) {
      _forget(); // Transfer the in-flight operation to this playback.
      final result = await pending;
      final value = result.media;
      if (value != null &&
          !value.isExpired(margin: const Duration(seconds: 5))) {
        value.validateFor(registry.provider(source).manifest);
        PublicHttp.mark('selected-hit');
        return value;
      }
      final error = result.error;
      if (error != null &&
          !const {'UNAVAILABLE', 'TIMEOUT'}.contains(error.code)) {
        throw error;
      }
    } else {
      clear();
    }
    registry.cancelPlayback();
    return registry.play(
      source,
      videoId: video,
      lineId: line,
      episodeId: episode,
    );
  }
}
