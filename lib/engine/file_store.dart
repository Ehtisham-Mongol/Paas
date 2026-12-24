import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'running_hash.dart';

Future<String> dartHashFile(File file) async =>
    (await sha256.bind(file.openRead()).first).toString();

class CorruptFileException implements Exception {
  @override
  String toString() => 'The file arrived damaged. Send it again.';
}

final _idPattern = RegExp(r'^[A-Za-z0-9-]{8,64}$');
bool isValidTransferId(Object? id) => id is String && _idPattern.hasMatch(id);

/// Turns a name chosen by the other phone into one that is safe to save.
String safeName(String name) {
  var s = name.split(RegExp(r'[/\\]')).last;
  s = s.replaceAll(RegExp(r'[\x00-\x1f\x7f<>:"|?*]'), '_').trim();
  s = s.replaceAll(RegExp(r'^\.+|\.+$'), '');
  if (s.isEmpty) return 'file';
  if (s.length > 120) {
    var ext = p.extension(s);
    if (ext.length > 20) ext = '';
    s = s.substring(0, 120 - ext.length) + ext;
  }
  return s;
}

/// Receives files as `<id>.part` and gives them their real name once verified.
class FileStore {
  FileStore(this.dir, {this.startHash = DartRunningHash.new});
  final Directory dir;
  final StartHash startHash;
  final _open = <String, RandomAccessFile>{};
  final _hashes = <String, RunningHash>{};
  final _last = <String, Future<void>>{};

  /// One at a time per file: it cannot be closed while it is being written.
  Future<T> _inTurn<T>(String id, Future<T> Function() work) {
    final result = (_last[id] ?? Future.value()).then((_) => work());
    final settled = result.then<void>((_) {}, onError: (_) {});
    _last[id] = settled;
    unawaited(
      settled.then((_) {
        if (_last[id] == settled) _last.remove(id);
      }),
    );
    return result;
  }

  File _part(String id) {
    if (!isValidTransferId(id)) throw const FormatException('Bad transfer id');
    return File(p.join(dir.path, '$id.part'));
  }

  Future<int> partialLength(String id) => _inTurn(id, () async {
    final open = _open[id];
    if (open != null) return open.position();
    final f = _part(id);
    return await f.exists() ? await f.length() : 0;
  });

  Future<void> append(String id, int offset, Uint8List bytes) =>
      _inTurn(id, () async {
        var file = _open[id];
        if (file == null) {
          await dir.create(recursive: true);
          file = await _part(id).open(mode: FileMode.append);
          _open[id] = file;
          _hashes[id] = startHash(_part(id).path);
        }
        final at = await file.position();
        if (at != offset) {
          throw FormatException('Expected offset $at, got $offset');
        }
        await file.writeFrom(bytes);
        _hashes[id]?.available(at + bytes.length);
      });

  Future<File> finish(String id, String name, String expectedSha256) =>
      _inTurn(id, () async {
        await _open.remove(id)?.close();
        final part = _part(id);
        if (!await part.exists()) await part.create(recursive: true);
        final hash = _hashes.remove(id) ?? startHash(part.path);
        if (await hash.finish(await part.length()) != expectedSha256) {
          await part.delete();
          throw CorruptFileException();
        }
        return part.rename(await _freePath(safeName(name)));
      });

  Future<String> _freePath(String name) async {
    final base = p.basenameWithoutExtension(name);
    final ext = p.extension(name);
    var path = p.join(dir.path, name);
    for (var n = 1; await File(path).exists(); n++) {
      path = p.join(dir.path, '$base ($n)$ext');
    }
    return path;
  }

  Future<void> _close(String id) async {
    await _hashes.remove(id)?.cancel();
    await _open.remove(id)?.close();
  }

  Future<void> release(String id) => _inTurn(id, () => _close(id));

  Future<void> releaseAll() async {
    for (final id in {..._open.keys, ..._last.keys}) {
      await release(id);
    }
  }

  Future<void> discard(String id) => _inTurn(id, () async {
    await _close(id);
    final f = _part(id);
    if (await f.exists()) await f.delete();
  });
}
