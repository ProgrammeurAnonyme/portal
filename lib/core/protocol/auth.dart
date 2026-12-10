import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import '../identity/identity.dart';

/// Request authentication (proof of possession of the Ed25519 identity key).
///
/// Every authenticated request carries:
///   X-Portal-Device, X-Portal-Key, X-Portal-Time, X-Portal-Nonce,
///   X-Portal-Signature
/// The signature covers the method, path, timestamp, nonce, the SHA-256 of the
/// body (or "-" for streamed uploads) and the fingerprint of the receiver's
/// TLS certificate as observed by the client. This last element is a channel
/// binding: a signature captured by a man in the middle (who necessarily uses
/// a different certificate) cannot be replayed to the real receiver.
class AuthHeaders {
  static const device = 'x-portal-device';
  static const key = 'x-portal-key';
  static const time = 'x-portal-time';
  static const nonce = 'x-portal-nonce';
  static const signature = 'x-portal-signature';
}

List<int> authMessage({
  required String method,
  required String path,
  required String time,
  required String nonce,
  required String serverCertFingerprint,
  required String bodyHash,
  required String deviceId,
}) =>
    utf8.encode([
      'PORTAL-AUTH-1',
      method.toUpperCase(),
      path,
      time,
      nonce,
      serverCertFingerprint,
      bodyHash,
      deviceId,
    ].join('\n'));

Future<Map<String, String>> buildAuthHeaders({
  required DeviceIdentity identity,
  required String method,
  required String path,
  required String serverCertFingerprint,
  String bodyHash = '-',
  DateTime? now,
  Random? random,
}) async {
  final rnd = random ?? Random.secure();
  final time = (now ?? DateTime.now()).millisecondsSinceEpoch.toString();
  final nonce = base64Url
      .encode(Uint8List.fromList(List.generate(16, (_) => rnd.nextInt(256))))
      .replaceAll('=', '');
  final sig = await identity.sign(authMessage(
    method: method,
    path: path,
    time: time,
    nonce: nonce,
    serverCertFingerprint: serverCertFingerprint,
    bodyHash: bodyHash,
    deviceId: identity.deviceId,
  ));
  return {
    AuthHeaders.device: identity.deviceId,
    AuthHeaders.key: identity.publicKeyBase64,
    AuthHeaders.time: time,
    AuthHeaders.nonce: nonce,
    AuthHeaders.signature: base64Encode(sig),
  };
}

class AuthenticatedPeer {
  AuthenticatedPeer(this.deviceId, this.publicKey);
  final String deviceId;
  final Uint8List publicKey;
  String get publicKeyBase64 => base64Encode(publicKey);
}

class AuthFailure implements Exception {
  AuthFailure(this.reason);
  final String reason;
  @override
  String toString() => 'AuthFailure($reason)';
}

/// Server-side verifier with replay protection.
class AuthVerifier {
  AuthVerifier({
    required this.ownCertFingerprint,
    this.maxSkew = const Duration(minutes: 15),
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final String ownCertFingerprint;
  final Duration maxSkew;
  final DateTime Function() _clock;
  final Map<String, DateTime> _seenNonces = {};

  Future<AuthenticatedPeer> verify({
    required String method,
    required String path,
    required String? Function(String name) header,
    String bodyHash = '-',
  }) async {
    final deviceId = header(AuthHeaders.device);
    final keyB64 = header(AuthHeaders.key);
    final time = header(AuthHeaders.time);
    final nonce = header(AuthHeaders.nonce);
    final sigB64 = header(AuthHeaders.signature);
    if ([deviceId, keyB64, time, nonce, sigB64].contains(null)) {
      throw AuthFailure('missing headers');
    }
    if (deviceId!.length > 64 || nonce!.length > 64) {
      throw AuthFailure('malformed headers');
    }
    final ts = int.tryParse(time!);
    if (ts == null) throw AuthFailure('bad time');
    final now = _clock();
    final sent = DateTime.fromMillisecondsSinceEpoch(ts);
    if (sent.difference(now).abs() > maxSkew) throw AuthFailure('clock skew');
    _purge(now);
    final nonceKey = '$deviceId/$nonce';
    if (_seenNonces.containsKey(nonceKey)) throw AuthFailure('replay');
    Uint8List key, sig;
    try {
      key = base64Decode(keyB64!);
      sig = base64Decode(sigB64!);
    } on FormatException {
      throw AuthFailure('bad encoding');
    }
    final ok = await DeviceIdentity.verify(
      authMessage(
        method: method,
        path: path,
        time: time,
        nonce: nonce,
        serverCertFingerprint: ownCertFingerprint,
        bodyHash: bodyHash,
        deviceId: deviceId,
      ),
      sig,
      key,
    );
    if (!ok) throw AuthFailure('bad signature');
    _seenNonces[nonceKey] = now;
    return AuthenticatedPeer(deviceId, key);
  }

  void _purge(DateTime now) {
    if (_seenNonces.length < 512) return;
    _seenNonces.removeWhere((_, t) => now.difference(t) > maxSkew * 2);
  }
}
