import 'package:shared_preferences/shared_preferences.dart';

/// Local preferences (F08).
class AppSettings {
  AppSettings(this._prefs);
  final SharedPreferences _prefs;

  static Future<AppSettings> load() async => AppSettings(await SharedPreferences.getInstance());

  String? get deviceName => _prefs.getString('deviceName');
  set deviceName(String? v) => v == null ? _prefs.remove('deviceName') : _prefs.setString('deviceName', v);

  bool get visible => _prefs.getBool('visible') ?? true;
  set visible(bool v) => _prefs.setBool('visible', v);

  bool get autoReceive => _prefs.getBool('autoReceive') ?? true;
  set autoReceive(bool v) => _prefs.setBool('autoReceive', v);

  bool get notifications => _prefs.getBool('notifications') ?? true;
  set notifications(bool v) => _prefs.setBool('notifications', v);

  String? get receiveDirectory => _prefs.getString('receiveDirectory');
  set receiveDirectory(String? v) =>
      v == null ? _prefs.remove('receiveDirectory') : _prefs.setString('receiveDirectory', v);
}
