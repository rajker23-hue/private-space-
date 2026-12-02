import 'dart:typed_data';
import 'package:flutter/services.dart';

class VaultStatus {
  final bool isSetup, unlocked, biometricEnabled, biometricAvailable;
  final int lockedUntilMs, autoLockMs;
  VaultStatus(Map m)
      : isSetup = m['isSetup'],
        unlocked = m['unlocked'],
        biometricEnabled = m['biometricEnabled'],
        biometricAvailable = m['biometricAvailable'],
        lockedUntilMs = m['lockedUntilMs'],
        autoLockMs = m['autoLockMs'];
}

class VaultChannel {
  static const _c = MethodChannel('com.privatespace/vault');

  static Future<VaultStatus> status() async =>
      VaultStatus(Map.from(await _c.invokeMethod('status')));
  static Future<void> setup(String pin) => _c.invokeMethod('setup', {'pin': pin});
  static Future<void> unlockPin(String pin) => _c.invokeMethod('unlockPin', {'pin': pin});
  static Future<void> unlockBiometric() => _c.invokeMethod('unlockBiometric');
  static Future<void> enableBiometric() => _c.invokeMethod('enableBiometric');
  static Future<void> disableBiometric() => _c.invokeMethod('disableBiometric');
  static Future<void> lock() => _c.invokeMethod('lock');
  static Future<void> changePin(String o, String n) =>
      _c.invokeMethod('changePin', {'old': o, 'new': n});
  static Future<void> setAutoLockMs(int ms) => _c.invokeMethod('setAutoLockMs', {'ms': ms});
  static Future<void> put(String name, Uint8List data) =>
      _c.invokeMethod('put', {'name': name, 'data': data});
  static Future<Uint8List?> get(String name) => _c.invokeMethod('get', {'name': name});
}
