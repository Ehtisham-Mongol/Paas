import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:offline_share/engine/aead.dart';
import 'package:offline_share/engine/connector.dart';
import 'package:offline_share/engine/duplex.dart';
import 'package:offline_share/engine/file_store.dart';
import 'package:offline_share/engine/running_hash.dart';
import 'package:offline_share/engine/session.dart';
import 'package:offline_share/link/bridge.dart';

const id1 = 'aaaaaaaa-1', id2 = 'bbbbbbbb-2';

class Side {
  Side(this.session) {
    session.events.listen(log.add);
  }
  final PeerSession session;
  final log = <SessionEvent>[];
  Future<T> wait<T extends SessionEvent>([bool Function(T)? test]) async {
    final end = DateTime.now().add(const Duration(seconds: 40));
    while (DateTime.now().isBefore(end)) {
      for (final e in log.whereType<T>()) {
        if (test == null || test(e)) return e;
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    throw TimeoutException('no $T in $log');
  }
}

/// As quick as the phone's own AES, which tests cannot reach.
class QuickAead implements Aead {
  @override
  Future<Uint8List> seal(Uint8List k, Uint8List n, Uint8List d) async =>
      Uint8List(d.length + 16)
        ..setAll(0, d)
        ..setAll(d.length, n);
  @override
  Future<Uint8List> open(Uint8List k, Uint8List n, Uint8List s) async =>
      Uint8List.sublistView(s, 0, s.length - 16);
}

/// Finishes in a random order, like native calls on several threads.
class JumpyAead extends QuickAead {
  final _r = Random(3);
  Future<void> _wait() => Future.delayed(Duration(milliseconds: _r.nextInt(6)));
  @override
  Future<Uint8List> seal(Uint8List k, Uint8List n, Uint8List d) async {
    await _wait();
    return super.seal(k, n, d);
  }

  @override
  Future<Uint8List> open(Uint8List k, Uint8List n, Uint8List s) async {
    await _wait();
    for (var i = 0; i < 12; i++) {
      if (s[s.length - 16 + i] != n[i]) throw const FormatException('order');
    }
    return super.open(k, n, s);
  }
}

/// Counts how far reading runs ahead, and whether its hash was stopped.
class CountingSource extends FileSource {
  CountingSource(super.file);
  int reading = 0, most = 0;
  RunningHash? hash;
  @override
  Future<Uint8List> read(int offset, int count) async {
    most = max(most, ++reading);
    await Future<void>.delayed(const Duration(milliseconds: 2));
    final data = await super.read(offset, count);
    reading--;
    return data;
  }

  @override
  RunningHash startHash() => hash = super.startHash();
}

class FakeWifi implements WifiLink {
  FakeWifi({
    this.works = true,
    this.canHost = true,
    this.on = true,
    this.joinTakes = Duration.zero,
  });
  final Duration joinTakes;
  final bool works, canHost, on;
  bool hosted = false;
  @override
  Future<bool> isOn() async => on;
  bool left = false;
  @override
  Future<bool> supports5GHz() async => true;
  @override
  Future<WifiCredentials> host({required bool ghz5}) async {
    hosted = true;
    if (!canHost) throw const SocketException('no wifi');
    return WifiCredentials('DIRECT-x', 'pw', '127.0.0.1', frequency: 5745);
  }

  @override
  Future<void> join(WifiCredentials c) async {
    expect(c.frequency, 5745);
    await Future<void>.delayed(joinTakes);
    if (!works) throw const SocketException('declined');
  }

  @override
  Future<void> leave() async => left = true;
}

late Directory tmp, inbox;
void useFolders() {
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('share');
    inbox = Directory('${tmp.path}/in')..createSync();
  });
  tearDown(() async {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    try {
      tmp.deleteSync(recursive: true);
    } on FileSystemException catch (_) {}
  });
}

File makeFile(String name, int size) {
  final r = Random(7);
  final block = Uint8List.fromList(
    List.generate(min(size, 1 << 20), (_) => r.nextInt(256)),
  );
  final f = File('${tmp.path}/$name');
  final raf = f.openSync(mode: FileMode.write);
  for (var left = size; left > 0; left -= block.length) {
    block[0] = left & 255;
    raf.writeFromSync(block, 0, min(left, block.length));
  }
  raf.closeSync();
  return f;
}

Future<(Side, Side)> connect({
  int free = 1 << 50,
  Set<String> complete = const {},
  Aead? aead,
}) async {
  final server = await ServerSocket.bind('127.0.0.1', 0);
  final incoming = server.first;
  final c = await Socket.connect('127.0.0.1', server.port);
  final s = await incoming;
  Side side(Socket x, String dir) => Side(
    PeerSession(
      SecureDuplex(
        FrameChannel(SocketDuplex(x)),
        Uint8List(32),
        Uint8List(32),
        aead ?? QuickAead(),
      ),
      store: FileStore(Directory(dir)),
      freeSpace: () async => free,
      isComplete: complete.contains,
    ),
  );
  final a = side(c, '${tmp.path}/a'), b = side(s, inbox.path);
  addTearDown(() async {
    await a.session.close();
    await b.session.close();
  });
  return (a, b);
}

PickedFile picked(File f) =>
    PickedFile(f.path, f.uri.pathSegments.last, f.lengthSync(), '');
