import 'dart:convert';

import 'package:flutter_secure_storage_ohos/flutter_secure_storage_ohos.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/device.dart';
import '../state/appearance.dart';
import '../state/behavior.dart';

class DeviceStore {
  DeviceStore._();

  static final DeviceStore instance = DeviceStore._();

  static const _indexKey = 'zremote.lcode.device.index';
  static const _deviceKeyPrefix = 'zremote.lcode.device.';
  static const _biometricKey = 'zremote.biometricEnabled';

  final _secure = const FlutterSecureStorage();

  Future<List<RemoteDevice>> loadAll() async {
    final ids = await _readIndex();
    final devices = <RemoteDevice>[];
    for (final id in ids) {
      final raw = await _secure.read(key: _deviceKey(id));
      if (raw == null) continue;
      try {
        devices.add(
          RemoteDevice.fromJson(jsonDecode(raw) as Map<String, dynamic>),
        );
      } on FormatException {
        continue;
      } on TypeError {
        continue;
      }
    }
    return devices;
  }

  Future<void> add(RemoteDevice device) async {
    final ids = await _readIndex();
    if (!ids.contains(device.id)) ids.add(device.id);
    await _secure.write(
      key: _deviceKey(device.id),
      value: jsonEncode(device.toJson()),
    );
    await _secure.write(key: _indexKey, value: jsonEncode(ids));
  }

  Future<void> update(RemoteDevice device) => _secure.write(
    key: _deviceKey(device.id),
    value: jsonEncode(device.toJson()),
  );

  Future<void> remove(String id) async {
    await _secure.delete(key: _deviceKey(id));
    final ids = await _readIndex();
    ids.remove(id);
    await _secure.write(key: _indexKey, value: jsonEncode(ids));
  }

  Future<void> saveOrder(List<String> ids) async {
    final current = await _readIndex();
    if (current.length != ids.length) return;
    final idSet = ids.toSet();
    if (idSet.length != ids.length) return;
    if (!current.toSet().containsAll(idSet)) return;
    await _secure.write(key: _indexKey, value: jsonEncode(ids));
  }

  Future<List<String>> _readIndex() async {
    final raw = await _secure.read(key: _indexKey);
    if (raw == null) return [];
    try {
      return (jsonDecode(raw) as List).cast<String>();
    } catch (_) {
      return [];
    }
  }

  String _deviceKey(String id) => '$_deviceKeyPrefix$id';

  Future<bool> biometricEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_biometricKey) ?? false;
  }

  Future<void> setBiometricEnabled(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_biometricKey, value);
  }

  static const _relockDelayKey = 'zremote.biometric.relockDelay';
  static const kRelockChoices = <int>[0, 10, 60, 300];

  /// 自动锁定延时（P3-8，秒）：立即 0 / 10s / 60s / 5min；非法值回落 10s。
  Future<int> relockDelaySeconds() async {
    final prefs = await SharedPreferences.getInstance();
    final v = prefs.getInt(_relockDelayKey);
    if (v == null || !kRelockChoices.contains(v)) return 10;
    return v;
  }

  Future<void> setRelockDelaySeconds(int seconds) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_relockDelayKey, seconds);
  }

  static const _keepAliveKey = 'zremote.keepalive';

  Future<bool> keepAliveEnabled() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_keepAliveKey) ?? true;
  }

  Future<void> setKeepAliveEnabled(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keepAliveKey, value);
  }

  static const _localeKey = 'zremote.locale';

  Future<String> localeSetting() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_localeKey) ?? 'system';
  }

  Future<void> setLocaleSetting(String value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_localeKey, value);
  }

  static const _themeModeKey = 'zremote.themeMode';

  Future<String> themeModeSetting() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_themeModeKey) ?? 'system';
  }

  Future<void> setThemeModeSetting(String value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_themeModeKey, value);
  }

  static const _appearanceFontScaleKey = 'zremote.appearance.fontScale';
  static const _appearanceReduceMotionKey = 'zremote.appearance.reduceMotion';
  static const _appearanceHapticsKey = 'zremote.appearance.haptics';

  /// 外观增强（P3-3）：字号/动效/触感；脏值回落默认档。
  Future<AppearancePrefs> appearancePrefs() async {
    final prefs = await SharedPreferences.getInstance();
    return AppearancePrefs(
      fontScale: ZrFontScale.ofKey(prefs.getString(_appearanceFontScaleKey)),
      reduceMotion: prefs.getBool(_appearanceReduceMotionKey) ?? false,
      haptics: prefs.getBool(_appearanceHapticsKey) ?? true,
    );
  }

  Future<void> setAppearancePrefs(AppearancePrefs value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_appearanceFontScaleKey, value.fontScale.key);
    await prefs.setBool(_appearanceReduceMotionKey, value.reduceMotion);
    await prefs.setBool(_appearanceHapticsKey, value.haptics);
  }

  static const _lastDeviceKey = 'zremote.lastDevice';
  static const _clientDeviceNameKey = 'zremote.clientDeviceName';

  Future<String> clientDeviceName() async {
    final prefs = await SharedPreferences.getInstance();
    return RemoteDevice.readDesktopName(
          prefs.getString(_clientDeviceNameKey),
        ) ??
        '';
  }

  Future<void> setClientDeviceName(String value) async {
    final prefs = await SharedPreferences.getInstance();
    final sanitized = RemoteDevice.readDesktopName(value);
    if (sanitized == null) {
      await prefs.remove(_clientDeviceNameKey);
    } else {
      await prefs.setString(_clientDeviceNameKey, sanitized);
    }
  }

  Future<String?> lastDeviceId() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_lastDeviceKey);
  }

  Future<void> setLastDeviceId(String id) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_lastDeviceKey, id);
  }

  static const _behaviorRestoreKey = 'zremote.behavior.restore';
  static const _behaviorSoftLimitKey = 'zremote.behavior.softLimit';

  /// 会话行为（P3-4）：默认权限模式 / 启动恢复 / 软上限；脏值回落默认。
  Future<BehaviorPrefs> behaviorPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    final limit = prefs.getInt(_behaviorSoftLimitKey);
    return BehaviorPrefs(
      restorePolicy: restorePolicyOf(prefs.getString(_behaviorRestoreKey)),
      softLimit: limit == null ? 5 : limit.clamp(1, 10),
    );
  }

  Future<void> setBehaviorPrefs(BehaviorPrefs value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_behaviorRestoreKey, value.restorePolicy.name);
    await prefs.setInt(_behaviorSoftLimitKey, value.softLimit);
  }
}
