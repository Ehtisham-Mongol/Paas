import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:offline_share/engine/file_store.dart';
import 'package:offline_share/engine/frame.dart';
import 'package:offline_share/engine/running_hash.dart';

import 'helpers.dart';

void main() {
  useFolders();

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
    test('hash of a growing file equals the hash of the whole', () async {
      final whole = makeFile('w', 3 << 20);
      final bytes = whole.readAsBytesSync();
      final growing = File('${tmp.path}/g')..createSync();
      final hash = DartRunningHash(growing.path);
      for (var at = 0; at < bytes.length; at += 700001) {
        final end = min(at + 700001, bytes.length);
        growing.writeAsBytesSync(bytes.sublist(at, end), mode: FileMode.append);
        hash.available(end);
        await Future<void>.delayed(const Duration(milliseconds: 3));
      }
      expect(await hash.finish(bytes.length), await dartHashFile(whole));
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
}
