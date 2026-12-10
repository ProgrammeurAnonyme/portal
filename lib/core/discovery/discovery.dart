import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../transfer/client.dart';

const String kServiceType = '_portal._tcp';

/// A Portal device seen on the local network.
class DiscoveredDevice {
  DiscoveredDevice({
    required this.deviceId,
    required this.name,
    required this.platform,
    required this.version,
    required this.endpoint,
    required this.lastSeen,
  });

  final String deviceId;
  final String name;
  final String platform; // "macos" | "android" | ...
  final String version;
  final PeerEndpoint endpoint;
  DateTime lastSeen;
}

/// TXT record content. Public data only: no private key, no token.
class ServiceAnnouncement {
  ServiceAnnouncement({
    required this.deviceId,
    required this.name,
    required this.platform,
    required this.version,
    required this.certificateFingerprint,
    required this.port,
  });

  final String deviceId;
  final String name;
  final String platform;
  final String version;
  final String certificateFingerprint;
  final int port;

  Map<String, Uint8List> toTxt() => {
        'id': _b(deviceId),
        'n': _b(name.length > 60 ? name.substring(0, 60) : name),
        'p': _b(platform),
        'v': _b(version),
        'fp': _b(certificateFingerprint),
      };

  static ServiceAnnouncement? fromTxt(Map<String, Uint8List?>? txt, int port) {
    if (txt == null) return null;
    String? s(String k) {
      final v = txt[k];
      if (v == null) return null;
      try {
        return utf8.decode(v);
      } on FormatException {
        return null;
      }
    }

    final id = s('id'), fp = s('fp');
    if (id == null || fp == null || !RegExp(r'^[0-9a-f]{64}$').hasMatch(fp)) return null;
    if (!RegExp(r'^[0-9a-f]{32}$').hasMatch(id)) return null;
    return ServiceAnnouncement(
      deviceId: id,
      name: s('n') ?? 'Appareil Portal',
      platform: s('p') ?? 'unknown',
      version: s('v') ?? '?',
      certificateFingerprint: fp,
      port: port,
    );
  }

  static Uint8List _b(String v) => Uint8List.fromList(utf8.encode(v));
}

/// Platform-independent discovery contract (Bonjour on macOS, NSD on Android).
abstract class DiscoveryService {
  /// Current list of devices, updated on every change.
  Stream<List<DiscoveredDevice>> get devices;
  List<DiscoveredDevice> get current;

  Future<void> advertise(ServiceAnnouncement announcement);
  Future<void> stopAdvertising();
  Future<void> startBrowsing();
  Future<void> stopBrowsing();
  Future<void> dispose();
}

/// Keeps the device table, de-duplicates and expires stale entries.
class DeviceTable {
  DeviceTable({this.ownDeviceId, this.expiry = const Duration(seconds: 90)});

  String? ownDeviceId;
  final Duration expiry;
  final Map<String, DiscoveredDevice> _byId = {};
  final _controller = StreamController<List<DiscoveredDevice>>.broadcast();

  Stream<List<DiscoveredDevice>> get stream => _controller.stream;

  List<DiscoveredDevice> get list => _byId.values.toList()
    ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  void upsert(DiscoveredDevice d) {
    if (d.deviceId == ownDeviceId) return;
    _byId[d.deviceId] = d;
    _publish();
  }

  void remove(String deviceId) {
    if (_byId.remove(deviceId) != null) _publish();
  }

  void removeWhere(bool Function(DiscoveredDevice) test) {
    final before = _byId.length;
    _byId.removeWhere((_, d) => test(d));
    if (_byId.length != before) _publish();
  }

  void expire([DateTime? now]) {
    final t = now ?? DateTime.now();
    removeWhere((d) => t.difference(d.lastSeen) > expiry);
  }

  void clear() {
    _byId.clear();
    _publish();
  }

  void _publish() {
    if (!_controller.isClosed) _controller.add(list);
  }

  Future<void> close() => _controller.close();
}
