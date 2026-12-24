import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:offline_share/engine/aead.dart';
import 'package:offline_share/engine/connector.dart';
import 'package:offline_share/engine/duplex.dart';
import 'package:offline_share/engine/file_store.dart';
import 'package:offline_share/engine/frame.dart';
import 'package:offline_share/engine/pairing.dart';
import 'package:offline_share/engine/session.dart';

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

class FakeWifi implements WifiLink {
  FakeWifi({this.works = true, this.canHost = true, this.on = true});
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
    if (!works) throw const SocketException('declined');
  }

  @override
  Future<void> leave() async => left = true;
}

void main() {
  late Directory tmp, inbox;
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
          QuickAead(),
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

  group('frames', () {
    final f = Frame({'t': 'data', 'n': 'سلام'}, Uint8List.fromList([1, 2, 3]));
    test('survive being split into single bytes', () {
      final d = FrameDecoder();
      final got = [
        for (final b in encodeFrame(f)) ...d.add([b]),
      ];
      expect(got.single.header, f.header);
      expect(got.single.body, [1, 2, 3]);
    });
    test('several in one chunk plus a partial one', () {
      final d = FrameDecoder(), e = encodeFrame(f);
      expect(d.add([...e, ...e, ...e.take(9)]), hasLength(2));
      expect(d.add(e.skip(9).toList()), hasLength(1));
    });
    test('oversized is rejected', () {
      final e = Uint8List(8);
      ByteData.sublistView(e).setUint32(4, maxBodyBytes + 1);
      expect(() => FrameDecoder().add(e), throwsFormatException);
    });
  });

  group('storage', () {
    test('names cannot escape the folder', () {
      expect(safeName('../../etc/passwd'), 'passwd');
      expect(safeName(r'C:\x\a?.txt'), 'a_.txt');
      expect(safeName('..'), 'file');
      expect(safeName('${'a' * 300}.jpg'), hasLength(120));
      expect(safeName('${'a' * 300}.jpg'), endsWith('.jpg'));
    });
    test('ids cannot be paths', () {
      expect(isValidTransferId('../../../x'), isFalse);
      expect(isValidTransferId(id1), isTrue);
    });
    test('same name does not overwrite', () async {
      final s = FileStore(inbox);
      for (final id in [id1, id2]) {
        await s.append(id, 0, Uint8List.fromList([1]));
      }
      final sha = await dartHashFile(File('${inbox.path}/$id1.part'));
      expect((await s.finish(id1, 'p.jpg', sha)).path, endsWith('p.jpg'));
      expect((await s.finish(id2, 'p.jpg', sha)).path, endsWith('p (1).jpg'));
    });
    test('wrong hash deletes the file', () async {
      final s = FileStore(inbox);
      await s.append(id1, 0, Uint8List.fromList([1]));
      await expectLater(
        s.finish(id1, 'x', 'nope'),
        throwsA(isA<CorruptFileException>()),
      );
      expect(inbox.listSync(), isEmpty);
    });
    test('discard waits for a write in progress', () async {
      final s = FileStore(inbox);
      for (var n = 0; n < 20; n++) {
        final writing = s.append(id1, 0, Uint8List(8 << 20));
        await s.discard(id1);
        await writing;
        expect(inbox.listSync(), isEmpty);
      }
    });
  });

  group('session over TCP', () {
    test('text arrives and is confirmed', () async {
      final (a, b) = await connect();
      a.session.sendText(id1, 'Assalam o alaikum 👋');
      expect((await b.wait<TextReceived>()).text, 'Assalam o alaikum 👋');
      expect((await a.wait<TextDelivered>()).id, id1);
    });

    test('100 MB file arrives intact, text overtakes it', () async {
      final f = makeFile('big.bin', 100 << 20);
      final (a, b) = await connect();
      final sw = Stopwatch()..start();
      a.session.sendFile(id1, FileSource(f), name: 'big.bin');
      await b.wait<FileProgress>((e) => e.bytes > 0);
      a.session.sendText(id2, 'hi');
      await b.wait<TextReceived>();
      expect(b.log.whereType<FileDone>(), isEmpty);
      final done = await b.wait<FileDone>();
      // ignore: avoid_print
      print('100 MB in ${sw.elapsedMilliseconds} ms incl. hashing');
      expect(await dartHashFile(done.file!), await dartHashFile(f));
      await a.wait<FileDone>();
    }, timeout: const Timeout(Duration(minutes: 1)));

    test('leaving tells the other phone it was on purpose', () async {
      final (a, b) = await connect();
      await a.session.leave();
      await b.session.done;
      expect(b.session.peerLeft, isTrue);
    });

    test('empty file arrives', () async {
      final (a, b) = await connect();
      a.session.sendFile(id1, FileSource(makeFile('e', 0)), name: 'e.txt');
      expect((await b.wait<FileDone>()).file!.lengthSync(), 0);
    });

    test('resumes after the connection drops', () async {
      final f = makeFile('r.bin', 60 << 20);
      final (a, b) = await connect();
      a.session.sendFile(id1, FileSource(f), name: 'r.bin');
      await b.wait<FileProgress>((e) => e.bytes > 8 << 20);
      await a.session.close();
      await b.session.done;
      final (c, d) = await connect();
      c.session.sendFile(id1, FileSource(f), name: 'r.bin');
      expect((await d.wait<FileProgress>()).bytes, greaterThan(8 << 20));
      final done = await d.wait<FileDone>();
      expect(await dartHashFile(done.file!), await dartHashFile(f));
    });

    test('pause from the receiver stops data, then continues', () async {
      final (a, b) = await connect();
      a.session.sendFile(
        id1,
        FileSource(makeFile('p.bin', 80 << 20)),
        name: 'p.bin',
      );
      await b.wait<FileProgress>((e) => e.bytes > 1 << 20);
      b.session.setPaused(id1, true);
      await a.wait<FilePaused>((e) => e.paused);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      final at = b.log.whereType<FileProgress>().last.bytes;
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(b.log.whereType<FileProgress>().last.bytes, at);
      expect(at, lessThan(80 << 20));
      b.session.setPaused(id1, false);
      await b.wait<FileDone>();
    });

    test('cancel removes the partial file, connection survives', () async {
      final (a, b) = await connect();
      a.session.sendFile(
        id1,
        FileSource(makeFile('c.bin', 80 << 20)),
        name: 'c.bin',
      );
      await b.wait<FileProgress>((e) => e.bytes > 1 << 20);
      await b.session.cancel(id1);
      await a.wait<FileCancelled>();
      a.session.sendText(id2, 'still here');
      await b.wait<TextReceived>();
      expect(inbox.listSync(), isEmpty);
    });

    test('too little space is reported before sending', () async {
      final (a, b) = await connect(free: 1000);
      a.session.sendFile(id1, FileSource(makeFile('s', 5000)), name: 's');
      expect((await a.wait<FileFailed>()).reason, contains('space'));
      expect(b.log.whereType<FileProgress>(), isEmpty);
    });

    test('a file the receiver already has is not sent again', () async {
      final (a, b) = await connect(complete: {id1});
      a.session.sendFile(id1, FileSource(makeFile('s', 5000)), name: 's');
      await a.wait<FileDone>();
      expect(b.log, isEmpty);
    });

    test('changed data and wrong keys are refused', () async {
      final aead = DartAead(), key = randomBytes(32), nonce = randomBytes(12);
      final sealed = await aead.seal(key, nonce, Uint8List.fromList([1, 2]));
      expect(sealed, hasLength(18));
      expect(await aead.open(key, nonce, sealed), [1, 2]);
      await expectLater(
        aead.open(randomBytes(32), nonce, sealed),
        throwsA(anything),
      );
      sealed[0] ^= 1;
      await expectLater(aead.open(key, nonce, sealed), throwsA(anything));
    });
  });

  group('pairing', () {
    Future<List<Paired>> run({
      Uint8List? secretA,
      Uint8List? secretB,
      bool accept = true,
      List<String>? codes,
    }) {
      final (x, y) = PipeDuplex.pair();
      Future<Paired> side(Duplex d, bool init, String id, Uint8List? s) => pair(
        raw: d,
        initiator: init,
        myId: id,
        myName: 'Phone $id',
        knownSecret: (_) async => s,
        confirm: (code, _) async {
          codes?.add(code);
          return init || accept;
        },
      );
      return Future.wait([
        side(x, true, 'A', secretA),
        side(y, false, 'B', secretB),
      ]);
    }

    test('both see one code and share a secret', () async {
      final codes = <String>[];
      final r = await run(codes: codes);
      expect(codes, hasLength(2));
      expect(codes[0], codes[1]);
      expect(codes[0], matches(r'^\d{6}$'));
      expect(r[0].secret, r[1].secret);
      expect(r[0].peerName, 'Phone B');
    });
    test('declining on one phone stops both', () async {
      await expectLater(run(accept: false), throwsA(isA<PairingRejected>()));
    });
    test('known phones reconnect without a code', () async {
      final codes = <String>[], s = randomBytes(32);
      await run(secretA: s, secretB: s, codes: codes);
      expect(codes, isEmpty);
    });
    test('a phone pretending to be known is refused', () async {
      await expectLater(
        run(secretA: randomBytes(32), secretB: randomBytes(32)),
        throwsA(anything),
      );
    });

    Future<List<Connected>> upgrade(FakeWifi host, FakeWifi joiner) async {
      final r = await run();
      return Future.wait([
        upgradeToWifi(r[0], initiator: true, wifi: joiner),
        upgradeToWifi(r[1], initiator: false, wifi: host),
      ]);
    }

    Future<void> chatWorks(List<Connected> c) async {
      final sides = [
        for (final x in c)
          Side(
            PeerSession(
              x.duplex,
              frames: x.frames,
              store: FileStore(inbox),
              freeSpace: () async => 1 << 40,
              isComplete: (_) => false,
              chunkSize: 4096,
            ),
          ),
      ];
      sides[0].session.sendText(id1, 'one');
      sides[1].session.sendText(id2, 'two');
      expect((await sides[1].wait<TextReceived>()).text, 'one');
      expect((await sides[0].wait<TextReceived>()).text, 'two');
      sides[0].session.sendFile(
        id1,
        FileSource(makeFile('w', 50000)),
        name: 'w',
      );
      expect((await sides[1].wait<FileDone>()).file!.lengthSync(), 50000);
      for (final s in sides) {
        await s.session.close();
      }
    }

    test('moves to Wi-Fi', () async {
      final c = await upgrade(FakeWifi(), FakeWifi());
      expect(c.map((x) => x.fast), [true, true]);
      await chatWorks(c);
    });
    test('stays on Bluetooth when joining fails', () async {
      final c = await upgrade(FakeWifi(), FakeWifi(works: false));
      expect(c.map((x) => x.slow), [SlowReason.failed, SlowReason.failed]);
      await chatWorks(c);
    });
    test('stays on Bluetooth when hosting fails', () async {
      final c = await upgrade(FakeWifi(canHost: false), FakeWifi());
      expect(c.map((x) => x.slow), [SlowReason.failed, SlowReason.failed]);
      await chatWorks(c);
    });
    test('both phones learn whose Wi-Fi is off, without trying', () async {
      // The first result belongs to the joining phone.
      var host = FakeWifi(on: false);
      var c = await upgrade(host, FakeWifi());
      expect(c.map((x) => x.slow), [
        SlowReason.wifiOffThere,
        SlowReason.wifiOffHere,
      ]);
      expect(host.hosted, isFalse);
      await chatWorks(c);
      host = FakeWifi();
      c = await upgrade(host, FakeWifi(on: false));
      expect(c.map((x) => x.slow), [
        SlowReason.wifiOffHere,
        SlowReason.wifiOffThere,
      ]);
      expect(host.hosted, isFalse);
      await chatWorks(c);
    });
    test('an older version of the app keeps working on Bluetooth', () async {
      final r = await run();
      final other = r[1].channel;
      final mine = upgradeToWifi(r[0], initiator: true, wifi: FakeWifi());
      await other.next('caps');
      await other.send(
        Frame({
          't': 'wifi',
          'ssid': 'DIRECT-x',
          'password': 'pw',
          'host': '127.0.0.1',
          'port': 1,
          'fingerprint': 'x',
          'token': 'y',
        }),
      );
      expect((await other.next('wifi_result')).header['ok'], isFalse);
      expect((await mine).slow, SlowReason.oldVersion);

      final q = await run();
      final theirs = upgradeToWifi(q[1], initiator: false, wifi: FakeWifi());
      await q[0].channel.send(Frame({'t': 'caps', 'ghz5': true}));
      expect((await q[0].channel.next('wifi')).header['ssid'], isNull);
      expect((await theirs).slow, SlowReason.oldVersion);
    });
    test('a stranger on the Wi-Fi link is turned away', () async {
      final r = await run();
      final host = upgradeToWifi(r[1], initiator: false, wifi: FakeWifi());
      final ch = r[0].channel;
      await ch.send(Frame({'t': 'caps', 'v': 2, 'on': true, 'ghz5': true}));
      final port = (await ch.next('wifi')).header['port'] as int;
      final s = await Socket.connect('127.0.0.1', port);
      final stranger = SecureDuplex(
        FrameChannel(SocketDuplex(s)),
        randomBytes(32),
        randomBytes(32),
      );
      await stranger.send(encodeFrame(Frame({'t': 'hello'})));
      await expectLater(stranger.input, emitsDone);
      await ch.send(Frame({'t': 'wifi_result', 'ok': false}));
      expect((await host).fast, isFalse);
    });
  });
}
