/// Device-local playback controls. A muted player retains its last audible
/// level. No source or media identifier is part of these preferences.
class PlaybackPreferences {
  const PlaybackPreferences({
    this.gain = 1,
    this.muted = false,
    this.rate = 1,
    this.autoNext = true,
    this.skipAds = true,
    this.pauseOnHeadphoneLoss = true,
    this.enhancePicture = false,
  });

  final double gain, rate;
  final bool muted, autoNext, skipAds, pauseOnHeadphoneLoss;
  final bool enhancePicture;
  double get output => muted ? 0 : gain;

  static const rates = <double>[.5, .75, 1, 1.25, 1.5, 2];
  static const storageKey = 'playback-controls-v1';

  factory PlaybackPreferences.fromJson(Object? raw) {
    if (raw is! Map) return const PlaybackPreferences();
    final gain = raw['gain'], rate = raw['rate'];
    return PlaybackPreferences(
      gain: gain is num && gain.isFinite && gain > 0 && gain <= 1
          ? gain.toDouble()
          : 1,
      rate: rate is num && rate.isFinite && rate >= .5 && rate <= 2
          ? rate.toDouble()
          : 1,
      muted: raw['muted'] == true,
      skipAds: raw['skipAds'] != false,
      pauseOnHeadphoneLoss: raw['pauseOnHeadphoneLoss'] != false,
      enhancePicture: raw['enhancePicture'] == true,
      autoNext: raw['autoNext'] is bool
          ? raw['autoNext'] as bool
          : const PlaybackPreferences().autoNext,
    );
  }

  /// Muting via the slider must not erase the last audible volume.
  PlaybackPreferences withVolume(double level) {
    if (!level.isFinite) return this;
    final amount = level.clamp(0.0, 1.0).toDouble();
    return copyWith(gain: amount > 0 ? amount : null, muted: amount == 0);
  }

  PlaybackPreferences copyWith({
    double? gain,
    double? rate,
    bool? muted,
    bool? autoNext,
    bool? skipAds,
    bool? pauseOnHeadphoneLoss,
    bool? enhancePicture,
  }) =>
      PlaybackPreferences(
        gain: gain ?? this.gain,
        rate: rate ?? this.rate,
        muted: muted ?? this.muted,
        autoNext: autoNext ?? this.autoNext,
        skipAds: skipAds ?? this.skipAds,
        pauseOnHeadphoneLoss: pauseOnHeadphoneLoss ?? this.pauseOnHeadphoneLoss,
        enhancePicture: enhancePicture ?? this.enhancePicture,
      );

  Map<String, Object> toJson() => {
        'gain': gain,
        'muted': muted,
        'rate': rate,
        'autoNext': autoNext,
        'skipAds': skipAds,
        'pauseOnHeadphoneLoss': pauseOnHeadphoneLoss,
        'enhancePicture': enhancePicture,
      };
}
