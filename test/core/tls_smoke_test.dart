import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:portal/core/identity/identity.dart';

void main() {
  test('self-signed EC cert works with Dart TLS and fingerprint pinning', () async {
    final id = await DeviceIdentity.generate();
    final ctx = SecurityContext()
      ..useCertificateChainBytes(utf8.encode(id.tlsCertificatePem))
      ..usePrivateKeyBytes(utf8.encode(id.tlsPrivateKeyPem))
      ..minimumTlsProtocolVersion = TlsProtocolVersion.tls1_2;
    final server = await HttpServer.bindSecure(InternetAddress.loopbackIPv4, 0, ctx);
    server.listen((r) { r.response.write('ok'); r.response.close(); });
    final client = HttpClient(context: SecurityContext(withTrustedRoots: false))
      ..badCertificateCallback = (c, h, p) => fingerprintOfDer(c.der) == id.certificateFingerprint;
    final req = await client.getUrl(Uri.parse('https://127.0.0.1:${server.port}/'));
    final res = await req.close();
    expect(await res.transform(utf8.decoder).join(), 'ok');
    expect(fingerprintOfDer(res.certificate!.der), id.certificateFingerprint);
    final s = await DeviceIdentity.verify([1, 2], await id.sign([1, 2]), id.publicKey);
    expect(s, isTrue);
    client.close(force: true);
    await server.close(force: true);
  });
}
