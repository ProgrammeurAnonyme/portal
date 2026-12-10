import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:path/path.dart' as p;

import '../identity/identity.dart';
import '../protocol/auth.dart';
import '../protocol/models.dart';
import '../trust/trust_store.dart';
import 'file_names.dart';
import 'inbound_session.dart';

typedef ConsentHandler = Future<ConsentDecision> Function(InboundSession session);
typedef FreeSpaceProvider = Future<int?> Function(String directory);

class ServerLimits {
  const ServerLimits({
    this.maxFileSize = 64 * 1024 * 1024 * 1024,
    this.maxOfferBytes = 256 * 1024 * 1024 * 1024,
    this.maxOfferJsonBytes = 1024 * 1024,
    this.maxConcurrentUploads = 2,
    this.maxPendingOffers = 5,
    this.maxOffersPerMinutePerAddress = 10,
    this.consentTimeout = const Duration(minutes: 2),
    this.tokenLifetime = const Duration(minutes: 10),
    this.maxLongPoll = const Duration(seconds: 30),
  });

  final int maxFileSize;
  final int maxOfferBytes;
  final int maxOfferJsonBytes;
  final int maxConcurrentUploads;
  final int maxPendingOffers;
  final int maxOffersPerMinutePerAddress;
  final Duration consentTimeout;
  final Duration tokenLifetime;
  final Duration maxLongPoll;
}

class _HttpError implements Exception {
  _HttpError(this.status, this.code, [this.message]);
  final int status;
  final String code;
  final String? message;
}

/// HTTPS server implementing the receiving side of the Portal protocol.
class PortalServer {
  PortalServer({
    required this.identity,
    required this.trustStore,
    required this.deviceName,
    required this.platform,
    required this.receiveDirectory,
    required this.consentHandler,
    this.autoReceiveEnabled = _true,
    this.freeSpace,
    this.limits = const ServerLimits(),
    this.allowNonLocalPeers = false,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final DateTime Function() _clock;

  final DeviceIdentity identity;
  final TrustStore trustStore;
  final String Function() deviceName;
  final String platform;
  final String Function() receiveDirectory;
  final ConsentHandler consentHandler;
  final bool Function() autoReceiveEnabled;
  final FreeSpaceProvider? freeSpace;
  final ServerLimits limits;

  /// Only for tests; production refuses non-private addresses.
  final bool allowNonLocalPeers;

  static bool _true() => true;

  HttpServer? _server;
  late final AuthVerifier _auth =
      AuthVerifier(ownCertFingerprint: identity.certificateFingerprint, clock: _clock);
  final Map<String, InboundSession> _sessions = {};
  final Map<String, Completer<void>> _decisionWaiters = {};
  final Map<String, List<DateTime>> _offerRate = {};
  final _updates = StreamController<InboundSession>.broadcast();
  final _random = Random.secure();
  int _activeUploads = 0;

  /// Emits a session every time its state or progress changes.
  Stream<InboundSession> get updates => _updates.stream;

  int? get port => _server?.port;

  Iterable<InboundSession> get sessions => _sessions.values;

  Future<int> start({InternetAddress? address, int port = 0}) async {
    final ctx = SecurityContext(withTrustedRoots: false)
      ..useCertificateChainBytes(utf8.encode(identity.tlsCertificatePem))
      ..usePrivateKeyBytes(utf8.encode(identity.tlsPrivateKeyPem))
      ..minimumTlsProtocolVersion = TlsProtocolVersion.tls1_2;
    // Dual-stack by default: phones often resolve peers to IPv6 first.
    final server = address != null
        ? await HttpServer.bindSecure(address, port, ctx)
        : await _bindDualStack(port, ctx);
    server.idleTimeout = const Duration(seconds: 60);
    server.autoCompress = false;
    _server = server;
    server.listen(_handle, onError: (_) {});
    return server.port;
  }

  static Future<HttpServer> _bindDualStack(int port, SecurityContext ctx) async {
    try {
      return await HttpServer.bindSecure(InternetAddress.anyIPv6, port, ctx, v6Only: false);
    } on SocketException {
      return HttpServer.bindSecure(InternetAddress.anyIPv4, port, ctx);
    }
  }

  List<InternetAddress> _ownAddresses = const [];
  DateTime _ownAddressesAt = DateTime.fromMillisecondsSinceEpoch(0);

  /// Private/link-local addresses, plus any address on the same subnet as
  /// one of our interfaces (/24 for IPv4, /64 for IPv6). The latter covers
  /// home networks that hand out global IPv6 addresses.
  Future<bool> _isAllowedPeer(InternetAddress remote) async {
    if (isLocalAddress(remote)) return true;
    if (DateTime.now().difference(_ownAddressesAt) > const Duration(seconds: 30)) {
      try {
        _ownAddresses = [
          for (final i in await NetworkInterface.list(includeLinkLocal: false)) ...i.addresses
        ];
      } catch (_) {
        _ownAddresses = const [];
      }
      _ownAddressesAt = DateTime.now();
    }
    return _ownAddresses.any((own) => sameSubnet(own, remote));
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
  }

  /// Receiver-side cancellation (button "Annuler" on the receiving device).
  Future<void> cancel(String offerId) async {
    final s = _sessions[offerId];
    if (s == null || s.isFinal) return;
    s.cancelRequested = true;
    if (s.offerStatus == OfferStatus.pending) s.offerStatus = OfferStatus.cancelled;
    await _finish(s, TransferState.cancelled);
  }

  // ---------------------------------------------------------------- routing

  Future<void> _handle(HttpRequest req) async {
    try {
      final remote = req.connectionInfo?.remoteAddress;
      if (!allowNonLocalPeers && (remote == null || !await _isAllowedPeer(remote))) {
        throw _HttpError(403, PortalErrorCode.forbidden, 'non-local peer');
      }
      final seg = req.uri.pathSegments;
      if (seg.length < 2 || seg[0] != 'v1') throw _HttpError(404, PortalErrorCode.notFound);
      final m = req.method;
      if (seg.length == 2 && seg[1] == 'identity' && m == 'GET') {
        return await _identity(req);
      }
      if (seg[1] == 'offers') {
        if (seg.length == 2 && m == 'POST') return await _postOffer(req);
        if (seg.length == 3 && m == 'GET') return await _getOffer(req, seg[2]);
      }
      if (seg[1] == 'transfers' && seg.length >= 3) {
        if (seg.length == 4 && m == 'PUT') return await _putFile(req, seg[2], seg[3]);
        if (seg.length == 3 && m == 'GET') return await _getTransfer(req, seg[2]);
        if (seg.length == 3 && m == 'DELETE') return await _deleteTransfer(req, seg[2]);
      }
      throw _HttpError(404, PortalErrorCode.notFound);
    } on _HttpError catch (e) {
      await _sendJson(req, e.status, {'error': e.code, if (e.message != null) 'message': e.message});
    } on AuthFailure catch (e) {
      // serverTime lets a client with a wrong clock correct its offset.
      await _sendJson(req, 401, {
        'error': PortalErrorCode.unauthenticated,
        'message': e.reason,
        'serverTime': _clock().millisecondsSinceEpoch,
      });
    } catch (e) {
      await _sendJson(req, 500, {'error': 'internal'});
    }
  }

  Future<void> _identity(HttpRequest req) async {
    final doc = await IdentityDocument.create(identity, deviceName(), platform);
    await _sendJson(req, 200, doc.toJson());
  }

  // ----------------------------------------------------------------- offers

  Future<void> _postOffer(HttpRequest req) async {
    _rateLimit(req);
    final body = await _readBody(req, limits.maxOfferJsonBytes);
    final peer = await _auth.verify(
      method: 'POST',
      path: req.uri.path,
      header: req.headers.value,
      bodyHash: sha256Hex(body),
    );
    Offer offer;
    try {
      offer = Offer.fromJson(jsonDecode(utf8.decode(body)));
    } on FormatException catch (e) {
      throw _HttpError(400, PortalErrorCode.invalidMetadata, e.message);
    }
    if (offer.senderId != peer.deviceId) {
      throw _HttpError(403, PortalErrorCode.forbidden, 'sender mismatch');
    }
    if (offer.version != kProtocolVersion) {
      throw _HttpError(400, PortalErrorCode.invalidMetadata, 'unsupported version');
    }
    if (offer.files.any((f) => f.size > limits.maxFileSize) ||
        offer.totalSize > limits.maxOfferBytes) {
      throw _HttpError(413, PortalErrorCode.tooLarge);
    }
    if (_sessions.containsKey(offer.id)) throw _HttpError(409, PortalErrorCode.conflict);

    final verdict = trustStore.check(peer.deviceId, peer.publicKeyBase64);
    if (verdict == TrustVerdict.keyChanged) {
      throw _HttpError(403, PortalErrorCode.keyChanged,
          'identity key changed; the device must be approved again');
    }
    await trustStore.noteSeen(peer.deviceId, peer.publicKeyBase64);

    final fs = freeSpace;
    if (fs != null) {
      final free = await fs(receiveDirectory());
      if (free != null && free < offer.totalSize) {
        throw _HttpError(507, PortalErrorCode.insufficientStorage);
      }
    }

    final pending = _sessions.values.where((s) => s.offerStatus == OfferStatus.pending).length;
    if (pending >= limits.maxPendingOffers) throw _HttpError(503, PortalErrorCode.busy);

    final trusted = trustStore[peer.deviceId];
    final session = InboundSession(offer: offer, peer: peer, trusted: trusted != null);
    _sessions[offer.id] = session;
    if (trusted != null) trusted.name = offer.senderName;

    if (trusted != null && trusted.autoAccept && autoReceiveEnabled()) {
      session.autoAccepted = true;
      _accept(session, ConsentDecision.acceptOnce);
      return _sendJson(req, 200, _offerJson(session));
    }

    _emit(session);
    _askConsent(session);
    await _sendJson(req, 202, _offerJson(session));
  }

  void _askConsent(InboundSession s) {
    final timeout = Timer(limits.consentTimeout, () {
      if (s.offerStatus == OfferStatus.pending) {
        s.offerStatus = OfferStatus.expired;
        _finish(s, TransferState.refused, error: 'consent_timeout');
      }
    });
    consentHandler(s).then((decision) async {
      timeout.cancel();
      if (s.offerStatus != OfferStatus.pending) return;
      if (decision == ConsentDecision.refuse) {
        s.decision = decision;
        s.offerStatus = OfferStatus.refused;
        await _finish(s, TransferState.refused);
        return;
      }
      if (decision == ConsentDecision.alwaysAllow) {
        await trustStore.approve(TrustedDevice(
          deviceId: s.peer.deviceId,
          publicKey: s.peer.publicKeyBase64,
          name: s.offer.senderName,
          platform: s.offer.senderPlatform,
          approvedAt: DateTime.now(),
        ));
      }
      _accept(s, decision);
    }, onError: (_) {
      timeout.cancel();
      if (s.offerStatus == OfferStatus.pending) {
        s.offerStatus = OfferStatus.refused;
        _finish(s, TransferState.refused, error: 'consent_error');
      }
    });
  }

  void _accept(InboundSession s, ConsentDecision decision) {
    s.decision = decision;
    s.offerStatus = OfferStatus.accepted;
    s.state = TransferState.accepted;
    s.token = _newToken();
    s.tokenExpiresAt = DateTime.now().add(limits.tokenLifetime);
    _wake(s);
    _emit(s);
  }

  Future<void> _getOffer(HttpRequest req, String id) async {
    final peer = await _auth.verify(method: 'GET', path: req.uri.path, header: req.headers.value);
    final s = _sessionFor(id, peer);
    final waitSec = int.tryParse(req.uri.queryParameters['wait'] ?? '') ?? 0;
    if (s.offerStatus == OfferStatus.pending && waitSec > 0) {
      final wait = Duration(seconds: min(waitSec, limits.maxLongPoll.inSeconds));
      final c = _decisionWaiters.putIfAbsent(id, Completer.new);
      await c.future.timeout(wait, onTimeout: () {});
    }
    await _sendJson(req, 200, _offerJson(s));
  }

  Map<String, dynamic> _offerJson(InboundSession s) => {
        'id': s.id,
        'status': s.offerStatus.name,
        if (s.offerStatus == OfferStatus.accepted && s.token != null && !s.isFinal) ...{
          'token': s.token,
          'expiresAt': s.tokenExpiresAt!.toUtc().toIso8601String(),
        },
      };

  // -------------------------------------------------------------- transfers

  Future<void> _putFile(HttpRequest req, String id, String indexStr) async {
    final peer = await _auth.verify(method: 'PUT', path: req.uri.path, header: req.headers.value);
    final s = _sessionFor(id, peer);
    _checkToken(req, s);
    final index = int.tryParse(indexStr);
    if (index == null || index < 0 || index >= s.files.length) {
      throw _HttpError(400, PortalErrorCode.invalidMetadata, 'bad file index');
    }
    final f = s.files[index];
    if (f.state != TransferState.pending) throw _HttpError(409, PortalErrorCode.conflict);
    final declared = req.headers.contentLength;
    if (declared != f.entry.size) {
      throw _HttpError(400, PortalErrorCode.invalidMetadata, 'content-length mismatch');
    }
    if (_activeUploads >= limits.maxConcurrentUploads) {
      throw _HttpError(503, PortalErrorCode.busy);
    }

    final dir = receiveDirectory();
    await Directory(dir).create(recursive: true);
    final tmp = File(p.join(dir, '.portal-${s.id}-$index.part'));
    _activeUploads++;
    f.state = TransferState.inProgress;
    s.state = TransferState.inProgress;
    s.startedAt ??= DateTime.now();
    _emit(s);

    RandomAccessFile? raf;
    final digest = _DigestSink();
    final hasher = crypto.sha256.startChunkedConversion(digest);
    var lastEmit = DateTime.now();
    final buffer = BytesBuilder(copy: true);
    try {
      raf = await tmp.open(mode: FileMode.write);
      await for (final chunk in req) {
        if (s.cancelRequested) throw _HttpError(410, PortalErrorCode.cancelled);
        if (f.bytesReceived + chunk.length > f.entry.size) {
          throw _HttpError(413, PortalErrorCode.tooLarge, 'more data than declared');
        }
        hasher.add(chunk);
        buffer.add(chunk);
        // Batch small TLS records into ~1 MiB writes (bounded memory).
        if (buffer.length >= 1 << 20) await raf.writeFrom(buffer.takeBytes());
        f.bytesReceived += chunk.length;
        final now = DateTime.now();
        if (now.difference(lastEmit).inMilliseconds > 200) {
          lastEmit = now;
          s.tokenExpiresAt = now.add(limits.tokenLifetime);
          _emit(s);
        }
      }
      if (buffer.isNotEmpty) await raf.writeFrom(buffer.takeBytes());
      await raf.flush();
      await raf.close();
      raf = null;
      hasher.close();
      if (s.cancelRequested) throw _HttpError(410, PortalErrorCode.cancelled);
      f.state = TransferState.verifying;
      _emit(s);
      if (f.bytesReceived != f.entry.size || digest.value.toString() != f.entry.sha256) {
        throw _HttpError(400, PortalErrorCode.integrityFailed);
      }
      // Synchronous section: no other Dart code can claim the same name.
      final dest = uniqueDestination(dir, sanitizeFileName(f.entry.name));
      tmp.renameSync(dest);
      f.savedPath = dest;
      f.state = TransferState.completed;
      _activeUploads--;
      if (s.files.every((x) => x.state == TransferState.completed)) {
        await _finish(s, TransferState.completed);
      } else {
        _emit(s);
      }
      await _sendJson(req, 200, {'index': index, 'state': 'completed', 'sha256': f.entry.sha256});
    } catch (e) {
      _activeUploads--;
      await raf?.close().catchError((_) => raf!);
      if (await tmp.exists()) await tmp.delete().catchError((_) => tmp);
      f.bytesReceived = 0;
      if (e is _HttpError) {
        f.state = e.code == PortalErrorCode.cancelled ? TransferState.cancelled : TransferState.failed;
        f.error = e.code;
        if (e.code != PortalErrorCode.cancelled) {
          await _finish(s, TransferState.failed, error: e.code);
        }
        rethrow;
      }
      final isNoSpace = e is FileSystemException && e.osError?.errorCode == 28;
      final code = isNoSpace ? PortalErrorCode.insufficientStorage : 'interrupted';
      f.state = TransferState.failed;
      f.error = code;
      await _finish(s, TransferState.failed, error: code);
      if (isNoSpace) throw _HttpError(507, code);
      throw _HttpError(500, code);
    }
  }

  Future<void> _getTransfer(HttpRequest req, String id) async {
    final peer = await _auth.verify(method: 'GET', path: req.uri.path, header: req.headers.value);
    final s = _sessionFor(id, peer);
    await _sendJson(req, 200, s.statusJson());
  }

  Future<void> _deleteTransfer(HttpRequest req, String id) async {
    final peer = await _auth.verify(method: 'DELETE', path: req.uri.path, header: req.headers.value);
    final s = _sessionFor(id, peer);
    if (!s.isFinal) {
      s.cancelRequested = true;
      if (s.offerStatus == OfferStatus.pending) s.offerStatus = OfferStatus.cancelled;
      await _finish(s, TransferState.cancelled, error: 'cancelled_by_sender');
    }
    await _sendJson(req, 200, s.statusJson());
  }

  // ---------------------------------------------------------------- helpers

  InboundSession _sessionFor(String id, AuthenticatedPeer peer) {
    final s = _sessions[id];
    // Same answer for "unknown" and "not yours": no information leak.
    if (s == null ||
        s.peer.deviceId != peer.deviceId ||
        s.peer.publicKeyBase64 != peer.publicKeyBase64) {
      throw _HttpError(404, PortalErrorCode.notFound);
    }
    return s;
  }

  void _checkToken(HttpRequest req, InboundSession s) {
    if (s.state == TransferState.cancelled) throw _HttpError(410, PortalErrorCode.cancelled);
    final auth = req.headers.value(HttpHeaders.authorizationHeader) ?? '';
    final token = auth.startsWith('Bearer ') ? auth.substring(7) : null;
    final expected = s.token;
    final exp = s.tokenExpiresAt;
    if (token == null ||
        expected == null ||
        s.isFinal ||
        exp == null ||
        DateTime.now().isAfter(exp) ||
        !_constantTimeEquals(token, expected)) {
      throw _HttpError(403, PortalErrorCode.forbidden, 'invalid or expired token');
    }
  }

  Future<void> _finish(InboundSession s, TransferState state, {String? error}) async {
    if (s.isFinal) return;
    s.state = state;
    s.error ??= error;
    s.token = null; // a finished transfer's token can never be used again
    s.tokenExpiresAt = null;
    s.finishedAt = DateTime.now();
    if (state != TransferState.completed) {
      await _cleanupParts(s);
    }
    _wake(s);
    _emit(s);
  }

  Future<void> _cleanupParts(InboundSession s) async {
    for (final f in s.files) {
      final tmp = File(p.join(receiveDirectory(), '.portal-${s.id}-${f.index}.part'));
      // An upload in progress deletes its own file when it notices the flag.
      if (f.state != TransferState.inProgress && await tmp.exists()) {
        await tmp.delete().catchError((_) => tmp);
      }
    }
  }

  void _wake(InboundSession s) {
    _decisionWaiters.remove(s.id)?.complete();
  }

  void _emit(InboundSession s) {
    if (!_updates.isClosed) _updates.add(s);
  }

  void _rateLimit(HttpRequest req) {
    final key = req.connectionInfo?.remoteAddress.address ?? '?';
    final now = DateTime.now();
    final list = _offerRate.putIfAbsent(key, () => []);
    list.removeWhere((t) => now.difference(t) > const Duration(minutes: 1));
    if (list.length >= limits.maxOffersPerMinutePerAddress) {
      throw _HttpError(429, PortalErrorCode.rateLimited);
    }
    list.add(now);
  }

  Future<List<int>> _readBody(HttpRequest req, int maxBytes) async {
    if (req.headers.contentLength > maxBytes) throw _HttpError(413, PortalErrorCode.tooLarge);
    final out = BytesBuilder(copy: false);
    await for (final chunk in req) {
      out.add(chunk);
      if (out.length > maxBytes) throw _HttpError(413, PortalErrorCode.tooLarge);
    }
    return out.takeBytes();
  }

  String _newToken() => base64Url
      .encode(List.generate(32, (_) => _random.nextInt(256)))
      .replaceAll('=', '');

  static bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var r = 0;
    for (var i = 0; i < a.length; i++) {
      r |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return r == 0;
  }

  static Future<void> _sendJson(HttpRequest req, int status, Object body) async {
    try {
      final res = req.response;
      res.statusCode = status;
      res.headers.contentType = ContentType.json;
      res.headers.set('cache-control', 'no-store');
      res.write(jsonEncode(body));
      await res.close();
    } catch (_) {
      // Client went away.
    }
  }
}

/// True for loopback, RFC 1918, link-local and IPv6 ULA/link-local addresses.
bool isLocalAddress(InternetAddress a) {
  if (a.isLoopback || a.isLinkLocal) return true;
  final b = a.rawAddress;
  if (a.type == InternetAddressType.IPv4) {
    return b[0] == 10 ||
        (b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
        (b[0] == 192 && b[1] == 168) ||
        (b[0] == 169 && b[1] == 254);
  }
  if (a.type == InternetAddressType.IPv6) {
    // IPv4-mapped ::ffff:a.b.c.d
    final mapped = b.sublist(0, 10).every((x) => x == 0) && b[10] == 0xff && b[11] == 0xff;
    if (mapped) {
      return isLocalAddress(InternetAddress.fromRawAddress(b.sublist(12)));
    }
    return (b[0] & 0xfe) == 0xfc || (b[0] == 0xfe && (b[1] & 0xc0) == 0x80);
  }
  return false;
}

InternetAddress _unmap(InternetAddress a) {
  final b = a.rawAddress;
  if (a.type == InternetAddressType.IPv6 &&
      b.sublist(0, 10).every((x) => x == 0) && b[10] == 0xff && b[11] == 0xff) {
    return InternetAddress.fromRawAddress(b.sublist(12));
  }
  return a;
}

/// Same /24 (IPv4) or /64 (IPv6) network.
bool sameSubnet(InternetAddress a, InternetAddress b) {
  final x = _unmap(a), y = _unmap(b);
  if (x.type != y.type) return false;
  final n = x.type == InternetAddressType.IPv4 ? 3 : 8;
  final rx = x.rawAddress, ry = y.rawAddress;
  for (var i = 0; i < n; i++) {
    if (rx[i] != ry[i]) return false;
  }
  return true;
}

class _DigestSink implements Sink<crypto.Digest> {
  late crypto.Digest value;
  @override
  void add(crypto.Digest data) => value = data;
  @override
  void close() {}
}
