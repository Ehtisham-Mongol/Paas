import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'aead.dart';
import 'duplex.dart';
import 'frame.dart';
import 'pairing.dart';

class WifiCredentials {
  WifiCredentials(
    this.ssid,
    this.password,
    this.hostAddress, {
    this.frequency = 0,
  });
  final String ssid, password, hostAddress;

  /// In MHz, so the other phone need not search every channel. 0 if unknown.
  final int frequency;
}

/// Phone-to-phone Wi-Fi, provided by the platform.
abstract class WifiLink {
  Future<bool> isOn();
  Future<bool> supports5GHz();
  Future<WifiCredentials> host({required bool ghz5});
  Future<void> join(WifiCredentials credentials);
  Future<void> leave();
}

/// Why a connection is still on slow Bluetooth.
enum SlowReason { wifiOffHere, wifiOffThere, oldVersion, failed }

class Connected {
  Connected(this.duplex, this.frames, {this.slow});
  final Duplex duplex;
  final Stream<Frame> frames;

  /// Null on Wi-Fi, otherwise why this runs over Bluetooth only.
  final SlowReason? slow;
  bool get fast => slow == null;
}

/// Version 2 replaced TLS, which is slow in Dart, with AES-GCM on plain TCP.
const _wifiVersion = 2;

/// Moves a paired connection to Wi-Fi, or keeps Bluetooth if that fails.
/// The phone that was contacted hosts, because an iPhone can only join.
///
/// The Wi-Fi keys are new each time and travel over the paired channel.
Future<Connected> upgradeToWifi(
  Paired paired, {
  required bool initiator,
  required WifiLink wifi,
  Aead? aead,
  Duration joinTimeout = const Duration(seconds: 75),
}) async {
  final ch = paired.channel;
  Connected bluetooth(SlowReason why) =>
      Connected(ch.duplex, ch.rest(), slow: why);

  if (!initiator) {
    final caps = (await ch.next('caps').timeout(const Duration(seconds: 15)))
        .header;
    Future<Connected> refuse(SlowReason why) async {
      final off = why == SlowReason.wifiOffHere;
      await ch.send(Frame({'t': 'wifi', 'ssid': null, 'off': off}));
      return bluetooth(why);
    }

    if (caps['v'] != _wifiVersion) return refuse(SlowReason.oldVersion);
    if (!await wifi.isOn()) return refuse(SlowReason.wifiOffHere);
    if (caps['on'] != true) return refuse(SlowReason.wifiOffThere);

    final WifiCredentials creds;
    final ServerSocket server;
    try {
      creds = await wifi.host(ghz5: caps['ghz5'] == true);
      server = await ServerSocket.bind(InternetAddress.anyIPv4, 0);
    } on Exception catch (_) {
      await wifi.leave();
      return refuse(SlowReason.failed);
    }
    final hostKey = randomBytes(32), joinKey = randomBytes(32);
    final arrived = Completer<Connected>();
    // The Bluetooth fallback may win; an unused result must stay quiet.
    arrived.future.ignore();
    final sub = server.listen((socket) async {
      final duplex = SecureDuplex(
        FrameChannel(SocketDuplex(socket)),
        hostKey,
        joinKey,
        aead,
      );
      final frames = FrameChannel(duplex);
      try {
        // Only the paired phone has the key to say this.
        await frames.next('hello').timeout(const Duration(seconds: 10));
        if (arrived.isCompleted) throw const FormatException('Already here');
        arrived.complete(Connected(duplex, frames.rest()));
      } catch (_) {
        await duplex.close();
      }
    }, onError: (_) {});
    try {
      await ch.send(
        Frame({
          't': 'wifi',
          'ssid': creds.ssid,
          'password': creds.password,
          'host': creds.hostAddress,
          'frequency': creds.frequency,
          'port': server.port,
          'hostKey': base64Encode(hostKey),
          'joinKey': base64Encode(joinKey),
        }),
      );
      final result = await ch
          .next('wifi_result')
          .timeout(joinTimeout + const Duration(seconds: 20));
      if (result.header['ok'] == true) {
        final c = await arrived.future.timeout(const Duration(seconds: 10));
        await ch.close();
        return c;
      }
    } finally {
      await sub.cancel();
      await server.close();
    }
    await wifi.leave();
    return bluetooth(SlowReason.failed);
  }

  final on = await wifi.isOn();
  await ch.send(
    Frame({
      't': 'caps',
      'v': _wifiVersion,
      'on': on,
      'ghz5': await wifi.supports5GHz(),
    }),
  );
  final h = (await ch.next('wifi').timeout(const Duration(seconds: 50))).header;
  if (h['ssid'] == null) {
    return bluetooth(
      !on
          ? SlowReason.wifiOffHere
          : switch (h['off']) {
              true => SlowReason.wifiOffThere,
              false => SlowReason.failed,
              _ => SlowReason.oldVersion,
            },
    );
  }
  Duplex? opened;
  var why = SlowReason.failed;
  try {
    if (h['hostKey'] == null) {
      why = SlowReason.oldVersion;
      throw const FormatException('Old version');
    }
    final creds = WifiCredentials(
      h['ssid'] as String,
      h['password'] as String,
      h['host'] as String,
      frequency: h['frequency'] as int,
    );
    await wifi.join(creds).timeout(joinTimeout);
    final duplex = opened = SecureDuplex(
      FrameChannel(
        SocketDuplex(await _dial(creds.hostAddress, h['port'] as int)),
      ),
      base64Decode(h['joinKey'] as String),
      base64Decode(h['hostKey'] as String),
      aead,
    );
    final frames = FrameChannel(duplex);
    await frames.send(Frame({'t': 'hello'}));
    await ch.send(Frame({'t': 'wifi_result', 'ok': true}));
    return Connected(duplex, frames.rest());
  } on Exception catch (_) {
    await opened?.close();
    await wifi.leave();
    await ch.send(Frame({'t': 'wifi_result', 'ok': false}));
    return bluetooth(why);
  }
}

/// A link that just came up may refuse the first try.
Future<Socket> _dial(String host, int port) async {
  for (var left = 3; ; left--) {
    try {
      return await Socket.connect(
        host,
        port,
        timeout: const Duration(seconds: 4),
      );
    } on SocketException {
      if (left == 1) rethrow;
      await Future<void>.delayed(const Duration(milliseconds: 500));
    }
  }
}

/// In-memory pipe, used where both ends live in one process.
class PipeDuplex implements Duplex {
  PipeDuplex._(this._in, this._out);
  final StreamController<List<int>> _in, _out;
  static (PipeDuplex, PipeDuplex) pair() {
    final a = StreamController<List<int>>(), b = StreamController<List<int>>();
    return (PipeDuplex._(a, b), PipeDuplex._(b, a));
  }

  @override
  Stream<List<int>> get input => _in.stream;
  @override
  Future<void> send(Uint8List bytes) async {
    if (_out.isClosed) throw const SocketException('closed');
    _out.add(bytes);
    await Future<void>.delayed(Duration.zero);
  }

  @override
  Future<void> close() async {
    unawaited(_in.close());
    unawaited(_out.close());
  }
}
