import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:cineisle_plugin_engine/cineisle_plugin_engine.dart';
import 'package:file_selector/file_selector.dart';

/// Every candidate goes through the same declarative manifest validator.
/// ZIP paths are inspected as metadata only. They are never written to disk.
final class PluginBatch {
  PluginBatch._(
    this.candidates,
    this.existing,
    this.duplicates,
    this.invalid,
    this.ignored,
  );
  final List<InstalledPlugin> candidates;
  final int existing, duplicates, invalid, ignored;
  int get skipped => existing + duplicates + invalid + ignored;
  static const maxCount = 64;
  static const maxFile = 256 * 1024;
  static const maxTotal = 4 * 1024 * 1024;

  static Future<PluginBatch> read(
    List<XFile> files,
    Set<String> installed,
  ) async {
    if (files.isEmpty || files.length > maxCount) throw const FormatException();
    final input = <(String, Uint8List)>[];
    int remaining = maxTotal;
    for (final file in files) {
      if (await file.length() > remaining) throw const FormatException();
      final buffer = BytesBuilder(copy: false);
      await for (final data in file.openRead()) {
        if (data.length > remaining) throw const FormatException();
        remaining -= data.length;
        buffer.add(data);
      }
      input.add((file.name, buffer.takeBytes()));
    }
    return Isolate.run(() => PluginBatch.review(input, installed));
  }

  factory PluginBatch.review(
    List<(String, Uint8List)> data,
    Set<String> installed,
  ) {
    if (data.isEmpty || data.length > maxCount) throw const FormatException();
    final reader = _BatchReader(installed);
    int incoming = 0;
    for (final (name, bytes) in data) {
      incoming += bytes.length;
      if (incoming > maxTotal) throw const FormatException();
      final zip =
          bytes.length >= 4 &&
          bytes[0] == 80 &&
          bytes[1] == 75 &&
          bytes[2] == 3 &&
          bytes[3] == 4;
      if (zip || name.toLowerCase().endsWith('.zip')) {
        reader.archive(bytes);
      } else {
        reader.add(bytes);
      }
    }
    return reader.finish();
  }

  factory PluginBatch.single(InstalledPlugin plugin, Set<String> installed) {
    final exists = installed.contains(plugin.manifest.id);
    return PluginBatch._(exists ? [] : [plugin], exists ? 1 : 0, 0, 0, 0);
  }
}

final class _BatchReader {
  _BatchReader(this.installed);
  final Set<String> installed;
  final _found = <String, InstalledPlugin>{};
  final _conflicts = <String>{};
  int _expanded = 0, _count = 0, _entries = 0;
  int _existing = 0, _duplicates = 0, _invalid = 0, _ignored = 0;

  void add(Uint8List bytes) {
    _expanded += bytes.length;
    if (++_count > PluginBatch.maxCount || _expanded > PluginBatch.maxTotal)
      throw const FormatException();
    if (bytes.isEmpty || bytes.length > PluginBatch.maxFile) {
      _invalid++;
      return;
    }
    try {
      final plugin = InstalledPlugin.parse(utf8.decode(bytes));
      final id = plugin.manifest.id;
      if (installed.contains(id)) {
        _existing++;
        return;
      }
      if (_conflicts.contains(id)) {
        _duplicates++;
        return;
      }
      final previous = _found[id];
      if (previous == null) {
        _found[id] = plugin;
      } else {
        _duplicates++;
        if (jsonEncode(previous.toJson()) != jsonEncode(plugin.toJson())) {
          // Never silently take the first of two conflicting permission sets.
          _duplicates++;
          _found.remove(id);
          _conflicts.add(id);
        }
      }
    } catch (_) {
      _invalid++;
    }
  }

  void archive(Uint8List bytes) {
    final input = InputMemoryStream(bytes);
    final directory = ZipDirectory();
    int entries = 0;
    try {
      for (final header in directory.headers(input, verify: true)) {
        entries++;
        if (++_entries > 128 ||
            header.diskNumberStart != 0 ||
            directory.numberOfThisDisk != 0 ||
            directory.totalCentralDirectoryEntries > 128 ||
            header.generalPurposeBitFlag & 1 != 0) {
          throw const FormatException();
        }
        final path = header.filename.replaceAll('\\', '/');
        final folder = path.endsWith('/');
        final parts = (folder ? path.substring(0, path.length - 1) : path)
            .split('/');
        if (path.length > 512 ||
            parts.any(
              (p) =>
                  p.isEmpty ||
                  p == '.' ||
                  p == '..' ||
                  p.contains(':') ||
                  RegExp(r'[\x00-\x1f\x7f]').hasMatch(p),
            ))
          throw const FormatException();
        final kind = (header.externalFileAttributes >> 16) & 0xf000;
        if (folder) {
          if (header.uncompressedSize != 0 || (kind != 0 && kind != 0x4000))
            throw const FormatException();
          continue;
        }
        if (kind != 0 && kind != 0x8000) throw const FormatException();
        if (!path.toLowerCase().endsWith('.json') ||
            parts.first == '__MACOSX') {
          _ignored++;
          continue;
        }
        if (header.uncompressedSize < 0 ||
            header.uncompressedSize > PluginBatch.maxFile ||
            header.uncompressedSize + _expanded > PluginBatch.maxTotal ||
            header.compressedSize > bytes.length ||
            !const {0, 8}.contains(header.compressionMethod))
          throw const FormatException();
        final file = header.file;
        if (file == null ||
            file.flags & 1 != 0 ||
            file.filename != header.filename ||
            file.uncompressedSize != header.uncompressedSize ||
            file.unsupportedMethod != null ||
            !const {
              CompressionType.none,
              CompressionType.deflate,
            }.contains(file.compressionMethod)) {
          throw const FormatException();
        }
        // archive 4.8 enforces the declared output limit while decoding and
        // checks CRC and length with verification enabled.
        file.verify = true;
        file.throwOnError = true;
        final content = file.getStream().toUint8List();
        if (content.length != header.uncompressedSize)
          throw const FormatException();
        add(content);
      }
      if (entries == 0 || entries != directory.totalCentralDirectoryEntries)
        throw const FormatException();
    } catch (_) {
      // No partially verified archive is offered for installation. Decoder
      // exceptions can include arbitrary file names, so always redact them.
      throw const FormatException('ZIP');
    } finally {
      input.closeSync();
    }
  }

  PluginBatch finish() => PluginBatch._(
    List.unmodifiable(_found.values),
    _existing,
    _duplicates,
    _invalid,
    _ignored,
  );
}
