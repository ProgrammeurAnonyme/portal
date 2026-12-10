import 'dart:convert';
import 'dart:io';

import 'identity.dart';

/// Persists the device identity (private keys included).
abstract class KeyStore {
  Future<DeviceIdentity?> load();
  Future<void> save(DeviceIdentity identity);

  Future<DeviceIdentity> loadOrCreate() async {
    final existing = await load();
    if (existing != null) return existing;
    final id = await DeviceIdentity.generate();
    await save(id);
    return id;
  }
}

/// File-based key store with owner-only permissions (0600).
///
/// Used on macOS for unsigned/ad-hoc builds, where Keychain access groups are
/// unavailable without an Apple Developer team, and in tests.
class FileKeyStore extends KeyStore {
  FileKeyStore(this.file);
  final File file;

  @override
  Future<DeviceIdentity?> load() async {
    if (!await file.exists()) return null;
    try {
      return DeviceIdentity.fromSecretJson(
          jsonDecode(await file.readAsString()) as Map<String, dynamic>);
    } on FormatException {
      return null;
    }
  }

  @override
  Future<void> save(DeviceIdentity identity) async {
    await file.parent.create(recursive: true);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(jsonEncode(identity.toSecretJson()), flush: true);
    if (!Platform.isWindows) {
      await Process.run('chmod', ['600', tmp.path]);
    }
    await tmp.rename(file.path);
  }
}

class MemoryKeyStore extends KeyStore {
  DeviceIdentity? _id;
  @override
  Future<DeviceIdentity?> load() async => _id;
  @override
  Future<void> save(DeviceIdentity identity) async => _id = identity;
}
