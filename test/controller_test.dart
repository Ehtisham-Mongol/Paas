import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:offline_share/app_controller.dart';
import 'package:offline_share/data/history.dart';
import 'package:offline_share/engine/connector.dart';
import 'package:offline_share/engine/pairing.dart';
import 'package:offline_share/engine/session.dart';
import 'package:offline_share/link/bridge.dart';

import 'fake_bridge.dart';
import 'helpers.dart';

final me = '5' * 32, small = '1' * 32, large = '9' * 32;
final secret = Uint8List.fromList(List.filled(32, 7));

Future<void> until(bool Function() ok) async {
  for (var n = 0; n < 1000; n++) {
    if (ok()) return;
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  fail('Did not happen in time');
}

ChatItem item(String id, String peer, {bool mine = false, DateTime? time}) =>
    ChatItem(
      id: id,
      peer: peer,
      mine: mine,
      kind: ItemKind.text,
      text: id,
      state: ItemState.done,
      time: time,
    );

void main() {
  useFolders();
  late FakeBridge bridge;
  late History history;

  AppController make({
    Map<String, String> peers = const {},
    DateTime Function() now = DateTime.now,
  }) {
    bridge = FakeBridge(inbox);
    history = History(
      File('${tmp.path}/h.json'),
      saveDelay: const Duration(hours: 9),
    );
    history.settings.addAll({'id': me, 'name': 'Mine'});
    for (final p in peers.entries) {
      history.peers[p.key] = KnownPeer(p.key, p.value, base64Encode(secret));
    }
    return AppController(bridge, history, now: now);
  }

  /// Runs with a clock that the test moves.
  void timed(
    void Function(FakeAsync, AppController) body, {
    Map<String, String>? peers,
    void Function()? before,
  }) => fakeAsync((async) {
    final base = DateTime(2026);
    final app = make(
      peers: peers ?? {small: 'Small', large: 'Large'},
      now: () => base.add(async.elapsed),
    );
    before?.call();
    unawaited(app.start());
    app.setInFront(true);
    async.flushMicrotasks();
    body(async, app);
    app.dispose();
    async.elapse(const Duration(minutes: 2));
  });

  group('staying connected', () {
    void lost({bool started = true}) {
      history.settings['livePeer'] = large;
      history.settings['liveStarted'] = started;
    }

    test('searches constantly, then each minute, then stops and says so', () {
      timed(before: lost, (async, app) {
        app.setInFront(false);
        expect(app.link, LinkState.reconnecting);
        async.elapse(const Duration(minutes: 3));
        final early = bridge.named('startScan').length;
        // Starting asks a few times; asking again changes nothing.
        expect(early, inInclusiveRange(16, 22));
        async.elapse(const Duration(minutes: 10));
        expect(
          bridge.named('startScan').length - early,
          inInclusiveRange(9, 11),
        );
        expect(app.link, LinkState.reconnecting);
        async.elapse(const Duration(minutes: 19));
        expect(app.link, LinkState.idle);
        expect(bridge.named('notifySent'), hasLength(1));
        expect(bridge.named('setBusy').last['text'], isNull);
        expect(history.settings.containsKey('livePeer'), isFalse);
      });
    });

    test('the phone that was contacted stays visible instead', () {
      timed(before: () => lost(started: false), (async, app) {
        async.elapse(const Duration(minutes: 1));
        expect(bridge.named('startScan'), isEmpty);
        expect(bridge.named('startVisible'), isNotEmpty);
      });
    });

    test('Disconnect ends the search', () {
      timed(before: lost, (async, app) {
        async.elapse(const Duration(seconds: 20));
        bridge.emit({'e': 'disconnect'});
        async.flushMicrotasks();
        expect(app.link, LinkState.idle);
        final n = bridge.named('startScan').length;
        async.elapse(const Duration(minutes: 5));
        expect(bridge.named('openPipe'), isEmpty);
        expect(bridge.named('startScan').length, n);
      });
    });

    test('other phones can be found while one is looked for', () {
      for (final started in [true, false]) {
        timed(before: () => lost(started: started), (async, app) {
          async.elapse(const Duration(seconds: 20));
          app.startFinding(Finding.both, "screen", ask: false);
          bridge.near(small);
          async.elapse(const Duration(seconds: 6));
          final last = bridge.calls
              .map((c) => c.$1)
              .lastWhere((m) => m == 'startScan' || m == 'stopScan');
          expect(last, 'startScan', reason: 'started: $started');
          expect(bridge.named('startVisible'), isNotEmpty);
          bridge.near(small);
          async.elapse(const Duration(seconds: 6));
          expect(app.nearbyById(small), isNotNull);
          expect(app.link, LinkState.reconnecting);
        });
      }
    });

    test('opening the app searches steadily again', () {
      timed(before: lost, (async, app) {
        app.setInFront(false);
        async.elapse(const Duration(minutes: 10));
        final n = bridge.named('startScan').length;
        app.setInFront(true);
        async.elapse(const Duration(minutes: 1));
        expect(bridge.named('startScan').length - n, greaterThan(4));
      });
    });

    test('Bluetooth coming back makes this phone visible again', () {
      timed(before: () => lost(started: false), (async, app) {
        async.elapse(const Duration(minutes: 1));
        final n = bridge.named('startVisible').length;
        bridge.emit({'e': 'bluetooth', 'on': true});
        async.elapse(const Duration(seconds: 1));
        expect(bridge.named('startVisible').length, n + 1);
      });
    });

    test('nothing to resume means no service', () {
      timed((async, app) {
        expect(app.link, LinkState.idle);
        expect(bridge.named('setBusy').last['text'], isNull);
      });
    });
  });

  group('auto-connect', () {
    Iterable<Object?> called() =>
        bridge.named('openPipe').map((a) => a['address']);

    test('the smaller id calls, the larger waits first', () {
      timed((async, app) {
        bridge.near(large);
        async.elapse(const Duration(seconds: 3));
        expect(called(), [large]);
      });
      timed((async, app) {
        bridge.near(small);
        async.elapse(const Duration(seconds: 9));
        expect(called(), isEmpty);
        async.elapse(const Duration(seconds: 2));
        expect(called(), [small]);
      });
    });

    test('the most recent chat wins, strangers are left alone', () {
      final other = '8' * 32;
      timed(
        peers: {large: 'Large', other: 'Other'},
        before: () => history
          ..add(item('a', large, time: DateTime(2020)))
          ..add(item('b', other, time: DateTime(2025))),
        (async, app) {
          bridge
            ..near('7' * 32)
            ..near(large);
          async.elapse(const Duration(seconds: 1));
          bridge.near(other);
          async.elapse(const Duration(seconds: 2));
          expect(called(), [other]);
        },
      );
    });

    test('not after Disconnect until the app is opened again', () {
      timed((async, app) {
        unawaited(app.disconnect());
        async.flushMicrotasks();
        bridge.near(large);
        async.elapse(const Duration(seconds: 5));
        expect(called(), isEmpty);
        app
          ..setInFront(false)
          ..setInFront(true);
        bridge.near(large);
        async.elapse(const Duration(seconds: 5));
        expect(called(), [large]);
      });
    });

    test('not while a phone is being chosen', () {
      timed((async, app) {
        app.addShared([PickedFile('/x', 'x.jpg', 1, 'image/jpeg')]);
        bridge.near(large);
        async.elapse(const Duration(seconds: 5));
        expect(called(), isEmpty);
        app.takeShared();
        app.choosing.add("screen");
        bridge.near(large);
        async.elapse(const Duration(seconds: 5));
        expect(called(), isEmpty);
        app.choosing.remove("screen");
        bridge.near(large);
        async.elapse(const Duration(seconds: 5));
        expect(called(), [large]);
      });
    });

    test('never from behind another app', () {
      timed((async, app) {
        app.setInFront(false);
        bridge.near(large);
        async.elapse(const Duration(seconds: 30));
        expect(called(), isEmpty);
      });
    });
  });

  group('with another phone', () {
    late AppController app;
    late Remote ali;

    Future<void> meet() async {
      app = make(peers: {small: 'Ali'});
      await app.start();
      app.setInFront(true);
      ali = await Remote.connect(
        bridge,
        small,
        Directory('${tmp.path}/ali'),
        secret: secret,
      );
      await until(() => app.isConnected);
      addTearDown(() async {
        app.dispose();
        await ali.session.close();
        // A save may still be writing into the folder.
        await history.save();
      });
    }

    Future<void> again() async {
      ali = await Remote.connect(
        bridge,
        small,
        Directory('${tmp.path}/ali'),
        secret: base64Decode(history.peers[small]!.secret),
      );
      await until(() => app.isConnected);
    }

    test('connecting is remembered, leaving is not', () async {
      await meet();
      expect(history.settings['livePeer'], small);
      await ali.session.leave();
      await until(() => app.link == LinkState.idle);
      expect(history.settings.containsKey('livePeer'), isFalse);
    });

    test('a message notifies once, unless its chat is in front', () async {
      await meet();
      ali.session.sendText('mmmmmmmm-1', 'salam');
      await ali.wait<TextDelivered>();
      ali.session.sendText('mmmmmmmm-1', 'salam');
      app.openChat(small);
      expect(bridge.named('clearNotifications'), hasLength(1));
      ali.session.sendText('mmmmmmmm-2', 'seen at once');
      await ali.wait<Seen>((e) => e.id == 'mmmmmmmm-2');
      expect(history.chat(small), hasLength(2));
      expect(bridge.named('notifyMessage').map((n) => n['text']), ['salam']);
      app.setInFront(false);
      ali.session.sendText('mmmmmmmm-3', 'behind');
      await until(() => bridge.named('notifyMessage').length == 2);
      expect(app.unread(small), 1);
    });

    test('files and deliveries notify too', () async {
      await meet();
      ali.session.sendFile(
        'ffffffff-1',
        FileSource(makeFile('p.jpg', 9000)),
        name: 'p.jpg',
        kind: 'image',
      );
      await ali.wait<FileDone>();
      await until(() => bridge.named('notifyMessage').isNotEmpty);
      expect(bridge.named('notifyMessage').single['text'], 'Photo: p.jpg');
      app.sendText(small, 'hello');
      await until(() => bridge.named('notifySent').isNotEmpty);
      expect(bridge.named('notifySent').single['text'], 'Delivered: hello');
    });

    test('a reply after the connection ended is kept and sent later', () async {
      await meet();
      await ali.session.leave();
      await until(() => app.link == LinkState.idle);
      bridge.emit({'e': 'reply', 'peer': small, 'text': 'on my way'});
      await until(() => history.items.isNotEmpty);
      await until(() {
        try {
          return File(
            '${tmp.path}/h.json',
          ).readAsStringSync().contains('on my way');
        } on FileSystemException {
          // Not there yet, or Windows holds it while it gets its name.
          return false;
        }
      });
      await again();
      expect((await ali.wait<TextReceived>()).text, 'on my way');
    });

    test('seen reaches them later if the phones were apart', () async {
      await meet();
      ali.session.sendText('mmmmmmmm-1', 'x');
      await ali.wait<TextDelivered>();
      await ali.session.leave();
      await until(() => app.link == LinkState.idle);
      app.openChat(small);
      await history.save();
      final kept = History(File('${tmp.path}/h.json'));
      await kept.load();
      expect(kept['mmmmmmmm-1']!.read, isTrue);
      expect(kept['mmmmmmmm-1']!.readAcked, isFalse);
      await again();
      expect((await ali.wait<Seen>()).id, 'mmmmmmmm-1');
      await until(() => history['mmmmmmmm-1']!.readAcked);
    });

    test('their Seen shows on mine, a quote travels along', () async {
      await meet();
      ali.session.sendText('mmmmmmmm-1', 'question');
      await ali.wait<TextDelivered>();
      app.sendText(small, 'answer', replyTo: history['mmmmmmmm-1']);
      final got = await ali.wait<TextReceived>();
      expect((got.replyTo, got.quote), ('mmmmmmmm-1', 'question'));
      ali.session.sendSeen(got.id);
      await until(() => history[got.id]!.seen);
      ali.session.sendText('mmmmmmmm-2', 'r', replyTo: got.id, quote: 'answer');
      await until(() => history['mmmmmmmm-2'] != null);
      expect(history['mmmmmmmm-2']!.quote, 'answer');
    });

    test('delete for both waits for the other phone', () async {
      await meet();
      app.sendText(small, 'oops');
      final id = (await ali.wait<TextReceived>()).id;
      await ali.session.leave();
      await until(() => app.link == LinkState.idle);
      await app.deleteForBoth(history[id]!);
      expect(history.chat(small), isEmpty);
      await again();
      expect((await ali.wait<Deleted>()).id, id);
      await until(() => !history[id]!.deletePending);
      expect(ali.log.whereType<TextReceived>(), isEmpty);
    });

    test('they can delete theirs, not mine', () async {
      await meet();
      ali.session.sendText('mmmmmmmm-1', 'theirs');
      app.sendText(small, 'mine');
      final mine = (await ali.wait<TextReceived>()).id;
      await ali.wait<TextDelivered>();
      ali.session
        ..sendDelete('mmmmmmmm-1')
        ..sendDelete(mine);
      await ali.wait<DeleteConfirmed>((e) => e.id == mine);
      expect(history.chat(small).map((i) => i.text), ['mine']);
      expect(bridge.named('removeNotification'), hasLength(1));
    });

    test('deleting a file on its way stops it on both phones', () async {
      await meet();
      final f = makeFile('big', 30 << 20);
      app.sendFiles(small, [picked(f)]);
      await ali.wait<FileProgress>((e) => e.bytes > 0);
      final id = history.items.single.id;
      await app.deleteForBoth(history.items.single);
      await ali.wait<FileCancelled>();
      expect((await ali.wait<Deleted>()).id, id);
      expect(Directory('${tmp.path}/ali').listSync(), isEmpty);
    });

    test('a third known phone stays known after calling a busy one', () async {
      await meet();
      history.peers[large] = KnownPeer(large, 'Cee', base64Encode(secret));
      final (mine, theirs) = PipeDuplex.pair();
      bridge.emit({'e': 'incoming', 'pipe': bridge.openPair(theirs)});
      final paired = await pair(
        raw: mine,
        initiator: true,
        myId: large,
        myName: 'Cee',
        knownSecret: (_) async => secret,
        confirm: (_, _) async => false,
      );
      await until(() => bridge.named('closePipe').isNotEmpty);
      expect(app.peerId, small);
      expect(app.isConnected, isTrue);
      expect(history.peers[large]!.secret, base64Encode(paired.secret));
      expect(history.peers[large]!.secret, base64Encode(secret));
      await ali.session.leave();
      await until(() => app.link == LinkState.idle);
      final cee = await Remote.connect(
        bridge,
        large,
        Directory('${tmp.path}/cee'),
        secret: paired.secret,
      );
      await until(() => app.isConnected);
      expect(app.peerId, large);
      await cee.session.close();
    });

    test('Disconnect while the lost phone returns does not stick', () async {
      await meet();
      final (mine, theirs) = PipeDuplex.pair();
      await ali.session.close();
      await until(() => app.link == LinkState.reconnecting);
      bridge.emit({'e': 'incoming', 'pipe': bridge.openPair(theirs)});
      final paired = pair(
        raw: mine,
        initiator: true,
        myId: small,
        myName: 'Ali',
        knownSecret: (_) async {
          // Disconnect lands in the middle of the handshake.
          unawaited(app.disconnect());
          return base64Decode(history.peers[small]!.secret);
        },
        confirm: (_, _) async => false,
      );
      await paired.then((_) {}, onError: (_) {});
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(app.link, LinkState.idle);
    });

    test('a phone that knows us, but not we it, asks nothing', () async {
      await meet();
      await ali.session.leave();
      await until(() => app.link == LinkState.idle);
      app.clearNotice();
      final (mine, theirs) = PipeDuplex.pair();
      bridge.emit({'e': 'incoming', 'pipe': bridge.openPair(theirs)});
      await expectLater(
        pair(
          raw: mine,
          initiator: true,
          myId: large,
          myName: 'Cee',
          knownSecret: (_) async => secret,
          confirm: (_, _) async => false,
          onlyKnown: true,
        ),
        throwsA(isA<CodeNeeded>()),
      );
      await until(() => app.link == LinkState.idle);
      expect(app.codeRequest, isNull);
      expect(app.notice, isNull);
    });

    test('deleting an unfinished file leaves nothing behind', () async {
      await meet();
      File part(String id) => File('${inbox.path}/$id.part');
      ChatItem received(String id, ItemState state) {
        final i = ChatItem(
          id: id,
          peer: small,
          mine: false,
          kind: ItemKind.file,
          text: 'x.mp4',
          size: 9,
          bytes: 5,
          state: state,
        );
        history.add(i);
        part(id).writeAsBytesSync([1, 2, 3, 4, 5]);
        return i;
      }

      // They deleted it while the phones were apart.
      received('pppppppp-1', ItemState.waiting);
      ali.session.sendDelete('pppppppp-1');
      await ali.wait<DeleteConfirmed>();
      await until(() => !part('pppppppp-1').existsSync());
      await app.deleteForMe(received('pppppppp-2', ItemState.failed));
      expect(part('pppppppp-2').existsSync(), isFalse);
      await app.cancel(received('pppppppp-3', ItemState.waiting));
      expect(part('pppppppp-3').existsSync(), isFalse);
    });

    test('a very long text goes in parts and the chat stays up', () async {
      await meet();
      final long = 'a\u{1F600}' * 100000;
      app.sendText(small, long);
      await until(() => history.items.every((i) => i.state == ItemState.done));
      expect(app.isConnected, isTrue);
      expect(ali.log.whereType<TextReceived>().map((t) => t.text).join(), long);
    });

    test('forwarding waits for that phone, a missing file says so', () async {
      await meet();
      history.peers[large] = KnownPeer(large, 'Large', '');
      app.forward(item('hello', small), large);
      expect(history.chat(large).single.state, ItemState.waiting);
      app.forward(
        ChatItem(
          id: 'gone',
          peer: large,
          mine: false,
          kind: ItemKind.file,
          text: 'gone.pdf',
          source: '${tmp.path}/gone.pdf',
        ),
        small,
      );
      final sent = history.chat(small).single;
      await until(() => sent.state == ItemState.failed);
      expect(sent.error, 'This file is no longer on this phone');
    });
  });

  test('an old message deleted for both is kept until they know', () async {
    final f = File('${tmp.path}/d.json');
    final h = History(f);
    ChatItem old(String id) =>
        item(id, small, mine: true, time: DateTime(2020))..deleted = true;
    h
      ..add(old('waiting')..deletePending = true)
      ..add(old('recent')..deletedAt = DateTime.now())
      ..add(old('gone')..deletedAt = DateTime(2020, 2));
    await h.save();
    final again = History(f);
    await again.load();
    expect(again.items.map((i) => i.id), ['waiting', 'recent']);
  });

  test('one failed save does not stop later ones', () async {
    final dir = Directory('${tmp.path}/later');
    final h = History(File('${dir.path}/h.json'));
    await expectLater(h.save(), throwsA(anything));
    dir.createSync();
    await h.save();
    expect(File('${dir.path}/h.json').existsSync(), isTrue);
  });

  test('a chat list from version 1.2.0 loads and counts as read', () async {
    final f = File('${tmp.path}/old.json')
      ..writeAsStringSync(
        jsonEncode({
          'settings': {'name': 'x'},
          'peers': [
            {'id': small, 'name': 'Ali', 'secret': ''},
          ],
          'items': [
            {
              'id': 'old',
              'peer': small,
              'mine': false,
              'kind': 'text',
              'text': 'salam',
              'size': 0,
              'bytes': 0,
              'source': null,
              'state': 'done',
              'error': null,
              'time': 1700000000000,
            },
          ],
        }),
      );
    final h = History(f);
    await h.load();
    expect(h['old']!.text, 'salam');
    expect(h.unread(small), 0);
    expect(h['old']!.readAcked, isTrue);
  });
}
