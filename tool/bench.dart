import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:offline_share/engine/aead.dart';
import 'package:offline_share/engine/duplex.dart';
import 'package:offline_share/engine/file_store.dart';
import 'package:offline_share/engine/running_hash.dart';
import 'package:offline_share/engine/session.dart';

class NoHash implements RunningHash {
  @override
  void available(int bytes) {}
  @override
  Future<String> finish(int size) async => 'x';
  @override
  Future<void> cancel() async {}
}

class Mem implements ByteSource {
  final block = Uint8List(1 << 20);
  @override
  int get length => 100 << 20;
  @override
  Future<Uint8List> read(int o, int c) async =>
      Uint8List.sublistView(block, 0, c);
  @override
  RunningHash startHash() => NoHash();
  @override
  Future<void> close() async {}
}

/// Costs the copies of sealing but not the cipher, which the phone does natively.
class CopyAead implements Aead {
  @override
  Future<Uint8List> seal(Uint8List k, Uint8List n, Uint8List d) async =>
      Uint8List(d.length + 16)..setAll(0, d);
  @override
  Future<Uint8List> open(Uint8List k, Uint8List n, Uint8List s) async =>
      Uint8List.fromList(Uint8List.sublistView(s, 0, s.length - 16));
}

Future<void> main() async {
  final dir = Directory.systemTemp.createTempSync('bench');
  final f = File('${dir.path}/h')..writeAsBytesSync(Uint8List(50 << 20));
  var sw = Stopwatch()..start();
  await dartHashFile(f);
  print('dart hash: ${50000 ~/ sw.elapsedMilliseconds} MB/s');
  for (final sealed in [true, false]) {
    for (final chunk in [256 << 10, 512 << 10]) {
      final s = await ServerSocket.bind('127.0.0.1', 0);
      final w = s.first;
      final a = await Socket.connect('127.0.0.1', s.port), b = await w;
      final key = Uint8List(32);
      Duplex pipe(Socket s) => sealed
          ? SecureDuplex(FrameChannel(SocketDuplex(s)), key, key, CopyAead())
          : SocketDuplex(s);
      PeerSession mk(Socket s, String d) => PeerSession(
        pipe(s),
        store: FileStore(
          Directory('${dir.path}/$d$sealed$chunk'),
          startHash: (_) => NoHash(),
        ),
        freeSpace: () async => 1 << 50,
        isComplete: (_) => false,
        chunkSize: chunk,
      );
      final x = mk(a, 'a'), y = mk(b, 'b');
      x.events.listen((_) {});
      sw = Stopwatch()..start();
      x.sendFile('aaaaaaaa-1', Mem(), name: 'm');
      await y.events.firstWhere((e) => e is FileDone);
      print(
        'sealed=$sealed chunk=${chunk >> 10}K: ${100000 ~/ sw.elapsedMilliseconds} MB/s (both ends on one core)',
      );
      await x.close();
    }
  }
  dir.deleteSync(recursive: true);
  exit(0);
}
