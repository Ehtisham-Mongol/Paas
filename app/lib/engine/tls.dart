import 'dart:convert';
import 'dart:io';

import 'package:basic_utils/basic_utils.dart';
import 'package:crypto/crypto.dart' as hash;

/// A throwaway certificate. The other phone learns its fingerprint over the
/// paired Bluetooth channel, so no certificate authority is needed.
class TlsIdentity {
  TlsIdentity._(this.context, this.fingerprint);
  final SecurityContext context;
  final String fingerprint;

  factory TlsIdentity.generate() {
    final pair = CryptoUtils.generateEcKeyPair();
    final key = pair.privateKey as ECPrivateKey;
    final csr = X509Utils.generateEccCsrPem(
      {'CN': 'offline-share'},
      key,
      pair.publicKey as ECPublicKey,
    );
    final cert = X509Utils.generateSelfSignedCertificate(
      key,
      csr,
      3650,
      notBefore: DateTime.now().subtract(const Duration(days: 365)),
    );
    final context = SecurityContext(withTrustedRoots: false)
      ..useCertificateChainBytes(utf8.encode(cert))
      ..usePrivateKeyBytes(
        utf8.encode(CryptoUtils.encodeEcPrivateKeyToPem(key)),
      );
    final der = base64Decode(
      cert.replaceAll(RegExp(r'-----[^-]+-----|\s'), ''),
    );
    return TlsIdentity._(context, hash.sha256.convert(der).toString());
  }
}

Future<SecureSocket> connectPinned(
  String host,
  int port,
  String fingerprint, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  bool matches(X509Certificate? c) =>
      c != null && hash.sha256.convert(c.der).toString() == fingerprint;
  final socket = await SecureSocket.connect(
    host,
    port,
    context: SecurityContext(withTrustedRoots: false),
    onBadCertificate: matches,
    timeout: timeout,
  );
  if (!matches(socket.peerCertificate)) {
    socket.destroy();
    throw const HandshakeException('Certificate does not match');
  }
  return socket;
}
