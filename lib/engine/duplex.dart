import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'aead.dart';
import 'frame.dart';

/// A two-way byte pipe. [send] completes once more data may be written.
abstract class Duplex {
  Stream<List<int>> get input;
  Future<void> send(Uint8List bytes);
  Future<void> close();
}

class SocketDuplex implements Duplex {
  SocketDuplex(this.socket) {
    socket.setOption(SocketOption.tcpNoDelay, true);
    // Write errors also surface through send(); keep them from going unhandled.
    socket.done.then((_) {}, onError: (_) {});
  }
  final Socket socket;
  @override
  Stream<List<int>> get input => socket;
  Future<void> _last = Future.value();

  @override
  Future<void> send(Uint8List bytes) {
    final result = _last.then((_) {
      socket.add(bytes);
      return socket.flush();
    });
    _last = result.then((_) {}, onError: (_) {});
    return result;
  }

  @override
  Future<void> close() async => socket.destroy();
}

/// Set-up messages between two phones, in either phase of a connection.
abstract class Control {
  Future<void> send(Frame f);

  /// The next message, which must be of one of these [types].
  Future<Frame> next(String type, [String? orType]);
}

/// Reads frames one at a time, so a handshake can hand the rest onwards.
class FrameChannel implements Control {
  FrameChannel(this.duplex) : _it = StreamIterator(_decode(duplex.input));
  final Duplex duplex;
  final StreamIterator<Frame> _it;

  static Stream<Frame> _decode(Stream<List<int>> input) async* {
    final decoder = FrameDecoder();
    await for (final chunk in input) {
      yield* Stream.fromIterable(decoder.add(chunk));
    }
  }

  @override
  Future<void> send(Frame f) => duplex.send(encodeFrame(f));

  @override
  Future<Frame> next(String type, [String? orType]) async {
    if (!await _it.moveNext()) throw const SocketException('Connection closed');
    final f = _it.current;
    if (f.type != type && f.type != orType) {
      throw FormatException('Expected $type, got ${f.type}');
    }
    return f;
  }

  Stream<Frame> rest() async* {
    while (await _it.moveNext()) {
      yield _it.current;
    }
  }

  Future<void> close() async {
    await duplex.close();
  }
}

/// Like asyncMap, but works on up to [ahead] items at once. Results keep
/// their order.
Stream<T> mapAhead<S, T>(
  Stream<S> source,
  Future<T> Function(S) work, {
  int ahead = 4,
}) {
  late final StreamController<T> out;
  late final StreamSubscription<S> sub;
  var busy = 0, held = false;
  Future<void> last = Future.value();

  void pace() {
    final hold = busy >= ahead || out.isPaused;
    if (hold == held) return;
    held = hold;
    hold ? sub.pause() : sub.resume();
  }

  void fail(Object e, StackTrace s) {
    if (out.isClosed) return;
    out.addError(e, s);
    unawaited(out.close());
    unawaited(sub.cancel());
  }

  out = StreamController<T>(
    onListen: () => sub = source.listen(
      (item) {
        busy++;
        final result = Future.sync(() => work(item))..ignore();
        last = last.then((_) async {
          try {
            final value = await result;
            if (!out.isClosed) out.add(value);
          } on Object catch (e, s) {
            fail(e, s);
          }
          busy--;
          if (!out.isClosed) pace();
        });
        pace();
      },
      onError: (Object e, StackTrace s) => last = last.then((_) => fail(e, s)),
      onDone: () => last = last.then((_) {
        if (!out.isClosed) unawaited(out.close());
      }),
    ),
    onPause: pace,
    onResume: pace,
    // Not waited for: a source that is itself waiting for data never ends.
    onCancel: () => unawaited(sub.cancel()),
  );
  return out.stream;
}

/// AES-GCM on top of a [FrameChannel], with one key per direction and a
/// counter nonce, so frames cannot be replayed, dropped or reordered.
class SecureDuplex implements Duplex {
  SecureDuplex(this._channel, this._sendKey, this._receiveKey, [Aead? aead])
    : _aead = aead ?? DartAead();
  final FrameChannel _channel;
  final Uint8List _sendKey, _receiveKey;
  final Aead _aead;
  int _sent = 0, _received = 0;
  Future<void> _lastSend = Future.value();

  static Uint8List _nonce(int n) {
    final b = Uint8List(12);
    ByteData.sublistView(b).setUint64(4, n);
    return b;
  }

  @override
  late final Stream<List<int>> input = mapAhead(_channel.rest(), (f) {
    if (f.type != 'sealed' || f.body.length < 16) {
      throw const FormatException('Unencrypted data');
    }
    return _aead.open(_receiveKey, _nonce(_received++), f.body);
  });

  @override
  Future<void> send(Uint8List bytes) {
    // Sealing starts at once; only the writing waits for its turn.
    final sealed = _aead.seal(_sendKey, _nonce(_sent++), bytes)..ignore();
    final result = _lastSend.then(
      (_) async => _channel.send(Frame({'t': 'sealed'}, await sealed)),
    );
    _lastSend = result.then((_) {}, onError: (_) {});
    return result;
  }

  @override
  Future<void> close() => _channel.close();
}
