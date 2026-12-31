import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:pub_semver/pub_semver.dart';

const repository = 'ss-sola/CineIsle';
const windowsAsset = 'CineIsle-Windows-x64.zip';
String? androidAsset(int sdk, String abi) {
  if (sdk < 24 || !const {'arm64-v8a', 'x86_64'}.contains(abi)) return null;
  return 'CineIsle-Android-${sdk < 28 ? '7-8-' : ''}$abi.apk';
}

class UpdateFailure implements Exception {
  const UpdateFailure(this.message);
  final String message;
}

class ReleaseAsset {
  const ReleaseAsset(this.url, this.bytes, this.digest);
  final Uri url;
  final int bytes;
  final String digest;
  String get size => '${(bytes / 1048576).toStringAsFixed(1)} MB';
}

class AppRelease {
  const AppRelease(this.version, this.date, this.notes, this.asset);
  final Version version;
  final String date, notes;
  final ReleaseAsset? asset;
}

// Release notes and attachment metadata are data, never navigation instructions.
List<AppRelease> parseReleases(
  Object? json,
  String? assetName, {
  required bool previews,
}) {
  if (json is! List) throw const FormatException();
  final releases = <AppRelease>[];
  for (final item in json.whereType<Map>()) {
    final tag = item['tag_name'];
    if (item['draft'] != false ||
        tag is! String ||
        tag.length > 96 ||
        !RegExp(r'^v?\d+\.\d+\.\d+(-[a-zA-Z0-9.-]+)?$').hasMatch(tag))
      continue;
    final Version version;
    try {
      version = Version.parse(tag.replaceFirst(RegExp('^v'), ''));
    } on FormatException {
      continue;
    }
    if (!previews && (item['prerelease'] != false || version.isPreRelease))
      continue;
    final date = DateTime.tryParse('${item['published_at']}');
    if (date == null) continue;
    final raw = item['body'];
    final notes = raw is String
        ? raw
              .replaceAll(RegExp(r'<!--[\s\S]*?-->'), '')
              .replaceAll(RegExp(r'^#{1,6} +', multiLine: true), '')
              .replaceAll('**', '')
              .trim()
        : '';
    ReleaseAsset? asset;
    final files = item['assets'];
    if (assetName != null && files is List) {
      final matches = files
          .whereType<Map>()
          .where((f) => f['name'] == assetName)
          .toList();
      if (matches.length == 1) {
        final f = matches.single;
        final size = f['size'], digest = f['digest'];
        final url = Uri.https(
          'github.com',
          '/$repository/releases/download/$tag/$assetName',
        );
        if (f['state'] == 'uploaded' &&
            f['browser_download_url'] == url.toString() &&
            size is int &&
            size > 0 &&
            size <= 512 * 1024 * 1024 &&
            digest is String &&
            RegExp(r'^sha256:[0-9a-f]{64}$').hasMatch(digest)) {
          asset = ReleaseAsset(url, size, digest.substring(7));
        }
      }
    }
    releases.add(
      AppRelease(
        version,
        date.toLocal().toIso8601String().substring(0, 10),
        notes.isEmpty ? '此版本暂无更新说明。' : notes,
        asset,
      ),
    );
  }
  return releases..sort((a, b) => b.version.compareTo(a.version));
}

bool allowedReleaseRedirect(Uri uri) =>
    uri.scheme == 'https' &&
    uri.port == 443 &&
    uri.userInfo.isEmpty &&
    !uri.hasFragment &&
    const {
      'release-assets.githubusercontent.com',
      'objects.githubusercontent.com',
    }.contains(uri.host);

class ReleaseFeed {
  HttpClient? _active;
  void cancel() => _active?.close(force: true);

  Future<T> _request<T>(
    Duration deadline,
    Future<T> Function(HttpClient) run,
  ) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10)
      ..userAgent = 'CineIsle-Update';
    _active = client;
    final timer = Timer(deadline, () => client.close(force: true));
    try {
      return await run(client);
    } finally {
      timer.cancel();
      client.close(force: true);
      if (identical(_active, client)) _active = null;
    }
  }

  Future<HttpClientResponse> _get(HttpClient client, Uri url) async {
    final req = await client.getUrl(url);
    req.followRedirects = false;
    return req.close();
  }

  Future<List<AppRelease>> fetch(String? assetName, bool previews) => _request(
    const Duration(seconds: 15),
    (client) async {
      final res = await _get(
        client,
        Uri.https('api.github.com', '/repos/$repository/releases', {
          'per_page': '30',
        }),
      );
      if (res.statusCode == 403 || res.statusCode == 429)
        throw const UpdateFailure('GitHub 暂时限制了访问，请稍后重试。');
      if (res.statusCode != 200) throw const UpdateFailure('无法读取 GitHub 发布记录。');
      final data = <int>[];
      await for (final chunk in res.timeout(const Duration(seconds: 10))) {
        if (data.length + chunk.length > 2 * 1024 * 1024)
          throw const FormatException();
        data.addAll(chunk);
      }
      return parseReleases(
        jsonDecode(utf8.decode(data)),
        assetName,
        previews: previews,
      );
    },
  );

  Future<File> download(
    ReleaseAsset asset,
    Directory folder,
    void Function(int) progress,
  ) => _request(const Duration(minutes: 20), (client) async {
    var response = await _get(client, asset.url);
    for (int i = 0; response.isRedirect && i < 3; i++) {
      final target = Uri.tryParse(response.headers.value('location') ?? '');
      if (target == null || !allowedReleaseRedirect(target))
        throw const UpdateFailure('更新包下载地址不受信任。');
      response = await _get(client, target);
    }
    if (response.statusCode != 200) throw const UpdateFailure('未能下载更新包，请重试。');
    return saveVerified(
      response.timeout(const Duration(seconds: 30)),
      asset,
      folder,
      progress,
    );
  });
}

Future<File> saveVerified(
  Stream<List<int>> body,
  ReleaseAsset asset,
  Directory folder,
  void Function(int) progress,
) async {
  final partial = File('${folder.path}/update.part');
  final path = '${folder.path}/${asset.url.pathSegments.last}';
  var received = 0;
  try {
    final output = await partial.open(mode: FileMode.write);
    try {
      await for (final chunk in body) {
        received += chunk.length;
        if (received > asset.bytes) throw const UpdateFailure('更新包大小异常。');
        await output.writeFrom(chunk);
        progress(received);
      }
    } finally {
      await output.close();
    }
    if (received != asset.bytes ||
        (await sha256.bind(partial.openRead()).single).toString() !=
            asset.digest) {
      throw const UpdateFailure('更新包校验失败，已停止安装。');
    }
    return await partial.rename(path);
  } finally {
    if (await partial.exists()) await partial.delete();
  }
}
