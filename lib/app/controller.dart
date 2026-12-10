import 'dart:async';
import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/discovery/discovery.dart';
import '../core/identity/identity.dart';
import '../core/identity/key_store.dart';
import '../core/protocol/models.dart';
import '../core/storage/history.dart';
import '../core/transfer/client.dart';
import '../core/transfer/inbound_session.dart';
import '../core/transfer/server.dart';
import '../core/trust/trust_store.dart';
import '../platform/nsd_discovery.dart';
import 'settings.dart';

/// A pending consent request shown to the user.
class ConsentRequest {
  ConsentRequest(this.session);
  final InboundSession session;
  final Completer<ConsentDecision> completer = Completer();
}

class OutgoingItem {
  OutgoingItem(this.device, this.transfer);
  final DiscoveredDevice device;
  final OutgoingTransfer transfer;
  OutgoingProgress? last;
}

/// Wires the core modules together for the UI. One instance per app.
class AppController extends ChangeNotifier {
  AppController._(this.settings);

  final AppSettings settings;
  late final DeviceIdentity identity;
  late final TrustStore trust;
  late final HistoryRepository history;
  late final PortalServer server;
  late final PortalClient client;
  late final DiscoveryService discovery;
  late final String platform;
  late String _defaultName;
  late String _defaultReceiveDir;

  List<DiscoveredDevice> devices = [];
  final List<ConsentRequest> consentQueue = [];
  final List<OutgoingItem> outgoing = [];
  final Map<String, InboundSession> inbound = {};
  String? networkError;
  final _queue = <(DiscoveredDevice, List<LocalFile>)>[];
  static const maxConcurrentSends = 2;

  String get deviceName => settings.deviceName ?? _defaultName;
  String get receiveDirectory => settings.receiveDirectory ?? _defaultReceiveDir;

  static Future<AppController> create() async {
    final c = AppController._(await AppSettings.load());
    await c._init();
    return c;
  }

  Future<void> _init() async {
    platform = Platform.isMacOS ? 'macos' : Platform.isAndroid ? 'android' : Platform.operatingSystem;
    final support = await getApplicationSupportDirectory();
    // Keys: file with 0600 permissions inside the app's private directory.
    // Android: app-private storage (not readable by other apps).
    // macOS: ~/Library/Application Support/<bundle> (see docs/SECURITY.md).
    identity = await FileKeyStore(File(p.join(support.path, 'identity.json'))).loadOrCreate();
    trust = TrustStore(file: File(p.join(support.path, 'trust.json')));
    await trust.load();
    history = await HistoryRepository.open(p.join(support.path, 'history.db'));
    _defaultName = await _systemName();
    _defaultReceiveDir = await _systemReceiveDir();

    server = PortalServer(
      identity: identity,
      trustStore: trust,
      deviceName: () => deviceName,
      platform: platform,
      receiveDirectory: () => receiveDirectory,
      autoReceiveEnabled: () => settings.autoReceive,
      consentHandler: _askUser,
    );
    server.updates.listen(_onInbound);
    client = PortalClient(
        identity: identity, trustStore: trust, deviceName: () => deviceName, platform: platform);
    discovery = NsdDiscoveryService(ownDeviceId: identity.deviceId);
    discovery.devices.listen((d) {
      devices = d;
      notifyListeners();
    });
    await startNetwork();
  }

  Future<void> startNetwork() async {
    networkError = null;
    try {
      if (server.port == null) await server.start();
      if (settings.visible) await _advertise();
      await discovery.startBrowsing();
    } catch (e) {
      networkError = 'Réseau local indisponible : $e';
    }
    notifyListeners();
  }

  Future<void> _advertise() => discovery.advertise(ServiceAnnouncement(
        deviceId: identity.deviceId,
        name: deviceName,
        platform: platform,
        version: kProtocolVersion,
        certificateFingerprint: identity.certificateFingerprint,
        port: server.port!,
      ));

  // ------------------------------------------------------------- settings

  Future<void> setDeviceName(String name) async {
    final n = name.trim();
    settings.deviceName = n.isEmpty ? null : n;
    if (settings.visible) await _advertise();
    notifyListeners();
  }

  Future<void> setVisible(bool v) async {
    settings.visible = v;
    v ? await _advertise() : await discovery.stopAdvertising();
    notifyListeners();
  }

  void setAutoReceive(bool v) {
    settings.autoReceive = v;
    notifyListeners();
  }

  void setReceiveDirectory(String? dir) {
    settings.receiveDirectory = dir;
    notifyListeners();
  }

  Future<void> revoke(String deviceId) async {
    await trust.revoke(deviceId);
    notifyListeners();
  }

  Future<void> setDeviceAutoAccept(String deviceId, bool v) async {
    await trust.setAutoAccept(deviceId, v);
    notifyListeners();
  }

  // -------------------------------------------------------------- receive

  Future<ConsentDecision> _askUser(InboundSession s) {
    final r = ConsentRequest(s);
    consentQueue.add(r);
    notifyListeners();
    return r.completer.future.whenComplete(() {
      consentQueue.remove(r);
      notifyListeners();
    });
  }

  void answer(ConsentRequest r, ConsentDecision d) {
    if (!r.completer.isCompleted) r.completer.complete(d);
  }

  final Set<String> _recorded = {};

  void _onInbound(InboundSession s) {
    inbound[s.id] = s;
    // A request that expired or was cancelled by the sender leaves the queue.
    if (s.isFinal) {
      for (final r in consentQueue.where((r) => r.session.id == s.id).toList()) {
        answer(r, ConsentDecision.refuse);
      }
      if (_recorded.add(s.id) && s.state != TransferState.refused) {
        for (final f in s.files) {
          history.add(HistoryEntry(
            transferId: s.id,
            date: DateTime.now(),
            direction: Direction.received,
            deviceName: s.offer.senderName,
            deviceId: s.peer.deviceId,
            fileName: f.savedPath == null ? f.entry.name : p.basename(f.savedPath!),
            size: f.entry.size,
            state: f.state == TransferState.completed ? 'completed' : s.state.name,
            path: f.savedPath,
          ));
        }
      }
    }
    notifyListeners();
  }

  Future<void> cancelInbound(String id) => server.cancel(id);

  // ----------------------------------------------------------------- send

  /// Queues a send; at most [maxConcurrentSends] run at the same time.
  void send(DiscoveredDevice device, List<LocalFile> files) {
    if (files.isEmpty) return;
    _queue.add((device, files));
    _pump();
  }

  void _pump() {
    final running = outgoing.where((o) => !_isFinal(o.last?.phase)).length;
    if (running >= maxConcurrentSends || _queue.isEmpty) return;
    final (device, files) = _queue.removeAt(0);
    final t = client.send(device.endpoint, files);
    final item = OutgoingItem(device, t);
    outgoing.insert(0, item);
    t.progress.listen((s) {
      item.last = s;
      notifyListeners();
    });
    t.done.then((s) {
      item.last = s;
      for (final f in files) {
        history.add(HistoryEntry(
          transferId: t.id,
          date: DateTime.now(),
          direction: Direction.sent,
          deviceName: device.name,
          deviceId: device.deviceId,
          fileName: f.name,
          size: 0,
          state: s.phase.name,
          path: f.path,
        ));
      }
      notifyListeners();
      _pump();
    });
    notifyListeners();
    _pump();
  }

  static bool _isFinal(OutgoingPhase? p) => const {
        OutgoingPhase.completed,
        OutgoingPhase.refused,
        OutgoingPhase.cancelled,
        OutgoingPhase.failed,
      }.contains(p);

  void clearFinishedTransfers() {
    outgoing.removeWhere((o) => _isFinal(o.last?.phase));
    inbound.removeWhere((_, s) => s.isFinal);
    notifyListeners();
  }

  // -------------------------------------------------------------- helpers

  static Future<String> _systemName() async {
    try {
      final info = DeviceInfoPlugin();
      if (Platform.isMacOS) return (await info.macOsInfo).computerName;
      if (Platform.isAndroid) {
        final a = await info.androidInfo;
        return '${a.manufacturer[0].toUpperCase()}${a.manufacturer.substring(1)} ${a.model}';
      }
    } catch (_) {}
    return Platform.localHostname;
  }

  static Future<String> _systemReceiveDir() async {
    if (Platform.isMacOS) {
      final dl = await getDownloadsDirectory();
      if (dl != null) return p.join(dl.path, 'Portal');
    }
    if (Platform.isAndroid) {
      // App-specific external storage. Export to the shared Downloads
      // collection (MediaStore) is part of Lot 3.
      final ext = await getExternalStorageDirectory();
      if (ext != null) return p.join(ext.path, 'Reçus');
    }
    return p.join((await getApplicationDocumentsDirectory()).path, 'Portal');
  }

  @override
  void dispose() {
    discovery.dispose();
    server.stop();
    history.close();
    super.dispose();
  }
}
