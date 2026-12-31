import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../browser/media_sniffer_service.dart';
import '../../data/local/database_helper.dart';
import '../../data/local/settings_storage.dart';
import '../../domain/models/app_settings.dart';
import '../../domain/models/download_task.dart';
import '../../domain/models/file_category.dart';
import '../../extractor/media_extractor_manager.dart';
import '../../services/download_engine.dart';
import '../../services/foreground_notification_service.dart';
import '../../services/native_file_service.dart';
import '../../services/sharing_intent_service.dart';
import '../../services/url_probe_service.dart';

final settingsStorageProvider = Provider<SettingsStorage>(
  (_) => SettingsStorage(),
);

final urlProbeServiceProvider = Provider<UrlProbeService>(
  (_) => UrlProbeService(),
);

final mediaExtractorProvider = Provider<MediaExtractorManager>((ref) {
  return MediaExtractorManager(
    probeService: ref.watch(urlProbeServiceProvider),
  );
});

final mediaSnifferServiceProvider = Provider<MediaSnifferService>((ref) {
  return MediaSnifferService(
    probeService: ref.watch(urlProbeServiceProvider),
  );
});

final sharingIntentServiceProvider = Provider<SharingIntentService>((ref) {
  final service = SharingIntentService();
  ref.onDispose(service.dispose);
  return service;
});

final activeTabIndexProvider = StateProvider<int>((_) => 0);

final browserTargetUrlProvider = StateProvider<String?>((_) => null);

final selectedCategoryFilterProvider = StateProvider<FileCategory?>(
  (_) => null,
);

final deviceStorageProvider = FutureProvider<DeviceStorageInfo>((ref) async {
  final settings = ref.watch(settingsProvider);
  // Refresh storage metrics whenever downloads complete or are deleted
  ref.watch(
    downloadsProvider.select((list) => list.length),
  );
  return NativeFileService.getStorageInfo(settings.defaultSavePath);
});

class SettingsNotifier extends StateNotifier<AppSettings> {
  final SettingsStorage _storage;
  final void Function(AppSettings)? onChanged;

  SettingsNotifier(
    this._storage,
    AppSettings initial, {
    this.onChanged,
  }) : super(initial);

  Future<void> updateMaxConcurrent(int value) async {
    state = state.copyWith(maxConcurrentDownloads: value);
    await _storage.saveSettings(state);
    onChanged?.call(state);
  }

  Future<void> updateDefaultChunks(int value) async {
    state = state.copyWith(defaultChunks: value);
    await _storage.saveSettings(state);
    onChanged?.call(state);
  }

  Future<void> updateWifiOnly(bool value) async {
    state = state.copyWith(wifiOnly: value);
    await _storage.saveSettings(state);
    onChanged?.call(state);
  }

  Future<void> updateAdBlock(bool value) async {
    state = state.copyWith(adBlockEnabled: value);
    await _storage.saveSettings(state);
    onChanged?.call(state);
  }

  Future<void> updateClipboardMonitor(bool value) async {
    state = state.copyWith(clipboardMonitorEnabled: value);
    await _storage.saveSettings(state);
    onChanged?.call(state);
  }

  Future<void> updateAutoCategorizeFolders(bool value) async {
    state = state.copyWith(autoCategorizeFolders: value);
    await _storage.saveSettings(state);
    onChanged?.call(state);
  }

  Future<void> updateSpeedLimitKbps(int value) async {
    state = state.copyWith(speedLimitKbps: value < 0 ? 0 : value);
    await _storage.saveSettings(state);
    onChanged?.call(state);
  }

  Future<void> updateThemeMode(ThemeMode mode) async {
    state = state.copyWith(themeMode: mode);
    await _storage.saveSettings(state);
  }

  Future<void> updateDefaultSavePath(String path) async {
    if (path.trim().isEmpty) return;
    state = state.copyWith(defaultSavePath: path.trim());
    await _storage.saveSettings(state);
    onChanged?.call(state);
  }
}

final initialSettingsProvider = Provider<AppSettings>((_) {
  throw UnimplementedError('initialSettingsProvider must be overridden in main');
});

final settingsProvider =
    StateNotifierProvider<SettingsNotifier, AppSettings>((ref) {
  final storage = ref.watch(settingsStorageProvider);
  final initial = ref.watch(initialSettingsProvider);
  return SettingsNotifier(
    storage,
    initial,
    onChanged: (updated) {
      ref.read(downloadsProvider.notifier).applySettings(updated);
    },
  );
});

class DownloadsNotifier extends StateNotifier<List<DownloadTask>> {
  late final DownloadEngine _engine;

  DownloadsNotifier(Ref ref) : super(const []) {
    _engine = DownloadEngine(
      db: DatabaseHelper.instance,
      probeService: ref.read(urlProbeServiceProvider),
      mediaExtractor: ref.read(mediaExtractorProvider),
      notificationService: ForegroundNotificationService.instance,
      onTasksUpdated: (tasks) {
        if (mounted) {
          state = List<DownloadTask>.unmodifiable(tasks);
        }
      },
    );

    final initialSettings = ref.read(initialSettingsProvider);
    _engine.initialize(initialSettings);

    ref.onDispose(_engine.dispose);
  }

  void applySettings(AppSettings settings) {
    _engine.updateSettings(settings);
  }

  Future<DownloadTask> startNewDownload({
    required String url,
    required String fileName,
    required String saveDirectory,
    int totalBytes = 0,
    bool supportsRange = true,
    int? chunksCount,
    FileCategory? category,
    Map<String, String> headers = const {},
  }) {
    return _engine.enqueueDownload(
      url: url,
      fileName: fileName,
      saveDirectory: saveDirectory,
      totalBytes: totalBytes,
      supportsRange: supportsRange,
      chunksCount: chunksCount,
      category: category,
      headers: headers,
    );
  }

  Future<void> pause(String id) => _engine.pauseDownload(id);

  Future<void> resume(String id) => _engine.resumeDownload(id);

  Future<void> pauseAll() => _engine.pauseAll();

  Future<void> resumeAll() => _engine.resumeAll();

  Future<void> togglePauseResumeAll() => _engine.togglePauseResumeAll();

  Future<void> updateTaskUrlAndResume(String id, String newUrl) =>
      _engine.updateTaskUrlAndResume(id, newUrl);

  Future<void> clearCompletedHistory() => _engine.clearCompletedHistory();

  Future<void> delete(String id, {bool deleteFile = false}) =>
      _engine.deleteDownload(id, deleteFile: deleteFile);
}

final downloadsProvider =
    StateNotifierProvider<DownloadsNotifier, List<DownloadTask>>((ref) {
  return DownloadsNotifier(ref);
});
