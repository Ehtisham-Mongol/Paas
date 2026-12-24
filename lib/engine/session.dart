import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

import 'duplex.dart';
import 'file_store.dart';
import 'frame.dart';

/// Something that can be read from any position, such as a picked document.
abstract class ByteSource {
  int get length;
  Future<Uint8List> read(int offset, int count);
  Future<String> sha256();
  Future<void> close();
}

class FileSource implements ByteSource {
  FileSource(this.file) : length = file.lengthSync();
  final File file;
  RandomAccessFile? _raf;
  Future<void> _last = Future.value();
  bool _closed = false;
  @override
  final int length;

  /// One at a time: a file cannot be closed while it is being read.
  Future<T> _inTurn<T>(Future<T> Function() work) {
    final result = _last.then((_) => work());
    _last = result.then((_) {}, onError: (_) {});
    return result;
  }

  @override
  Future<Uint8List> read(int offset, int count) => _inTurn(() async {
    if (_closed) throw const FileSystemException('The file is closed');
    final raf = _raf ??= await file.open();
    await raf.setPosition(offset);
    return raf.read(count);
  });

  @override
  Future<String> sha256() => dartHashFile(file);
  @override
  Future<void> close() {
    _closed = true;
    return _inTurn(() async {
      final raf = _raf;
      _raf = null;
      await raf?.close();
    });
  }
}

sealed class SessionEvent {}

class TextReceived extends SessionEvent {
  TextReceived(this.id, this.text);
  final String id, text;
}

class TextDelivered extends SessionEvent {
  TextDelivered(this.id);
  final String id;
}

class FileOffered extends SessionEvent {
  FileOffered(this.id, this.name, this.size, this.kind);
  final String id, name, kind;
  final int size;
}

class FileProgress extends SessionEvent {
  FileProgress(this.id, this.bytes);
  final String id;
  final int bytes;
}

class FilePaused extends SessionEvent {
  FilePaused(this.id, this.paused);
  final String id;
  final bool paused;
}

/// [file] is set on the receiving side only.
class FileDone extends SessionEvent {
  FileDone(this.id, [this.file]);
  final String id;
  final File? file;
}

class FileFailed extends SessionEvent {
  FileFailed(this.id, this.reason);
  final String id, reason;
}

class FileCancelled extends SessionEvent {
  FileCancelled(this.id);
  final String id;
}

class _Outgoing {
  _Outgoing(this.id, this.source);
  final String id;
  final ByteSource source;
  int offset = 0;
  bool accepted = false, paused = false, ended = false;
}

class _Incoming {
  _Incoming(this.name, this.size, this.received);
  final String name;
  final int size;
  int received;
}

/// Chat and files with one connected phone.
///
/// A single writer sends control frames and texts before file data, so a chat
/// message overtakes a large file. Unfinished files are offered again with
/// the same id on the next session and continue where the receiver stopped.
class PeerSession {
  PeerSession(
    this.duplex, {
    required this.store,
    required this.freeSpace,
    required this.isComplete,
    this.chunkSize = 256 * 1024,
    this.pingEvery = const Duration(seconds: 5),
    Stream<Frame>? frames,
  }) {
    unawaited(_read(frames ?? FrameChannel(duplex).rest()));
    unawaited(_write());
    _ping = Timer.periodic(pingEvery, (_) {
      if (DateTime.now().difference(_lastHeard) > pingEvery * 4) {
        close();
      } else if (_urgent.isEmpty) {
        _post({'t': 'ping'});
      }
    });
  }

  final Duplex duplex;
  final FileStore store;
  final Future<int> Function() freeSpace;
  final bool Function(String id) isComplete;
  final int chunkSize;
  final Duration pingEvery;

  final _events = StreamController<SessionEvent>();
  final _closed = Completer<void>();
  final _urgent = Queue<Frame>();
  final _out = <String, _Outgoing>{};
  final _in = <String, _Incoming>{};
  final _pausedByMe = <String>{};
  late final Timer _ping;
  var _wake = Completer<void>();
  var _lastHeard = DateTime.now();

  /// Kept back from a full disk so the phone stays usable.
  static const reserveBytes = 20 * 1024 * 1024;

  Stream<SessionEvent> get events => _events.stream;
  Future<void> get done => _closed.future;
  bool get isClosed => _closed.isCompleted;

  void sendText(String id, String text) =>
      _post({'t': 'text', 'id': id, 'text': text});

  void sendFile(
    String id,
    ByteSource source, {
    required String name,
    String kind = 'file',
  }) {
    if (_out.containsKey(id)) return;
    _out[id] = _Outgoing(id, source);
    _post({
      't': 'offer',
      'id': id,
      'name': name,
      'size': source.length,
      'kind': kind,
    });
  }

  /// Pauses or continues a file in either direction.
  void setPaused(String id, bool paused) {
    final out = _out[id];
    if (out != null) {
      out.paused = paused;
      _wakeUp();
    } else if (_in.containsKey(id)) {
      paused ? _pausedByMe.add(id) : _pausedByMe.remove(id);
    }
    _post({'t': 'pause', 'id': id, 'paused': paused});
  }

  Future<void> cancel(String id) async {
    _post({'t': 'cancel', 'id': id});
    await _drop(id);
  }

  /// True when the other person disconnected, so nobody should reconnect.
  bool get peerLeft => _peerLeft;
  bool _peerLeft = false;

  /// Says goodbye, then closes.
  Future<void> leave() async {
    _urgent.addFirst(Frame({'t': 'bye'}));
    _wakeUp();
    await done.timeout(const Duration(seconds: 2), onTimeout: () {});
    await close();
  }

  Future<void> close() async {
    if (_closed.isCompleted) return;
    _closed.complete();
    _ping.cancel();
    _wakeUp();
    await duplex.close();
    for (final o in _out.values) {
      await o.source.close();
    }
  }

  Future<void> _drop(String id) async {
    await _out.remove(id)?.source.close();
    if (_in.remove(id) != null) await store.discard(id);
    _pausedByMe.remove(id);
  }

  void _emit(SessionEvent e) {
    if (!_events.isClosed) _events.add(e);
  }

  void _post(Map<String, dynamic> header) {
    _urgent.add(Frame(header));
    _wakeUp();
  }

  void _wakeUp() {
    if (!_wake.isCompleted) _wake.complete();
  }

  Future<void> _write() async {
    try {
      while (!isClosed) {
        if (_urgent.isNotEmpty) {
          await duplex.send(encodeFrame(_urgent.removeFirst()));
          continue;
        }
        final next = _out.values
            .where((o) => o.accepted && !o.paused && !o.ended)
            .firstOrNull;
        if (next == null) {
          _wake = Completer();
          if (_urgent.isEmpty) await _wake.future;
          continue;
        }
        await _sendChunk(next);
      }
    } catch (_) {
      await close();
    }
  }

  Future<void> _sendChunk(_Outgoing o) async {
    final left = o.source.length - o.offset;
    try {
      if (left <= 0) {
        o.ended = true;
        // Hashing a huge file takes a while; let other frames go meanwhile.
        unawaited(
          o.source.sha256().then(
            (h) => _post({'t': 'end', 'id': o.id, 'sha256': h}),
            onError: (_) => _sourceLost(o),
          ),
        );
        return;
      }
      final data = await o.source.read(
        o.offset,
        left < chunkSize ? left : chunkSize,
      );
      if (data.isEmpty) return _sourceLost(o);
      if (!_out.containsKey(o.id)) return;
      final at = o.offset;
      o.offset += data.length;
      await duplex.send(
        encodeFrame(Frame({'t': 'data', 'id': o.id, 'at': at}, data)),
      );
      _emit(FileProgress(o.id, o.offset));
    } on SocketException {
      rethrow;
    } catch (_) {
      if (isClosed) rethrow;
      _sourceLost(o);
    }
  }

  void _sourceLost(_Outgoing o) {
    if (isClosed || _out.remove(o.id) == null) return;
    _post({'t': 'cancel', 'id': o.id});
    _emit(FileFailed(o.id, 'This file can no longer be read'));
  }

  Future<void> _read(Stream<Frame> frames) async {
    try {
      await for (final f in frames) {
        _lastHeard = DateTime.now();
        await _handle(f);
        // Writing to a slow disk must not look like a silent peer.
        _lastHeard = DateTime.now();
      }
    } catch (_) {
      // A broken or misbehaving connection ends the session.
    } finally {
      await store.releaseAll();
      await close();
      await _events.close();
    }
  }

  Future<void> _handle(Frame f) async {
    final h = f.header;
    if (f.type == 'ping') return;
    if (f.type == 'bye') {
      _peerLeft = true;
      return close();
    }
    final id = h['id'];
    if (!isValidTransferId(id)) throw const FormatException('Bad id');
    id as String;
    switch (f.type) {
      case 'text':
        _emit(TextReceived(id, h['text'] as String));
        _post({'t': 'got', 'id': id});
      case 'got':
        _emit(TextDelivered(id));
      case 'offer':
        await _onOffer(
          id,
          safeName(h['name'] as String),
          h['size'] as int,
          h['kind'] as String,
        );
      case 'accept':
        final o = _out[id];
        final at = h['offset'] as int;
        if (o == null || o.accepted) return;
        if (at < 0 || at > o.source.length) {
          throw const FormatException('Bad offset');
        }
        o
          ..offset = at
          ..accepted = true;
        _emit(FileProgress(id, at));
        _wakeUp();
      case 'data':
        // Data already on its way after a cancel is ignored.
        final i = _in[id];
        if (i == null) return;
        final at = h['at'] as int;
        if (at != i.received || at + f.body.length > i.size) {
          throw const FormatException('Unexpected data');
        }
        try {
          await store.append(id, at, f.body);
        } on FileSystemException {
          _in.remove(id);
          await store.release(id);
          _post({'t': 'failed', 'id': id, 'reason': 'The receiving phone ran out of space'});
          _emit(FileFailed(id, 'The receiving phone ran out of space'));
          return;
        }
        // It may have been cancelled during the write.
        if (_in[id] != i) return;
        i.received += f.body.length;
        _emit(FileProgress(id, i.received));
      case 'end':
        final i = _in[id];
        if (i == null) return;
        if (i.received != i.size) throw const FormatException('Too short');
        _in.remove(id);
        _pausedByMe.remove(id);
        try {
          final file = await store.finish(id, i.name, h['sha256'] as String);
          _emit(FileDone(id, file));
          _post({'t': 'done', 'id': id});
        } on CorruptFileException catch (e) {
          _post({'t': 'failed', 'id': id, 'reason': '$e'});
          _emit(FileFailed(id, '$e'));
        }
      case 'done':
        final o = _out.remove(id);
        if (o == null) return;
        await o.source.close();
        _emit(FileDone(id));
      case 'failed':
        final o = _out.remove(id);
        if (o == null) return;
        await o.source.close();
        _emit(FileFailed(id, h['reason'] as String));
      case 'pause':
        final paused = h['paused'] == true;
        _out[id]?.paused = paused;
        _wakeUp();
        _emit(FilePaused(id, paused));
      case 'cancel':
        if (_out.containsKey(id) || _in.containsKey(id)) {
          await _drop(id);
          _emit(FileCancelled(id));
        }
    }
  }

  Future<void> _onOffer(String id, String name, int size, String kind) async {
    if (size < 0) throw const FormatException('Bad size');
    if (isComplete(id)) return _post({'t': 'done', 'id': id});
    var have = await store.partialLength(id);
    if (have > size) {
      await store.discard(id);
      have = 0;
    }
    _emit(FileOffered(id, name, size, kind));
    if (await freeSpace() < size - have + reserveBytes) {
      const reason = 'Not enough space on the other phone';
      _post({'t': 'failed', 'id': id, 'reason': reason});
      return _emit(FileFailed(id, 'Not enough space on this phone'));
    }
    _in[id] = _Incoming(name, size, have);
    _emit(FileProgress(id, have));
    _post({'t': 'accept', 'id': id, 'offset': have});
  }
}
