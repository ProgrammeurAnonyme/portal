// Large-file streaming check. Skipped unless PORTAL_LARGE_MB is set, e.g.:
//   PORTAL_LARGE_MB=5120 flutter test test/core/large_transfer_test.dart
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:portal/core/identity/identity.dart';
import 'package:portal/core/protocol/models.dart';
import 'package:portal/core/transfer/client.dart';
import 'package:portal/core/transfer/hashing.dart';
import 'package:portal/core/transfer/server.dart';
import 'package:portal/core/trust/trust_store.dart';

void main() {
  final mb = int.tryParse(Platform.environment['PORTAL_LARGE_MB'] ?? '');
  test('streams a large file without loading it in memory', () async {
    final tmp = await Directory.systemTemp.createTemp('portal_large');
    final src = File(p.join(tmp.path, 'big.bin'));
    final raf = src.openSync(mode: FileMode.write);
    final block = Uint8List(1 << 20);
    for (var i = 0; i < mb!; i++) {
      block[0] = i & 0xff;
      block[block.length - 1] = (i >> 8) & 0xff;
      raf.writeFromSync(block);
    }
    raf.closeSync();

    final a = await DeviceIdentity.generate(), b = await DeviceIdentity.generate();
    final server = PortalServer(
      identity: b, trustStore: TrustStore(), deviceName: () => 'B', platform: 'test',
      receiveDirectory: () => p.join(tmp.path, 'inbox'),
      consentHandler: (_) async => ConsentDecision.acceptOnce,
    );
    final port = await server.start(address: InternetAddress.loopbackIPv4);
    final client = PortalClient(identity: a, trustStore: TrustStore(), deviceName: () => 'A', platform: 'test');
    final rssBefore = ProcessInfo.currentRss;
    var peakRss = rssBefore;
    final sw = Stopwatch()..start();
    final t = client.send(
        PeerEndpoint(host: '127.0.0.1', port: port, deviceId: b.deviceId, certificateFingerprint: b.certificateFingerprint),
        [LocalFile(src.path)]);
    t.progress.listen((_) {
      final r = ProcessInfo.currentRss;
      if (r > peakRss) peakRss = r;
    });
    final r = await t.done;
    sw.stop();
    expect(r.phase, OutgoingPhase.completed, reason: r.error);
    final dst = File(p.join(tmp.path, 'inbox', 'big.bin'));
    expect(await sha256OfFile(dst), await sha256OfFile(src));
    // ignore: avoid_print
    print('size=${mb}MB total=${sw.elapsed.inSeconds}s (hash+transfer, sender and receiver in one process) '
        'rss_before=${rssBefore >> 20}MB peak=${peakRss >> 20}MB delta=${(peakRss - rssBefore) >> 20}MB');
    expect(peakRss - rssBefore, lessThan(250 << 20));
    await server.stop();
    await tmp.delete(recursive: true);
  }, skip: mb == null ? 'set PORTAL_LARGE_MB to run' : false, timeout: const Timeout(Duration(hours: 1)));
}
