import 'package:flutter/services.dart';

abstract final class AppSettings {
  static const MethodChannel _channel = MethodChannel('zremote/app');

  static Future<void> open() async {
    try {
      await _channel.invokeMethod<void>('openAppSettings');
    } catch (_) {}
  }

  /// Opens the native system image picker and copies the chosen image to a
  /// temporary local path for QR analysis. Returns `null` if cancelled.
  static Future<String?> pickImage() async {
    try {
      final path = await _channel.invokeMethod<String>('pickImage');
      if (path == null || path.trim().isEmpty) return null;
      return path;
    } catch (_) {
      return null;
    }
  }
}
