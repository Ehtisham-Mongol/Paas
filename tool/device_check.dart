// Runs the native cipher and Wi-Fi Direct hosting on a phone or emulator:
// (with two of them and tool/relay.cjs, also joining and a transfer)
// flutter run --release -t tool/device_check.dart, then read the log.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:offline_share/engine/aead.dart';
import 'package:offline_share/engine/connector.dart';
import 'package:offline_share/engine/duplex.dart';
import 'package:offline_share/engine/file_store.dart';
import 'package:offline_share/engine/pairing.dart';
import 'package:offline_share/engine/session.dart';
import 'package:offline_share/link/bridge.dart';
import 'package:path_provider/path_provider.dart';

void say(String s) => debugPrint('CHECK $s');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const SizedBox());
  final bridge = Bridge(), dart = DartAead();
  final key = randomBytes(32),
      nonce = randomBytes(12),
      data = randomBytes(5000);
  final sealed = Uint8List.fromList(await bridge.seal(key, nonce, data));
  final same = '${await dart.seal(key, nonce, data)}' == '$sealed';
  final back = '${await bridge.open(key, nonce, sealed)}' == '$data';
  sealed[7] ^= 1;
  var refused = false;
  try {
    await bridge.open(key, nonce, sealed);
  } on Object catch (_) {
    refused = true;
  }
  say('native cipher matches=$same opens=$back refusesChanged=$refused');

  final dir = await getTemporaryDirectory();
  for (final d in ['a', 'b', 'z', 't']) {
    final old = Directory('${dir.path}/$d');
    if (old.existsSync()) old.deleteSync(recursive: true);
  }
  final src = File('${dir.path}/src')..writeAsBytesSync(randomBytes(1 << 20));
  final raf = src.openSync(mode: FileMode.append);
  final block = src.readAsBytesSync();
  for (var i = 1; i < 48; i++) {
    raf.writeFromSync(block);
  }
  raf.closeSync();
  final part = Uint8List.sublistView(block, 0, 512 * 1024);
  Future<void> time(String what, Future<void> Function(int) work) async {
    final sw = Stopwatch()..start();
    for (var i = 0; i < 40; i++) {
      await work(i);
    }
    say('$what: ${20000 ~/ sw.elapsedMilliseconds} MB/s');
  }

  final source = await bridge.openSource(src.path);
  await time('read', (i) => source.read(i << 19, 512 * 1024));
  await time('seal', (_) => bridge.seal(key, nonce, part));
  final whole = await bridge.seal(key, nonce, part);
  await time('unseal', (_) => bridge.open(key, nonce, whole));
  final out = FileStore(Directory('${dir.path}/t'));
  await time('write', (i) => out.append('cccccccc-1', i << 19, part));
  await out.discard('cccccccc-1');
  await source.close();
  final server = await ServerSocket.bind('127.0.0.1', 0);
  final incoming = server.first;
  final a = await Socket.connect('127.0.0.1', server.port), b = await incoming;
  PeerSession side(Socket s, String d) => PeerSession(
    SecureDuplex(FrameChannel(SocketDuplex(s)), key, key, bridge),
    store: FileStore(Directory('${dir.path}/$d'), startHash: bridge.startHash),
    freeSpace: () async => 1 << 50,
    isComplete: (_) => false,
    chunkSize: 512 * 1024,
  );
  final x = side(a, 'a'), y = side(b, 'b');
  x.events.listen((_) {});
  final sw = Stopwatch()..start();
  x.sendFile('aaaaaaaa-1', await bridge.openSource(src.path), name: 'm');
  var moved = 0;
  await for (final e in y.events) {
    if (e is FileProgress && e.bytes == 48 << 20)
      moved = sw.elapsedMilliseconds;
    if (e is FileDone || e is FileFailed) {
      say(
        '$e: 48 MB at ${48000 ~/ moved} MB/s, both ends on this device; '
        'verified after ${sw.elapsedMilliseconds} ms',
      );
      break;
    }
  }
  await x.close();
  final hello = await Socket.connect('10.0.2.2', 5599).catchError((Object e) {
    say('no relay, so Wi-Fi Direct is not checked');
    exit(0);
  });
  // The relay stands in for Bluetooth; it tells the first phone to host.
  final chunks = StreamIterator(hello);
  await chunks.moveNext();
  final initiator = chunks.current.first == 1;
  say(
    'wifi on=${await bridge.isOn()} 5GHz=${await bridge.supports5GHz()} joins=$initiator',
  );
  try {
    final paired = await pair(
      raw: _Relay(hello, chunks),
      initiator: initiator,
      myId: initiator ? 'joiner' : 'host',
      myName: 'x',
      knownSecret: (_) async => null,
      confirm: (_, _) async => true,
    );
    final sw = Stopwatch()..start();
    final c = await openLink(
      live: false,
      paired,
      initiator: initiator,
      wifi: bridge,
      aead: bridge,
    );
    say('fast=${c.fast} slow=${c.slow} after ${sw.elapsedMilliseconds} ms');
    final z = PeerSession(
      c.duplex,
      frames: c.frames,
      store: FileStore(Directory('${dir.path}/z'), startHash: bridge.startHash),
      freeSpace: () async => 1 << 50,
      isComplete: (_) => false,
      chunkSize: 512 * 1024,
    );
    if (c.fast && initiator) {
      z.sendFile('bbbbbbbb-1', await bridge.openSource(src.path), name: 'w');
    }
    sw.reset();
    await for (final e in z.events.timeout(const Duration(seconds: 60))) {
      if (e is FileProgress && e.bytes == 48 << 20) {
        say('48 MB over the link at ${48000 ~/ sw.elapsedMilliseconds} MB/s');
      }
      if (e is FileDone || e is FileFailed) {
        say('$e');
        break;
      }
    }
  } on Object catch (e) {
    say('failed: $e');
  }
  say('end');
}

class _Relay implements Duplex {
  _Relay(this.socket, this.chunks);
  final Socket socket;
  final StreamIterator<Uint8List> chunks;
  @override
  Stream<List<int>> get input async* {
    while (await chunks.moveNext()) {
      yield chunks.current;
    }
  }

  @override
  Future<void> send(Uint8List bytes) {
    socket.add(bytes);
    return socket.flush();
  }

  @override
  Future<void> close() async => socket.destroy();
}
