import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import '../identity/identity.dart';
import '../protocol/auth.dart';
import '../protocol/models.dart';
import '../trust/trust_store.dart';
import 'hashing.dart';

/// Where to reach a peer, as announced over mDNS/NSD.
class PeerEndpoint {
  PeerEndpoint({
    required this.host,
    required this.port,
    required this.deviceId,
    required this.certificateFingerprint,
  });

  final String host;
  final int port;
  final String deviceId;

  /// SHA-256 of the peer's TLS certificate, announced in the TXT record and
  /// re-checked against the signed identity document.
  final String certificateFingerprint;

  Uri uri(String path, [Map<String, String>? query]) => Uri(
        scheme: 'https',
        host: host,
        port: port,
        path: path,
        queryParameters: query,
      );
}

/// A file to send. Backed by a path (macOS, tests) or by any readable source
/// such as a `content://` document on Android (via XFile).
class LocalFile {
  LocalFile(String path, {String? displayName})
      : this.source(
          name: displayName ?? p.basename(path),
          path: path,
          length: () => File(path).length(),
          openRead: () => File(path).openRead(),
        );

  LocalFile.source({
    required this.name,
    required Future<int> Function() length,
    required Stream<List<int>> Function() openRead,
    this.path,
  // ignore: prefer_initializing_formals
  })  : _length = length,
        // ignore: prefer_initializing_formals
        _openRead = openRead;

  final String name;
  final String? path;
  final Future<int> Function() _length;
  final Stream<List<int>> Function() _openRead;

  Future<int> length() => _length();
  Stream<List<int>> openRead() => _openRead();
}

enum OutgoingPhase { preparing, connecting, waitingForConsent, sending, verifying, completed, refused, cancelled, failed }

class PortalClientException implements Exception {
  PortalClientException(this.code, [this.message]);
  final String code;
  final String? message;
  @override
  String toString() => 'PortalClientException($code${message == null ? '' : ': $message'})';
}

/// Snapshot of an outgoing transfer.
class OutgoingProgress {
  OutgoingProgress({
    required this.phase,
    required this.bytesSent,
    required this.totalBytes,
    required this.currentFile,
    required this.startedAt,
    this.error,
    this.errorDetail,
  });

  final OutgoingPhase phase;
  final int bytesSent;
  final int totalBytes;
  final int currentFile;
  final DateTime? startedAt;
  final String? error;

  /// Technical detail from the peer (e.g. "clock skew"), for diagnostics.
  final String? errorDetail;

  double get fraction => totalBytes == 0 ? (phase == OutgoingPhase.completed ? 1 : 0) : bytesSent / totalBytes;

  /// Bytes per second since the upload started.
  double? get rate {
    final s = startedAt;
    if (s == null) return null;
    final ms = DateTime.now().difference(s).inMilliseconds;
    return ms <= 0 ? null : bytesSent * 1000 / ms;
  }

  Duration? get eta {
    final r = rate;
    if (r == null || r <= 0) return null;
    return Duration(seconds: ((totalBytes - bytesSent) / r).ceil());
  }
}

/// Sending side of the Portal protocol.
class PortalClient {
  PortalClient({
    required this.identity,
    required this.trustStore,
    required this.deviceName,
    required this.platform,
  });

  final DeviceIdentity identity;
  final TrustStore trustStore;
  final String Function() deviceName;
  final String platform;

  HttpClient _httpFor(PeerEndpoint ep) {
    final c = HttpClient(context: SecurityContext(withTrustedRoots: false))
      ..connectionTimeout = const Duration(seconds: 5)
      ..idleTimeout = const Duration(seconds: 30)
      ..autoUncompress = false
      // Local transfers never go through an HTTP proxy.
      ..findProxy = ((_) => 'DIRECT')
      // Accept only the exact certificate announced by the peer.
      ..badCertificateCallback =
          (cert, host, port) => fingerprintOfDer(cert.der) == ep.certificateFingerprint;
    return c;
  }

  /// Fetches and verifies the peer's signed identity.
  Future<IdentityDocument> fetchIdentity(PeerEndpoint ep, {HttpClient? client}) async {
    final http = client ?? _httpFor(ep);
    try {
      final req = await http.getUrl(ep.uri('/v1/identity'));
      final res = await req.close();
      _checkCert(res, ep);
      final body = await _readJson(res);
      if (res.statusCode != 200) throw PortalClientException('identity_unavailable');
      final doc = IdentityDocument.fromJson(body);
      if (!await doc.verifySignature()) throw PortalClientException('bad_identity_signature');
      if (doc.certificateFingerprint != ep.certificateFingerprint) {
        throw PortalClientException('certificate_mismatch');
      }
      if (doc.deviceId != ep.deviceId) throw PortalClientException('device_mismatch');
      final verdict = trustStore.check(doc.deviceId, base64Encode(doc.publicKey));
      if (verdict == TrustVerdict.keyChanged) {
        throw PortalClientException(PortalErrorCode.keyChanged,
            "La clé d'identité de cet appareil a changé.");
      }
      await trustStore.noteSeen(doc.deviceId, base64Encode(doc.publicKey));
      return doc;
    } finally {
      if (client == null) http.close(force: true);
    }
  }

  OutgoingTransfer send(PeerEndpoint ep, List<LocalFile> files) =>
      OutgoingTransfer._(this, ep, files)..start();
}

class OutgoingTransfer {
  OutgoingTransfer._(this._client, this.endpoint, this.files)
      : id = _newId();

  final PortalClient _client;
  final PeerEndpoint endpoint;
  final List<LocalFile> files;
  final String id;

  final _progress = StreamController<OutgoingProgress>.broadcast();
  final Completer<OutgoingProgress> _done = Completer();
  late final HttpClient _http = _client._httpFor(endpoint);

  OutgoingPhase _phase = OutgoingPhase.preparing;
  int _total = 0;
  int _sent = 0;
  int _current = 0;
  DateTime? _startedAt;
  bool _cancelled = false;
  bool _offerSent = false;
  HttpClientRequest? _activeRequest;
  String? _token;
  IdentityDocument? peerIdentity;

  Stream<OutgoingProgress> get progress => _progress.stream;
  Future<OutgoingProgress> get done => _done.future;
  OutgoingProgress get snapshot => _snap();

  static String _newId() {
    final r = Random.secure();
    return base64Url.encode(List.generate(18, (_) => r.nextInt(256))).replaceAll('=', '');
  }

  Future<void> cancel() async {
    if (_done.isCompleted) return;
    _cancelled = true;
    _activeRequest?.abort();
    if (_offerSent) {
      try {
        await _authed('DELETE', '/v1/transfers/$id');
      } catch (_) {}
    }
    _end(OutgoingPhase.cancelled);
  }

  void start() => _run().catchError((Object e) {
        if (_done.isCompleted) return;
        if (_cancelled) return _end(OutgoingPhase.cancelled);
        _errorDetail = e is PortalClientException ? e.message : e.toString();
        final code = e is PortalClientException
            ? e.code
            : (e is SocketException || e is HandshakeException || e is HttpException || e is TimeoutException)
                ? 'unreachable'
                : 'error';
        _end(code == PortalErrorCode.cancelled ? OutgoingPhase.cancelled : OutgoingPhase.failed, code);
      });

  Future<void> _run() async {
    // 1. Hash every file (streamed).
    final entries = <OfferFile>[];
    for (final f in files) {
      final size = await f.length();
      _total += size;
      _emit();
      final sha = await sha256OfStream(f.openRead());
      if (_cancelled) return;
      entries.add(OfferFile(name: f.name, size: size, sha256: sha));
    }

    // 2. Verify the peer.
    _set(OutgoingPhase.connecting);
    peerIdentity = await _client.fetchIdentity(endpoint, client: _http);
    if (_cancelled) return;

    // 3. Offer.
    final offer = Offer(
      id: id,
      version: kProtocolVersion,
      senderId: _client.identity.deviceId,
      senderName: _client.deviceName(),
      senderPlatform: _client.platform,
      files: entries,
    );
    var res = await _authed('POST', '/v1/offers', body: utf8.encode(jsonEncode(offer.toJson())));
    _offerSent = true;
    _throwIfError(res);
    var status = res.json['status'];
    _token = res.json['token'] as String?;

    // 4. Wait for the decision (long poll).
    _set(OutgoingPhase.waitingForConsent);
    while (status == 'pending' && !_cancelled) {
      res = await _authed('GET', '/v1/offers/$id', query: {'wait': '25'});
      _throwIfError(res);
      status = res.json['status'];
      _token = res.json['token'] as String?;
    }
    if (_cancelled) return;
    if (status == 'refused' || status == 'expired') return _end(OutgoingPhase.refused, status as String);
    if (status == 'cancelled') return _end(OutgoingPhase.cancelled, 'cancelled_by_receiver');
    if (status != 'accepted' || _token == null) throw PortalClientException('protocol_error');

    // 5. Stream each file.
    _startedAt = DateTime.now();
    _set(OutgoingPhase.sending);
    for (var i = 0; i < files.length; i++) {
      if (_cancelled) return;
      _current = i;
      await _upload(i, files[i], entries[i].size);
    }

    // 6. Confirm.
    _set(OutgoingPhase.verifying);
    res = await _authed('GET', '/v1/transfers/$id');
    _throwIfError(res);
    if (res.json['state'] != 'completed') {
      throw PortalClientException('not_confirmed', res.json['state']?.toString());
    }
    _end(OutgoingPhase.completed);
  }

  Future<void> _upload(int index, LocalFile file, int size) async {
    final path = '/v1/transfers/$id/$index';
    final headers = await buildAuthHeaders(
      identity: _client.identity,
      method: 'PUT',
      path: path,
      serverCertFingerprint: endpoint.certificateFingerprint,
      now: DateTime.now().add(_clockOffset),
    );
    final req = await _http.openUrl('PUT', endpoint.uri(path));
    _activeRequest = req;
    headers.forEach(req.headers.set);
    req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $_token');
    req.headers.contentType = ContentType.binary;
    req.contentLength = size;
    req.bufferOutput = false;
    final base = _sent;
    var lastEmit = DateTime.now();
    var fileSent = 0;
    final source = file.openRead().map((chunk) {
      if (_cancelled) throw PortalClientException(PortalErrorCode.cancelled);
      fileSent += chunk.length;
      _sent = base + fileSent;
      final now = DateTime.now();
      if (now.difference(lastEmit).inMilliseconds > 150) {
        lastEmit = now;
        _emit();
      }
      return chunk;
    });
    await req.addStream(source);
    final res = await req.close();
    _activeRequest = null;
    _checkCert(res, endpoint);
    final r = _Res(res.statusCode, await _readJson(res));
    _throwIfError(r);
    if (fileSent != size) throw PortalClientException('file_changed', file.name);
    _sent = base + size;
    _emit();
  }

  Future<_Res> _authed(String method, String path,
      {List<int>? body, Map<String, String>? query, bool retried = false}) async {
    final res = await _authedOnce(method, path, body: body, query: query);
    // The peer's clock differs too much: adopt its time and retry once.
    final serverTime = res.json['serverTime'];
    if (!retried && res.status == 401 && res.json['message'] == 'clock skew' && serverTime is int) {
      _clockOffset = DateTime.fromMillisecondsSinceEpoch(serverTime).difference(DateTime.now());
      return _authed(method, path, body: body, query: query, retried: true);
    }
    return res;
  }

  Future<_Res> _authedOnce(String method, String path, {List<int>? body, Map<String, String>? query}) async {
    final headers = await buildAuthHeaders(
      identity: _client.identity,
      method: method,
      path: path,
      serverCertFingerprint: endpoint.certificateFingerprint,
      bodyHash: body == null ? '-' : sha256Hex(body),
      now: DateTime.now().add(_clockOffset),
    );
    final req = await _http.openUrl(method, endpoint.uri(path, query));
    headers.forEach(req.headers.set);
    if (body != null) {
      req.headers.contentType = ContentType.json;
      req.contentLength = body.length;
      req.add(body);
    }
    final res = await req.close().timeout(const Duration(seconds: 45));
    _checkCert(res, endpoint);
    return _Res(res.statusCode, await _readJson(res));
  }

  void _throwIfError(_Res r) {
    if (r.status >= 200 && r.status < 300) return;
    final code = r.json['error'] as String? ?? 'http_${r.status}';
    throw PortalClientException(code, r.json['message'] as String?);
  }

  void _set(OutgoingPhase p) {
    _phase = p;
    _emit();
  }

  String? _errorDetail;
  Duration _clockOffset = Duration.zero;

  OutgoingProgress _snap([String? error]) => OutgoingProgress(
        errorDetail: error == null ? null : _errorDetail,
        phase: _phase,
        bytesSent: _sent,
        totalBytes: _total,
        currentFile: _current,
        startedAt: _startedAt,
        error: error,
      );

  void _emit() {
    if (!_progress.isClosed) _progress.add(_snap());
  }

  void _end(OutgoingPhase phase, [String? error]) {
    if (_done.isCompleted) return;
    _phase = phase;
    final s = _snap(error);
    if (!_progress.isClosed) {
      _progress.add(s);
      _progress.close();
    }
    _http.close(force: true);
    _done.complete(s);
  }
}

class _Res {
  _Res(this.status, this.json);
  final int status;
  final Map<String, dynamic> json;
}

void _checkCert(HttpClientResponse res, PeerEndpoint ep) {
  final cert = res.certificate;
  if (cert == null || fingerprintOfDer(cert.der) != ep.certificateFingerprint) {
    throw PortalClientException('certificate_mismatch');
  }
}

Future<Map<String, dynamic>> _readJson(HttpClientResponse res) async {
  final text = await res.transform(utf8.decoder).join();
  if (text.isEmpty) return {};
  try {
    final j = jsonDecode(text);
    return j is Map<String, dynamic> ? j : {};
  } on FormatException {
    return {};
  }
}
