import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as hash;
import 'package:cryptography/cryptography.dart';

import 'duplex.dart';
import 'frame.dart';

class PairingRejected implements Exception {
  @override
  String toString() => 'The connection was declined';
}

/// Only a code could connect these phones, and nobody was to be asked.
class CodeNeeded implements Exception {}

class Paired {
  Paired(this.channel, this.peerId, this.peerName, this.secret);

  /// Encrypted channel to the confirmed phone.
  final FrameChannel channel;
  final String peerId, peerName;

  /// Remembered so the next connection needs no code.
  final Uint8List secret;
}

Uint8List randomBytes(int n) {
  final r = Random.secure();
  return Uint8List.fromList(List.generate(n, (_) => r.nextInt(256)));
}

/// Key agreement in which both people compare a 6-digit code.
///
/// The initiator commits to its key before seeing the other one, so somebody
/// in the middle cannot search for keys that give matching codes.
Future<Paired> pair({
  required Duplex raw,
  required bool initiator,
  required String myId,
  required String myName,
  required Future<Uint8List?> Function(String peerId) knownSecret,
  required Future<bool> Function(String code, String peerName) confirm,
  Duration timeout = const Duration(seconds: 90),

  /// Gives up before anybody is asked to compare a code.
  bool onlyKnown = false,
}) async {
  final ch = FrameChannel(raw);
  try {
    final x = X25519();
    final keys = await x.newKeyPair();
    final myKey = Uint8List.fromList((await keys.extractPublicKey()).bytes);
    final myNonce = randomBytes(16);
    List<int> commitment(List<int> key, List<int> nonce) =>
        hash.sha256.convert([...key, ...nonce]).bytes;

    const step = Duration(seconds: 15);
    late Frame hello, keyFrame;
    Uint8List? known;
    if (initiator) {
      await ch.send(
        Frame({
          't': 'hello',
          'v': 1,
          'id': myId,
          'name': myName,
          'commit': base64Encode(commitment(myKey, myNonce)),
        }),
      );
      hello = keyFrame = await ch.next('hello2').timeout(step);
      known = await knownSecret(hello.header['id'] as String);
      if (onlyKnown && (known == null || hello.header['known'] != true)) {
        throw CodeNeeded();
      }
      await ch.send(
        Frame({
          't': 'reveal',
          'key': base64Encode(myKey),
          'nonce': base64Encode(myNonce),
          'known': known != null,
        }),
      );
    } else {
      hello = await ch.next('hello').timeout(step);
      known = await knownSecret(hello.header['id'] as String);
      await ch.send(
        Frame({
          't': 'hello2',
          'v': 1,
          'id': myId,
          'name': myName,
          'key': base64Encode(myKey),
          'nonce': base64Encode(myNonce),
          'known': known != null,
        }),
      );
      keyFrame = await ch.next('reveal').timeout(step);
    }
    final peerId = hello.header['id'] as String;
    final rawName = hello.header['name'] as String;
    final peerName = rawName.length > 40 ? rawName.substring(0, 40) : rawName;
    final peerKey = base64Decode(keyFrame.header['key'] as String);
    final peerNonce = base64Decode(keyFrame.header['nonce'] as String);
    if (!initiator &&
        base64Encode(commitment(peerKey, peerNonce)) !=
            hello.header['commit']) {
      throw PairingRejected();
    }
    final trusted = known != null && keyFrame.header['known'] == true;

    List<int> side(String id, String name, List<int> key, List<int> nonce) =>
        utf8.encode(
          jsonEncode([id, name, base64Encode(key), base64Encode(nonce)]),
        );
    final mine = side(myId, myName, myKey, myNonce);
    final theirs = side(peerId, rawName, peerKey, peerNonce);
    final transcript = hash.sha256
        .convert(initiator ? [...mine, ...theirs] : [...theirs, ...mine])
        .bytes;
    final digest = ByteData.sublistView(Uint8List.fromList(transcript));
    final code = (digest.getUint32(0) % 1000000).toString().padLeft(6, '0');

    final shared = await x.sharedSecretKey(
      keyPair: keys,
      remotePublicKey: SimplePublicKey(peerKey, type: KeyPairType.x25519),
    );
    final material =
        await (await Hkdf(hmac: Hmac.sha256(), outputLength: 96).deriveKey(
          secretKey: shared,
          nonce: trusted ? known : List.filled(32, 0),
          info: transcript,
        )).extractBytes();
    final a = Uint8List.fromList(material.sublist(0, 32));
    final b = Uint8List.fromList(material.sublist(32, 64));
    final secure = FrameChannel(
      SecureDuplex(ch, initiator ? a : b, initiator ? b : a),
    );

    final ok = trusted || await confirm(code, peerName).timeout(timeout);
    await secure.send(Frame({'t': 'confirmed', 'ok': ok, 'keep': trusted}));
    if (!ok) throw PairingRejected();
    final answer = await secure.next('confirmed').timeout(timeout);
    if (answer.header['ok'] != true) throw PairingRejected();
    return Paired(
      secure,
      peerId,
      peerName,
      // Phones that know each other keep their secret. A new one each time
      // would part them for good when the link breaks right here. Version
      // 1.2.0 still expects a new one.
      trusted && answer.header['keep'] == true
          ? known
          : Uint8List.fromList(material.sublist(64, 96)),
    );
  } catch (_) {
    await ch.close();
    rethrow;
  }
}
