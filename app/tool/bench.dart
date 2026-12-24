import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'package:offline_share/engine/duplex.dart';
import 'package:offline_share/engine/file_store.dart';
import 'package:offline_share/engine/session.dart';
import 'package:offline_share/engine/tls.dart';

class Mem implements ByteSource {
  final block = Uint8List(1 << 20);
  @override
  int get length => 100 << 20;
  @override
  Future<Uint8List> read(int o, int c) async => Uint8List.sublistView(block, 0, c);
  @override
  Future<String> sha256() async => 'x';
  @override
  Future<void> close() async {}
}

Future<void> main() async {
  final dir = Directory.systemTemp.createTempSync('bench');
  final f = File('${dir.path}/h')..writeAsBytesSync(Uint8List(50 << 20));
  var sw = Stopwatch()..start();
  await dartHashFile(f);
  print('dart hash: ${50000 ~/ sw.elapsedMilliseconds} MB/s');
  for (final tls in [true, false]) {
    for (final chunk in [256 << 10, 512 << 10]) {
      final id = TlsIdentity.generate();
      Socket a, b;
      if (tls) {
        final s = await SecureServerSocket.bind('127.0.0.1', 0, id.context);
        final w = s.first;
        a = await connectPinned('127.0.0.1', s.port, id.fingerprint);
        b = await w;
      } else {
        final s = await ServerSocket.bind('127.0.0.1', 0);
        final w = s.first;
        a = await Socket.connect('127.0.0.1', s.port);
        b = await w;
      }
      PeerSession mk(Socket s, String d) => PeerSession(SocketDuplex(s),
          store: FileStore(Directory('${dir.path}/$d$tls$chunk'), hashFile: (_) async => 'x'),
          freeSpace: () async => 1 << 50, isComplete: (_) => false, chunkSize: chunk);
      final x = mk(a, 'a'), y = mk(b, 'b');
      x.events.listen((_) {});
      sw = Stopwatch()..start();
      x.sendFile('aaaaaaaa-1', Mem(), name: 'm');
      await y.events.firstWhere((e) => e is FileDone);
      print('tls=$tls chunk=${chunk >> 10}K: ${100000 ~/ sw.elapsedMilliseconds} MB/s (both ends on one core)');
      await x.close();
    }
  }
  dir.deleteSync(recursive: true);
  exit(0);
}
