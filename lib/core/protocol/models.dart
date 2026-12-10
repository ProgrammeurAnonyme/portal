/// Wire models of the Portal protocol v1 (see docs/PROTOCOL.md).
library;

enum OfferStatus { pending, accepted, refused, cancelled, expired }

enum TransferState {
  discovered,
  pending,
  accepted,
  inProgress,
  verifying,
  completed,
  refused,
  cancelled,
  failed,
}

/// Decision taken by the receiver for an incoming offer.
enum ConsentDecision { refuse, acceptOnce, alwaysAllow }

class OfferFile {
  OfferFile({required this.name, required this.size, required this.sha256});

  final String name;
  final int size;
  final String sha256;

  Map<String, dynamic> toJson() => {'name': name, 'size': size, 'sha256': sha256};

  static OfferFile fromJson(Object? raw) {
    if (raw is! Map) throw const FormatException('file entry must be an object');
    final name = raw['name'];
    final size = raw['size'];
    final sha = raw['sha256'];
    if (name is! String || name.isEmpty || name.length > 1024) {
      throw const FormatException('invalid file name');
    }
    if (size is! int || size < 0) throw const FormatException('invalid size');
    if (sha is! String || !RegExp(r'^[0-9a-f]{64}$').hasMatch(sha)) {
      throw const FormatException('invalid sha256');
    }
    return OfferFile(name: name, size: size, sha256: sha);
  }
}

class Offer {
  Offer({
    required this.id,
    required this.version,
    required this.senderId,
    required this.senderName,
    required this.senderPlatform,
    required this.files,
  });

  final String id;
  final String version;
  final String senderId;
  final String senderName;
  final String senderPlatform;
  final List<OfferFile> files;

  int get totalSize => files.fold(0, (a, f) => a + f.size);

  Map<String, dynamic> toJson() => {
        'id': id,
        'version': version,
        'sender': {'id': senderId, 'name': senderName, 'platform': senderPlatform},
        'files': files.map((f) => f.toJson()).toList(),
      };

  static const int maxFiles = 1000;

  static Offer fromJson(Object? raw) {
    if (raw is! Map) throw const FormatException('offer must be an object');
    final id = raw['id'];
    final version = raw['version'];
    final sender = raw['sender'];
    final files = raw['files'];
    if (id is! String || !RegExp(r'^[A-Za-z0-9_-]{8,64}$').hasMatch(id)) {
      throw const FormatException('invalid offer id');
    }
    if (version is! String) throw const FormatException('invalid version');
    if (sender is! Map) throw const FormatException('invalid sender');
    final sid = sender['id'], sname = sender['name'], splat = sender['platform'];
    if (sid is! String || sname is! String || splat is! String ||
        sname.length > 128 || sid.length > 64) {
      throw const FormatException('invalid sender');
    }
    if (files is! List || files.isEmpty || files.length > maxFiles) {
      throw const FormatException('invalid file list');
    }
    return Offer(
      id: id,
      version: version,
      senderId: sid,
      senderName: sname,
      senderPlatform: splat,
      files: files.map(OfferFile.fromJson).toList(),
    );
  }
}

/// Error codes returned in JSON bodies: `{"error": code, "message": ...}`.
class PortalErrorCode {
  static const invalidMetadata = 'invalid_metadata'; // 400
  static const integrityFailed = 'integrity_failed'; // 400
  static const unauthenticated = 'unauthenticated'; // 401
  static const forbidden = 'forbidden'; // 403
  static const keyChanged = 'key_changed'; // 403
  static const notFound = 'not_found'; // 404
  static const conflict = 'conflict'; // 409
  static const cancelled = 'cancelled'; // 410
  static const tooLarge = 'too_large'; // 413
  static const rateLimited = 'rate_limited'; // 429
  static const busy = 'busy'; // 503
  static const insufficientStorage = 'insufficient_storage'; // 507
}
