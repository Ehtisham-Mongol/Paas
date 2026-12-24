import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'duplex.dart';
import 'frame.dart';
import 'pairing.dart';
import 'tls.dart';

class WifiCredentials {
  WifiCredentials(this.ssid, this.password, this.hostAddress);
  final String ssid, password, hostAddress;
}

/// Phone-to-phone Wi-Fi, provided by the platform.
abstract class WifiLink {
  Future<bool> supports5GHz();
  Future<WifiCredentials> host({required bool ghz5});
  Future<void> join(String ssid, String password);
  Future<void> leave();
}

class Connected {
  Connected(this.duplex, this.frames, {required this.fast});
  final Duplex duplex;
  final Stream<Frame> frames;

  /// True on Wi-Fi, false when running over Bluetooth only.
  final bool fast;
}

/// Moves a paired connection to Wi-Fi, or keeps Bluetooth if that fails.
/// The phone that was contacted hosts, because an iPhone can only join.
Future<Connected> upgradeToWifi(
  Paired paired, {
  required bool initiator,
  required WifiLink wifi,
  Duration joinTimeout = const Duration(seconds: 60),
}) async {
  final ch = paired.channel;
  Connected bluetooth() => Connected(ch.duplex, ch.rest(), fast: false);

  if (!initiator) {
    SecureServerSocket? server;
    StreamSubscription<SecureSocket>? sub;
    final arrived = Completer<Connected>();
    // The Bluetooth fallback may win; an unused result must stay quiet.
    arrived.future.ignore();
    final caps = await ch.next('caps').timeout(const Duration(seconds: 15));
    try {
      final creds = await wifi.host(ghz5: caps.header['ghz5'] == true);
      final id = TlsIdentity.generate();
      final token = base64Encode(randomBytes(32));
      server = await SecureServerSocket.bind(
        InternetAddress.anyIPv4,
        0,
        id.context,
      );
      sub = server.listen((socket) async {
        final duplex = SocketDuplex(socket);
        final frames = FrameChannel(duplex);
        try {
          final f = await frames
              .next('token')
              .timeout(const Duration(seconds: 10));
          if (f.header['token'] != token || arrived.isCompleted) {
            throw const FormatException('Bad token');
          }
          arrived.complete(Connected(duplex, frames.rest(), fast: true));
        } catch (_) {
          await duplex.close();
        }
      }, onError: (_) {});
      await ch.send(
        Frame({
          't': 'wifi',
          'ssid': creds.ssid,
          'password': creds.password,
          'host': creds.hostAddress,
          'port': server.port,
          'fingerprint': id.fingerprint,
          'token': token,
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
    } on Exception catch (_) {
      if (server != null) rethrow;
      // Hosting failed before anything was sent: say so and stay on Bluetooth.
      await ch.send(Frame({'t': 'wifi', 'ssid': null}));
    } finally {
      await sub?.cancel();
      await server?.close();
    }
    await wifi.leave();
    return bluetooth();
  }

  await ch.send(Frame({'t': 'caps', 'ghz5': await wifi.supports5GHz()}));
  final h = (await ch.next('wifi').timeout(const Duration(seconds: 40))).header;
  if (h['ssid'] == null) return bluetooth();
  Duplex? opened;
  try {
    await wifi
        .join(h['ssid'] as String, h['password'] as String)
        .timeout(joinTimeout);
    final socket = await connectPinned(
      h['host'] as String,
      h['port'] as int,
      h['fingerprint'] as String,
    );
    final duplex = opened = SocketDuplex(socket);
    final frames = FrameChannel(duplex);
    await frames.send(Frame({'t': 'token', 'token': h['token']}));
    await ch.send(Frame({'t': 'wifi_result', 'ok': true}));
    return Connected(duplex, frames.rest(), fast: true);
  } on Exception catch (_) {
    await opened?.close();
    await wifi.leave();
    await ch.send(Frame({'t': 'wifi_result', 'ok': false}));
    return bluetooth();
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
