import 'dart:io';
import 'dart:convert';

import 'package:cineisle_core/cineisle_core.dart';
import 'package:cineisle_plugin_engine/cineisle_plugin_engine.dart';

/// Portable Windows installations keep all user-managed files next to
/// cineisle.exe. Never derive their location from the process working directory.
final class InstallFolders {
  const InstallFolders(this.home);
  final Directory home;
  static InstallFolders resolve(
    Directory appData, {
    String? executable,
    bool? windows,
  }) {
    if (windows ?? Platform.isWindows) {
      return InstallFolders(
        File(executable ?? Platform.resolvedExecutable).absolute.parent,
      );
    }
    // A signed application bundle or mobile APK cannot be written to.
    return InstallFolders(appData.absolute);
  }

  Directory get downloads =>
      Directory('${home.path}${Platform.pathSeparator}download');
  Directory get plugins =>
      Directory('${home.path}${Platform.pathSeparator}plugins');
}

class PluginFolder {
  PluginFolder(this.root);
  final Directory root;
  static const maxPlugins = 64;
  final files = <String, File>{};
  final rejected = <String>[];

  Future<List<InstalledPlugin>> scan() async {
    final plugins = <InstalledPlugin>[];
    files.clear();
    rejected.clear();
    try {
      if (!await root.exists()) return plugins;
      if (await FileSystemEntity.type(root.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        rejected.add('plugins');
        return plugins;
      }
      final entries = await root
          .list(followLinks: false)
          .where((f) => f is File && f.path.toLowerCase().endsWith('.json'))
          .cast<File>()
          .take(maxPlugins + 1)
          .toList();
      entries.sort((a, b) => a.path.compareTo(b.path));
      if (entries.length > maxPlugins) rejected.add('limit');
      for (final file in entries.take(maxPlugins)) {
        try {
          if (await file.length() > 256 * 1024) throw const FormatException();
          final plugin = InstalledPlugin.parse(await file.readAsString());
          final id = plugin.manifest.id;
          if (files.containsKey(id)) throw const FormatException();
          files[id] = file;
          plugins.add(plugin);
        } catch (_) {
          rejected.add(file.uri.pathSegments.last);
        }
      }
    } on FileSystemException {
      rejected.add('plugins');
    }
    return plugins;
  }

  Future<void> requireSpace(int count) async {
    try {
      final kind = await FileSystemEntity.type(root.path, followLinks: false);
      if (kind == FileSystemEntityType.notFound) return;
      if (kind != FileSystemEntityType.directory)
        throw const SourceException('POLICY_DENIED');
      final existing = await root
          .list(followLinks: false)
          .where((f) => f is File && f.path.toLowerCase().endsWith('.json'))
          .take(maxPlugins)
          .length;
      if (existing + count > maxPlugins)
        throw const SourceException('PLUGIN_LIMIT');
    } on FileSystemException {
      throw const SourceException('PLUGIN_FOLDER_UNWRITABLE');
    }
  }

  Future<void> add(InstalledPlugin plugin) async {
    final id = plugin.manifest.id;
    if (files.length >= maxPlugins) throw const SourceException('PLUGIN_LIMIT');
    final body = jsonEncode(plugin.toJson());
    if (utf8.encode(body).length > 256 * 1024)
      throw const SourceException('INVALID_RESPONSE');
    if (files.containsKey(id)) throw const SourceException('POLICY_DENIED');
    try {
      await root.create(recursive: true);
      if (await FileSystemEntity.type(root.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        throw const SourceException('POLICY_DENIED');
      }
      final file = File('${root.path}/$id.json');
      await file.create(exclusive: true);
      try {
        await file.writeAsString(body, flush: true);
      } catch (_) {
        await file.delete();
        rethrow;
      }
      files[id] = file;
    } on FileSystemException {
      throw const SourceException('PLUGIN_FOLDER_UNWRITABLE');
    }
  }

  /// Keep the user's plugin recoverable, even after uninstalling it.
  Future<void> detach(String id) async {
    final file = files[id];
    if (file == null) return;
    if (await file.exists()) {
      if (await FileSystemEntity.type(root.path, followLinks: false) !=
              FileSystemEntityType.directory ||
          await FileSystemEntity.type(file.path, followLinks: false) !=
              FileSystemEntityType.file ||
          await file.length() > 256 * 1024 ||
          InstalledPlugin.parse(await file.readAsString()).manifest.id != id) {
        throw const SourceException('POLICY_DENIED');
      }
      final archive =
          '${file.path}.${DateTime.now().microsecondsSinceEpoch}.disabled';
      if (await File(archive).exists())
        throw const SourceException('POLICY_DENIED');
      await file.rename(archive);
    }
    files.remove(id);
  }
}
