import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

typedef HashFile = Future<String> Function(File file);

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
  FileStore(this.dir, {this.hashFile = dartHashFile});
  final Directory dir;
  final HashFile hashFile;
  final _open = <String, RandomAccessFile>{};

  File _part(String id) {
    if (!isValidTransferId(id)) throw const FormatException('Bad transfer id');
    return File(p.join(dir.path, '$id.part'));
  }

  Future<int> partialLength(String id) async {
    final open = _open[id];
    if (open != null) return open.position();
    final f = _part(id);
    return await f.exists() ? f.length() : 0;
  }

  Future<void> append(String id, int offset, Uint8List bytes) async {
    var file = _open[id];
    if (file == null) {
      await dir.create(recursive: true);
      file = await _part(id).open(mode: FileMode.append);
      _open[id] = file;
    }
    final at = await file.position();
    if (at != offset) throw FormatException('Expected offset $at, got $offset');
    await file.writeFrom(bytes);
  }

  Future<File> finish(String id, String name, String expectedSha256) async {
    await release(id);
    final part = _part(id);
    if (!await part.exists()) await part.create(recursive: true);
    if (await hashFile(part) != expectedSha256) {
      await part.delete();
      throw CorruptFileException();
    }
    return part.rename(await _freePath(safeName(name)));
  }

  Future<String> _freePath(String name) async {
    final base = p.basenameWithoutExtension(name);
    final ext = p.extension(name);
    var path = p.join(dir.path, name);
    for (var n = 1; await File(path).exists(); n++) {
      path = p.join(dir.path, '$base ($n)$ext');
    }
    return path;
  }

  Future<void> release(String id) async => _open.remove(id)?.close();

  Future<void> releaseAll() async {
    for (final id in _open.keys.toList()) {
      await release(id);
    }
  }

  Future<void> discard(String id) async {
    await release(id);
    final f = _part(id);
    if (await f.exists()) await f.delete();
  }
}
