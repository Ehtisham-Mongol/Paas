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
  @override
  Future<void> send(Uint8List bytes) {
    socket.add(bytes);
    return socket.flush();
  }

  @override
  Future<void> close() async => socket.destroy();
}

/// Reads frames one at a time, so a handshake can hand the rest onwards.
class FrameChannel {
  FrameChannel(this.duplex) : _it = StreamIterator(_decode(duplex.input));
  final Duplex duplex;
  final StreamIterator<Frame> _it;

  static Stream<Frame> _decode(Stream<List<int>> input) async* {
    final decoder = FrameDecoder();
    await for (final chunk in input) {
      yield* Stream.fromIterable(decoder.add(chunk));
    }
  }

  Future<void> send(Frame f) => duplex.send(encodeFrame(f));

  Future<Frame> next(String type) async {
    if (!await _it.moveNext()) throw const SocketException('Connection closed');
    final f = _it.current;
    if (f.type != type) {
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
  late final Stream<List<int>> input = _channel.rest().asyncMap((f) {
    if (f.type != 'sealed' || f.body.length < 16) {
      throw const FormatException('Unencrypted data');
    }
    return _aead.open(_receiveKey, _nonce(_received++), f.body);
  });

  @override
  Future<void> send(Uint8List bytes) {
    final result = _lastSend.then((_) async {
      final body = await _aead.seal(_sendKey, _nonce(_sent++), bytes);
      await _channel.send(Frame({'t': 'sealed'}, body));
    });
    _lastSend = result.then((_) {}, onError: (_) {});
    return result;
  }

  @override
  Future<void> close() => _channel.close();
}
