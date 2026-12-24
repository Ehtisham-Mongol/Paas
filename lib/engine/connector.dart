import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'aead.dart';
import 'duplex.dart';
import 'frame.dart';
import 'pairing.dart';
import 'session.dart';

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
enum SlowReason { settingUp, wifiOffHere, wifiOffThere, oldVersion, failed }

class _StaysSlow implements Exception {
  _StaysSlow(this.why);
  final SlowReason why;
}

class Connected {
  Connected(this.duplex, this.frames, {this.slow, this.caps});
  final Duplex duplex;
  final Stream<Frame> frames;

  /// Null on Wi-Fi, otherwise why this runs over Bluetooth only.
  final SlowReason? slow;

  /// Set when both phones can set up Wi-Fi during the chat: what the phone
  /// that made contact can do.
  final Map<String, dynamic>? caps;
  bool get fast => slow == null;
}

/// Version 2 replaced TLS, which is slow in Dart, with AES-GCM on plain TCP.
/// Phones that also say "live" chat first and set up Wi-Fi meanwhile.
const _wifiVersion = 2;

const _joinTimeout = Duration(seconds: 75);

/// Opens the chat on a paired connection. Between two current versions that
/// is at once, over Bluetooth, to be followed by [moveToWifi]. With an older
/// one Wi-Fi comes first, or Bluetooth stays if that fails.
///
/// The phone that was contacted hosts, because an iPhone can only join.
/// The Wi-Fi keys are new each time and travel over the paired channel.
Future<Connected> openLink(
  Paired paired, {
  required bool initiator,
  required WifiLink wifi,
  Aead? aead,
  bool live = true,
  Duration joinTimeout = _joinTimeout,
}) async {
  final ch = paired.channel;
  Connected chatFirst(Map<String, dynamic> caps) =>
      Connected(ch.duplex, ch.rest(), slow: SlowReason.settingUp, caps: caps);
  try {
    final WifiPipe pipe;
    if (initiator) {
      final caps = {
        't': 'caps',
        'v': _wifiVersion,
        'on': await wifi.isOn(),
        'ghz5': await wifi.supports5GHz(),
        if (live) 'live': 1,
      };
      await ch.send(Frame(caps));
      final answer = await ch
          .next('wifi', 'live')
          .timeout(const Duration(seconds: 50));
      if (answer.type == 'live') return chatFirst(caps);
      pipe = await _join(
        ch,
        answer.header,
        on: caps['on']! as bool,
        wifi: wifi,
        aead: aead,
        joinTimeout: joinTimeout,
      );
    } else {
      final caps = (await ch.next('caps').timeout(const Duration(seconds: 15)))
          .header;
      if (live && caps['live'] == 1) {
        await ch.send(Frame({'t': 'live'}));
        return chatFirst(caps);
      }
      pipe = await _host(
        ch,
        caps,
        wifi: wifi,
        aead: aead,
        joinTimeout: joinTimeout,
      );
      await ch.close();
    }
    return Connected(pipe.duplex, pipe.frames);
  } on _StaysSlow catch (e) {
    return Connected(ch.duplex, ch.rest(), slow: e.why);
  }
}

/// Sets up Wi-Fi during a chat and moves it there. Returns why it stayed on
/// Bluetooth, or null when it moved.
Future<SlowReason?> moveToWifi(
  PeerSession session,
  Map<String, dynamic> caps, {
  required bool initiator,
  required WifiLink wifi,
  Aead? aead,
  Duration joinTimeout = _joinTimeout,
}) async {
  try {
    final control = session.control;
    final pipe = initiator
        ? await _join(
            control,
            (await control.next('wifi').timeout(const Duration(seconds: 50)))
                .header,
            on: caps['on'] == true,
            wifi: wifi,
            aead: aead,
            joinTimeout: joinTimeout,
            abandoned: () => session.isClosed,
          )
        : await _host(
            control,
            caps,
            wifi: wifi,
            aead: aead,
            joinTimeout: joinTimeout,
            abandoned: () => session.isClosed,
          );
    if (session.isClosed) {
      await pipe.duplex.close();
      return SlowReason.failed;
    }
    await session.moveTo(
      pipe.duplex,
      pipe.frames,
      chunkSize: 512 * 1024,
      inFlight: 4,
    );
    return null;
  } on _StaysSlow catch (e) {
    return e.why;
  } on Exception catch (_) {
    return SlowReason.failed;
  }
}

class WifiPipe {
  WifiPipe(this.duplex, this.frames);
  final Duplex duplex;
  final Stream<Frame> frames;
}

bool _never() => false;

/// [abandoned] says that the chat has ended. Whoever ended it also leaves
/// Wi-Fi, and doing so here could break the next connection.
Future<WifiPipe> _host(
  Control ch,
  Map<String, dynamic> caps, {
  required WifiLink wifi,
  required Aead? aead,
  required Duration joinTimeout,
  bool Function() abandoned = _never,
}) async {
  Future<Never> refuse(SlowReason why) async {
    final off = why == SlowReason.wifiOffHere;
    await ch.send(Frame({'t': 'wifi', 'ssid': null, 'off': off}));
    throw _StaysSlow(why);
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
    if (!abandoned()) await wifi.leave();
    return refuse(SlowReason.failed);
  }
  final hostKey = randomBytes(32), joinKey = randomBytes(32);
  final arrived = Completer<WifiPipe>();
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
      arrived.complete(WifiPipe(duplex, frames.rest()));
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
      return await arrived.future.timeout(const Duration(seconds: 10));
    }
  } finally {
    await sub.cancel();
    await server.close();
  }
  if (!abandoned()) await wifi.leave();
  throw _StaysSlow(SlowReason.failed);
}

Future<WifiPipe> _join(
  Control ch,
  Map<String, dynamic> h, {
  required bool on,
  required WifiLink wifi,
  required Aead? aead,
  required Duration joinTimeout,
  bool Function() abandoned = _never,
}) async {
  if (h['ssid'] == null) {
    throw _StaysSlow(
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
    if (abandoned()) throw const SocketException('The chat ended');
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
    return WifiPipe(duplex, frames.rest());
  } on Exception catch (_) {
    await opened?.close();
    if (!abandoned()) {
      await wifi.leave();
      await ch.send(Frame({'t': 'wifi_result', 'ok': false}));
    }
    throw _StaysSlow(why);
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
