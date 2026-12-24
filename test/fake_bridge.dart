import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:offline_share/engine/connector.dart';
import 'package:offline_share/engine/duplex.dart';
import 'package:offline_share/engine/file_store.dart';
import 'package:offline_share/engine/pairing.dart';
import 'package:offline_share/engine/running_hash.dart';
import 'package:offline_share/engine/session.dart';
import 'package:offline_share/link/bridge.dart';

import 'helpers.dart';

/// Stands in for the phone. Wi-Fi is off, so chats stay on "Bluetooth".
class FakeBridge extends Bridge {
  FakeBridge(this.dir);
  final Directory dir;
  final calls = <(String, Map<String, Object?>)>[];
  final _out = StreamController<Map<Object?, Object?>>.broadcast();
  final pipes = <int, Duplex>{};
  int _next = 1;

  /// Answers a call to another phone. Fails by default.
  Duplex? Function(String address)? reach;

  Iterable<Map<String, Object?>> named(String method) =>
      calls.where((c) => c.$1 == method).map((c) => c.$2);

  @override
  Stream<Map<Object?, Object?>> get events => _out.stream;

  void emit(Map<String, Object?> event) => _out.add(event);

  void near(String id, [String name = 'x']) => emit({
    'e': 'peer',
    'address': id,
    'short': id.substring(0, 8),
    'name': name,
  });

  int openPair(Duplex d) {
    final pipe = _next++;
    pipes[pipe] = d;
    scheduleMicrotask(
      () => d.input.listen(
        (b) =>
            emit({'e': 'data', 'pipe': pipe, 'bytes': Uint8List.fromList(b)}),
        onDone: () => emit({'e': 'closed', 'pipe': pipe}),
      ),
    );
    return pipe;
  }

  @override
  Future<T?> call<T>(String method, [Map<String, Object?>? args]) async {
    calls.add((method, args ?? const {}));
    switch (method) {
      case 'status':
        return <Object?, Object?>{
          'bluetooth': true,
          'wifi': false,
          'location': true,
          'permitted': true,
          'model': 'Fake',
        } as T;
      case 'inbox':
        return dir.path as T;
      case 'freeSpace':
        return (1 << 40) as T;
      case 'requestPermissions' || 'enableBluetooth':
        return true as T;
      case 'openPipe':
        final d = reach?.call(args!['address']! as String);
        if (d == null) throw const SocketException('nobody');
        return openPair(d) as T;
      case 'writePipe':
        await pipes[args!['pipe']]!.send(args['bytes']! as Uint8List);
      case 'closePipe':
        await pipes[args!['pipe']]?.close();
    }
    return null;
  }

  @override
  Future<ByteSource> openSource(String source) async =>
      FileSource(File(source));
  @override
  RunningHash startHash(String source) => DartRunningHash(source);
}

/// The phone at the other end.
class Remote extends Side {
  Remote._(super.session, this.secret);
  final Uint8List secret;

  /// Makes contact with the app behind [bridge].
  static Future<Remote> connect(
    FakeBridge bridge,
    String id,
    Directory dir, {
    Uint8List? secret,
  }) async {
    final (mine, theirs) = PipeDuplex.pair();
    bridge.emit({'e': 'incoming', 'pipe': bridge.openPair(theirs)});
    final paired = await pair(
      raw: mine,
      initiator: true,
      myId: id,
      myName: 'Ali',
      knownSecret: (_) async => secret,
      confirm: (_, _) async => true,
    );
    final c = await openLink(
      paired,
      initiator: true,
      wifi: FakeWifi(on: false),
    );
    return Remote._(
      PeerSession(
        c.duplex,
        frames: c.frames,
        store: FileStore(dir),
        freeSpace: () async => 1 << 40,
        isComplete: (_) => false,
      ),
      paired.secret,
    );
  }
}
