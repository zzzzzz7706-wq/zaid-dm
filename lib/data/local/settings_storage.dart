import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../domain/models/app_settings.dart';

class SettingsStorage {
  static const _keyMaxConcurrent = 'max_concurrent_downloads';
  static const _keyDefaultChunks = 'default_chunks';
  static const _keyWifiOnly = 'wifi_only';
  static const _keyAdBlock = 'ad_block_enabled';
  static const _keyClipboardMonitor = 'clipboard_monitor_enabled';
  static const _keyAutoCategorize = 'auto_categorize_folders';
  static const _keySpeedLimitKbps = 'speed_limit_kbps';
  static const _keyThemeMode = 'theme_mode';
  static const _keySavePath = 'default_save_path';
  static const _keyWelcomeDialogShown = 'zaid_welcome_dialog_shown_v1';

  Future<String> resolveDefaultDirectory() async {
    if (Platform.isAndroid) {
      final publicDownloads = Directory('/storage/emulated/0/Download/ZaidDM');
      try {
        if (!await publicDownloads.exists()) {
          await publicDownloads.create(recursive: true);
        }
        return publicDownloads.path;
      } catch (_) {
        final extDir = await getExternalStorageDirectory();
        if (extDir != null) {
          final fallback = Directory(p.join(extDir.path, 'Downloads'));
          if (!await fallback.exists()) {
            await fallback.create(recursive: true);
          }
          return fallback.path;
        }
      }
    }
    final docsDir = await getApplicationDocumentsDirectory();
    final dir = Directory(p.join(docsDir.path, 'ZaidDM'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir.path;
  }

  Future<AppSettings> loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    var savedPath = prefs.getString(_keySavePath) ?? '';
    if (savedPath.isEmpty) {
      savedPath = await resolveDefaultDirectory();
      await prefs.setString(_keySavePath, savedPath);
    }

    final themeName = prefs.getString(_keyThemeMode);
    final themeMode = ThemeMode.values.firstWhere(
      (m) => m.name == themeName,
      orElse: () => ThemeMode.system,
    );

    return AppSettings(
      maxConcurrentDownloads:
          (prefs.getInt(_keyMaxConcurrent) ?? 3).clamp(1, 6),
      defaultChunks: (prefs.getInt(_keyDefaultChunks) ?? 8).clamp(4, 16),
      wifiOnly: prefs.getBool(_keyWifiOnly) ?? false,
      adBlockEnabled: prefs.getBool(_keyAdBlock) ?? true,
      clipboardMonitorEnabled: prefs.getBool(_keyClipboardMonitor) ?? true,
      autoCategorizeFolders: prefs.getBool(_keyAutoCategorize) ?? false,
      speedLimitKbps: (prefs.getInt(_keySpeedLimitKbps) ?? 0).clamp(0, 102400),
      themeMode: themeMode,
      defaultSavePath: savedPath,
    );
  }

  Future<void> saveSettings(AppSettings settings) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_keyMaxConcurrent, settings.maxConcurrentDownloads);
    await prefs.setInt(_keyDefaultChunks, settings.defaultChunks);
    await prefs.setBool(_keyWifiOnly, settings.wifiOnly);
    await prefs.setBool(_keyAdBlock, settings.adBlockEnabled);
    await prefs.setBool(
      _keyClipboardMonitor,
      settings.clipboardMonitorEnabled,
    );
    await prefs.setBool(_keyAutoCategorize, settings.autoCategorizeFolders);
    await prefs.setInt(_keySpeedLimitKbps, settings.speedLimitKbps);
    await prefs.setString(_keyThemeMode, settings.themeMode.name);
    await prefs.setString(_keySavePath, settings.defaultSavePath);
  }

  Future<bool> hasShownWelcomeDialog() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_keyWelcomeDialogShown) ?? false;
  }

  Future<void> markWelcomeDialogShown() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_keyWelcomeDialogShown, true);
  }
}
