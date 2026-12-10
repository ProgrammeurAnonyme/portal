import 'dart:convert';
import 'dart:io';

/// A device the user explicitly approved ("Toujours autoriser").
class TrustedDevice {
  TrustedDevice({
    required this.deviceId,
    required this.publicKey,
    required this.name,
    required this.platform,
    required this.approvedAt,
    this.autoAccept = true,
  });

  final String deviceId;
  final String publicKey; // base64 Ed25519
  String name;
  final String platform;
  final DateTime approvedAt;
  bool autoAccept;

  Map<String, dynamic> toJson() => {
        'deviceId': deviceId,
        'publicKey': publicKey,
        'name': name,
        'platform': platform,
        'approvedAt': approvedAt.toIso8601String(),
        'autoAccept': autoAccept,
      };

  static TrustedDevice fromJson(Map<String, dynamic> j) => TrustedDevice(
        deviceId: j['deviceId'] as String,
        publicKey: j['publicKey'] as String,
        name: j['name'] as String,
        platform: j['platform'] as String,
        approvedAt: DateTime.parse(j['approvedAt'] as String),
        autoAccept: j['autoAccept'] as bool? ?? true,
      );
}

enum TrustVerdict { unknown, trusted, keyChanged }

/// Trust pinned to the public key (TOFU after explicit approval).
class TrustStore {
  // ignore: prefer_initializing_formals
  TrustStore({File? file}) : _file = file;

  final File? _file;
  final Map<String, TrustedDevice> _devices = {};

  /// Keys of devices we have talked to (pinned on first contact even when
  /// not approved), so a key change is detected and reported.
  final Map<String, String> _seenKeys = {};

  List<TrustedDevice> get devices => _devices.values.toList()
    ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  TrustedDevice? operator [](String deviceId) => _devices[deviceId];

  TrustVerdict check(String deviceId, String publicKeyB64) {
    final t = _devices[deviceId];
    if (t != null) {
      return t.publicKey == publicKeyB64 ? TrustVerdict.trusted : TrustVerdict.keyChanged;
    }
    final seen = _seenKeys[deviceId];
    if (seen != null && seen != publicKeyB64) return TrustVerdict.keyChanged;
    return TrustVerdict.unknown;
  }

  Future<void> noteSeen(String deviceId, String publicKeyB64) async {
    if (_seenKeys[deviceId] == publicKeyB64) return;
    _seenKeys.putIfAbsent(deviceId, () => publicKeyB64);
    await _persist();
  }

  Future<void> approve(TrustedDevice device) async {
    _devices[device.deviceId] = device;
    _seenKeys[device.deviceId] = device.publicKey;
    await _persist();
  }

  Future<void> setAutoAccept(String deviceId, bool value) async {
    _devices[deviceId]?.autoAccept = value;
    await _persist();
  }

  /// Revocation: the device must be approved again. Its key is forgotten so
  /// the user can re-approve a re-installed device.
  Future<void> revoke(String deviceId) async {
    _devices.remove(deviceId);
    _seenKeys.remove(deviceId);
    await _persist();
  }

  Future<void> load() async {
    final f = _file;
    if (f == null || !await f.exists()) return;
    try {
      final j = jsonDecode(await f.readAsString()) as Map<String, dynamic>;
      for (final d in (j['devices'] as List? ?? const [])) {
        final t = TrustedDevice.fromJson(Map<String, dynamic>.from(d as Map));
        _devices[t.deviceId] = t;
      }
      (j['seen'] as Map? ?? const {}).forEach((k, v) => _seenKeys[k as String] = v as String);
    } on FormatException {
      // Corrupted file: start clean rather than crash.
    }
  }

  Future<void> _persist() async {
    final f = _file;
    if (f == null) return;
    await f.parent.create(recursive: true);
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(jsonEncode({
      'devices': _devices.values.map((d) => d.toJson()).toList(),
      'seen': _seenKeys,
    }), flush: true);
    await tmp.rename(f.path);
  }
}
