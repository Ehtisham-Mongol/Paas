import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:typed_data';

import 'duplex.dart';
import 'file_store.dart';
import 'frame.dart';
import 'running_hash.dart';

/// Something that can be read from any position, such as a picked document.
abstract class ByteSource {
  int get length;
  Future<Uint8List> read(int offset, int count);
  RunningHash startHash();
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
  RunningHash startHash() => DartRunningHash(file.path);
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
  TextReceived(this.id, this.text, [this.replyTo, this.quote]);
  final String id, text;

  /// The message that this one answers, and the start of its text.
  final String? replyTo, quote;
}

/// The other person has seen this message or file.
class Seen extends SessionEvent {
  Seen(this.id);
  final String id;
}

/// The other phone knows that this one has seen a message.
class SeenConfirmed extends SessionEvent {
  SeenConfirmed(this.id);
  final String id;
}

/// The other person deleted something for both.
class Deleted extends SessionEvent {
  Deleted(this.id);
  final String id;
}

class DeleteConfirmed extends SessionEvent {
  DeleteConfirmed(this.id);
  final String id;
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
  RunningHash? hash;

  /// Read ahead, in order, waiting to be sent.
  final pieces = Queue<(int, int, Future<Uint8List>)>();

  /// Where the next piece is read from.
  int offset = 0;
  bool accepted = false, paused = false, ended = false;

  Future<void> close() async {
    await hash?.cancel();
    await source.close();
  }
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
    this._duplex, {
    required this.store,
    required this.freeSpace,
    required this.isComplete,
    this.chunkSize = 256 * 1024,
    this.inFlight = 4,
    this.pingEvery = const Duration(seconds: 5),
    Stream<Frame>? frames,
  }) {
    unawaited(_read(frames ?? FrameChannel(_duplex).rest()));
    unawaited(_write());
    _ping = Timer.periodic(pingEvery, (_) {
      if (DateTime.now().difference(_lastHeard) > pingEvery * 4) {
        close();
      } else if (_urgent.isEmpty) {
        _post({'t': 'ping'});
      }
    });
  }

  Duplex _duplex;
  final FileStore store;
  final Future<int> Function() freeSpace;
  final bool Function(String id) isComplete;
  int chunkSize;

  /// How many pieces of a file may be read, encrypted or sent at once.
  int inFlight;
  final Duration pingEvery;

  final _events = StreamController<SessionEvent>();
  final _closed = Completer<void>();
  late final _control = _SessionControl(this);
  final _moved = Completer<Stream<Frame>>();
  Duplex? _old;
  Future<void>? _said;
  final _urgent = Queue<Frame>();
  final _out = <String, _Outgoing>{};
  final _in = <String, _Incoming>{};
  final _pausedByMe = <String>{};
  late final Timer _ping;
  var _wake = Completer<void>();
  int _sending = 0;
  var _lastHeard = DateTime.now();

  /// Kept back from a full disk so the phone stays usable.
  static const reserveBytes = 20 * 1024 * 1024;

  /// Carries messages about the connection itself alongside the chat.
  Control get control => _control;

  /// Continues on another pipe that both phones have opened, without losing
  /// or repeating anything: each side ends the old one with "moved", and
  /// reads it to that point before turning to the new one.
  Future<void> moveTo(
    Duplex next,
    Stream<Frame> frames, {
    required int chunkSize,
    required int inFlight,
  }) async {
    final old = _old = _duplex;
    // What was said before the move, "Wi-Fi works" included, goes before it.
    while (_urgent.isNotEmpty) {
      old.send(encodeFrame(_urgent.removeFirst())).ignore();
    }
    final said = _said = old.send(encodeFrame(Frame({'t': 'moved'})));
    _duplex = next;
    this.chunkSize = chunkSize;
    this.inFlight = inFlight;
    _moved.complete(frames);
    _wakeUp();
    await said;
  }

  Stream<SessionEvent> get events => _events.stream;
  Future<void> get done => _closed.future;
  bool get isClosed => _closed.isCompleted;

  void sendText(String id, String text, {String? replyTo, String? quote}) =>
      _post({
        't': 'text',
        'id': id,
        'text': text,
        'replyTo': ?replyTo,
        'quote': ?quote,
      });

  void sendSeen(String id) => _post({'t': 'seen', 'id': id});

  void sendDelete(String id) => _post({'t': 'delete', 'id': id});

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
    _control._end();
    _ping.cancel();
    _wakeUp();
    await _old?.close();
    await _duplex.close();
    for (final o in _out.values) {
      await o.close();
    }
  }

  Future<void> _drop(String id) async {
    await _out.remove(id)?.close();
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
          await _duplex.send(encodeFrame(_urgent.removeFirst()));
          continue;
        }
        final next = _out.values
            .where((o) => o.accepted && !o.paused && !o.ended)
            .firstOrNull;
        if (next != null) _readAhead(next);
        if (next == null || next.pieces.isEmpty && !_isRead(next)) {
          _wake = Completer();
          await _wake.future;
          continue;
        }
        await _sendNext(next);
      }
    } catch (_) {
      await close();
    }
  }

  bool _isRead(_Outgoing o) => o.offset >= o.source.length;

  void _readAhead(_Outgoing o) {
    while (!_isRead(o) && o.pieces.length + _sending < inFlight) {
      final left = o.source.length - o.offset;
      final count = left < chunkSize ? left : chunkSize;
      o.pieces.add((o.offset, count, o.source.read(o.offset, count)..ignore()));
      o.offset += count;
    }
  }

  Future<void> _sendNext(_Outgoing o) async {
    if (o.pieces.isEmpty) {
      o.ended = true;
      // The hash may still be running; let other frames go meanwhile.
      unawaited(
        o.hash!
            .finish(o.source.length)
            .then(
              (h) => _post({'t': 'end', 'id': o.id, 'sha256': h}),
              onError: (_) => _sourceLost(o),
            ),
      );
      return;
    }
    final (at, count, reading) = o.pieces.removeFirst();
    final Uint8List data;
    try {
      data = await reading;
      if (data.length != count) {
        throw const FileSystemException('The file is shorter');
      }
    } catch (_) {
      return _sourceLost(o);
    }
    if (!_out.containsKey(o.id)) return;
    _sending++;
    // Not awaited, so the next piece is read and encrypted meanwhile.
    unawaited(
      _duplex
          .send(encodeFrame(Frame({'t': 'data', 'id': o.id, 'at': at}, data)))
          .then((_) {
            _sending--;
            _wakeUp();
            if (_out[o.id] == o) _emit(FileProgress(o.id, at + data.length));
          }, onError: (_) => close()),
    );
  }

  void _sourceLost(_Outgoing o) {
    if (isClosed || _out.remove(o.id) == null) return;
    unawaited(o.close());
    _post({'t': 'cancel', 'id': o.id});
    _emit(FileFailed(o.id, 'This file can no longer be read'));
  }

  Future<void> _read(Stream<Frame> frames) async {
    try {
      if (await _readUntilMoved(frames)) {
        final next = await _moved.future.timeout(const Duration(seconds: 10));
        // The other phone may still be reading the end of the old pipe.
        await _said;
        Timer(const Duration(seconds: 3), () => _old?.close());
        await _readUntilMoved(next);
      }
    } catch (_) {
      // A broken or misbehaving connection ends the session.
    } finally {
      await store.releaseAll();
      await close();
      await _events.close();
    }
  }

  Future<bool> _readUntilMoved(Stream<Frame> frames) async {
    final it = StreamIterator(frames);
    while (await it.moveNext()) {
      final f = it.current;
      _lastHeard = DateTime.now();
      if (f.type == 'moved') return true;
      await _handle(f);
      // Writing to a slow disk must not look like a silent peer.
      _lastHeard = DateTime.now();
    }
    return false;
  }

  Future<void> _handle(Frame f) async {
    final h = f.header;
    if (f.type == 'ping') return;
    if (f.type == 'wifi' || f.type == 'wifi_result') return _control._add(f);
    if (f.type == 'bye') {
      _peerLeft = true;
      return close();
    }
    final id = h['id'];
    if (!isValidTransferId(id)) throw const FormatException('Bad id');
    id as String;
    switch (f.type) {
      case 'text':
        final quote = h['quote'] as String?;
        _emit(
          TextReceived(
            id,
            h['text'] as String,
            isValidTransferId(h['replyTo']) ? h['replyTo'] as String : null,
            quote != null && quote.length > 200
                ? quote.substring(0, 200)
                : quote,
          ),
        );
        _post({'t': 'got', 'id': id});
      case 'seen':
        _emit(Seen(id));
        _post({'t': 'seenGot', 'id': id});
      case 'seenGot':
        _emit(SeenConfirmed(id));
      case 'delete':
        if (_in.containsKey(id)) await _drop(id);
        _emit(Deleted(id));
        _post({'t': 'deleteGot', 'id': id});
      case 'deleteGot':
        _emit(DeleteConfirmed(id));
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
          ..hash = (o.source.startHash()..available(o.source.length))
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
          _post({
            't': 'failed',
            'id': id,
            'reason': 'The receiving phone ran out of space',
          });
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
        await o.close();
        _emit(FileDone(id));
      case 'failed':
        final o = _out.remove(id);
        if (o == null) return;
        await o.close();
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

class _SessionControl implements Control {
  _SessionControl(this._session);
  final PeerSession _session;
  final _waiting = Queue<Frame>();
  Completer<void>? _more;

  void _add(Frame f) {
    // Nobody needs more; a flood must not fill the memory.
    if (_waiting.length < 8) _waiting.add(f);
    _end();
  }

  void _end() {
    _more?.complete();
    _more = null;
  }

  @override
  Future<void> send(Frame f) async {
    if (_session.isClosed) throw const SocketException('Connection closed');
    _session._post(f.header);
  }

  @override
  Future<Frame> next(String type, [String? orType]) async {
    while (_waiting.isEmpty) {
      if (_session.isClosed) throw const SocketException('Connection closed');
      await (_more ??= Completer()).future;
    }
    final f = _waiting.removeFirst();
    if (f.type != type && f.type != orType) {
      throw FormatException('Expected $type, got ${f.type}');
    }
    return f;
  }
}
