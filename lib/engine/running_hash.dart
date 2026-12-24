import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';

/// SHA-256 of a file that is still growing, so nobody waits for it at the end.
abstract class RunningHash {
  /// The first [bytes] of the file can be read now.
  void available(int bytes);

  /// Completes once all [size] bytes are hashed.
  Future<String> finish(int size);

  /// Stops and lets go of the file.
  Future<void> cancel();
}

typedef StartHash = RunningHash Function(String source);

class DartRunningHash implements RunningHash {
  DartRunningHash(this._path) {
    _result.future.ignore();
    unawaited(_run());
  }
  final String _path;
  final _result = Completer<String>();
  final _ended = Completer<void>();
  var _more = Completer<void>();
  int _available = 0;
  int? _size;
  bool _stopped = false;

  Future<void> _run() async {
    Digest? digest;
    final sink = sha256.startChunkedConversion(_DigestSink((d) => digest = d));
    RandomAccessFile? file;
    var at = 0;
    try {
      while (!_stopped && at != _size) {
        if (at >= _available) {
          _more = Completer();
          await _more.future;
          continue;
        }
        file ??= await File(_path).open();
        final data = await file.read(min(1 << 18, _available - at));
        if (data.isEmpty) {
          throw const FileSystemException('The file is shorter');
        }
        sink.add(data);
        at += data.length;
      }
      sink.close();
      await file?.close();
      if (_stopped) throw StateError('Stopped');
      _result.complete('$digest');
    } on Object catch (e) {
      if (!_stopped) await file?.close().then((_) {}, onError: (_) {});
      _result.completeError(e);
    } finally {
      _ended.complete();
    }
  }

  void _wake() {
    if (!_more.isCompleted) _more.complete();
  }

  @override
  void available(int bytes) {
    _available = max(_available, bytes);
    _wake();
  }

  @override
  Future<String> finish(int size) {
    _size = size;
    available(size);
    return _result.future;
  }

  @override
  Future<void> cancel() {
    _stopped = true;
    _wake();
    return _ended.future;
  }
}

class _DigestSink implements Sink<Digest> {
  _DigestSink(this._done);
  final void Function(Digest) _done;
  @override
  void add(Digest data) => _done(data);
  @override
  void close() {}
}
