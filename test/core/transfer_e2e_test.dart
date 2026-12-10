import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:portal/core/identity/identity.dart';
import 'package:portal/core/protocol/auth.dart';
import 'package:portal/core/protocol/models.dart';
import 'package:portal/core/transfer/client.dart';
import 'package:portal/core/transfer/hashing.dart';
import 'package:portal/core/transfer/server.dart';
import 'package:portal/core/trust/trust_store.dart';

class Device {
  Device(this.name, this.identity, this.dir);
  final String name;
  final DeviceIdentity identity;
  final Directory dir;
  final trust = TrustStore();
  late final client = PortalClient(
      identity: identity, trustStore: trust, deviceName: () => name, platform: 'test');
  PortalServer? server;
  ConsentDecision Function(dynamic)? decide;
  int consentCalls = 0;
  bool autoReceive = true;

  String get inbox => p.join(dir.path, 'inbox');

  Future<PeerEndpoint> serve({ServerLimits limits = const ServerLimits()}) async {
    server = PortalServer(
      identity: identity,
      trustStore: trust,
      deviceName: () => name,
      platform: 'test',
      receiveDirectory: () => inbox,
      autoReceiveEnabled: () => autoReceive,
      limits: limits,
      consentHandler: (s) async {
        consentCalls++;
        return (decide ?? (_) => ConsentDecision.acceptOnce)(s);
      },
    );
    final port = await server!.start(address: InternetAddress.loopbackIPv4);
    return PeerEndpoint(
        host: '127.0.0.1',
        port: port,
        deviceId: identity.deviceId,
        certificateFingerprint: identity.certificateFingerprint);
  }
}

late DeviceIdentity idA, idB;

void main() {
  late Directory tmp;
  late Device a, b;
  late PeerEndpoint epB;

  setUpAll(() async {
    idA = await DeviceIdentity.generate();
    idB = await DeviceIdentity.generate();
  });

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('portal_test');
    a = Device('Mac de test', idA, Directory(p.join(tmp.path, 'a'))..createSync());
    b = Device('Pixel', idB, Directory(p.join(tmp.path, 'b'))..createSync());
    epB = await b.serve();
  });

  tearDown(() async {
    await b.server?.stop();
    await tmp.delete(recursive: true);
  });

  File makeFile(String name, int size, {int seed = 1}) {
    final f = File(p.join(a.dir.path, name));
    final rnd = Random(seed);
    final raf = f.openSync(mode: FileMode.write);
    const chunk = 1 << 20;
    var left = size;
    while (left > 0) {
      final n = min(chunk, left);
      raf.writeFromSync(List.generate(n, (_) => rnd.nextInt(256)));
      left -= n;
    }
    raf.closeSync();
    return f;
  }

  test('transfers several files (empty, unicode, 8 MB) with SHA-256 verification', () async {
    final files = [
      makeFile('photo été 🌅.jpg', 300000),
      makeFile('vide.txt', 0),
      makeFile('archive.zip', 8 * 1024 * 1024, seed: 7),
    ];
    final t = a.client.send(epB, files.map((f) => LocalFile(f.path)).toList());
    final r = await t.done;
    expect(r.phase, OutgoingPhase.completed, reason: r.error);
    expect(b.consentCalls, 1);
    for (final f in files) {
      final recv = File(p.join(b.inbox, p.basename(f.path)));
      expect(recv.existsSync(), isTrue, reason: recv.path);
      expect(await sha256OfFile(recv), await sha256OfFile(f));
    }
    expect(Directory(b.inbox).listSync().where((e) => e.path.endsWith('.part')), isEmpty);
  });

  test('duplicate names never overwrite existing files', () async {
    final f = makeFile('rapport.pdf', 1000);
    Directory(b.inbox).createSync(recursive: true);
    File(p.join(b.inbox, 'rapport.pdf')).writeAsStringSync('original');
    final r = await a.client.send(epB, [LocalFile(f.path), LocalFile(f.path)]).done;
    expect(r.phase, OutgoingPhase.completed, reason: r.error);
    expect(File(p.join(b.inbox, 'rapport.pdf')).readAsStringSync(), 'original');
    expect(File(p.join(b.inbox, 'rapport (1).pdf')).lengthSync(), 1000);
    expect(File(p.join(b.inbox, 'rapport (2).pdf')).lengthSync(), 1000);
  });

  test('refusal: no content is written', () async {
    b.decide = (_) => ConsentDecision.refuse;
    final f = makeFile('secret.bin', 5000);
    final r = await a.client.send(epB, [LocalFile(f.path)]).done;
    expect(r.phase, OutgoingPhase.refused);
    expect(Directory(b.inbox).existsSync() ? Directory(b.inbox).listSync() : [], isEmpty);
  });

  test('"always allow" pins the key and later offers are auto-accepted', () async {
    b.decide = (_) => ConsentDecision.alwaysAllow;
    final f = makeFile('a.txt', 10);
    expect((await a.client.send(epB, [LocalFile(f.path)]).done).phase, OutgoingPhase.completed);
    expect(b.trust[idA.deviceId], isNotNull);
    expect((await a.client.send(epB, [LocalFile(f.path)]).done).phase, OutgoingPhase.completed);
    expect(b.consentCalls, 1, reason: 'second transfer must not ask again');

    // Auto-receive disabled globally -> consent asked again.
    b.autoReceive = false;
    b.decide = (_) => ConsentDecision.acceptOnce;
    expect((await a.client.send(epB, [LocalFile(f.path)]).done).phase, OutgoingPhase.completed);
    expect(b.consentCalls, 2);

    // Revocation -> consent required again.
    b.autoReceive = true;
    await b.trust.revoke(idA.deviceId);
    expect((await a.client.send(epB, [LocalFile(f.path)]).done).phase, OutgoingPhase.completed);
    expect(b.consentCalls, 3);
  });

  test('a changed identity key for a known device is refused', () async {
    b.decide = (_) => ConsentDecision.alwaysAllow;
    final f = makeFile('a.txt', 10);
    await a.client.send(epB, [LocalFile(f.path)]).done;
    // Same deviceId, new key (simulated re-key / impostor).
    final other = await DeviceIdentity.generate();
    final impostor = DeviceIdentity.fromSecretJson({
      ...other.toSecretJson(),
      'deviceId': idA.deviceId,
    });
    final c = PortalClient(
        identity: impostor, trustStore: TrustStore(), deviceName: () => 'Mac de test', platform: 'test');
    final r = await c.send(epB, [LocalFile(f.path)]).done;
    expect(r.phase, OutgoingPhase.failed);
    expect(r.error, PortalErrorCode.keyChanged);
  });

  test('client refuses a receiver whose certificate differs from the announced one', () async {
    final f = makeFile('a.txt', 10);
    final wrong = PeerEndpoint(
        host: epB.host, port: epB.port, deviceId: epB.deviceId,
        certificateFingerprint: idA.certificateFingerprint);
    final r = await a.client.send(wrong, [LocalFile(f.path)]).done;
    expect(r.phase, OutgoingPhase.failed);
    expect(b.consentCalls, 0);
  });

  test('sender cancellation cleans partial data on the receiver', () async {
    final gate = Completer<void>();
    b.decide = (_) => ConsentDecision.acceptOnce;
    final f = makeFile('gros.bin', 64 * 1024 * 1024, seed: 3);
    final t = a.client.send(epB, [LocalFile(f.path)]);
    t.progress.listen((s) {
      if (s.phase == OutgoingPhase.sending && s.bytesSent > 4 * 1024 * 1024 && !gate.isCompleted) {
        gate.complete();
      }
    });
    await gate.future.timeout(const Duration(seconds: 30));
    await t.cancel();
    expect((await t.done).phase, OutgoingPhase.cancelled);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(File(p.join(b.inbox, 'gros.bin')).existsSync(), isFalse);
    expect(Directory(b.inbox).listSync().where((e) => e.path.endsWith('.part')), isEmpty);
    expect(b.server!.sessions.single.state, TransferState.cancelled);
  });

  test('sender with a wrong clock recovers using the receiver time', () async {
    final f = makeFile('horloge.txt', 100);
    // Receiver clock 2 hours ahead of the sender.
    await b.server!.stop();
    b.server = null;
    epB = await b.serve();
    final skewed = PortalServer(
      identity: idB, trustStore: TrustStore(), deviceName: () => 'B', platform: 'test',
      receiveDirectory: () => b.inbox, consentHandler: (_) async => ConsentDecision.acceptOnce,
      clock: () => DateTime.now().add(const Duration(hours: 2)),
    );
    final port = await skewed.start(address: InternetAddress.loopbackIPv4);
    final r = await a.client.send(
        PeerEndpoint(host: '127.0.0.1', port: port, deviceId: idB.deviceId, certificateFingerprint: idB.certificateFingerprint),
        [LocalFile(f.path)]).done;
    await skewed.stop();
    expect(r.phase, OutgoingPhase.completed, reason: '${r.error} ${r.errorDetail}');
  });

  group('raw protocol attacks', () {
    late HttpClient http;
    setUp(() {
      http = HttpClient(context: SecurityContext(withTrustedRoots: false))
        ..badCertificateCallback = (c, h, port) => true;
    });
    tearDown(() => http.close(force: true));

    Future<(int, Map<String, dynamic>)> call(String method, String path,
        {List<int>? body, Map<String, String>? headers, bool sign = true, DeviceIdentity? as, int? contentLength}) async {
      final req = await http.openUrl(method, Uri.parse('https://127.0.0.1:${epB.port}$path'));
      if (sign) {
        final h = await buildAuthHeaders(
            identity: as ?? idA,
            method: method,
            path: Uri.parse(path).path,
            serverCertFingerprint: idB.certificateFingerprint,
            bodyHash: body == null || method == 'PUT' ? '-' : sha256Hex(body));
        h.forEach(req.headers.set);
      }
      headers?.forEach(req.headers.set);
      if (body != null) {
        req.contentLength = contentLength ?? body.length;
        req.add(body);
      }
      final res = await req.close();
      final text = await res.transform(utf8.decoder).join();
      return (res.statusCode, text.isEmpty ? <String, dynamic>{} : jsonDecode(text) as Map<String, dynamic>);
    }

    Map<String, dynamic> offerJson(String id, {String name = 'x.txt', int size = 3, String? sha}) => {
          'id': id,
          'version': '1',
          'sender': {'id': idA.deviceId, 'name': 'A', 'platform': 'test'},
          'files': [
            {'name': name, 'size': size, 'sha256': sha ?? sha256Hex(utf8.encode('abc'))}
          ],
        };

    test('unsigned offer is rejected (401)', () async {
      final (s, j) = await call('POST', '/v1/offers',
          body: utf8.encode(jsonEncode(offerJson('offer00001'))), sign: false);
      expect(s, 401);
      expect(j['error'], PortalErrorCode.unauthenticated);
    });

    test('signature bound to another certificate is rejected', () async {
      final body = utf8.encode(jsonEncode(offerJson('offer00002')));
      final req = await http.openUrl('POST', Uri.parse('https://127.0.0.1:${epB.port}/v1/offers'));
      (await buildAuthHeaders(identity: idA, method: 'POST', path: '/v1/offers',
              serverCertFingerprint: idA.certificateFingerprint, bodyHash: sha256Hex(body)))
          .forEach(req.headers.set);
      req.contentLength = body.length;
      req.add(body);
      expect((await req.close()).statusCode, 401);
    });

    test('invalid metadata (400) and oversize (413)', () async {
      var (s, _) = await call('POST', '/v1/offers', body: utf8.encode('{"id": 3}'));
      expect(s, 400);
      (s, _) = await call('POST', '/v1/offers',
          body: utf8.encode(jsonEncode(offerJson('offer00003', size: 1 << 50))));
      expect(s, 413);
    });

    test('PUT without token, with wrong token, from another identity, wrong size', () async {
      final (s0, j0) = await call('POST', '/v1/offers', body: utf8.encode(jsonEncode(offerJson('offer00004'))));
      expect(s0, 202, reason: '$j0');
      final (_, j) = await call('GET', '/v1/offers/offer00004?wait=5');
      final token = j['token'] as String;
      final data = utf8.encode('abc');
      var (s, _) = await call('PUT', '/v1/transfers/offer00004/0', body: data);
      expect(s, 403);
      (s, _) = await call('PUT', '/v1/transfers/offer00004/0',
          body: data, headers: {'authorization': 'Bearer nope'});
      expect(s, 403);
      final other = await DeviceIdentity.generate();
      (s, _) = await call('PUT', '/v1/transfers/offer00004/0',
          body: data, headers: {'authorization': 'Bearer $token'}, as: other);
      expect(s, 404);
      (s, _) = await call('PUT', '/v1/transfers/offer00004/0',
          body: utf8.encode('abcd'), headers: {'authorization': 'Bearer $token'});
      expect(s, 400);
      (s, _) = await call('PUT', '/v1/transfers/offer00004/0',
          body: data, headers: {'authorization': 'Bearer $token'});
      expect(s, 200);
      // Token unusable once the transfer is complete.
      (s, _) = await call('PUT', '/v1/transfers/offer00004/0',
          body: data, headers: {'authorization': 'Bearer $token'});
      expect(s, isNot(200));
    });

    test('hostile file name stays inside the inbox; bad hash is rejected', () async {
      final evil = offerJson('offer00005', name: '../../../etc/.bashrc');
      (evil['files'] as List).add({'name': '/tmp/x.sh', 'size': 3, 'sha256': '0' * 64});
      await call('POST', '/v1/offers', body: utf8.encode(jsonEncode(evil)));
      final (_, j) = await call('GET', '/v1/offers/offer00005?wait=5');
      final auth = {'authorization': 'Bearer ${j['token']}'};
      var (s, _) = await call('PUT', '/v1/transfers/offer00005/0', body: utf8.encode('abc'), headers: auth);
      expect(s, 200);
      expect(File(p.join(b.inbox, 'bashrc')).existsSync(), isTrue);
      (s, _) = await call('PUT', '/v1/transfers/offer00005/1', body: utf8.encode('abc'), headers: auth);
      expect(s, 400);
      expect(File(p.join(b.inbox, 'x.sh')).existsSync(), isFalse);
    });

    test('replayed request is rejected', () async {
      final req1 = await http.openUrl('GET', Uri.parse('https://127.0.0.1:${epB.port}/v1/offers/zzzzzzzz'));
      final h = await buildAuthHeaders(identity: idA, method: 'GET', path: '/v1/offers/zzzzzzzz',
          serverCertFingerprint: idB.certificateFingerprint);
      h.forEach(req1.headers.set);
      expect((await req1.close()).statusCode, 404);
      final req2 = await http.openUrl('GET', Uri.parse('https://127.0.0.1:${epB.port}/v1/offers/zzzzzzzz'));
      h.forEach(req2.headers.set);
      expect((await req2.close()).statusCode, 401);
    });
  });
}
