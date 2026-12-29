import 'package:cineisle_plugin_engine/cineisle_plugin_engine.dart';

import 'dart:convert';

import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_downloads/cineisle_downloads.dart';
import 'package:flutter/foundation.dart';

Future<Map<String, dynamic>> postJson(
  SourceManifest manifest,
  Uri target,
  Map<String, dynamic> payload,
) async {
  if (!manifest.allowsApi(target)) throw const SourceException('POLICY_DENIED');
  final connection = PublicHttp();
  SourceRegistry.currentCancellation?.then((_) => connection.close());
  try {
    final bytes = await connection.bytes(
      target,
      manifest.siteHosts,
      headers: {
        'content-type': 'application/json; charset=utf-8',
        'accept': 'application/json',
      },
      body: utf8.encode(jsonEncode(payload)),
    );
    return decodeSourceJson(utf8.decode(bytes));
  } on TransferFailure catch (e) {
    throw SourceException(e.code);
  } on FormatException {
    throw const SourceException('INVALID_RESPONSE');
  } finally {
    connection.close();
  }
}

Future<SourceManifest> loadRemoteManifest(Uri url) async {
  if (url.hasQuery || url.hasFragment || url.userInfo.isNotEmpty)
    throw const SourceException('POLICY_DENIED');
  final connection = PublicHttp();
  try {
    final bytes = await connection.bytes(url, [url.host], max: 256 * 1024);
    return SourceManifest.parse(utf8.decode(bytes));
  } on TransferFailure catch (e) {
    throw SourceException(e.code);
  } finally {
    connection.close();
  }
}

Future<Uint8List> fetchCover(
  SourceManifest manifest,
  Uri url, {
  bool builtIn = false,
  PublicHttp? client,
}) async {
  if (!manifest.allowsImage(url)) throw const SourceException('POLICY_DENIED');
  final connection =
      client ?? PublicHttp(builtIn: builtIn || manifest.type == 'web');
  try {
    return await connection.bytes(
      url,
      [url.host],
      max: 5 * 1024 * 1024,
      redirects: 3,
    );
  } finally {
    connection.close();
  }
}
