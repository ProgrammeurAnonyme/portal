import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:basic_utils/basic_utils.dart' hide Signature;
import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';

/// Version of the Portal wire protocol.
const String kProtocolVersion = '1';

/// The cryptographic identity of a Portal installation.
///
/// * [deviceId] is a random, stable installation identifier (UUID-like).
/// * The Ed25519 key pair is the long-term identity: trust is pinned to its
///   public key, never to the name or IP address.
/// * The TLS certificate is self-signed and only used to encrypt the channel.
///   Its SHA-256 fingerprint is bound to the Ed25519 key through a signed
///   identity document (see [IdentityDocument]).
class DeviceIdentity {
  DeviceIdentity({
    required this.deviceId,
    required Uint8List signingSeed,
    required this.publicKey,
    required this.tlsCertificatePem,
    required this.tlsPrivateKeyPem,
  }) : _seed = signingSeed;

  final String deviceId;
  final Uint8List _seed;
  final Uint8List publicKey;
  final String tlsCertificatePem;
  final String tlsPrivateKeyPem;

  static final Ed25519 _ed25519 = Ed25519();

  /// SHA-256 of the DER-encoded TLS certificate, lowercase hex.
  late final String certificateFingerprint =
      fingerprintOfPemCertificate(tlsCertificatePem);

  /// Human-comparable short fingerprint of the identity key.
  String get displayFingerprint => formatDisplayFingerprint(publicKey);

  String get publicKeyBase64 => base64Encode(publicKey);

  static Future<DeviceIdentity> generate({Random? random}) async {
    final rnd = random ?? Random.secure();
    final seed = Uint8List.fromList(List.generate(32, (_) => rnd.nextInt(256)));
    final keyPair = await _ed25519.newKeyPairFromSeed(seed);
    final pub = await keyPair.extractPublicKey();
    final idBytes = List.generate(16, (_) => rnd.nextInt(256));
    final deviceId = idBytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();

    final ecPair = CryptoUtils.generateEcKeyPair();
    final privateKey = ecPair.privateKey as ECPrivateKey;
    final publicKey = ecPair.publicKey as ECPublicKey;
    final csr = X509Utils.generateEccCsrPem(
      {'CN': 'portal-$deviceId', 'O': 'Portal'},
      privateKey,
      publicKey,
    );
    final serial = BigInt.parse(
            idBytes.take(8).map((b) => b.toRadixString(16).padLeft(2, '0')).join(),
            radix: 16)
        .toString();
    final cert = X509Utils.generateSelfSignedCertificate(
      privateKey,
      csr,
      3650,
      serialNumber: serial,
      notBefore: DateTime.now().subtract(const Duration(days: 2)),
    );
    return DeviceIdentity(
      deviceId: deviceId,
      signingSeed: seed,
      publicKey: Uint8List.fromList(pub.bytes),
      tlsCertificatePem: cert,
      tlsPrivateKeyPem: CryptoUtils.encodeEcPrivateKeyToPem(privateKey),
    );
  }

  Future<Uint8List> sign(List<int> message) async {
    final keyPair = await _ed25519.newKeyPairFromSeed(_seed);
    final sig = await _ed25519.sign(message, keyPair: keyPair);
    return Uint8List.fromList(sig.bytes);
  }

  static Future<bool> verify(
      List<int> message, List<int> signature, List<int> publicKey) async {
    if (publicKey.length != 32 || signature.length != 64) return false;
    try {
      return await _ed25519.verify(
        message,
        signature: Signature(signature,
            publicKey: SimplePublicKey(publicKey, type: KeyPairType.ed25519)),
      );
    } catch (_) {
      return false;
    }
  }

  /// Serialised form for the secure key store. Contains the private keys:
  /// never log it, never send it over the network.
  Map<String, dynamic> toSecretJson() => {
        'v': 1,
        'deviceId': deviceId,
        'seed': base64Encode(_seed),
        'publicKey': base64Encode(publicKey),
        'tlsCert': tlsCertificatePem,
        'tlsKey': tlsPrivateKeyPem,
      };

  static DeviceIdentity fromSecretJson(Map<String, dynamic> json) =>
      DeviceIdentity(
        deviceId: json['deviceId'] as String,
        signingSeed: base64Decode(json['seed'] as String),
        publicKey: base64Decode(json['publicKey'] as String),
        tlsCertificatePem: json['tlsCert'] as String,
        tlsPrivateKeyPem: json['tlsKey'] as String,
      );
}

String sha256Hex(List<int> bytes) => crypto.sha256.convert(bytes).toString();

String fingerprintOfDer(List<int> der) => sha256Hex(der);

String fingerprintOfPemCertificate(String pem) {
  final body = pem
      .split(RegExp(r'\r?\n'))
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty && !l.startsWith('-----'))
      .join();
  return fingerprintOfDer(base64Decode(body));
}

/// e.g. "3F2A-91C0-77BE-0D14" (first 8 bytes of SHA-256(publicKey)).
String formatDisplayFingerprint(List<int> publicKey) {
  final hex = sha256Hex(publicKey).substring(0, 16).toUpperCase();
  return [for (var i = 0; i < 16; i += 4) hex.substring(i, i + 4)].join('-');
}

/// Public, signed description of a device, served at `GET /v1/identity`.
///
/// The signature binds the TLS certificate fingerprint to the Ed25519 key,
/// so a client that pins the key can detect a substituted certificate.
class IdentityDocument {
  IdentityDocument({
    required this.deviceId,
    required this.name,
    required this.platform,
    required this.publicKey,
    required this.certificateFingerprint,
    required this.version,
    this.signature,
  });

  final String deviceId;
  final String name;
  final String platform;
  final Uint8List publicKey;
  final String certificateFingerprint;
  final String version;
  Uint8List? signature;

  List<int> canonicalBytes() => utf8.encode([
        'PORTAL-IDENTITY-1',
        deviceId,
        name,
        platform,
        base64Encode(publicKey),
        certificateFingerprint,
        version,
      ].join('\n'));

  static Future<IdentityDocument> create(
      DeviceIdentity id, String name, String platform) async {
    final doc = IdentityDocument(
      deviceId: id.deviceId,
      name: name,
      platform: platform,
      publicKey: id.publicKey,
      certificateFingerprint: id.certificateFingerprint,
      version: kProtocolVersion,
    );
    doc.signature = await id.sign(doc.canonicalBytes());
    return doc;
  }

  Future<bool> verifySignature() async => signature != null &&
      await DeviceIdentity.verify(canonicalBytes(), signature!, publicKey);

  Map<String, dynamic> toJson() => {
        'deviceId': deviceId,
        'name': name,
        'platform': platform,
        'publicKey': base64Encode(publicKey),
        'certificateFingerprint': certificateFingerprint,
        'version': version,
        'signature': signature == null ? null : base64Encode(signature!),
      };

  static IdentityDocument fromJson(Map<String, dynamic> j) => IdentityDocument(
        deviceId: j['deviceId'] as String,
        name: j['name'] as String,
        platform: j['platform'] as String,
        publicKey: base64Decode(j['publicKey'] as String),
        certificateFingerprint: j['certificateFingerprint'] as String,
        version: j['version'] as String,
        signature:
            j['signature'] == null ? null : base64Decode(j['signature'] as String),
      );
}
