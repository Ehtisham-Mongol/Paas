import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:offline_share/engine/connector.dart';
import 'package:offline_share/engine/duplex.dart';
import 'package:offline_share/engine/file_store.dart';
import 'package:offline_share/engine/frame.dart';
import 'package:offline_share/engine/pairing.dart';
import 'package:offline_share/engine/session.dart';

import 'helpers.dart';

void main() {
  useFolders();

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
    test('a link lost at the very end leaves both with one secret', () async {
      final s = randomBytes(32);
      final (x, y) = PipeDuplex.pair();
      Future<Paired> side(Duplex d, bool init) => pair(
        raw: d,
        initiator: init,
        myId: init ? 'A' : 'B',
        myName: 'x',
        knownSecret: (_) async => s,
        confirm: (_, _) async => false,
        timeout: const Duration(milliseconds: 300),
      );
      // The third message of A, its confirmation, never arrives.
      final a = side(_Losing(x, 2), true);
      final b = expectLater(side(y, false), throwsA(anything));
      expect((await a).secret, s);
      await b;
    });
    test('a phone pretending to be known is refused', () async {
      await expectLater(
        run(secretA: randomBytes(32), secretB: randomBytes(32)),
        throwsA(anything),
      );
    });

    Future<List<Connected>> upgrade(
      FakeWifi host,
      FakeWifi joiner, {
      bool liveA = false,
      bool liveB = false,
    }) async {
      final r = await run();
      return Future.wait([
        openLink(r[0], initiator: true, wifi: joiner, live: liveA),
        openLink(r[1], initiator: false, wifi: host, live: liveB),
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
      final mine = openLink(r[0], initiator: true, wifi: FakeWifi());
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
      final theirs = openLink(q[1], initiator: false, wifi: FakeWifi());
      await q[0].channel.send(Frame({'t': 'caps', 'ghz5': true}));
      expect((await q[0].channel.next('wifi')).header['ssid'], isNull);
      expect((await theirs).slow, SlowReason.oldVersion);
    });
    test('a stranger on the Wi-Fi link is turned away', () async {
      final r = await run();
      final host = openLink(r[1], initiator: false, wifi: FakeWifi());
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

    test('new and 1.2.0 phones still reach Wi-Fi, both ways round', () async {
      for (final newer in [true, false]) {
        final c = await upgrade(
          FakeWifi(),
          FakeWifi(),
          liveA: newer,
          liveB: !newer,
        );
        expect(c.map((x) => x.fast), [true, true]);
        await chatWorks(c);
      }
    });

    /// Two chats on a slow pipe that are about to move to Wi-Fi.
    Future<(Side, Side, Future<List<SlowReason?>> Function())> live(
      FakeWifi host,
      FakeWifi joiner,
    ) async {
      final c = await upgrade(host, joiner, liveA: true, liveB: true);
      expect(c.map((x) => x.slow), everyElement(SlowReason.settingUp));
      Side side(Connected x, String dir) => Side(
        PeerSession(
          x.duplex,
          frames: x.frames,
          store: FileStore(Directory(dir)),
          freeSpace: () async => 1 << 40,
          isComplete: (_) => false,
          chunkSize: 4096,
          inFlight: 1,
        ),
      );
      final a = side(c[0], '${tmp.path}/a'), b = side(c[1], inbox.path);
      addTearDown(() async {
        await a.session.close();
        await b.session.close();
      });
      return (
        a,
        b,
        () => Future.wait([
          moveToWifi(
            a.session,
            c[0].caps!,
            initiator: true,
            wifi: joiner,
            aead: QuickAead(),
          ),
          moveToWifi(
            b.session,
            c[1].caps!,
            initiator: false,
            wifi: host,
            aead: QuickAead(),
          ),
        ]),
      );
    }

    test('a text arrives before Wi-Fi is up', () async {
      final slow = FakeWifi(joinTakes: const Duration(seconds: 2));
      final (a, b, move) = await live(FakeWifi(), slow);
      final moving = move();
      final sw = Stopwatch()..start();
      a.session.sendText(id1, 'early');
      await b.wait<TextReceived>();
      expect(sw.elapsedMilliseconds, lessThan(500));
      expect(await moving, [null, null]);
      b.session.sendText(id2, 'later');
      await a.wait<TextReceived>();
    });

    test('a file moves to Wi-Fi halfway with the right hash', () async {
      final f = makeFile('m.bin', 30 << 20);
      final joiner = FakeWifi(joinTakes: const Duration(milliseconds: 300));
      final (a, b, move) = await live(FakeWifi(), joiner);
      a.session.sendFile(id1, FileSource(f), name: 'm.bin');
      await b.wait<FileProgress>((e) => e.bytes > 0);
      expect(await move(), [null, null]);
      expect(b.log.whereType<FileDone>(), isEmpty);
      final done = await b.wait<FileDone>();
      expect(await dartHashFile(done.file!), await dartHashFile(f));
    });

    test('texts sent across the move arrive once each, in order', () async {
      final (a, b, move) = await live(FakeWifi(), FakeWifi());
      final moving = move();
      for (var n = 0; n < 100; n++) {
        a.session.sendText('aaaaaaaa-$n', '$n');
        b.session.sendText('bbbbbbbb-$n', '$n');
        await Future<void>.delayed(const Duration(milliseconds: 2));
      }
      expect(await moving, [null, null]);
      for (final s in [a, b]) {
        await s.wait<TextReceived>((e) => e.text == '99');
        await s.wait<TextDelivered>((e) => e.id.endsWith('-99'));
        expect(s.log.whereType<TextReceived>().map((e) => e.text), [
          for (var n = 0; n < 100; n++) '$n',
        ]);
      }
    });

    test('a failed join leaves the Bluetooth chat running', () async {
      final (a, b, move) = await live(FakeWifi(), FakeWifi(works: false));
      expect(await move(), [SlowReason.failed, SlowReason.failed]);
      a.session.sendText(id1, 'still here');
      await b.wait<TextReceived>();
    });

    test('a chat that ends meanwhile does not touch Wi-Fi again', () async {
      final joiner = FakeWifi(joinTakes: const Duration(milliseconds: 300));
      final (a, _, move) = await live(FakeWifi(), joiner);
      final moving = move();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await a.session.close();
      expect(await moving, [SlowReason.failed, SlowReason.failed]);
      expect(joiner.left, isFalse);
    });
  });
}

/// Loses everything after the first [keep] messages.
class _Losing implements Duplex {
  _Losing(this._inner, this.keep);
  final Duplex _inner;
  int keep;
  @override
  Stream<List<int>> get input => _inner.input;
  @override
  Future<void> send(Uint8List bytes) async {
    if (keep-- > 0) await _inner.send(bytes);
  }

  @override
  Future<void> close() => _inner.close();
}
