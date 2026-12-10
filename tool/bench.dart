// AOT benchmark of the transfer core (no Flutter needed):
//   dart compile exe tool/bench.dart -o /tmp/portal_bench && /tmp/portal_bench 1024
// Sender and receiver run in the same process over loopback TLS.
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:portal/core/identity/identity.dart';
import 'package:portal/core/protocol/models.dart';
import 'package:portal/core/transfer/client.dart';
import 'package:portal/core/transfer/hashing.dart';
import 'package:portal/core/transfer/server.dart';
import 'package:portal/core/trust/trust_store.dart';

Future<void> main(List<String> args) async {
  final mb = int.parse(args.isEmpty ? '1024' : args[0]);
  final tmp = await Directory.systemTemp.createTemp('portal_bench');
  final src = File(p.join(tmp.path, 'big.bin'));
  final raf = src.openSync(mode: FileMode.write);
  final block = Uint8List(1 << 20);
  for (var i = 0; i < mb; i++) {
    block[0] = i & 0xff;
    raf.writeFromSync(block);
  }
  raf.closeSync();
  final a = await DeviceIdentity.generate(), b = await DeviceIdentity.generate();
  final server = PortalServer(
    identity: b, trustStore: TrustStore(), deviceName: () => 'B', platform: 'bench',
    receiveDirectory: () => p.join(tmp.path, 'inbox'),
    consentHandler: (_) async => ConsentDecision.acceptOnce,
  );
  final port = await server.start(address: InternetAddress.loopbackIPv4);
  final client = PortalClient(identity: a, trustStore: TrustStore(), deviceName: () => 'A', platform: 'bench');
  final rss0 = ProcessInfo.currentRss;
  var peak = rss0;
  final sw = Stopwatch()..start();
  DateTime? sendStart;
  final t = client.send(
      PeerEndpoint(host: '127.0.0.1', port: port, deviceId: b.deviceId, certificateFingerprint: b.certificateFingerprint),
      [LocalFile(src.path)]);
  t.progress.listen((s) {
    if (s.phase == OutgoingPhase.sending) sendStart ??= DateTime.now();
    final r = ProcessInfo.currentRss;
    if (r > peak) peak = r;
  });
  final r = await t.done;
  sw.stop();
  final sendSecs = DateTime.now().difference(sendStart!).inMilliseconds / 1000;
  final ok = r.phase == OutgoingPhase.completed &&
      await sha256OfFile(File(p.join(tmp.path, 'inbox', 'big.bin'))) == await sha256OfFile(src);
  stdout.writeln('result=${r.phase.name} sha256_match=$ok size=${mb}MB '
      'total=${(sw.elapsedMilliseconds / 1000).toStringAsFixed(1)}s '
      'upload=${sendSecs.toStringAsFixed(1)}s (${(mb / sendSecs).toStringAsFixed(1)} MB/s) '
      'rss_delta_peak=${(peak - rss0) >> 20}MB');
  await server.stop();
  await tmp.delete(recursive: true);
  exit(ok ? 0 : 1);
}
