import 'package:flutter/material.dart';

class AppSettings {
  final int maxConcurrentDownloads;
  final int defaultChunks;
  final bool wifiOnly;
  final bool adBlockEnabled;
  final ThemeMode themeMode;
  final String defaultSavePath;

  const AppSettings({
    this.maxConcurrentDownloads = 3,
    this.defaultChunks = 8,
    this.wifiOnly = false,
    this.adBlockEnabled = true,
    this.themeMode = ThemeMode.system,
    this.defaultSavePath = '',
  });

  AppSettings copyWith({
    int? maxConcurrentDownloads,
    int? defaultChunks,
    bool? wifiOnly,
    bool? adBlockEnabled,
    ThemeMode? themeMode,
    String? defaultSavePath,
  }) {
    return AppSettings(
      maxConcurrentDownloads:
          (maxConcurrentDownloads ?? this.maxConcurrentDownloads).clamp(1, 6),
      defaultChunks: (defaultChunks ?? this.defaultChunks).clamp(4, 16),
      wifiOnly: wifiOnly ?? this.wifiOnly,
      adBlockEnabled: adBlockEnabled ?? this.adBlockEnabled,
      themeMode: themeMode ?? this.themeMode,
      defaultSavePath: defaultSavePath ?? this.defaultSavePath,
    );
  }
}
