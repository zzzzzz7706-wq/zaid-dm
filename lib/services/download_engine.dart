import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/utils/formatters.dart';
import '../data/local/database_helper.dart';
import '../domain/models/app_settings.dart';
import '../domain/models/download_chunk.dart';
import '../domain/models/download_status.dart';
import '../domain/models/download_task.dart';
import '../domain/models/file_category.dart';
import '../extractor/media_extractor_manager.dart';
import '../extractor/models/extracted_media.dart';
import '../extractor/youtube_extractor_service.dart';
import 'foreground_notification_service.dart';
import 'native_file_service.dart';
import 'native_media_muxer.dart';
import 'url_probe_service.dart';

/// Mutable per-chunk runtime state used inside the hot network loop (zero GC allocation per packet).
class _RuntimeChunk {
  final String id;
  final String downloadId;
  final int index;
  final int startByte;
  int endByte;
  int downloadedBytes;
  bool isCompleted;
  bool isAssigned;

  _RuntimeChunk({
    required this.id,
    required this.downloadId,
    required this.index,
    required this.startByte,
    required this.endByte,
    this.downloadedBytes = 0,
    this.isCompleted = false,
    this.isAssigned = false,
  });

  int get totalBytes => endByte >= startByte ? (endByte - startByte + 1) : 0;

  int get remainingBytes => math.max(0, totalBytes - downloadedBytes);

  DownloadChunk toImmutable() {
    return DownloadChunk(
      id: id,
      downloadId: downloadId,
      index: index,
      startByte: startByte,
      endByte: endByte,
      downloadedBytes: downloadedBytes.clamp(0, totalBytes),
      isCompleted: isCompleted,
    );
  }
}

class _ActiveRunContext {
  final List<CancelToken> cancelTokens = [];
  final List<Future<void> Function()> abortCallbacks = [];
  final List<_RuntimeChunk> runtimeChunks = [];
  final Completer<void> doneCompleter = Completer<void>();

  int nextDynamicChunkIndex = 0;
  bool isPaused = false;
  bool isCancelled = false;
  bool serverIgnoredRange = false;
  bool throttleToSequential = false;
  bool urlRefreshAttempted = false;
  Future<bool>? inFlightUrlRefresh;

  int bytesSinceLastTick = 0;
  int singleStreamDownloaded = 0;
  int singleStreamTotal = 0;

  // Dual-track muxing progress tracking (e.g. YouTube 1080p/720p video + M4A audio)
  int muxAudioTotalBytes = 0;
  int muxAudioDownloadedBytes = 0;
  int muxCompletedVideoBytes = 0;

  DateTime lastTickTime = DateTime.now();
  DateTime lastDbSyncTime = DateTime.now();

  void cancelAll([String reason = 'cancelled']) {
    for (final token in cancelTokens.toList()) {
      if (!token.isCancelled) {
        token.cancel(reason);
      }
    }
    cancelTokens.clear();
    for (final cb in abortCallbacks.toList()) {
      unawaited(cb());
    }
    abortCallbacks.clear();
  }
}

class DownloadEngine {
  static const String _defaultUserAgent =
      'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';
  static const int _writeBufferThreshold = 256 * 1024; // 256 KB buffered disk flush
  static const int _minStealRemainingBytes =
      1024 * 1024; // 1 MB threshold for dynamic work-stealing
  static const int _mergeBufferSize = 512 * 1024; // 512 KB merge block size

  final DatabaseHelper _db;
  final UrlProbeService _probeService;
  final MediaExtractorManager _mediaExtractor;
  final ForegroundNotificationService _notificationService;
  final void Function(List<DownloadTask> tasks) onTasksUpdated;

  late final Dio _dio;

  final Map<String, DownloadTask> _tasksMap = {};
  final List<String> _taskOrder = [];
  final Map<String, _ActiveRunContext> _activeRuns = {};

  AppSettings _settings = const AppSettings();
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  Timer? _uiTickTimer;
  String? _tempPartsDir;
  bool _hasNetwork = true;
  bool _isOnWifi = true;
  DateTime _speedWindowStart = DateTime.now();
  int _speedWindowBytes = 0;

  DownloadEngine({
    required DatabaseHelper db,
    required UrlProbeService probeService,
    required MediaExtractorManager mediaExtractor,
    required ForegroundNotificationService notificationService,
    required this.onTasksUpdated,
  })  : _db = db,
        _probeService = probeService,
        _mediaExtractor = mediaExtractor,
        _notificationService = notificationService {
    _dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 35),
        receiveTimeout: const Duration(seconds: 90),
        followRedirects: true,
        maxRedirects: 10,
        headers: const {
          'User-Agent': _defaultUserAgent,
          'Accept': '*/*',
          'Accept-Encoding': 'identity',
          'Connection': 'keep-alive',
        },
      ),
    );

    // High-concurrency native HttpClient socket pool for REAL parallel speed acceleration
    (_dio.httpClientAdapter as IOHttpClientAdapter).createHttpClient = () {
      final client = HttpClient()
        ..maxConnectionsPerHost = 32
        ..autoUncompress = false
        ..connectionTimeout = const Duration(seconds: 35)
        ..idleTimeout = const Duration(seconds: 30);
      return client;
    };
  }

  Future<void> initialize(AppSettings initialSettings) async {
    _settings = initialSettings;
    final tempDir = await getTemporaryDirectory();
    final partsDir = Directory(p.join(tempDir.path, 'zaid_dm_parts'));
    if (!await partsDir.exists()) {
      await partsDir.create(recursive: true);
    }
    _tempPartsDir = partsDir.path;

    await _notificationService.initialize();
    _notificationService.onTogglePauseAllPressed = togglePauseResumeAll;

    final savedTasks = await _db.loadAllTasks();
    for (final task in savedTasks) {
      // Any task that was 'downloading' or 'merging' when app closed should safely resume cleanly
      final normalized = (task.status == DownloadStatus.downloading ||
              task.status == DownloadStatus.merging)
          ? task.copyWith(
              status: DownloadStatus.paused,
              speedBytesPerSec: 0,
              clearEta: true,
            )
          : task;
      _tasksMap[normalized.id] = normalized;
      _taskOrder.add(normalized.id);
    }
    _emitTasks();

    final initialConn = await Connectivity().checkConnectivity();
    _updateConnectivityFlags(initialConn);

    _connectivitySub =
        Connectivity().onConnectivityChanged.listen(_onConnectivityChanged);

    _uiTickTimer = Timer.periodic(
      const Duration(milliseconds: 250),
      (_) => _onPeriodicTick(),
    );

    _scheduleQueue();
  }

  void updateSettings(AppSettings newSettings) {
    final prevWifiOnly = _settings.wifiOnly;
    _settings = newSettings;

    if (_settings.wifiOnly && !_isOnWifi) {
      _pauseActiveForWifiWait();
    } else if (prevWifiOnly && !_settings.wifiOnly) {
      _resumeWifiWaitingTasks();
    }
    _scheduleQueue();
  }

  List<DownloadTask> get currentTasks =>
      _taskOrder.map((id) => _tasksMap[id]!).toList(growable: false);

  Map<String, String> _buildHttpHeaders(Map<String, String> rawHeaders) {
    final headers = <String, String>{
      'User-Agent': _defaultUserAgent,
      'Accept': '*/*',
      'Accept-Encoding': 'identity',
      'Connection': 'keep-alive',
    };
    for (final entry in rawHeaders.entries) {
      if (!entry.key.toLowerCase().startsWith('x-zaid-')) {
        headers[entry.key] = entry.value;
      }
    }
    return headers;
  }

  bool _isGoogleVideoUrl(String url) =>
      url.toLowerCase().contains('googlevideo.com');

  String _categorySubfolderName(FileCategory category) {
    switch (category) {
      case FileCategory.video:
        return 'Videos';
      case FileCategory.audio:
        return 'Music';
      case FileCategory.apk:
        return 'APKs';
      case FileCategory.document:
        return 'Documents';
      case FileCategory.compressed:
        return 'Archives';
      case FileCategory.other:
        return 'Others';
    }
  }

  Future<void> _applySpeedLimitIfNeeded(
    int bytesJustRead,
    _ActiveRunContext runCtx,
  ) async {
    final limitKbps = _settings.speedLimitKbps;
    if (limitKbps <= 0 || bytesJustRead <= 0) return;

    final maxBytesPerSec = limitKbps * 1024;
    final now = DateTime.now();
    final elapsedMs = now.difference(_speedWindowStart).inMilliseconds;
    if (elapsedMs >= 1000) {
      _speedWindowStart = now;
      _speedWindowBytes = 0;
    }

    _speedWindowBytes += bytesJustRead;
    final expectedMs = ((_speedWindowBytes * 1000) / maxBytesPerSec).round();
    final sleepMs = expectedMs - now.difference(_speedWindowStart).inMilliseconds;
    if (sleepMs > 12) {
      await _cancellableDelay(
        Duration(milliseconds: sleepMs.clamp(12, 600)),
        runCtx,
      );
    }
  }

  Future<DownloadTask> enqueueDownload({
    required String url,
    required String fileName,
    required String saveDirectory,
    int totalBytes = 0,
    bool supportsRange = true,
    int? chunksCount,
    FileCategory? category,
    Map<String, String> headers = const {},
  }) async {
    await _notificationService.requestPermissionsIfNeeded();

    final sanitizedName = Formatters.sanitizeFileName(fileName);
    final detectedCategory =
        category ?? FileCategory.detect(fileName: sanitizedName);

    var effectiveDirectory = saveDirectory.trim();
    if (_settings.autoCategorizeFolders &&
        effectiveDirectory == _settings.defaultSavePath.trim()) {
      effectiveDirectory = p.join(
        effectiveDirectory,
        _categorySubfolderName(detectedCategory),
      );
    }

    final uniqueFileName = await _resolveUniqueFileName(
      effectiveDirectory,
      sanitizedName,
    );
    final id = 'dl_${DateTime.now().microsecondsSinceEpoch}';

    int selectedChunks = !supportsRange
        ? 1
        : (chunksCount ?? _settings.defaultChunks).clamp(1, 16);
    if (_isGoogleVideoUrl(url) && selectedChunks > 4) {
      selectedChunks = 4; // Safe parallel Range cap for YouTube GVS servers
    }

    final initialStatus = (_settings.wifiOnly && !_isOnWifi)
        ? DownloadStatus.waitingForWifi
        : DownloadStatus.queued;

    final task = DownloadTask(
      id: id,
      url: url.trim(),
      fileName: uniqueFileName,
      saveDirectory: effectiveDirectory,
      totalBytes: totalBytes,
      downloadedBytes: 0,
      chunksCount: selectedChunks,
      supportsRange: supportsRange,
      category: detectedCategory,
      status: initialStatus,
      headers: headers,
      createdAt: DateTime.now(),
      chunks: const [],
    );

    _tasksMap[id] = task;
    _taskOrder.insert(0, id);
    await _db.upsertTask(task);
    _emitTasks();
    _scheduleQueue();
    return task;
  }

  Future<void> pauseDownload(String id) async {
    final task = _tasksMap[id];
    if (task == null) return;
    if (task.status == DownloadStatus.completed ||
        task.status == DownloadStatus.merging) {
      return;
    }

    final run = _activeRuns[id];
    if (run != null) {
      run.isPaused = true;
      run.cancelAll('paused');
      // Wait for workers to flush their 256 KB write buffers and close .part file handles
      await run.doneCompleter.future.timeout(
        const Duration(milliseconds: 1800),
        onTimeout: () {},
      );
    }

    final latest = _tasksMap[id] ?? task;
    final updated = latest.copyWith(
      status: DownloadStatus.paused,
      speedBytesPerSec: 0,
      clearEta: true,
    );
    _tasksMap[id] = updated;
    if (updated.chunks.isNotEmpty) {
      await _db.replaceChunks(id, updated.chunks);
    }
    await _db.updateTaskProgress(updated);
    _emitTasks();
    await _syncForegroundNotification(forceImmediate: true);
    _scheduleQueue();
  }

  Future<void> resumeDownload(String id) async {
    final task = _tasksMap[id];
    if (task == null || task.status == DownloadStatus.completed) return;

    // Wait briefly if a previous pause run is still finishing its file close
    final lingeringRun = _activeRuns[id];
    if (lingeringRun != null) {
      await lingeringRun.doneCompleter.future.timeout(
        const Duration(milliseconds: 1500),
        onTimeout: () {},
      );
    }

    final refreshed = _tasksMap[id];
    if (refreshed == null || refreshed.status == DownloadStatus.completed) {
      return;
    }

    final nextStatus = (_settings.wifiOnly && !_isOnWifi)
        ? DownloadStatus.waitingForWifi
        : DownloadStatus.queued;

    final updated = refreshed.copyWith(
      status: nextStatus,
      clearError: true,
      speedBytesPerSec: 0,
      clearEta: true,
    );
    _tasksMap[id] = updated;
    await _db.updateTaskProgress(updated);
    _emitTasks();
    _scheduleQueue();
  }

  /// 1DM Expired-Link Refresher: replaces the URL of an existing task while preserving
  /// 100% of its downloaded .part files and chunk boundaries, then resumes immediately!
  Future<void> updateTaskUrlAndResume(String id, String newUrl) async {
    final cleanUrl = newUrl.trim();
    if (cleanUrl.isEmpty) return;
    final existing = _tasksMap[id];
    if (existing == null || existing.status == DownloadStatus.completed) return;

    if (_activeRuns.containsKey(id)) {
      await pauseDownload(id);
    }

    final current = _tasksMap[id];
    if (current == null) return;

    final updatedHeaders = Map<String, String>.from(current.headers);
    if (SocialPlatform.isSupportedSocialUrl(cleanUrl)) {
      updatedHeaders[YoutubeExtractorService.metaSourceUrlKey] = cleanUrl;
    }

    final updated = current.copyWith(
      url: cleanUrl,
      headers: updatedHeaders,
      clearError: true,
    );
    _tasksMap[id] = updated;
    await _db.upsertTask(updated);
    _emitTasks();
    await resumeDownload(id);
  }

  Future<void> pauseAll() async {
    for (final task in _tasksMap.values.toList()) {
      if (task.status == DownloadStatus.downloading ||
          task.status == DownloadStatus.queued ||
          task.status == DownloadStatus.retrying) {
        await pauseDownload(task.id);
      }
    }
    await _syncForegroundNotification(forceImmediate: true);
  }

  Future<void> resumeAll() async {
    final resumable = _tasksMap.values
        .where(
          (t) =>
              t.status == DownloadStatus.paused ||
              t.status == DownloadStatus.failed,
        )
        .toList();
    for (final task in resumable) {
      await resumeDownload(task.id);
    }
  }

  Future<void> clearCompletedHistory() async {
    final completedIds = _tasksMap.values
        .where((t) => t.status == DownloadStatus.completed)
        .map((t) => t.id)
        .toList();
    if (completedIds.isEmpty) return;

    for (final id in completedIds) {
      _tasksMap.remove(id);
      _taskOrder.remove(id);
      await _db.deleteTask(id);
    }
    _emitTasks();
  }

  Future<void> togglePauseResumeAll() async {
    final hasRunning = _tasksMap.values.any(
      (t) =>
          t.status == DownloadStatus.downloading ||
          t.status == DownloadStatus.queued ||
          t.status == DownloadStatus.retrying,
    );

    if (hasRunning) {
      await pauseAll();
    } else {
      await resumeAll();
    }
  }

  Future<void> deleteDownload(String id, {bool deleteFile = false}) async {
    final run = _activeRuns.remove(id);
    if (run != null) {
      run.isCancelled = true;
      run.cancelAll('deleted');
      await run.doneCompleter.future.timeout(
        const Duration(milliseconds: 1200),
        onTimeout: () {},
      );
    }

    final task = _tasksMap.remove(id);
    _taskOrder.remove(id);
    await _db.deleteTask(id);
    await _cleanupPartFiles(id);

    if (deleteFile && task != null) {
      final outFile = File(task.filePath);
      if (await outFile.exists()) {
        try {
          await outFile.delete();
        } catch (_) {}
      }
    }

    _emitTasks();
    await _syncForegroundNotification();
    _scheduleQueue();
  }

  void _scheduleQueue() {
    if (!_hasNetwork) return;
    if (_settings.wifiOnly && !_isOnWifi) return;

    int activeCount = _activeRuns.length;
    if (activeCount >= _settings.maxConcurrentDownloads) return;

    for (final id in _taskOrder.reversed.toList()) {
      if (activeCount >= _settings.maxConcurrentDownloads) break;
      final task = _tasksMap[id];
      if (task != null &&
          task.status == DownloadStatus.queued &&
          !_activeRuns.containsKey(id)) {
        activeCount++;
        unawaited(_executeTask(id));
      }
    }
  }

  Future<void> _executeTask(String id) async {
    var task = _tasksMap[id];
    if (task == null) return;

    final runCtx = _ActiveRunContext();
    _activeRuns[id] = runCtx;

    try {
      final saveDir = Directory(task.saveDirectory);
      if (!await saveDir.exists()) {
        await saveDir.create(recursive: true);
      }

      int consecutiveZeroProgressCycles = 0;
      const int maxAutoRetryCycles = 18;

      while (!runCtx.isPaused && !runCtx.isCancelled) {
        task = _tasksMap[id];
        if (task == null) return;

        final bytesBeforeCycle = task.downloadedBytes;

        task = task.copyWith(
          status: DownloadStatus.downloading,
          clearError: true,
        );
        _tasksMap[id] = task;
        await _db.updateTaskProgress(task);
        _emitTasks();
        await _syncForegroundNotification(forceImmediate: true);

        try {
          // 0. Resolve indirect hosting pages (e.g. MediaFire landing URL -> direct CDN URL + cookies)
          final landing = await _probeService.resolveLandingPage(
            task.url,
            customHeaders: task.headers,
          );
          if (landing.url != task.url) {
            task = task.copyWith(
              url: landing.url,
              headers: landing.extraHeaders,
            );
            _tasksMap[id] = task;
            await _db.upsertTask(task);
          }

          // 1. HLS (.m3u8) concurrent segment downloader
          if (_isHlsUrl(task.url, task.fileName)) {
            await _downloadHlsStream(id, runCtx);
            return;
          }

          // 2. Dual-Track HD Video + Audio (e.g. YouTube 1080p/720p/480p MP4 + M4A Audio -> Native MediaMuxer)
          final muxAudioUrl =
              task.headers[YoutubeExtractorService.metaMuxAudioUrlKey];
          if (muxAudioUrl != null && muxAudioUrl.isNotEmpty) {
            await _downloadAndMuxDualTrack(id, runCtx);
            return;
          }

          // 3. Probe size & Range capability ONLY if totalBytes is still unknown AND no chunks exist yet
          if (task.totalBytes <= 0 && task.chunks.isEmpty) {
            final probeToken = CancelToken();
            runCtx.cancelTokens.add(probeToken);
            var probe = await _probeService.probeUrl(
              task.url,
              customHeaders: task.headers,
              cancelToken: probeToken,
            );
            runCtx.cancelTokens.remove(probeToken);

            if (probe.totalBytes <= 0 &&
                task.headers
                    .containsKey(YoutubeExtractorService.metaSourceUrlKey)) {
              final refreshed = await _tryRefreshExpiredTaskUrl(id, runCtx);
              if (refreshed) {
                task = _tasksMap[id]!;
                final retryToken = CancelToken();
                runCtx.cancelTokens.add(retryToken);
                probe = await _probeService.probeUrl(
                  task.url,
                  customHeaders: task.headers,
                  cancelToken: retryToken,
                );
                runCtx.cancelTokens.remove(retryToken);
              }
            }

            task = _tasksMap[id]!;
            final confirmedRange = probe.supportsRange || task.supportsRange;
            int effectiveChunks = confirmedRange ? task.chunksCount : 1;
            if (_isGoogleVideoUrl(probe.resolvedUrl) && effectiveChunks > 4) {
              effectiveChunks = 4;
            }
            task = task.copyWith(
              url: probe.resolvedUrl.isNotEmpty ? probe.resolvedUrl : task.url,
              totalBytes:
                  probe.totalBytes > 0 ? probe.totalBytes : task.totalBytes,
              supportsRange: confirmedRange,
              chunksCount: effectiveChunks,
            );
            _tasksMap[id] = task;
            await _db.updateTaskProgress(task);
          }

          if (runCtx.isPaused || runCtx.isCancelled) return;

          task = _tasksMap[id]!;
          final hasSavedMultiChunks = task.chunks.isNotEmpty;
          final canMultiThread = hasSavedMultiChunks ||
              (task.supportsRange &&
                  task.chunksCount > 1 &&
                  task.totalBytes > 256 * 1024);

          if (canMultiThread) {
            await _downloadMultiThreaded(id, runCtx);
          } else {
            await _downloadSingleStream(id, runCtx);
          }
          return;
        } catch (cycleErr) {
          if (runCtx.isPaused || runCtx.isCancelled) return;
          await _persistRuntimeProgressSnapshot(id, runCtx);

          if (!_hasNetwork || (_settings.wifiOnly && !_isOnWifi)) {
            rethrow;
          }

          final currentBytes = _tasksMap[id]?.downloadedBytes ?? 0;
          if (currentBytes > bytesBeforeCycle + 16384) {
            // Made real download progress during this cycle -> reset retry counter!
            consecutiveZeroProgressCycles = 0;
            runCtx.urlRefreshAttempted = false;
          } else {
            consecutiveZeroProgressCycles++;
          }

          if (!_isAutoRetryableError(cycleErr) ||
              consecutiveZeroProgressCycles > maxAutoRetryCycles) {
            rethrow;
          }

          // Allow fresh expired-link check after every 3 cycles on long multi-hour downloads
          if (consecutiveZeroProgressCycles % 3 == 0) {
            runCtx.urlRefreshAttempted = false;
          }

          final delaySec = math.min(2 + (consecutiveZeroProgressCycles * 2), 14);
          final retryStateTask = _tasksMap[id]?.copyWith(
            status: DownloadStatus.retrying,
            speedBytesPerSec: 0,
            clearEta: true,
            errorMessage:
                'ضعف مؤقت في استجابة الخادم — جاري الاستئناف تلقائياً خلال $delaySec ث...',
          );
          if (retryStateTask != null) {
            _tasksMap[id] = retryStateTask;
            _emitTasks();
            await _syncForegroundNotification(forceImmediate: true);
          }

          await _cancellableDelay(
            Duration(seconds: delaySec),
            runCtx,
          );
        }
      }
    } catch (e) {
      if (runCtx.isPaused || runCtx.isCancelled) return;
      await _persistRuntimeProgressSnapshot(id, runCtx);
      await _handleTaskFailure(id, e);
    } finally {
      await _persistRuntimeProgressSnapshot(id, runCtx);
      _activeRuns.remove(id);
      if (!runCtx.doneCompleter.isCompleted) {
        runCtx.doneCompleter.complete();
      }
      await _syncForegroundNotification(forceImmediate: true);
      _scheduleQueue();
    }
  }

  Future<void> _cancellableDelay(
    Duration duration,
    _ActiveRunContext runCtx,
  ) async {
    final wake = Completer<void>();
    Future<void> abortHook() async {
      if (!wake.isCompleted) wake.complete();
    }

    runCtx.abortCallbacks.add(abortHook);
    final timer = Timer(duration, () {
      if (!wake.isCompleted) wake.complete();
    });
    try {
      await wake.future;
    } finally {
      timer.cancel();
      runCtx.abortCallbacks.remove(abortHook);
    }
  }

  bool _isAutoRetryableError(Object e) {
    if (e is SocketException || e is HttpException || e is TimeoutException) {
      return true;
    }
    if (e is DioException) {
      final code = e.response?.statusCode;
      if (code == 404 || code == 401) return false;
      return true;
    }
    return true;
  }

  /// Refreshes expired signed CDN links (YouTube, Facebook, TikTok, Instagram, MediaFire)
  /// using the saved original page URL (`X-Zaid-Source-Url`), preserving 100% of downloaded bytes!
  Future<bool> _tryRefreshExpiredTaskUrl(
    String id,
    _ActiveRunContext runCtx,
  ) {
    if (runCtx.inFlightUrlRefresh != null) {
      return runCtx.inFlightUrlRefresh!;
    }
    if (runCtx.urlRefreshAttempted) {
      return Future.value(false);
    }

    final future = _performUrlRefresh(id, runCtx);
    runCtx.inFlightUrlRefresh = future;
    future.whenComplete(() {
      runCtx.inFlightUrlRefresh = null;
    });
    return future;
  }

  Future<bool> _performUrlRefresh(String id, _ActiveRunContext runCtx) async {
    runCtx.urlRefreshAttempted = true;
    final task = _tasksMap[id];
    if (task == null) return false;

    final sourceUrl =
        task.headers[YoutubeExtractorService.metaSourceUrlKey]?.trim() ?? '';
    if (sourceUrl.isEmpty) return false;

    try {
      // 1. Social/Video platforms (YouTube, Facebook, TikTok, Instagram)
      if (SocialPlatform.isSupportedSocialUrl(sourceUrl)) {
        final info = await _mediaExtractor.extractMedia(sourceUrl);
        if (info.qualities.isEmpty) return false;

        final wantedQualityId =
            task.headers[YoutubeExtractorService.metaQualityIdKey];
        final wantsAudio =
            task.headers[YoutubeExtractorService.metaYtIsAudioKey] == '1' ||
                task.category == FileCategory.audio;
        final wantedHeight = int.tryParse(
              task.headers[YoutubeExtractorService.metaYtHeightKey] ?? '',
            ) ??
            0;

        MediaQualityOption? matched;
        if (wantedQualityId != null && wantedQualityId.isNotEmpty) {
          for (final q in info.qualities) {
            if (q.id == wantedQualityId) {
              matched = q;
              break;
            }
          }
        }
        if (matched == null && wantedHeight > 0 && !wantsAudio) {
          for (final q in info.videoQualities) {
            if (q.label.contains('${wantedHeight}p')) {
              matched = q;
              break;
            }
          }
        }
        if (matched == null) {
          final pool =
              wantsAudio ? info.audioQualities : info.videoQualities;
          if (pool.isNotEmpty) matched = pool.first;
        }
        matched ??= info.qualities.first;

        final updatedTask = _tasksMap[id]!.copyWith(
          url: matched.directUrl,
          headers: {
            ..._tasksMap[id]!.headers,
            ...matched.headers,
          },
        );
        _tasksMap[id] = updatedTask;
        await _db.upsertTask(updatedTask);
        return true;
      }

      // 2. Indirect file hosting pages (e.g. MediaFire landing page)
      final resolved = await _probeService.resolveLandingPage(
        sourceUrl,
        customHeaders: task.headers,
      );
      if (resolved.url.isNotEmpty && resolved.url != task.url) {
        final updatedTask = _tasksMap[id]!.copyWith(
          url: resolved.url,
          headers: {
            ..._tasksMap[id]!.headers,
            ...resolved.extraHeaders,
          },
        );
        _tasksMap[id] = updatedTask;
        await _db.upsertTask(updatedTask);
        return true;
      }
    } catch (_) {}

    return false;
  }

  /// Downloads HD MP4 Video + M4A Audio tracks with full Range Pause/Resume support,
  /// then losslessly muxes them into a single MP4 via Android's native MediaMuxer.
  Future<void> _downloadAndMuxDualTrack(
    String id,
    _ActiveRunContext runCtx,
  ) async {
    var task = _tasksMap[id]!;
    final audioSizeMeta = int.tryParse(
          task.headers[YoutubeExtractorService.metaMuxAudioSizeKey] ?? '0',
        ) ??
        0;
    runCtx.muxAudioTotalBytes = audioSizeMeta;

    final videoMergedTemp = File(_videoTrackTempPath(id));
    final audioPartFile = File(_audioTrackTempPath(id));
    runCtx.muxAudioDownloadedBytes =
        await audioPartFile.exists() ? await audioPartFile.length() : 0;

    // Determine exact video track byte length
    int videoTotalBytes =
        (task.totalBytes > audioSizeMeta && audioSizeMeta > 0)
            ? (task.totalBytes - audioSizeMeta)
            : 0;

    if (videoTotalBytes <= 0 && task.chunks.isNotEmpty) {
      int maxEnd = 0;
      for (final c in task.chunks) {
        if (c.endByte > maxEnd) maxEnd = c.endByte;
      }
      if (maxEnd > 0) videoTotalBytes = maxEnd + 1;
    }

    if (videoTotalBytes <= 0) {
      final probe = await _probeService.probeUrl(
        task.url,
        customHeaders: task.headers,
      );
      if (probe.totalBytes <= 0) {
        final refreshed = await _tryRefreshExpiredTaskUrl(id, runCtx);
        if (refreshed) {
          task = _tasksMap[id]!;
          final retryProbe = await _probeService.probeUrl(
            task.url,
            customHeaders: task.headers,
          );
          videoTotalBytes = retryProbe.totalBytes;
        }
      } else {
        videoTotalBytes = probe.totalBytes;
      }
    }

    if (videoTotalBytes > 0 && task.totalBytes <= 0) {
      task = task.copyWith(
        totalBytes: videoTotalBytes + runCtx.muxAudioTotalBytes,
      );
      _tasksMap[id] = task;
      await _db.updateTaskProgress(task);
    }

    // Step 1: Download Video Track (unless already merged on a prior paused run!)
    final videoAlreadyReady = await videoMergedTemp.exists() &&
        (videoTotalBytes <= 0 ||
            await videoMergedTemp.length() == videoTotalBytes);

    if (!videoAlreadyReady) {
      if (videoTotalBytes > 256 * 1024) {
        await _downloadMultiThreaded(
          id,
          runCtx,
          overrideTargetTotalBytes: videoTotalBytes,
          overrideMergedOutputFile: videoMergedTemp,
          maxWorkersCap: 4,
        );
      } else {
        await _downloadSingleStream(
          id,
          runCtx,
          overrideTargetFile: videoMergedTemp,
        );
      }
    }

    if (runCtx.isPaused || runCtx.isCancelled) return;
    if (!await videoMergedTemp.exists()) {
      throw Exception('تعذر تجهيز مسار الفيديو للدمج');
    }

    runCtx.muxCompletedVideoBytes = await videoMergedTemp.length();
    runCtx.runtimeChunks.clear();

    // Step 2: Download M4A Audio Track with Range Resume support
    await _downloadAuxAudioTrack(id, runCtx, audioPartFile);
    if (runCtx.isPaused || runCtx.isCancelled) return;

    // Step 3: Lossless native Android MediaMuxer merge (<1s, 0 quality loss)
    task = _tasksMap[id]!.copyWith(
      status: DownloadStatus.merging,
      speedBytesPerSec: 0,
      clearEta: true,
    );
    _tasksMap[id] = task;
    _emitTasks();

    await NativeMediaMuxer.muxVideoAndAudio(
      videoPath: videoMergedTemp.path,
      audioPath: audioPartFile.path,
      outputPath: task.filePath,
    );

    final outFile = File(task.filePath);
    final finalSize =
        await outFile.exists() ? await outFile.length() : task.totalBytes;

    await _cleanupPartFiles(id);

    final completedTask = _tasksMap[id]!.copyWith(
      status: DownloadStatus.completed,
      totalBytes: finalSize,
      downloadedBytes: finalSize,
      chunks: const [],
      speedBytesPerSec: 0,
      clearEta: true,
      completedAt: DateTime.now(),
    );
    _tasksMap[id] = completedTask;
    await _db.replaceChunks(id, const []);
    await _db.upsertTask(completedTask);
    _emitTasks();

    unawaited(NativeFileService.scanMediaFile(completedTask.filePath));
    await _notificationService.showDownloadCompletedNotification(
      completedTask.fileName,
      totalBytes: completedTask.totalBytes,
      filePath: completedTask.filePath,
    );
  }

  Future<void> _downloadAuxAudioTrack(
    String id,
    _ActiveRunContext runCtx,
    File audioPartFile,
  ) async {
    for (int attempt = 1; attempt <= 3; attempt++) {
      if (runCtx.isPaused || runCtx.isCancelled) return;

      final task = _tasksMap[id]!;
      final audioUrl =
          task.headers[YoutubeExtractorService.metaMuxAudioUrlKey] ?? '';
      if (audioUrl.isEmpty) {
        throw Exception('رابط مسار الصوت المرافق غير متوفر');
      }
      final audioUa = task.headers[YoutubeExtractorService.metaMuxAudioUaKey] ??
          task.headers['User-Agent'] ??
          _defaultUserAgent;

      int existingBytes =
          await audioPartFile.exists() ? await audioPartFile.length() : 0;
      if (runCtx.muxAudioTotalBytes > 0 &&
          existingBytes >= runCtx.muxAudioTotalBytes) {
        runCtx.muxAudioDownloadedBytes = existingBytes;
        return;
      }

      final cancelToken = CancelToken();
      runCtx.cancelTokens.add(cancelToken);
      RandomAccessFile? raf;
      final buffer = BytesBuilder(copy: false);

      try {
        final reqHeaders = <String, String>{
          'User-Agent': audioUa,
          'Accept': '*/*',
          'Accept-Encoding': 'identity',
          'Connection': 'keep-alive',
          if (existingBytes > 0) 'Range': 'bytes=$existingBytes-',
        };

        final resp = await _dio.get<ResponseBody>(
          audioUrl,
          cancelToken: cancelToken,
          options: Options(
            responseType: ResponseType.stream,
            headers: reqHeaders,
            validateStatus: (s) =>
                s != null &&
                (s == 200 || s == 206 || s == 416 || s == 403 || s == 410),
          ),
        );

        final code = resp.statusCode ?? 0;
        if (code == 403 || code == 410) {
          await resp.data?.stream.listen((_) {}).cancel();
          final refreshed = await _tryRefreshExpiredTaskUrl(id, runCtx);
          if (refreshed) continue;
          throw Exception('انتهت صلاحية رابط الصوت (HTTP $code)');
        }

        if (code == 416) {
          await resp.data?.stream.listen((_) {}).cancel();
          if (existingBytes > 0) {
            runCtx.muxAudioDownloadedBytes = existingBytes;
            return;
          }
        }

        if (code == 200 && existingBytes > 0) {
          // Server ignored Range and sent from byte 0
          existingBytes = 0;
        }

        final rawLen =
            int.tryParse(resp.headers.value('content-length') ?? '') ?? 0;
        if (rawLen > 0) {
          runCtx.muxAudioTotalBytes = existingBytes + rawLen;
        }

        raf = await audioPartFile.open(
          mode: existingBytes > 0 ? FileMode.append : FileMode.writeOnly,
        );
        int received = existingBytes;
        runCtx.muxAudioDownloadedBytes = received;

        await for (final chunk in resp.data!.stream) {
          if (runCtx.isPaused || runCtx.isCancelled) break;
          buffer.add(chunk);
          received += chunk.length;
          runCtx.muxAudioDownloadedBytes = received;
          runCtx.bytesSinceLastTick += chunk.length;

          if (buffer.length >= _writeBufferThreshold) {
            raf.writeFromSync(buffer.takeBytes());
          }
        }

        if (buffer.isNotEmpty) {
          raf.writeFromSync(buffer.takeBytes());
        }
        await raf.flush();
        await raf.close();
        raf = null;

        if (runCtx.isPaused || runCtx.isCancelled) return;
        if (runCtx.muxAudioTotalBytes <= 0 ||
            received >= runCtx.muxAudioTotalBytes) {
          return;
        }
      } catch (e) {
        if (raf != null) {
          try {
            if (buffer.isNotEmpty) {
              raf.writeFromSync(buffer.takeBytes());
            }
            await raf.flush();
            await raf.close();
          } catch (_) {}
          raf = null;
        }
        if (runCtx.isPaused || runCtx.isCancelled) return;
        if (e is DioException && CancelToken.isCancel(e)) return;
        if (attempt >= 3 || !_hasNetwork) rethrow;
        await Future<void>.delayed(Duration(milliseconds: 800 * attempt));
      } finally {
        runCtx.cancelTokens.remove(cancelToken);
      }
    }
  }

  Future<void> _switchToSingleThreadAtZero(
    String id,
    _ActiveRunContext runCtx,
  ) async {
    runCtx.runtimeChunks.clear();
    runCtx.serverIgnoredRange = false;
    final current = _tasksMap[id];
    if (current == null) return;
    await _cleanupPartFiles(id);
    final fallbackTask = current.copyWith(
      supportsRange: false,
      chunksCount: 1,
      downloadedBytes: 0,
      chunks: const [],
    );
    _tasksMap[id] = fallbackTask;
    await _db.replaceChunks(id, const []);
    await _db.updateTaskProgress(fallbackTask);
    _emitTasks();
  }

  /// REAL High-Speed Multi-threaded Downloader with 256 KB buffered I/O, Dynamic Work-Stealing,
  /// crash-safe Resume, expired-URL auto-refresh, and non-destructive sequential Range step-down.
  Future<void> _downloadMultiThreaded(
    String id,
    _ActiveRunContext runCtx, {
    int? overrideTargetTotalBytes,
    File? overrideMergedOutputFile,
    int? maxWorkersCap,
  }) async {
    var task = _tasksMap[id]!;
    final targetTotalBytes = overrideTargetTotalBytes ?? task.totalBytes;
    runCtx.runtimeChunks.clear();
    runCtx.serverIgnoredRange = false;
    runCtx.throttleToSequential = false;

    final isGoogleVideo = _isGoogleVideoUrl(task.url);
    final effectiveCap = maxWorkersCap ?? (isGoogleVideo ? 4 : 16);
    final desiredChunkCount = task.chunksCount.clamp(2, effectiveCap);

    int initialDiskBytes = 0;

    if (task.chunks.isEmpty) {
      final initial = _buildChunks(
        downloadId: id,
        totalBytes: targetTotalBytes,
        count: desiredChunkCount,
      );
      for (final c in initial) {
        runCtx.runtimeChunks.add(
          _RuntimeChunk(
            id: c.id,
            downloadId: c.downloadId,
            index: c.index,
            startByte: c.startByte,
            endByte: c.endByte,
          ),
        );
      }
      runCtx.nextDynamicChunkIndex = initial.length;
      task = task.copyWith(chunks: initial);
      _tasksMap[id] = task;
      await _db.replaceChunks(id, initial);
    } else {
      // Exact crash-safe resume from actual on-disk .part file sizes
      int maxIdx = -1;
      for (final c in task.chunks) {
        if (c.index > maxIdx) maxIdx = c.index;
        final partFile = File(_partFilePath(id, c.index));
        final diskLen = await partFile.exists() ? await partFile.length() : 0;
        final chunkTotal = c.totalBytes;
        final clampedLen = diskLen.clamp(0, chunkTotal);
        initialDiskBytes += clampedLen;
        runCtx.runtimeChunks.add(
          _RuntimeChunk(
            id: c.id,
            downloadId: c.downloadId,
            index: c.index,
            startByte: c.startByte,
            endByte: c.endByte,
            downloadedBytes: clampedLen,
            isCompleted: clampedLen >= chunkTotal,
          ),
        );
      }
      runCtx.nextDynamicChunkIndex = maxIdx + 1;
      task = task.copyWith(
        downloadedBytes: initialDiskBytes + runCtx.muxAudioDownloadedBytes,
        chunks: runCtx.runtimeChunks.map((rc) => rc.toImmutable()).toList(),
      );
      _tasksMap[id] = task;
      await _db.updateTaskProgress(task);
    }

    _emitTasks();

    final workerCount = desiredChunkCount;
    int activeWorkers = workerCount;
    Object? fatalError;

    // Launch N independent parallel TCP workers with Adaptive Retirement & Work-Stealing
    Future<void> runWorkerLoop(int workerSlot) async {
      try {
        while (!runCtx.isPaused &&
            !runCtx.isCancelled &&
            !runCtx.serverIgnoredRange &&
            fatalError == null) {
          if (runCtx.throttleToSequential && workerSlot > 0) {
            break;
          }

          final chunk = _claimOrStealNextChunk(
            id,
            runCtx,
            allowWorkStealing: !isGoogleVideo &&
                !runCtx.throttleToSequential &&
                activeWorkers > 1,
          );
          if (chunk == null) break;

          try {
            await _downloadSingleRuntimeChunk(
              taskId: id,
              chunk: chunk,
              runCtx: runCtx,
              initialSessionDiskBytes: initialDiskBytes,
            );
          } catch (e) {
            chunk.isAssigned = false;
            if (!runCtx.isPaused &&
                !runCtx.isCancelled &&
                !runCtx.serverIgnoredRange) {
              // CRITICAL: If OTHER workers are still alive and downloading, NEVER kill them!
              // Simply retire this excess/starved socket so the healthy workers pick up this chunk!
              if (activeWorkers > 1 && _isConcurrencyOrRateLimitError(e)) {
                return;
              }

              fatalError ??= e;
              runCtx.cancelAll('worker_error');
            }
            break;
          }
        }
      } finally {
        activeWorkers = math.max(0, activeWorkers - 1);
      }
    }

    await Future.wait(
      List.generate(workerCount, (slot) => runWorkerLoop(slot)),
    );

    // ONLY fall back to single-stream from 0 if server genuinely ignored Range (sent HTTP 200)
    // AND zero prior bytes existed on disk! NEVER wipe already-downloaded progress!
    if (runCtx.serverIgnoredRange &&
        !runCtx.isPaused &&
        !runCtx.isCancelled) {
      final totalSavedBefore = initialDiskBytes;
      if (totalSavedBefore == 0) {
        await _switchToSingleThreadAtZero(id, runCtx);
        await _downloadSingleStream(
          id,
          runCtx,
          overrideTargetFile: overrideMergedOutputFile,
        );
        return;
      } else {
        throw Exception(
          'الخادم رفض طلب الاستئناف الجزئي لهذا الرابط — أعد المحاولة لتجديد الجلسة',
        );
      }
    }

    if (runCtx.isPaused || runCtx.isCancelled) return;
    if (fatalError != null) throw fatalError!;

    _syncRuntimeChunksToTask(id, runCtx);

    final allDone = runCtx.runtimeChunks.every((c) => c.isCompleted);
    if (!allDone) {
      throw Exception('لم تكتمل جميع الأجزاء المتوازية');
    }

    await _mergeRuntimeChunks(
      id,
      runCtx,
      overrideOutputFile: overrideMergedOutputFile,
    );
  }

  bool _isConcurrencyOrRateLimitError(Object e) {
    if (e is SocketException || e is HttpException || e is TimeoutException) {
      return true;
    }
    if (e is DioException) {
      final code = e.response?.statusCode;
      if (code == 408 ||
          code == 429 ||
          code == 500 ||
          code == 502 ||
          code == 503 ||
          code == 504 ||
          code == 403) {
        return true;
      }
      if (e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.sendTimeout ||
          e.type == DioExceptionType.receiveTimeout ||
          e.type == DioExceptionType.connectionError ||
          e.type == DioExceptionType.unknown) {
        return true;
      }
    }
    return false;
  }

  /// Claims an unassigned chunk, or steals half of the slowest active chunk (>1 MB left)
  /// so all N connections stay saturated at 100% peak bandwidth until completion.
  _RuntimeChunk? _claimOrStealNextChunk(
    String taskId,
    _ActiveRunContext runCtx, {
    required bool allowWorkStealing,
  }) {
    // 1. Prefer any incomplete, unassigned chunk first
    for (final c in runCtx.runtimeChunks) {
      if (!c.isCompleted && !c.isAssigned) {
        c.isAssigned = true;
        return c;
      }
    }

    if (!allowWorkStealing) return null;

    // 2. Dynamic Work-Stealing: split the largest remaining active chunk in half!
    if (runCtx.runtimeChunks.length >= 32) return null;

    _RuntimeChunk? victim;
    int maxRem = 0;
    for (final c in runCtx.runtimeChunks) {
      if (!c.isCompleted && c.isAssigned) {
        final rem = c.remainingBytes;
        if (rem >= _minStealRemainingBytes && rem > maxRem) {
          maxRem = rem;
          victim = c;
        }
      }
    }

    if (victim == null) return null;

    final currentPos = victim.startByte + victim.downloadedBytes;
    final splitMid = currentPos + (maxRem ~/ 2);
    if (splitMid <= currentPos || splitMid >= victim.endByte) return null;

    final stolenEnd = victim.endByte;
    victim.endByte = splitMid;

    final newIdx = runCtx.nextDynamicChunkIndex++;
    final stolenChunk = _RuntimeChunk(
      id: '${taskId}_c$newIdx',
      downloadId: taskId,
      index: newIdx,
      startByte: splitMid + 1,
      endByte: stolenEnd,
      downloadedBytes: 0,
      isCompleted: false,
      isAssigned: true,
    );
    runCtx.runtimeChunks.add(stolenChunk);

    // Persist new chunk split immediately to SQLite so Pause/Resume never loses dynamic boundaries!
    _syncRuntimeChunksToTask(taskId, runCtx);
    final updatedTask = _tasksMap[taskId];
    if (updatedTask != null) {
      unawaited(_db.replaceChunks(taskId, updatedTask.chunks));
    }

    return stolenChunk;
  }

  Future<void> _downloadSingleRuntimeChunk({
    required String taskId,
    required _RuntimeChunk chunk,
    required _ActiveRunContext runCtx,
    required int initialSessionDiskBytes,
  }) async {
    int consecutiveStalls = 0;
    const maxConsecutiveStalls = 6;

    while (consecutiveStalls < maxConsecutiveStalls &&
        !runCtx.isPaused &&
        !runCtx.isCancelled &&
        !runCtx.serverIgnoredRange) {
      final task = _tasksMap[taskId];
      if (task == null) return;

      final partFile = File(_partFilePath(taskId, chunk.index));
      final existingLen =
          await partFile.exists() ? await partFile.length() : 0;
      chunk.downloadedBytes = existingLen;
      final bytesAtAttemptStart = existingLen;

      final initialTotal = chunk.totalBytes;
      if (existingLen >= initialTotal) {
        chunk.downloadedBytes = initialTotal;
        chunk.isCompleted = true;
        chunk.isAssigned = false;
        return;
      }

      final rangeStart = chunk.startByte + existingLen;
      final rangeEnd = chunk.endByte;
      final cancelToken = CancelToken();
      runCtx.cancelTokens.add(cancelToken);

      final httpHeaders = _buildHttpHeaders(task.headers);
      httpHeaders['Range'] = 'bytes=$rangeStart-$rangeEnd';

      RandomAccessFile? raf;
      final buffer = BytesBuilder(copy: false);

      try {
        final response = await _dio.get<ResponseBody>(
          task.url,
          cancelToken: cancelToken,
          options: Options(
            responseType: ResponseType.stream,
            headers: httpHeaders,
            validateStatus: (status) =>
                status != null && (status == 206 || status == 200),
          ),
        );

        // Server ignored Range header and sent full 200 body
        if (response.statusCode == 200) {
          await response.data?.stream.listen((_) {}).cancel();
          final currentDiskSum = runCtx.runtimeChunks.fold<int>(
            0,
            (acc, c) => acc + c.downloadedBytes,
          );
          if (initialSessionDiskBytes == 0 && currentDiskSum == 0) {
            if (!runCtx.serverIgnoredRange) {
              runCtx.serverIgnoredRange = true;
              runCtx.cancelAll('server_ignored_range');
            }
            return;
          } else {
            throw Exception('الخادم لم يستجب لطلب الاستئناف الجزئي (HTTP 200)');
          }
        }

        raf = await partFile.open(mode: FileMode.append);
        int localDownloaded = existingLen;

        await for (final data in response.data!.stream) {
          if (runCtx.isPaused ||
              runCtx.isCancelled ||
              runCtx.serverIgnoredRange) {
            break;
          }

          final currentTarget = chunk.totalBytes;
          final remaining = currentTarget - localDownloaded;
          if (remaining <= 0) break;

          final slice =
              data.length > remaining ? data.sublist(0, remaining) : data;
          buffer.add(slice);
          localDownloaded += slice.length;
          chunk.downloadedBytes = localDownloaded;
          runCtx.bytesSinceLastTick += slice.length;

          if (buffer.length >= _writeBufferThreshold) {
            raf.writeFromSync(buffer.takeBytes());
          }
          await _applySpeedLimitIfNeeded(slice.length, runCtx);

          if (localDownloaded >= chunk.totalBytes) {
            cancelToken.cancel('chunk_done');
            break;
          }
        }

        if (buffer.isNotEmpty) {
          raf.writeFromSync(buffer.takeBytes());
        }
        await raf.flush();
        await raf.close();
        raf = null;

        if (runCtx.isPaused ||
            runCtx.isCancelled ||
            runCtx.serverIgnoredRange) {
          return;
        }

        if (localDownloaded >= chunk.totalBytes) {
          chunk.downloadedBytes = chunk.totalBytes;
          chunk.isCompleted = true;
          chunk.isAssigned = false;
          return;
        }

        // Socket closed cleanly (EOF) before range end -> if we got new bytes, reset stall counter!
        if (localDownloaded > bytesAtAttemptStart) {
          consecutiveStalls = 0;
        } else {
          consecutiveStalls++;
        }
      } catch (e) {
        if (raf != null) {
          try {
            if (buffer.isNotEmpty) {
              raf.writeFromSync(buffer.takeBytes());
            }
            await raf.flush();
            await raf.close();
          } catch (_) {}
          raf = null;
        }

        if (chunk.downloadedBytes >= chunk.totalBytes) {
          chunk.downloadedBytes = chunk.totalBytes;
          chunk.isCompleted = true;
          chunk.isAssigned = false;
          return;
        }

        if (runCtx.isPaused ||
            runCtx.isCancelled ||
            runCtx.serverIgnoredRange) {
          return;
        }
        if (e is DioException && CancelToken.isCancel(e)) return;

        if (e is DioException) {
          final code = e.response?.statusCode;
          // Expired signed CDN URL (YouTube, Facebook, TikTok, MediaFire) -> auto-refresh & resume!
          if (code == 403 || code == 410) {
            final refreshed = await _tryRefreshExpiredTaskUrl(taskId, runCtx);
            if (refreshed) {
              consecutiveStalls = 0;
              continue;
            }
          }
          // Server explicitly does not implement Range at initial byte 0 -> switch to single-stream
          if ((code == 416 || code == 501 || code == 400) &&
              initialSessionDiskBytes == 0 &&
              chunk.downloadedBytes == 0) {
            if (!runCtx.serverIgnoredRange) {
              runCtx.serverIgnoredRange = true;
              runCtx.cancelAll('range_unsupported');
            }
            return;
          }
        }

        // If this socket transferred new data before dropping/timing out, reset stall count and reconnect!
        if (chunk.downloadedBytes > bytesAtAttemptStart) {
          consecutiveStalls = 0;
          await _cancellableDelay(const Duration(milliseconds: 500), runCtx);
          continue;
        }

        consecutiveStalls++;
        if (consecutiveStalls >= maxConsecutiveStalls || !_hasNetwork) {
          rethrow;
        }
        await _cancellableDelay(
          Duration(milliseconds: 1200 * consecutiveStalls),
          runCtx,
        );
      } finally {
        runCtx.cancelTokens.remove(cancelToken);
      }
    }

    if (!chunk.isCompleted &&
        !runCtx.isPaused &&
        !runCtx.isCancelled &&
        !runCtx.serverIgnoredRange) {
      throw Exception('تعذر إكمال الجزء رقم ${chunk.index + 1} من التحميل');
    }
  }

  /// Resumable Single-Stream Downloader with progress-resetting automatic reconnection.
  Future<void> _downloadSingleStream(
    String id,
    _ActiveRunContext runCtx, {
    File? overrideTargetFile,
  }) async {
    int consecutiveStalls = 0;
    const maxConsecutiveStalls = 6;

    while (consecutiveStalls < maxConsecutiveStalls &&
        !runCtx.isPaused &&
        !runCtx.isCancelled) {
      var task = _tasksMap[id]!;
      final partFile = File(_partFilePath(id, 0));
      int existingBytes =
          await partFile.exists() ? await partFile.length() : 0;
      final bytesAtAttemptStart = existingBytes;

      final cancelToken = CancelToken();
      runCtx.cancelTokens.add(cancelToken);
      RandomAccessFile? raf;
      final buffer = BytesBuilder(copy: false);

      try {
        final httpHeaders = _buildHttpHeaders(task.headers);
        if (existingBytes > 0) {
          httpHeaders['Range'] = 'bytes=$existingBytes-';
        }

        final response = await _dio.get<ResponseBody>(
          task.url,
          cancelToken: cancelToken,
          options: Options(
            responseType: ResponseType.stream,
            headers: httpHeaders,
            validateStatus: (s) =>
                s != null &&
                (s == 200 || s == 206 || s == 416 || s == 403 || s == 410),
          ),
        );

        final code = response.statusCode ?? 0;

        if (code == 403 || code == 410) {
          await response.data?.stream.listen((_) {}).cancel();
          final refreshed = await _tryRefreshExpiredTaskUrl(id, runCtx);
          if (refreshed) {
            consecutiveStalls = 0;
            continue;
          }
          throw Exception('رفض الخادم الوصول للرابط (HTTP $code)');
        }

        if (code == 416) {
          await response.data?.stream.listen((_) {}).cancel();
          if (existingBytes > 0 &&
              task.totalBytes > 0 &&
              existingBytes >= task.totalBytes) {
            await _finalizeSingleStreamOutput(
              id: id,
              partFile: partFile,
              totalBytes: existingBytes,
              overrideTargetFile: overrideTargetFile,
            );
            return;
          }
          if (await partFile.exists()) await partFile.delete();
          consecutiveStalls++;
          continue;
        }

        if (code == 206 && existingBytes > 0) {
          if (!task.supportsRange) {
            task = task.copyWith(supportsRange: true);
            _tasksMap[id] = task;
          }
        } else if (code == 200 && existingBytes > 0) {
          existingBytes = 0;
          if (task.supportsRange) {
            task = task.copyWith(supportsRange: false);
            _tasksMap[id] = task;
          }
        } else if (code == 200) {
          final acceptRanges =
              response.headers.value('accept-ranges')?.toLowerCase();
          if (acceptRanges == 'bytes' && !task.supportsRange) {
            task = task.copyWith(supportsRange: true);
            _tasksMap[id] = task;
          }
        }

        final contentRange = response.headers.value('content-range');
        final rawLen =
            int.tryParse(response.headers.value('content-length') ?? '') ?? 0;
        int expectedTotal = task.totalBytes;
        if (contentRange != null && contentRange.contains('/')) {
          final totalPart = contentRange.split('/').last.trim();
          expectedTotal = int.tryParse(totalPart) ?? expectedTotal;
        }
        if (rawLen > 0 && expectedTotal <= 0) {
          expectedTotal = existingBytes + rawLen;
        }

        runCtx.singleStreamTotal = expectedTotal;
        runCtx.singleStreamDownloaded = existingBytes;

        raf = await partFile.open(
          mode: existingBytes > 0 ? FileMode.append : FileMode.writeOnly,
        );
        int received = existingBytes;

        await for (final bytes in response.data!.stream) {
          if (runCtx.isPaused || runCtx.isCancelled) break;
          buffer.add(bytes);
          received += bytes.length;
          runCtx.singleStreamDownloaded = received;
          runCtx.bytesSinceLastTick += bytes.length;

          if (buffer.length >= _writeBufferThreshold) {
            raf.writeFromSync(buffer.takeBytes());
          }
          await _applySpeedLimitIfNeeded(bytes.length, runCtx);
        }

        if (buffer.isNotEmpty) {
          raf.writeFromSync(buffer.takeBytes());
        }
        await raf.flush();
        await raf.close();
        raf = null;

        if (runCtx.isPaused || runCtx.isCancelled) return;

        // Verify full expected size arrived before finalizing (guard against premature CDN EOF!)
        if (expectedTotal > 0 && received < expectedTotal) {
          if (received > bytesAtAttemptStart) {
            consecutiveStalls = 0;
          } else {
            consecutiveStalls++;
          }
          continue;
        }

        await _finalizeSingleStreamOutput(
          id: id,
          partFile: partFile,
          totalBytes: received,
          overrideTargetFile: overrideTargetFile,
        );
        return;
      } catch (e) {
        if (raf != null) {
          try {
            if (buffer.isNotEmpty) {
              raf.writeFromSync(buffer.takeBytes());
            }
            await raf.flush();
            await raf.close();
          } catch (_) {}
          raf = null;
        }
        if (runCtx.isPaused || runCtx.isCancelled) return;
        if (e is DioException && CancelToken.isCancel(e)) return;

        final nowLen = await partFile.exists() ? await partFile.length() : 0;
        if (nowLen > bytesAtAttemptStart) {
          consecutiveStalls = 0;
          await _cancellableDelay(const Duration(milliseconds: 600), runCtx);
          continue;
        }

        consecutiveStalls++;
        if (consecutiveStalls >= maxConsecutiveStalls || !_hasNetwork) rethrow;
        await _cancellableDelay(
          Duration(milliseconds: 1200 * consecutiveStalls),
          runCtx,
        );
      } finally {
        runCtx.cancelTokens.remove(cancelToken);
      }
    }
  }

  Future<void> _finalizeSingleStreamOutput({
    required String id,
    required File partFile,
    required int totalBytes,
    File? overrideTargetFile,
  }) async {
    if (overrideTargetFile != null) {
      if (await overrideTargetFile.exists()) {
        await overrideTargetFile.delete();
      }
      try {
        await partFile.rename(overrideTargetFile.path);
      } catch (_) {
        await partFile.copy(overrideTargetFile.path);
        await partFile.delete();
      }
      return;
    }
    await _moveSinglePartToFinal(id, partFile, totalBytes);
  }

  /// Downloads HLS (.m3u8) playlists using concurrent worker threads and resumes intact segments.
  Future<void> _downloadHlsStream(String id, _ActiveRunContext runCtx) async {
    var task = _tasksMap[id]!;
    final cancelToken = CancelToken();
    runCtx.cancelTokens.add(cancelToken);
    var httpHeaders = _buildHttpHeaders(task.headers);

    Response<String> playlistResp;
    try {
      playlistResp = await _dio.get<String>(
        task.url,
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.plain,
          headers: httpHeaders,
        ),
      );
    } on DioException catch (e) {
      final code = e.response?.statusCode;
      if ((code == 403 || code == 410) &&
          await _tryRefreshExpiredTaskUrl(id, runCtx)) {
        task = _tasksMap[id]!;
        httpHeaders = _buildHttpHeaders(task.headers);
        playlistResp = await _dio.get<String>(
          task.url,
          cancelToken: cancelToken,
          options: Options(
            responseType: ResponseType.plain,
            headers: httpHeaders,
          ),
        );
      } else {
        rethrow;
      }
    }

    var baseUri = playlistResp.realUri;
    var content = playlistResp.data ?? '';

    if (content.contains('#EXT-X-STREAM-INF')) {
      final lines = content.split('\n').map((l) => l.trim()).toList();
      String? bestVariant;
      int bestBandwidth = -1;
      for (int i = 0; i < lines.length; i++) {
        if (lines[i].startsWith('#EXT-X-STREAM-INF')) {
          final bwMatch = RegExp(r'BANDWIDTH=(\d+)').firstMatch(lines[i]);
          final bw = int.tryParse(bwMatch?.group(1) ?? '0') ?? 0;
          if (i + 1 < lines.length &&
              lines[i + 1].isNotEmpty &&
              !lines[i + 1].startsWith('#')) {
            if (bw >= bestBandwidth) {
              bestBandwidth = bw;
              bestVariant = lines[i + 1];
            }
          }
        }
      }
      if (bestVariant != null) {
        final variantUri = baseUri.resolve(bestVariant);
        final variantResp = await _dio.get<String>(
          variantUri.toString(),
          cancelToken: cancelToken,
          options: Options(
            responseType: ResponseType.plain,
            headers: httpHeaders,
          ),
        );
        baseUri = variantResp.realUri;
        content = variantResp.data ?? '';
      }
    }

    final segmentUrls = content
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty && !l.startsWith('#'))
        .map((l) => baseUri.resolve(l).toString())
        .toList();

    if (segmentUrls.isEmpty) {
      throw Exception('تعذر استخراج مقاطع البث من ملف m3u8');
    }

    final totalSegments = segmentUrls.length;
    int completedSegments = 0;
    int totalReceivedBytes = 0;
    final pendingIndices = <int>[];

    // Pre-scan already-downloaded segments on disk so Pause/Resume starts instantaneously at exact %!
    for (int i = 0; i < totalSegments; i++) {
      final segFile = File(_partFilePath(id, i));
      if (await segFile.exists()) {
        final len = await segFile.length();
        if (len > 0) {
          completedSegments++;
          totalReceivedBytes += len;
          continue;
        }
      }
      pendingIndices.add(i);
    }

    if (completedSegments > 0) {
      final estimatedTotal =
          ((totalReceivedBytes / completedSegments) * totalSegments).round();
      runCtx.singleStreamDownloaded = totalReceivedBytes;
      runCtx.singleStreamTotal = math.max(estimatedTotal, totalReceivedBytes);
    }

    int cursor = 0;
    final workerCount =
        math.min(math.max(task.chunksCount, 6), math.max(1, pendingIndices.length));

    Future<void> worker() async {
      while (!runCtx.isPaused && !runCtx.isCancelled) {
        if (cursor >= pendingIndices.length) break;
        final segIdx = pendingIndices[cursor++];
        final segFile = File(_partFilePath(id, segIdx));

        for (int segAttempt = 1; segAttempt <= 3; segAttempt++) {
          if (runCtx.isPaused || runCtx.isCancelled) return;
          final segToken = CancelToken();
          runCtx.cancelTokens.add(segToken);
          try {
            final resp = await _dio.get<List<int>>(
              segmentUrls[segIdx],
              cancelToken: segToken,
              options: Options(
                responseType: ResponseType.bytes,
                headers: httpHeaders,
              ),
            );
            final data = resp.data ?? const <int>[];
            await segFile.writeAsBytes(data, flush: true);
            totalReceivedBytes += data.length;
            runCtx.bytesSinceLastTick += data.length;
            await _applySpeedLimitIfNeeded(data.length, runCtx);
            break;
          } catch (_) {
            if (segAttempt >= 3 ||
                runCtx.isPaused ||
                runCtx.isCancelled ||
                !_hasNetwork) {
              rethrow;
            }
            await Future<void>.delayed(
              Duration(milliseconds: 600 * segAttempt),
            );
          } finally {
            runCtx.cancelTokens.remove(segToken);
          }
        }

        completedSegments++;
        final estimatedTotal = completedSegments > 0
            ? ((totalReceivedBytes / completedSegments) * totalSegments).round()
            : totalReceivedBytes;
        runCtx.singleStreamDownloaded = totalReceivedBytes;
        runCtx.singleStreamTotal =
            math.max(estimatedTotal, totalReceivedBytes);
      }
    }

    if (pendingIndices.isNotEmpty) {
      await Future.wait(List.generate(workerCount, (_) => worker()));
    }
    if (runCtx.isPaused || runCtx.isCancelled) return;

    task = _tasksMap[id]!;
    var finalName = task.fileName;
    if (finalName.toLowerCase().endsWith('.m3u8')) {
      finalName = '${finalName.substring(0, finalName.length - 5)}.mp4';
      task = task.copyWith(fileName: finalName);
      _tasksMap[id] = task;
    }

    await _mergeSequentialFiles(id, totalSegments);
  }

  /// Fast 512 KB buffered merge sorted strictly by startByte ASC so dynamically stolen
  /// chunks assemble with 100% byte-exact integrity.
  Future<void> _mergeRuntimeChunks(
    String id,
    _ActiveRunContext runCtx, {
    File? overrideOutputFile,
  }) async {
    var task = _tasksMap[id];
    if (task == null) return;

    if (overrideOutputFile == null) {
      task = task.copyWith(
        status: DownloadStatus.merging,
        speedBytesPerSec: 0,
        clearEta: true,
      );
      _tasksMap[id] = task;
      _emitTasks();
    }

    final sortedChunks = List<_RuntimeChunk>.from(runCtx.runtimeChunks)
      ..sort((a, b) => a.startByte.compareTo(b.startByte));

    final outputFile = overrideOutputFile ?? File(task.filePath);
    if (await outputFile.exists()) {
      await outputFile.delete();
    }

    final outRaf = await outputFile.open(mode: FileMode.writeOnly);
    final readBuf = Uint8List(_mergeBufferSize);
    int totalWritten = 0;

    try {
      for (final chunk in sortedChunks) {
        final expectedLen = chunk.totalBytes;
        if (expectedLen <= 0) continue;

        final partFile = File(_partFilePath(id, chunk.index));
        if (!await partFile.exists()) {
          throw Exception('ملف الجزء رقم ${chunk.index} مفقود أثناء الدمج');
        }

        final inRaf = await partFile.open(mode: FileMode.read);
        int remaining = expectedLen;
        try {
          while (remaining > 0) {
            final toRead = math.min(readBuf.length, remaining);
            final bytesRead = await inRaf.readInto(readBuf, 0, toRead);
            if (bytesRead <= 0) break;
            await outRaf.writeFrom(readBuf, 0, bytesRead);
            remaining -= bytesRead;
            totalWritten += bytesRead;
          }
        } finally {
          await inRaf.close();
        }
      }
      await outRaf.flush();
    } finally {
      await outRaf.close();
    }

    // Delete numbered .part files after merging
    await _cleanupNumberedChunkPartFiles(id);

    if (overrideOutputFile != null) {
      // Caller (_downloadAndMuxDualTrack) will now fetch audio and run MediaMuxer
      return;
    }

    await _cleanupPartFiles(id);

    final completedTask = _tasksMap[id]!.copyWith(
      status: DownloadStatus.completed,
      totalBytes: totalWritten > 0 ? totalWritten : task.totalBytes,
      downloadedBytes: totalWritten > 0 ? totalWritten : task.downloadedBytes,
      speedBytesPerSec: 0,
      clearEta: true,
      completedAt: DateTime.now(),
    );
    _tasksMap[id] = completedTask;
    await _db.upsertTask(completedTask);
    _emitTasks();

    unawaited(NativeFileService.scanMediaFile(completedTask.filePath));
    await _notificationService.showDownloadCompletedNotification(
      completedTask.fileName,
      totalBytes: completedTask.totalBytes,
      filePath: completedTask.filePath,
    );
  }

  Future<void> _mergeSequentialFiles(String id, int partsCount) async {
    var task = _tasksMap[id];
    if (task == null) return;

    task = task.copyWith(
      status: DownloadStatus.merging,
      speedBytesPerSec: 0,
      clearEta: true,
    );
    _tasksMap[id] = task;
    _emitTasks();
    await _syncForegroundNotification(forceImmediate: true);

    final outputFile = File(task.filePath);
    if (await outputFile.exists()) {
      await outputFile.delete();
    }

    final outRaf = await outputFile.open(mode: FileMode.writeOnly);
    final readBuf = Uint8List(_mergeBufferSize);
    int totalWritten = 0;

    try {
      for (int i = 0; i < partsCount; i++) {
        final partFile = File(_partFilePath(id, i));
        if (!await partFile.exists()) {
          throw Exception('ملف الجزء رقم $i مفقود أثناء الدمج');
        }
        final inRaf = await partFile.open(mode: FileMode.read);
        try {
          while (true) {
            final bytesRead = await inRaf.readInto(readBuf);
            if (bytesRead <= 0) break;
            await outRaf.writeFrom(readBuf, 0, bytesRead);
            totalWritten += bytesRead;
          }
        } finally {
          await inRaf.close();
        }
      }
      await outRaf.flush();
    } finally {
      await outRaf.close();
    }

    await _cleanupPartFiles(id);

    final completedTask = _tasksMap[id]!.copyWith(
      status: DownloadStatus.completed,
      totalBytes: totalWritten > 0 ? totalWritten : task.totalBytes,
      downloadedBytes: totalWritten > 0 ? totalWritten : task.downloadedBytes,
      speedBytesPerSec: 0,
      clearEta: true,
      completedAt: DateTime.now(),
    );
    _tasksMap[id] = completedTask;
    await _db.upsertTask(completedTask);
    _emitTasks();

    unawaited(NativeFileService.scanMediaFile(completedTask.filePath));
    await _notificationService.showDownloadCompletedNotification(
      completedTask.fileName,
      totalBytes: completedTask.totalBytes,
      filePath: completedTask.filePath,
    );
  }

  Future<void> _moveSinglePartToFinal(
    String id,
    File partFile,
    int totalBytes,
  ) async {
    final task = _tasksMap[id]!;
    final outFile = File(task.filePath);
    if (await outFile.exists()) {
      await outFile.delete();
    }
    try {
      await partFile.rename(outFile.path);
    } catch (_) {
      await partFile.copy(outFile.path);
      await partFile.delete();
    }

    final completedTask = task.copyWith(
      status: DownloadStatus.completed,
      totalBytes: totalBytes,
      downloadedBytes: totalBytes,
      speedBytesPerSec: 0,
      clearEta: true,
      completedAt: DateTime.now(),
    );
    _tasksMap[id] = completedTask;
    await _db.upsertTask(completedTask);
    _emitTasks();

    unawaited(NativeFileService.scanMediaFile(completedTask.filePath));
    await _notificationService.showDownloadCompletedNotification(
      completedTask.fileName,
      totalBytes: completedTask.totalBytes,
      filePath: completedTask.filePath,
    );
  }

  Future<void> _persistRuntimeProgressSnapshot(
    String id,
    _ActiveRunContext run,
  ) async {
    final task = _tasksMap[id];
    if (task == null || task.status == DownloadStatus.completed) return;

    _syncRuntimeChunksToTask(id, run);
    final synced = _tasksMap[id];
    if (synced == null) return;

    if (synced.chunks.isNotEmpty) {
      await _db.replaceChunks(id, synced.chunks);
    }
    await _db.updateTaskProgress(synced);
  }

  Future<void> _handleTaskFailure(String id, Object error) async {
    final task = _tasksMap[id];
    if (task == null) return;

    if (!_hasNetwork) {
      final retryTask = task.copyWith(
        status: DownloadStatus.retrying,
        speedBytesPerSec: 0,
        clearEta: true,
        errorMessage: 'انقطع الاتصال بالإنترنت، سيتم الاستئناف تلقائياً...',
      );
      _tasksMap[id] = retryTask;
      await _db.updateTaskProgress(retryTask);
    } else if (_settings.wifiOnly && !_isOnWifi) {
      final wifiTask = task.copyWith(
        status: DownloadStatus.waitingForWifi,
        speedBytesPerSec: 0,
        clearEta: true,
      );
      _tasksMap[id] = wifiTask;
      await _db.updateTaskProgress(wifiTask);
    } else {
      final failedTask = task.copyWith(
        status: DownloadStatus.failed,
        speedBytesPerSec: 0,
        clearEta: true,
        errorMessage: _friendlyError(error),
      );
      _tasksMap[id] = failedTask;
      await _db.updateTaskProgress(failedTask);
    }
    _emitTasks();
  }

  void _syncRuntimeChunksToTask(String id, _ActiveRunContext run) {
    final task = _tasksMap[id];
    if (task == null) return;

    if (run.runtimeChunks.isNotEmpty) {
      int sum = 0;
      final sorted = List<_RuntimeChunk>.from(run.runtimeChunks)
        ..sort((a, b) => a.startByte.compareTo(b.startByte));
      final immutableChunks = <DownloadChunk>[];
      for (final rc in sorted) {
        final imm = rc.toImmutable();
        sum += imm.downloadedBytes;
        immutableChunks.add(imm);
      }
      final rawCombined = sum + run.muxAudioDownloadedBytes;
      final monotonicDownloaded = run.serverIgnoredRange
          ? rawCombined
          : math.max(task.downloadedBytes, rawCombined);
      _tasksMap[id] = task.copyWith(
        downloadedBytes: task.totalBytes > 0
            ? monotonicDownloaded.clamp(0, task.totalBytes)
            : monotonicDownloaded,
        chunks: immutableChunks,
      );
    } else if (run.muxCompletedVideoBytes > 0) {
      final combined =
          run.muxCompletedVideoBytes + run.muxAudioDownloadedBytes;
      final combinedTotal = run.muxAudioTotalBytes > 0
          ? (run.muxCompletedVideoBytes + run.muxAudioTotalBytes)
          : math.max(task.totalBytes, combined);
      _tasksMap[id] = task.copyWith(
        downloadedBytes:
            math.max(task.downloadedBytes, combined).clamp(0, combinedTotal),
        totalBytes: combinedTotal,
      );
    } else if (run.singleStreamDownloaded > 0 || run.singleStreamTotal > 0) {
      final nextTotal = run.singleStreamTotal > 0
          ? run.singleStreamTotal
          : math.max(task.totalBytes, run.singleStreamDownloaded);
      final monotonicSingle = task.supportsRange
          ? math.max(task.downloadedBytes, run.singleStreamDownloaded)
          : run.singleStreamDownloaded;
      _tasksMap[id] = task.copyWith(
        downloadedBytes: nextTotal > 0
            ? monotonicSingle.clamp(0, nextTotal)
            : monotonicSingle,
        totalBytes: nextTotal,
      );
    }
  }

  void _onPeriodicTick() {
    if (_activeRuns.isEmpty) return;

    final now = DateTime.now();
    bool anyChanged = false;

    for (final entry in _activeRuns.entries) {
      final id = entry.key;
      final run = entry.value;
      final task = _tasksMap[id];
      if (task == null || task.status != DownloadStatus.downloading) continue;

      _syncRuntimeChunksToTask(id, run);
      final syncedTask = _tasksMap[id]!;

      final elapsedMs = now.difference(run.lastTickTime).inMilliseconds;
      if (elapsedMs <= 0) continue;

      final instantSpeed = (run.bytesSinceLastTick * 1000.0) / elapsedMs;
      final smoothedSpeed = syncedTask.speedBytesPerSec <= 0
          ? instantSpeed
          : (syncedTask.speedBytesPerSec * 0.55) + (instantSpeed * 0.45);

      run.bytesSinceLastTick = 0;
      run.lastTickTime = now;

      int? eta;
      if (smoothedSpeed > 64 &&
          syncedTask.totalBytes > syncedTask.downloadedBytes) {
        eta = ((syncedTask.totalBytes - syncedTask.downloadedBytes) /
                smoothedSpeed)
            .ceil();
      }

      final updated = syncedTask.copyWith(
        speedBytesPerSec: smoothedSpeed,
        etaSeconds: eta,
        clearEta: eta == null,
      );
      _tasksMap[id] = updated;
      anyChanged = true;

      if (now.difference(run.lastDbSyncTime).inSeconds >= 2) {
        run.lastDbSyncTime = now;
        if (updated.chunks.isNotEmpty) {
          unawaited(_db.replaceChunks(id, updated.chunks));
        }
        unawaited(_db.updateTaskProgress(updated));
      }
    }

    if (anyChanged) {
      _emitTasks();
      unawaited(_syncForegroundNotification());
    }
  }

  Future<void> _syncForegroundNotification({
    bool forceImmediate = false,
  }) async {
    final activeTasks = _tokenOrderedTasksWhere(
      (t) =>
          t.status == DownloadStatus.downloading ||
          t.status == DownloadStatus.merging ||
          t.status == DownloadStatus.retrying,
    );

    if (activeTasks.isEmpty) {
      final pausedTasks = _tokenOrderedTasksWhere(
        (t) => t.status == DownloadStatus.paused,
      );
      if (pausedTasks.isNotEmpty) {
        int pTotal = 0;
        int pDone = 0;
        for (final t in pausedTasks) {
          pTotal += t.totalBytes;
          pDone += t.downloadedBytes;
        }
        final pProg = pTotal > 0 ? (pDone / pTotal).clamp(0.0, 1.0) : 0.0;
        await _notificationService.updateActiveDownloadsNotification(
          activeCount: pausedTasks.length,
          overallProgress: pProg,
          totalSpeedBytesPerSec: 0,
          isPausedState: true,
          primaryFileName: pausedTasks.first.fileName,
          downloadedBytes: pDone,
          totalBytes: pTotal,
          forceImmediate: true,
        );
      } else {
        await _notificationService.updateActiveDownloadsNotification(
          activeCount: 0,
          overallProgress: 0,
          totalSpeedBytesPerSec: 0,
          isPausedState: false,
          forceImmediate: true,
        );
      }
      return;
    }

    double sumSpeed = 0;
    int sumTotal = 0;
    int sumDownloaded = 0;
    bool allMerging = true;
    bool allRetrying = true;

    for (final t in activeTasks) {
      sumSpeed += t.speedBytesPerSec;
      sumTotal += t.totalBytes;
      sumDownloaded += t.downloadedBytes;
      if (t.status != DownloadStatus.merging) allMerging = false;
      if (t.status != DownloadStatus.retrying) allRetrying = false;
    }

    int? combinedEta;
    if (sumSpeed > 64 && sumTotal > sumDownloaded) {
      combinedEta = ((sumTotal - sumDownloaded) / sumSpeed).ceil();
    }

    final progress =
        sumTotal > 0 ? (sumDownloaded / sumTotal).clamp(0.0, 1.0) : 0.0;
    await _notificationService.updateActiveDownloadsNotification(
      activeCount: activeTasks.length,
      overallProgress: progress,
      totalSpeedBytesPerSec: sumSpeed,
      isPausedState: false,
      primaryFileName: activeTasks.first.fileName,
      downloadedBytes: sumDownloaded,
      totalBytes: sumTotal,
      etaSeconds: combinedEta,
      isMerging: allMerging,
      isRetrying: allRetrying,
      forceImmediate: forceImmediate,
    );
  }

  List<DownloadTask> _tokenOrderedTasksWhere(
    bool Function(DownloadTask) test,
  ) {
    final result = <DownloadTask>[];
    for (final id in _taskOrder) {
      final t = _tasksMap[id];
      if (t != null && test(t)) {
        result.add(t);
      }
    }
    return result;
  }

  double _calculateOverallProgress() {
    final inProgress =
        _tasksMap.values.where((t) => t.status != DownloadStatus.completed);
    int total = 0;
    int done = 0;
    for (final t in inProgress) {
      total += t.totalBytes;
      done += t.downloadedBytes;
    }
    return total > 0 ? (done / total).clamp(0.0, 1.0) : 0.0;
  }

  void _updateConnectivityFlags(List<ConnectivityResult> results) {
    _hasNetwork = results.isNotEmpty &&
        !results.every((r) => r == ConnectivityResult.none);
    _isOnWifi = results.contains(ConnectivityResult.wifi) ||
        results.contains(ConnectivityResult.ethernet);
  }

  void _onConnectivityChanged(List<ConnectivityResult> results) {
    _updateConnectivityFlags(results);

    if (!_hasNetwork) {
      for (final entry in _activeRuns.entries.toList()) {
        final task = _tasksMap[entry.key];
        if (task != null && task.status == DownloadStatus.downloading) {
          entry.value.cancelAll('offline');
        }
      }
      return;
    }

    if (_settings.wifiOnly && !_isOnWifi) {
      _pauseActiveForWifiWait();
      return;
    }

    bool anyRequeued = false;
    for (final task in _tasksMap.values.toList()) {
      if (task.status == DownloadStatus.retrying ||
          (task.status == DownloadStatus.waitingForWifi &&
              (!_settings.wifiOnly || _isOnWifi))) {
        _tasksMap[task.id] = task.copyWith(
          status: DownloadStatus.queued,
          clearError: true,
        );
        anyRequeued = true;
      }
    }
    if (anyRequeued) {
      _emitTasks();
    }
    _scheduleQueue();
  }

  void _pauseActiveForWifiWait() {
    for (final id in _activeRuns.keys.toList()) {
      final run = _activeRuns[id];
      if (run != null) {
        run.isPaused = true;
        _syncRuntimeChunksToTask(id, run);
        run.cancelAll('wifi_only');
      }
      final task = _tasksMap[id];
      if (task != null) {
        _tasksMap[id] = task.copyWith(
          status: DownloadStatus.waitingForWifi,
          speedBytesPerSec: 0,
          clearEta: true,
        );
      }
    }
    for (final task in _tasksMap.values.toList()) {
      if (task.status == DownloadStatus.queued) {
        _tasksMap[task.id] = task.copyWith(
          status: DownloadStatus.waitingForWifi,
        );
      }
    }
    _emitTasks();
  }

  void _resumeWifiWaitingTasks() {
    for (final task in _tasksMap.values.toList()) {
      if (task.status == DownloadStatus.waitingForWifi) {
        _tasksMap[task.id] = task.copyWith(status: DownloadStatus.queued);
      }
    }
    _emitTasks();
  }

  List<DownloadChunk> _buildChunks({
    required String downloadId,
    required int totalBytes,
    required int count,
  }) {
    final chunkSize = totalBytes ~/ count;
    final list = <DownloadChunk>[];
    for (int i = 0; i < count; i++) {
      final start = i * chunkSize;
      final end = (i == count - 1)
          ? (totalBytes - 1)
          : ((i + 1) * chunkSize - 1);
      list.add(
        DownloadChunk(
          id: '${downloadId}_c$i',
          downloadId: downloadId,
          index: i,
          startByte: start,
          endByte: end,
        ),
      );
    }
    return list;
  }

  String _partFilePath(String taskId, int index) =>
      p.join(_tempPartsDir!, '$taskId.part$index');

  String _videoTrackTempPath(String taskId) =>
      p.join(_tempPartsDir!, '$taskId.video_track.mp4');

  String _audioTrackTempPath(String taskId) =>
      p.join(_tempPartsDir!, '$taskId.audio_track.m4a');

  Future<void> _cleanupNumberedChunkPartFiles(String taskId) async {
    if (_tempPartsDir == null) return;
    final dir = Directory(_tempPartsDir!);
    if (!await dir.exists()) return;
    await for (final entity in dir.list()) {
      if (entity is File &&
          p.basename(entity.path).startsWith('$taskId.part')) {
        try {
          await entity.delete();
        } catch (_) {}
      }
    }
  }

  Future<void> _cleanupPartFiles(String taskId) async {
    if (_tempPartsDir == null) return;
    final dir = Directory(_tempPartsDir!);
    if (!await dir.exists()) return;
    await for (final entity in dir.list()) {
      final name = p.basename(entity.path);
      if (entity is File &&
          (name.startsWith('$taskId.part') ||
              name == '$taskId.video_track.mp4' ||
              name == '$taskId.audio_track.m4a')) {
        try {
          await entity.delete();
        } catch (_) {}
      }
    }
  }

  Future<String> _resolveUniqueFileName(String dirPath, String fileName) async {
    final dotIdx = fileName.lastIndexOf('.');
    final baseName = dotIdx > 0 ? fileName.substring(0, dotIdx) : fileName;
    final ext = dotIdx > 0 ? fileName.substring(dotIdx) : '';

    var candidate = fileName;
    int counter = 1;
    while (await File(p.join(dirPath, candidate)).exists() ||
        _tasksMap.values.any(
          (t) => t.saveDirectory == dirPath && t.fileName == candidate,
        )) {
      candidate = '$baseName ($counter)$ext';
      counter++;
    }
    return candidate;
  }

  bool _isHlsUrl(String url, String fileName) {
    final lowerUrl = url.toLowerCase();
    return lowerUrl.contains('.m3u8') ||
        fileName.toLowerCase().endsWith('.m3u8');
  }

  String _friendlyError(Object e) {
    if (e is DioException) {
      if (e.response?.statusCode != null) {
        return 'خطأ من الخادم (HTTP ${e.response!.statusCode}) — اضغط استئناف للمحاولة مجدداً';
      }
      if (e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.receiveTimeout) {
        return 'انتهت مهلة الاتصال بالخادم — اضغط استئناف للمتابعة من حيث توقف';
      }
      return 'انقطع الاتصال مؤقتاً — اضغط استئناف للمتابعة من حيث توقف';
    }
    return e.toString().replaceFirst('Exception: ', '');
  }

  void _emitTasks() {
    onTasksUpdated(currentTasks);
  }

  void dispose() {
    _uiTickTimer?.cancel();
    _connectivitySub?.cancel();
  }
}
