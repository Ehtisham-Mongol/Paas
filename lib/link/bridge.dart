import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import '../engine/aead.dart';
import '../engine/connector.dart';
import '../engine/duplex.dart';
import '../engine/running_hash.dart';
import '../engine/session.dart';

/// A message fit for showing to the user, whatever went wrong.
String errorText(Object e) => switch (e) {
  PlatformException(:final message?) => message,
  TimeoutException() => 'The other phone did not respond',
  SocketException() || HandshakeException() => 'Could not connect',
  _ => e.toString(),
};

class PickedFile {
  PickedFile(this.source, this.name, this.size, this.mime);
  factory PickedFile.fromMap(Map<Object?, Object?> m) => PickedFile(
    m['source']! as String,
    m['name']! as String,
    m['size']! as int,
    m['mime']! as String,
  );
  final String source, name, mime;
  final int size;
}

/// Everything the app needs from the phone itself.
class Bridge implements WifiLink, Aead {
  static const _methods = MethodChannel('offline_share/methods');
  static const _eventChannel = EventChannel('offline_share/events');

  final Stream<Map<Object?, Object?>> events = _eventChannel
      .receiveBroadcastStream()
      .cast<Map<Object?, Object?>>();

  Future<T?> call<T>(String method, [Map<String, Object?>? args]) =>
      _methods.invokeMethod<T>(method, args);

  Future<Map<Object?, Object?>> status() async => (await call('status'))!;

  Future<Duplex> openPipe(String address) async =>
      BluetoothPipe(this, (await call<int>('openPipe', {'address': address}))!);

  Future<List<PickedFile>> pickFiles({required bool images}) async {
    final list = await call<List<Object?>>('pickFiles', {'images': images});
    return [
      for (final m in list ?? const [])
        PickedFile.fromMap(m! as Map<Object?, Object?>),
    ];
  }

  Future<ByteSource> openSource(String source) async {
    final m = (await call<Map<Object?, Object?>>('sourceOpen', {
      'source': source,
    }))!;
    return _NativeSource(this, source, m['handle']! as int, m['size']! as int);
  }

  RunningHash startHash(String source) => _NativeHash(this, source);

  @override
  Future<Uint8List> seal(Uint8List key, Uint8List nonce, Uint8List data) =>
      _crypt('seal', key, nonce, data);

  @override
  Future<Uint8List> open(Uint8List key, Uint8List nonce, Uint8List sealed) =>
      _crypt('unseal', key, nonce, sealed);

  Future<Uint8List> _crypt(
    String method,
    Uint8List key,
    Uint8List nonce,
    Uint8List bytes,
  ) async => (await call<Uint8List>(method, {
    'key': key,
    'nonce': nonce,
    'bytes': bytes,
  }))!;

  @override
  Future<bool> isOn() async => (await status())['wifi'] == true;

  @override
  Future<bool> supports5GHz() async => (await status())['ghz5'] == true;

  @override
  Future<WifiCredentials> host({required bool ghz5}) async {
    final m = (await call<Map<Object?, Object?>>('wifiHost', {'ghz5': ghz5}))!;
    return WifiCredentials(
      m['ssid']! as String,
      m['password']! as String,
      m['host']! as String,
      frequency: m['frequency']! as int,
    );
  }

  @override
  Future<void> join(WifiCredentials c) => call('wifiJoin', {
    'ssid': c.ssid,
    'password': c.password,
    'frequency': c.frequency,
  });

  @override
  Future<void> leave() => call('wifiLeave');
}

class BluetoothPipe implements Duplex {
  BluetoothPipe(this._bridge, this.id) {
    _sub = _bridge.events.listen((e) {
      if (e['pipe'] != id) return;
      if (e['e'] == 'data') _in.add(e['bytes']! as Uint8List);
      if (e['e'] == 'closed') _end();
    });
  }
  final Bridge _bridge;
  final int id;
  final _in = StreamController<List<int>>();
  late final StreamSubscription<void> _sub;

  void _end() {
    unawaited(_sub.cancel());
    if (!_in.isClosed) unawaited(_in.close());
  }

  @override
  Stream<List<int>> get input => _in.stream;

  @override
  Future<void> send(Uint8List bytes) =>
      _bridge.call('writePipe', {'pipe': id, 'bytes': bytes});

  @override
  Future<void> close() async {
    _end();
    await _bridge.call<void>('closePipe', {'pipe': id});
  }
}

/// Hashes on the phone's own SHA instructions, on a thread of its own.
class _NativeHash implements RunningHash {
  _NativeHash(this._bridge, String source)
    : _handle = _bridge.call<int>('hashStart', {'source': source}) {
    _handle.ignore();
  }
  final Bridge _bridge;
  final Future<int?> _handle;

  Future<T?> _call<T>(String method, [int bytes = 0]) async =>
      _bridge.call<T>(method, {'handle': await _handle, 'bytes': bytes});

  @override
  void available(int bytes) => _call<void>('hashAvailable', bytes).ignore();

  @override
  Future<String> finish(int size) async =>
      (await _call<String>('hashFinish', size))!;

  @override
  Future<void> cancel() =>
      _call<void>('hashCancel').then((_) {}, onError: (_) {});
}

class _NativeSource implements ByteSource {
  _NativeSource(this._bridge, this._source, this._handle, this.length);
  final Bridge _bridge;
  final String _source;
  final int _handle;
  @override
  final int length;

  @override
  Future<Uint8List> read(int offset, int count) async =>
      (await _bridge.call<Uint8List>('sourceRead', {
        'handle': _handle,
        'offset': offset,
        'count': count,
      }))!;

  @override
  RunningHash startHash() => _bridge.startHash(_source);

  @override
  Future<void> close() => _bridge.call('sourceClose', {'handle': _handle});
}
