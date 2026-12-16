import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class KeepAliveService {
  KeepAliveService._()
    : _invoke = ((method, [arguments]) =>
          _channel.invokeMethod(method, arguments));

  @visibleForTesting
  KeepAliveService.forTesting(
    Future<Object?> Function(String method) invoke, {
    Future<Object?> Function(String method, Object? arguments)? invokeWithArgs,
  }) : _invoke = ((method, [arguments]) => invokeWithArgs != null
           ? invokeWithArgs(method, arguments)
           : invoke(method));

  static final KeepAliveService instance = KeepAliveService._();

  static const MethodChannel _channel = MethodChannel('zremote/keepalive');

  final Future<Object?> Function(String method, [Object? arguments]) _invoke;

  Future<void> start() async {
    try {
      await _invoke('start');
    } catch (_) {}
  }

  Future<void> stop() async {
    try {
      await _invoke('stop');
    } catch (_) {}
  }

  Future<void> updateNotification({
    required String title,
    required String body,
  }) async {
    try {
      await _invoke('updateNotification', <String, Object>{
        'title': title,
        'body': body,
      });
    } catch (_) {}
  }

  Future<void> notifyAlert({
    required int id,
    required String title,
    required String body,
  }) async {
    try {
      await _invoke('notifyAlert', <String, Object>{
        'id': id,
        'title': title,
        'body': body,
      });
    } catch (_) {}
  }

  Future<bool> get isRunning async {
    try {
      return await _invoke('isRunning') == true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> get isBatteryIgnored async {
    try {
      return await _invoke('isBatteryIgnored') == true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> get isBlocked async {
    try {
      return await _invoke('isBlocked') == true;
    } catch (_) {
      return false;
    }
  }

  Future<void> requestBatteryExemption() async {
    try {
      await _invoke('requestBatteryIgnore');
    } catch (_) {}
  }

  Future<void> requestVendorExemption() async {
    try {
      await _invoke('requestVendorExemption');
    } catch (_) {}
  }
}
