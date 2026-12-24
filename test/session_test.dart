import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:offline_share/engine/aead.dart';
import 'package:offline_share/engine/file_store.dart';
import 'package:offline_share/engine/pairing.dart';
import 'package:offline_share/engine/session.dart';

import 'helpers.dart';

void main() {
  useFolders();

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

    test(
      'pieces stay in order when encryption finishes out of order',
      () async {
        final f = makeFile('o.bin', 20 << 20);
        final (a, b) = await connect(aead: JumpyAead());
        a.session.sendFile(id1, FileSource(f), name: 'o.bin');
        final done = await b.wait<FileDone>();
        expect(await dartHashFile(done.file!), await dartHashFile(f));
      },
    );

    test('at most inFlight pieces are read ahead', () async {
      final source = CountingSource(makeFile('n.bin', 10 << 20));
      final (a, b) = await connect(aead: JumpyAead());
      a.session.sendFile(id1, source, name: 'n.bin');
      await b.wait<FileDone>();
      expect(source.most, inInclusiveRange(2, a.session.inFlight));
    });

    test('a cancelled file stops its hash', () async {
      final source = CountingSource(makeFile('h.bin', 60 << 20));
      final (a, b) = await connect();
      a.session.sendFile(id1, source, name: 'h.bin');
      await b.wait<FileProgress>((e) => e.bytes > 1 << 20);
      await a.session.cancel(id1);
      await expectLater(source.hash!.finish(60 << 20), throwsStateError);
      await b.wait<FileCancelled>();
      expect(inbox.listSync(), isEmpty);
    });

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
}
