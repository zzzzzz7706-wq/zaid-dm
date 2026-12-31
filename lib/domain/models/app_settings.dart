import 'package:flutter/material.dart';

class AppSettings {
  final int maxConcurrentDownloads;
  final int defaultChunks;
  final bool wifiOnly;
  final bool adBlockEnabled;
  final bool clipboardMonitorEnabled;
  final bool autoCategorizeFolders;
  final int speedLimitKbps; // 0 = unlimited (1DM Speed Limiter)
  final ThemeMode themeMode;
  final String defaultSavePath;

  const AppSettings({
    this.maxConcurrentDownloads = 3,
    this.defaultChunks = 8,
    this.wifiOnly = false,
    this.adBlockEnabled = true,
    this.clipboardMonitorEnabled = true,
    this.autoCategorizeFolders = false,
    this.speedLimitKbps = 0,
    this.themeMode = ThemeMode.system,
    this.defaultSavePath = '',
  });

  AppSettings copyWith({
    int? maxConcurrentDownloads,
    int? defaultChunks,
    bool? wifiOnly,
    bool? adBlockEnabled,
    bool? clipboardMonitorEnabled,
    bool? autoCategorizeFolders,
    int? speedLimitKbps,
    ThemeMode? themeMode,
    String? defaultSavePath,
  }) {
    return AppSettings(
      maxConcurrentDownloads:
          (maxConcurrentDownloads ?? this.maxConcurrentDownloads).clamp(1, 6),
      defaultChunks: (defaultChunks ?? this.defaultChunks).clamp(4, 16),
      wifiOnly: wifiOnly ?? this.wifiOnly,
      adBlockEnabled: adBlockEnabled ?? this.adBlockEnabled,
      clipboardMonitorEnabled:
          clipboardMonitorEnabled ?? this.clipboardMonitorEnabled,
      autoCategorizeFolders:
          autoCategorizeFolders ?? this.autoCategorizeFolders,
      speedLimitKbps: (speedLimitKbps ?? this.speedLimitKbps).clamp(0, 102400),
      themeMode: themeMode ?? this.themeMode,
      defaultSavePath: defaultSavePath ?? this.defaultSavePath,
    );
  }
}
