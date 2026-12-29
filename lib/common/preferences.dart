import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fl_clash/common/boot_record.dart';
import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/common/system_dns.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:shared_preferences/shared_preferences.dart';

abstract interface class _PreferenceStore {
  int? getInt(String key);

  Future<bool> setInt(String key, int value);

  String? getString(String key);

  Future<bool> setString(String key, String value);

  bool? getBool(String key);

  Future<bool> setBool(String key, bool value);

  Future<bool> remove(String key);

  Future<bool> clear();
}

final class _SharedPreferencesStore implements _PreferenceStore {
  _SharedPreferencesStore(this._inner);

  final SharedPreferences _inner;

  @override
  int? getInt(String key) => _inner.getInt(key);

  @override
  Future<bool> setInt(String key, int value) => _inner.setInt(key, value);

  @override
  String? getString(String key) => _inner.getString(key);

  @override
  Future<bool> setString(String key, String value) =>
      _inner.setString(key, value);

  @override
  bool? getBool(String key) => _inner.getBool(key);

  @override
  Future<bool> setBool(String key, bool value) => _inner.setBool(key, value);

  @override
  Future<bool> remove(String key) => _inner.remove(key);

  @override
  Future<bool> clear() => _inner.clear();
}

final class PortablePreferencesStore implements _PreferenceStore {
  PortablePreferencesStore._(this._file, this._data);

  final File _file;
  final Map<String, Object?> _data;
  Future<void> _writeChain = Future<void>.value();

  static Future<PortablePreferencesStore?> open(File file) async {
    try {
      if (!await file.exists()) {
        return PortablePreferencesStore._(file, <String, Object?>{});
      }
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) {
        return PortablePreferencesStore._(file, <String, Object?>{});
      }
      final decoded = json.decode(raw);
      if (decoded is! Map) {
        return null;
      }
      return PortablePreferencesStore._(
        file,
        Map<String, Object?>.from(decoded),
      );
    } catch (e) {
      commonPrint.log(
        'PortablePreferencesStore open error $e',
        logLevel: LogLevel.warning,
      );
      return null;
    }
  }

  Future<bool> _persist() {
    final snapshot = json.encode(_data);
    final completer = Completer<bool>();
    _writeChain = _writeChain.then((_) async {
      final tmpFile = File('${_file.path}.tmp');
      try {
        await tmpFile.safeWriteAsString(snapshot);
        try {
          if (await _file.exists()) {
            await _file.delete();
          }
          await tmpFile.rename(_file.path);
        } catch (_) {
          await _file.safeWriteAsString(snapshot);
          await tmpFile.safeDelete();
        }
        completer.complete(true);
      } catch (e) {
        commonPrint.log(
          'PortablePreferencesStore persist error $e',
          logLevel: LogLevel.warning,
        );
        await tmpFile.safeDelete();
        completer.complete(false);
      }
    });
    return completer.future;
  }

  @override
  int? getInt(String key) {
    final value = _data[key];
    return value is int ? value : null;
  }

  @override
  Future<bool> setInt(String key, int value) {
    _data[key] = value;
    return _persist();
  }

  @override
  String? getString(String key) {
    final value = _data[key];
    return value is String ? value : null;
  }

  @override
  Future<bool> setString(String key, String value) {
    _data[key] = value;
    return _persist();
  }

  @override
  bool? getBool(String key) {
    final value = _data[key];
    return value is bool ? value : null;
  }

  @override
  Future<bool> setBool(String key, bool value) {
    _data[key] = value;
    return _persist();
  }

  @override
  Future<bool> remove(String key) {
    _data.remove(key);
    return _persist();
  }

  @override
  Future<bool> clear() {
    _data.clear();
    return _persist();
  }
}

class Preferences {
  static Preferences? _instance;
  final Completer<_PreferenceStore?> _storeCompleter = Completer();

  Future<bool> get isInit async => await _storeCompleter.future != null;

  Preferences._internal() {
    if (appPath.isPortableMode) {
      appPath.sharedPreferencesPath
          .then((path) => PortablePreferencesStore.open(File(path)))
          .then((store) => _storeCompleter.complete(store))
          .onError((_, _) => _storeCompleter.complete(null));
      return;
    }
    SharedPreferences.getInstance()
        .then(
          (value) => _storeCompleter.complete(_SharedPreferencesStore(value)),
        )
        .onError((_, _) => _storeCompleter.complete(null));
  }

  factory Preferences() {
    _instance ??= Preferences._internal();
    return _instance!;
  }

  Future<int> getVersion() async {
    final store = await _storeCompleter.future;
    return store?.getInt('version') ?? 0;
  }

  Future<void> setVersion(int version) async {
    final store = await _storeCompleter.future;
    await store?.setInt('version', version);
  }

  Future<void> saveShareState(SharedState shareState) async {
    final store = await _storeCompleter.future;
    await store?.setString('sharedState', json.encode(shareState));
  }

  Future<Map<String, Object?>?> getConfigMap() async {
    try {
      final store = await _storeCompleter.future;
      final configString = store?.getString(configKey);
      if (configString == null) return null;
      final Map<String, Object?>? configMap = json.decode(configString);
      return configMap;
    } catch (e) {
      commonPrint.log(
        'getConfigMap error ${e.toString()}',
        logLevel: LogLevel.warning,
      );
      return null;
    }
  }

  Future<Map<String, Object?>?> getClashConfigMap() async {
    try {
      final store = await _storeCompleter.future;
      final clashConfigString = store?.getString(clashConfigKey);
      if (clashConfigString == null) return null;
      return json.decode(clashConfigString);
    } catch (e) {
      commonPrint.log(
        'getClashConfigMap error ${e.toString()}',
        logLevel: LogLevel.warning,
      );
      return null;
    }
  }

  Future<void> clearClashConfig() async {
    try {
      final store = await _storeCompleter.future;
      await store?.remove(clashConfigKey);
      return;
    } catch (e) {
      commonPrint.log(
        'clearClashConfig error ${e.toString()}',
        logLevel: LogLevel.warning,
      );
      return;
    }
  }

  Future<Config?> getConfig() async {
    final configMap = await getConfigMap();
    if (configMap == null) {
      return null;
    }
    return Config.fromJson(configMap);
  }

  Future<bool> saveConfig(Config config) async {
    final store = await _storeCompleter.future;
    return store?.setString(configKey, json.encode(config)) ?? false;
  }

  Future<SystemDnsRecord?> getSystemDnsRecord() async {
    try {
      final store = await _storeCompleter.future;
      final raw = store?.getString(systemDnsRecordKey);
      if (raw == null) {
        return null;
      }
      return SystemDnsRecord.fromJson(json.decode(raw));
    } catch (e) {
      commonPrint.log(
        'getSystemDnsRecord error ${e.toString()}',
        logLevel: LogLevel.warning,
      );
      return null;
    }
  }

  Future<void> saveSystemDnsRecord(SystemDnsRecord record) async {
    final store = await _storeCompleter.future;
    await store?.setString(systemDnsRecordKey, json.encode(record));
  }

  Future<void> clearSystemDnsRecord() async {
    final store = await _storeCompleter.future;
    await store?.remove(systemDnsRecordKey);
  }

  Future<BootRecord?> getBootRecord() async {
    try {
      final store = await _storeCompleter.future;
      final raw = store?.getString(bootRecordKey);
      if (raw == null) {
        return null;
      }
      return BootRecord.fromJson(json.decode(raw));
    } catch (e) {
      commonPrint.log(
        'getBootRecord error ${e.toString()}',
        logLevel: LogLevel.warning,
      );
      return null;
    }
  }

  Future<void> saveBootRecord(BootRecord record) async {
    final store = await _storeCompleter.future;
    await store?.setString(bootRecordKey, json.encode(record));
  }

  Future<bool> isIpv6DefaultMigrated() async {
    final store = await _storeCompleter.future;
    return store?.getBool(ipv6DefaultMigratedKey) ?? false;
  }

  Future<void> markIpv6DefaultMigrated() async {
    final store = await _storeCompleter.future;
    await store?.setBool(ipv6DefaultMigratedKey, true);
  }

  Future<void> clearPreferences() async {
    final store = await _storeCompleter.future;
    await store?.clear();
  }
}

final preferences = Preferences();
