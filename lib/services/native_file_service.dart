import 'dart:io';

import 'package:flutter/services.dart';

class DeviceStorageInfo {
  final int freeBytes;
  final int totalBytes;

  const DeviceStorageInfo({
    required this.freeBytes,
    required this.totalBytes,
  });

  double get usedRatio =>
      totalBytes > 0 ? ((totalBytes - freeBytes) / totalBytes).clamp(0.0, 1.0) : 0.0;
}

class NativeFileService {
  static const MethodChannel _channel = MethodChannel('com.zaiddm.app/files');

  static Future<bool> openFile(String filePath) async {
    if (!Platform.isAndroid) return false;
    try {
      final ok = await _channel.invokeMethod<bool>(
        'openFile',
        {'filePath': filePath},
      );
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> shareFile(String filePath) async {
    if (!Platform.isAndroid) return false;
    try {
      final ok = await _channel.invokeMethod<bool>(
        'shareFile',
        {'filePath': filePath},
      );
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> scanMediaFile(String filePath) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<bool>(
        'scanMediaFile',
        {'filePath': filePath},
      );
    } catch (_) {}
  }

  static Future<DeviceStorageInfo> getStorageInfo([String? dirPath]) async {
    if (!Platform.isAndroid) {
      return const DeviceStorageInfo(freeBytes: 0, totalBytes: 0);
    }
    try {
      final map = await _channel.invokeMapMethod<String, dynamic>(
        'getStorageInfo',
        {'dirPath': dirPath},
      );
      return DeviceStorageInfo(
        freeBytes: (map?['freeBytes'] as num?)?.toInt() ?? 0,
        totalBytes: (map?['totalBytes'] as num?)?.toInt() ?? 0,
      );
    } catch (_) {
      return const DeviceStorageInfo(freeBytes: 0, totalBytes: 0);
    }
  }

  static Future<bool> openExternalUri(String uri) async {
    if (!Platform.isAndroid) return false;
    try {
      final ok = await _channel.invokeMethod<bool>(
        'openExternalUri',
        {'uri': uri},
      );
      return ok ?? false;
    } catch (_) {
      return false;
    }
  }
}
