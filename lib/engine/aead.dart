import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

/// AES-256-GCM. Sealed data ends with its 16-byte tag.
abstract class Aead {
  Future<Uint8List> seal(Uint8List key, Uint8List nonce, Uint8List data);

  /// Throws when [sealed] was changed or the key is wrong.
  Future<Uint8List> open(Uint8List key, Uint8List nonce, Uint8List sealed);
}

/// Works anywhere but is slow: enough for Bluetooth, not for Wi-Fi.
class DartAead implements Aead {
  final _aes = AesGcm.with256bits();

  @override
  Future<Uint8List> seal(Uint8List key, Uint8List nonce, Uint8List data) async {
    final box = await _aes.encrypt(
      data,
      secretKey: SecretKey(key),
      nonce: nonce,
    );
    return Uint8List(box.cipherText.length + 16)
      ..setAll(0, box.cipherText)
      ..setAll(box.cipherText.length, box.mac.bytes);
  }

  @override
  Future<Uint8List> open(
    Uint8List key,
    Uint8List nonce,
    Uint8List sealed,
  ) async {
    final split = sealed.length - 16;
    return Uint8List.fromList(
      await _aes.decrypt(
        SecretBox(
          Uint8List.sublistView(sealed, 0, split),
          nonce: nonce,
          mac: Mac(Uint8List.sublistView(sealed, split)),
        ),
        secretKey: SecretKey(key),
      ),
    );
  }
}
