part of 'media_gateway.dart';

/// A small VOD-only DASH profile. The host turns fixed-duration AVC/AAC
/// segments into local fMP4 HLS, so the decoder never parses an external MPD.
/// No dynamic manifests, BaseURL, XLink, encryption or template expressions
/// beyond the literal Number form below.
String rewriteStaticDash(
  String source,
  Uri base,
  Uri Function(Resource) register,
  Uri Function(String) storeList,
) => staticDashToHls(
  source,
  base,
  (uri) => register((uri: uri, type: ResourceType.segment)),
  storeList,
);
