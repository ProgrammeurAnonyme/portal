import 'dart:async';
import 'dart:io';

import 'package:nsd/nsd.dart' as nsd;

import '../core/discovery/discovery.dart';
import '../core/transfer/client.dart';

/// mDNS/DNS-SD via the `nsd` plugin: Bonjour (NetService) on macOS and
/// NsdManager on Android.
class NsdDiscoveryService implements DiscoveryService {
  NsdDiscoveryService({String? ownDeviceId}) : _table = DeviceTable(ownDeviceId: ownDeviceId);

  final DeviceTable _table;
  nsd.Registration? _registration;
  nsd.Discovery? _discovery;
  Timer? _expiryTimer;
  final Map<String, String> _serviceNameToId = {};

  @override
  Stream<List<DiscoveredDevice>> get devices => _table.stream;

  @override
  List<DiscoveredDevice> get current => _table.list;

  @override
  Future<void> advertise(ServiceAnnouncement a) async {
    await stopAdvertising();
    _table.ownDeviceId = a.deviceId;
    _registration = await nsd.register(nsd.Service(
      // Unique instance name; the display name travels in the TXT record.
      name: 'Portal-${a.deviceId.substring(0, 12)}',
      type: kServiceType,
      port: a.port,
      txt: a.toTxt(),
    ));
  }

  @override
  Future<void> stopAdvertising() async {
    final r = _registration;
    _registration = null;
    if (r != null) await nsd.unregister(r);
  }

  @override
  Future<void> startBrowsing() async {
    if (_discovery != null) return;
    final d = await nsd.startDiscovery(kServiceType, ipLookupType: nsd.IpLookupType.any);
    _discovery = d;
    d.addServiceListener(_onService);
    _expiryTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      // Refresh entries still present in the plugin's list, expire others.
      final now = DateTime.now();
      final live = d.services.map((s) => _serviceNameToId[s.name]).whereType<String>().toSet();
      for (final dev in _table.list) {
        if (live.contains(dev.deviceId)) dev.lastSeen = now;
      }
      _table.expire(now);
    });
  }

  void _onService(nsd.Service s, nsd.ServiceStatus status) {
    if (status == nsd.ServiceStatus.lost) {
      final id = _serviceNameToId.remove(s.name);
      if (id != null) _table.remove(id);
      return;
    }
    final port = s.port;
    if (port == null) return;
    final ann = ServiceAnnouncement.fromTxt(s.txt, port);
    if (ann == null) return;
    final host = _pickAddress(s.addresses) ?? s.host;
    if (host == null) return;
    if (s.name != null) _serviceNameToId[s.name!] = ann.deviceId;
    _table.upsert(DiscoveredDevice(
      deviceId: ann.deviceId,
      name: ann.name,
      platform: ann.platform,
      version: ann.version,
      endpoint: PeerEndpoint(
        host: host,
        port: port,
        deviceId: ann.deviceId,
        certificateFingerprint: ann.certificateFingerprint,
      ),
      lastSeen: DateTime.now(),
    ));
  }

  /// Prefer IPv4, then IPv6 (link-local needs a scope, avoid when possible).
  static String? _pickAddress(List<InternetAddress>? addrs) {
    if (addrs == null || addrs.isEmpty) return null;
    final v4 = addrs.where((a) => a.type == InternetAddressType.IPv4);
    if (v4.isNotEmpty) return v4.first.address;
    final global = addrs.where((a) => !a.isLinkLocal);
    return (global.isNotEmpty ? global.first : addrs.first).address;
  }

  @override
  Future<void> stopBrowsing() async {
    _expiryTimer?.cancel();
    final d = _discovery;
    _discovery = null;
    if (d != null) await nsd.stopDiscovery(d);
    _table.clear();
  }

  @override
  Future<void> dispose() async {
    await stopBrowsing();
    await stopAdvertising();
    await _table.close();
  }
}
