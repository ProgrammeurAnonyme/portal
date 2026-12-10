import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:portal/core/discovery/discovery.dart';
import 'package:portal/core/storage/history.dart';
import 'package:portal/core/transfer/client.dart';
import 'package:portal/core/transfer/file_names.dart';
import 'package:portal/core/transfer/server.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  test('sanitizeFileName', () {
    expect(sanitizeFileName('../../etc/passwd'), 'passwd');
    expect(sanitizeFileName('/abs/path/a.txt'), 'a.txt');
    expect(sanitizeFileName(r'C:\Users\x\b.doc'), 'b.doc');
    expect(sanitizeFileName('..'), 'fichier');
    expect(sanitizeFileName('.hidden'), 'hidden');
    expect(sanitizeFileName('a\u0000b<c>.txt'), 'a_b_c_.txt');
    expect(sanitizeFileName('été 日本.pdf'), 'été 日本.pdf');
    final long = '${'x' * 300}.jpeg';
    expect(sanitizeFileName(long).length, 200);
    expect(sanitizeFileName(long).endsWith('.jpeg'), isTrue);
  });

  test('uniqueDestination', () {
    final d = Directory.systemTemp.createTempSync();
    File(p.join(d.path, 'a.txt')).writeAsStringSync('1');
    File(p.join(d.path, 'a (1).txt')).writeAsStringSync('1');
    expect(p.basename(uniqueDestination(d.path, 'a.txt')), 'a (2).txt');
    expect(p.basename(uniqueDestination(d.path, 'b.txt')), 'b.txt');
    d.deleteSync(recursive: true);
  });

  test('isLocalAddress', () {
    for (final a in ['127.0.0.1', '10.1.2.3', '172.20.0.1', '192.168.1.5', '169.254.3.3', '::1', 'fe80::1', 'fd00::5', '::ffff:192.168.0.2']) {
      expect(isLocalAddress(InternetAddress(a)), isTrue, reason: a);
    }
    for (final a in ['8.8.8.8', '172.32.0.1', '2001:db8::1', '::ffff:8.8.8.8']) {
      expect(isLocalAddress(InternetAddress(a)), isFalse, reason: a);
    }
  });

  test('sameSubnet', () {
    expect(sameSubnet(InternetAddress('2a01:e0a:1:2::10'), InternetAddress('2a01:e0a:1:2:abcd::1')), isTrue);
    expect(sameSubnet(InternetAddress('2a01:e0a:1:2::10'), InternetAddress('2a01:e0a:1:3::1')), isFalse);
    expect(sameSubnet(InternetAddress('100.64.3.4'), InternetAddress('::ffff:100.64.3.9')), isTrue);
    expect(sameSubnet(InternetAddress('100.64.3.4'), InternetAddress('100.64.4.4')), isFalse);
  });

  test('TXT announcement roundtrip and validation', () {
    final a = ServiceAnnouncement(
        deviceId: 'a' * 32, name: 'Mac de Léa', platform: 'macos', version: '1',
        certificateFingerprint: 'b' * 64, port: 4242);
    final back = ServiceAnnouncement.fromTxt(a.toTxt(), 4242)!;
    expect(back.name, 'Mac de Léa');
    expect(back.certificateFingerprint, 'b' * 64);
    expect(ServiceAnnouncement.fromTxt({'id': Uint8List.fromList([1])}, 1), isNull);
  });

  test('device table expires stale devices and ignores itself', () {
    final t = DeviceTable(ownDeviceId: 'me', expiry: const Duration(seconds: 10));
    final now = DateTime.now();
    DiscoveredDevice d(String id, DateTime seen) => DiscoveredDevice(
        deviceId: id, name: id, platform: 'android', version: '1', lastSeen: seen,
        endpoint: PeerEndpoint(host: '10.0.0.2', port: 1, deviceId: id, certificateFingerprint: 'f'));
    t.upsert(d('me', now));
    t.upsert(d('old', now.subtract(const Duration(seconds: 30))));
    t.upsert(d('fresh', now));
    expect(t.list.map((e) => e.deviceId), ['fresh', 'old']);
    t.expire(now);
    expect(t.list.map((e) => e.deviceId), ['fresh']);
  });

  test('history: add, search, clear', () async {
    sqfliteFfiInit();
    final repo = await HistoryRepository.open(inMemoryDatabasePath, factory: databaseFactoryFfi);
    await repo.add(HistoryEntry(transferId: 't', date: DateTime.now(), direction: Direction.received,
        deviceName: 'Pixel', deviceId: 'x', fileName: 'vacances.jpg', size: 10, state: 'completed'));
    await repo.add(HistoryEntry(transferId: 't', date: DateTime.now(), direction: Direction.sent,
        deviceName: 'Pixel', deviceId: 'x', fileName: 'rapport.pdf', size: 10, state: 'completed'));
    expect((await repo.list()).length, 2);
    expect((await repo.list(search: 'vac')).single.fileName, 'vacances.jpg');
    await repo.clear();
    expect(await repo.list(), isEmpty);
  });
}
