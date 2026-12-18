import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

import '../core/utils/formatters.dart';
import '../data/local/database_helper.dart';
import '../domain/models/app_settings.dart';
import '../domain/models/download_chunk.dart';
import '../domain/models/download_status.dart';
import '../domain/models/download_task.dart';
import '../domain/models/file_category.dart';
import '../extractor/youtube_extractor_service.dart';
import 'foreground_notification_service.dart';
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

  int get totalBytes =>
      endByte >= startByte ? (endByte - startByte + 1) : 0;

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
  int nextDynamicChunkIndex = 0;
  bool isPaused = false;
  bool isCancelled = false;
  bool fallbackToSingle = false;
  int bytesSinceLastTick = 0;
  int singleStreamDownloaded = 0;
  int singleStreamTotal = 0;
  DateTime lastTickTime = DateTime.now();
  DateTime lastDbSyncTime = DateTime.now();

  void cancelAll([String reason = 'cancelled']) {
    for (final token in cancelTokens) {
      if (!token.isCancelled) {
        token.cancel(reason);
      }
    }
    cancelTokens.clear();
    for (final cb in abortCallbacks) {
      unawaited(cb());
    }
    abortCallbacks.clear();
  }
}

class DownloadEngine {
  static const String _defaultUserAgent =
      'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36';
  static const int _writeBufferThreshold = 256 * 1024; // 256 KB buffered disk flush
  static const int _minStealRemainingBytes = 1024 * 1024; // 1 MB threshold for dynamic work-stealing
  static const int _mergeBufferSize = 512 * 1024; // 512 KB merge block size

  final DatabaseHelper _db;
  final UrlProbeService _probeService;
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

  DownloadEngine({
    required DatabaseHelper db,
    required UrlProbeService probeService,
    required ForegroundNotificationService notificationService,
    required this.onTasksUpdated,
  })  : _db = db,
        _probeService = probeService,
        _notificationService = notificationService {
    _dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 20),
        receiveTimeout: const Duration(seconds: 45),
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
        ..connectionTimeout = const Duration(seconds: 20)
        ..idleTimeout = const Duration(seconds: 15);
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
      _tasksMap[task.id] = task;
      _taskOrder.add(task.id);
    }
    _emitTasks();

    final initialConn = await Connectivity().checkConnectivity();
    _updateConnectivityFlags(initialConn);

    _connectivitySub =
        Connectivity().onConnectivityChanged.listen(_onConnectivityChanged);

    _uiTickTimer = Timer.periodic(
      const Duration(milliseconds: 400),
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
    final uniqueFileName = await _resolveUniqueFileName(
      saveDirectory,
      sanitizedName,
    );
    final id = 'dl_${DateTime.now().microsecondsSinceEpoch}';
    final detectedCategory =
        category ?? FileCategory.detect(fileName: uniqueFileName);

    final selectedChunks = !supportsRange
        ? 1
        : (chunksCount ?? _settings.defaultChunks).clamp(1, 16);

    final initialStatus = (_settings.wifiOnly && !_isOnWifi)
        ? DownloadStatus.waitingForWifi
        : DownloadStatus.queued;

    final task = DownloadTask(
      id: id,
      url: url.trim(),
      fileName: uniqueFileName,
      saveDirectory: saveDirectory,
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
      _syncRuntimeChunksToTask(id, run);
      run.cancelAll('paused');
    }

    final latest = _tasksMap[id] ?? task;
    final updated = latest.copyWith(
      status: DownloadStatus.paused,
      speedBytesPerSec: 0,
      clearEta: true,
    );
    _tasksMap[id] = updated;
    await _db.replaceChunks(id, updated.chunks);
    await _db.updateTaskProgress(updated);
    _emitTasks();
    await _syncForegroundNotification();
    _scheduleQueue();
  }

  Future<void> resumeDownload(String id) async {
    final task = _tasksMap[id];
    if (task == null || task.status == DownloadStatus.completed) return;

    final nextStatus = (_settings.wifiOnly && !_isOnWifi)
        ? DownloadStatus.waitingForWifi
        : DownloadStatus.queued;

    final updated = task.copyWith(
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

  Future<void> togglePauseResumeAll() async {
    final hasRunning = _tasksMap.values.any(
      (t) =>
          t.status == DownloadStatus.downloading ||
          t.status == DownloadStatus.queued ||
          t.status == DownloadStatus.retrying,
    );

    if (hasRunning) {
      for (final task in _tasksMap.values.toList()) {
        if (task.status == DownloadStatus.downloading ||
            task.status == DownloadStatus.queued ||
            task.status == DownloadStatus.retrying) {
          await pauseDownload(task.id);
        }
      }
      await _notificationService.updateActiveDownloadsNotification(
        activeCount: 0,
        overallProgress: _calculateOverallProgress(),
        totalSpeedBytesPerSec: 0,
        isPausedState: true,
      );
    } else {
      final pausedList = _tasksMap.values
          .where((t) => t.status == DownloadStatus.paused)
          .toList();
      for (final task in pausedList) {
        await resumeDownload(task.id);
      }
    }
  }

  Future<void> deleteDownload(String id, {bool deleteFile = false}) async {
    final run = _activeRuns.remove(id);
    if (run != null) {
      run.isCancelled = true;
      run.cancelAll('deleted');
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
      task = task.copyWith(
        status: DownloadStatus.downloading,
        clearError: true,
      );
      _tasksMap[id] = task;
      await _db.updateTaskProgress(task);
      _emitTasks();
      await _syncForegroundNotification();

      final saveDir = Directory(task.saveDirectory);
      if (!await saveDir.exists()) {
        await saveDir.create(recursive: true);
      }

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

      final ytVideoId = task.headers[YoutubeExtractorService.metaYtVideoIdKey];

      // 2. YouTube Audio: stream directly via YoutubeExplode resilient multi-client stream first
      if (task.category == FileCategory.audio && ytVideoId != null) {
        try {
          await _downloadViaYoutubeExplodeStream(id, runCtx);
          return;
        } catch (_) {
          if (runCtx.isPaused || runCtx.isCancelled || !_hasNetwork) rethrow;
          await _downloadSingleStream(id, runCtx);
          return;
        }
      }

      // 3. Probe size & Range capability if unknown
      if (task.totalBytes <= 0) {
        final probeToken = CancelToken();
        runCtx.cancelTokens.add(probeToken);
        final probe = await _probeService.probeUrl(
          task.url,
          customHeaders: task.headers,
          cancelToken: probeToken,
        );
        runCtx.cancelTokens.remove(probeToken);

        task = _tasksMap[id]!;
        final confirmedRange = probe.supportsRange && task.chunksCount > 1;
        task = task.copyWith(
          url: probe.resolvedUrl.isNotEmpty ? probe.resolvedUrl : task.url,
          totalBytes: probe.totalBytes,
          supportsRange: confirmedRange,
          chunksCount: confirmedRange ? task.chunksCount : 1,
        );
        _tasksMap[id] = task;
        await _db.updateTaskProgress(task);
      }

      if (runCtx.isPaused || runCtx.isCancelled) return;

      task = _tasksMap[id]!;
      final canMultiThread = task.supportsRange &&
          task.chunksCount > 1 &&
          task.totalBytes > 256 * 1024;

      if (canMultiThread) {
        try {
          await _downloadMultiThreaded(id, runCtx);
          return;
        } catch (_) {
          if (runCtx.isPaused || runCtx.isCancelled || !_hasNetwork) {
            rethrow;
          }
          // Seamless fallback: Range blocked (403/416/etc.) -> Single-thread -> YoutubeExplode stream
          await _switchToSingleThreadFallback(id, runCtx);
          try {
            await _downloadSingleStream(id, runCtx);
            return;
          } catch (_) {
            if (ytVideoId != null && !runCtx.isPaused && !runCtx.isCancelled) {
              await _downloadViaYoutubeExplodeStream(id, runCtx);
              return;
            }
            rethrow;
          }
        }
      } else {
        try {
          await _downloadSingleStream(id, runCtx);
        } catch (_) {
          if (ytVideoId != null &&
              _hasNetwork &&
              !runCtx.isPaused &&
              !runCtx.isCancelled) {
            await _downloadViaYoutubeExplodeStream(id, runCtx);
            return;
          }
          rethrow;
        }
      }
    } catch (e) {
      if (runCtx.isPaused || runCtx.isCancelled) return;
      await _handleTaskFailure(id, e);
    } finally {
      _activeRuns.remove(id);
      await _syncForegroundNotification();
      _scheduleQueue();
    }
  }

  Future<void> _switchToSingleThreadFallback(
    String id,
    _ActiveRunContext runCtx,
  ) async {
    runCtx.runtimeChunks.clear();
    runCtx.fallbackToSingle = false;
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

  /// Resilient direct YoutubeExplode stream fallback (handles androidSdkless/tv/ios/androidVr/androidMusic).
  Future<void> _downloadViaYoutubeExplodeStream(
    String id,
    _ActiveRunContext runCtx,
  ) async {
    var task = _tasksMap[id]!;
    final videoId = task.headers[YoutubeExtractorService.metaYtVideoIdKey];
    if (videoId == null || videoId.isEmpty) {
      throw Exception('معرّف فيديو يوتيوب غير متوفر');
    }
    final desiredTag = int.tryParse(
      task.headers[YoutubeExtractorService.metaYtStreamTagKey] ?? '',
    );
    final desiredHeight = int.tryParse(
      task.headers[YoutubeExtractorService.metaYtHeightKey] ?? '',
    );
    final wantsAudio =
        task.headers[YoutubeExtractorService.metaYtIsAudioKey] == '1' ||
            task.category == FileCategory.audio;

    runCtx.runtimeChunks.clear();
    if (task.chunksCount > 1 || task.chunks.isNotEmpty) {
      task = task.copyWith(
        supportsRange: false,
        chunksCount: 1,
        downloadedBytes: 0,
        chunks: const [],
      );
      _tasksMap[id] = task;
      await _db.replaceChunks(id, const []);
      _emitTasks();
    }

    final yt = YoutubeExplode();
    RandomAccessFile? raf;
    StreamSubscription<List<int>>? streamSub;

    runCtx.abortCallbacks.add(() async {
      await streamSub?.cancel();
      yt.close();
    });

    try {
      final manifest =
          await YoutubeExtractorService.fetchResilientManifest(yt, videoId);
      if (runCtx.isPaused || runCtx.isCancelled) return;

      StreamInfo? chosen;
      final allStreams = <StreamInfo>[
        ...manifest.audioOnly,
        ...manifest.muxed,
        ...manifest.videoOnly,
      ];

      // 1. Exact stream tag match
      if (desiredTag != null) {
        for (final s in allStreams) {
          if (s.tag == desiredTag) {
            chosen = s;
            break;
          }
        }
      }

      // 2. Fallback match by audio/video type + target height
      if (chosen == null) {
        if (wantsAudio && manifest.audioOnly.isNotEmpty) {
          final sortedAudio = manifest.audioOnly.toList()
            ..sort(
              (a, b) =>
                  b.bitrate.bitsPerSecond.compareTo(a.bitrate.bitsPerSecond),
            );
          final mp4Audio = sortedAudio.where(
            (a) => a.container.name.toLowerCase() == 'mp4',
          );
          chosen = mp4Audio.isNotEmpty ? mp4Audio.first : sortedAudio.first;
        } else {
          if (desiredHeight != null && desiredHeight > 0) {
            for (final s in manifest.muxed) {
              if (s.videoResolution.height == desiredHeight) {
                chosen = s;
                break;
              }
            }
            if (chosen == null) {
              for (final s in manifest.videoOnly) {
                if (s.videoResolution.height == desiredHeight) {
                  chosen = s;
                  break;
                }
              }
            }
          }
          if (chosen == null && manifest.muxed.isNotEmpty) {
            final sortedMuxed = manifest.muxed.toList()
              ..sort(
                (a, b) => b.videoResolution.height.compareTo(
                  a.videoResolution.height,
                ),
              );
            chosen = sortedMuxed.first;
          }
          if (chosen == null && manifest.videoOnly.isNotEmpty) {
            chosen = manifest.videoOnly.first;
          }
        }
      }

      if (chosen == null) {
        throw Exception('لم يتوفر بث قابل للتنزيل لهذا المقطع');
      }

      final expectedSize = chosen.size.totalBytes;
      runCtx.singleStreamTotal = expectedSize > 0 ? expectedSize : task.totalBytes;
      runCtx.singleStreamDownloaded = 0;

      final partFile = File(_partFilePath(id, 0));
      if (await partFile.exists()) {
        await partFile.delete();
      }

      raf = await partFile.open(mode: FileMode.writeOnly);
      final buffer = BytesBuilder(copy: false);
      final byteStream = yt.videos.streams.get(chosen);
      int received = 0;

      final completer = Completer<void>();
      streamSub = byteStream.listen(
        (chunk) {
          if (runCtx.isPaused || runCtx.isCancelled) {
            streamSub?.cancel();
            if (!completer.isCompleted) completer.complete();
            return;
          }
          buffer.add(chunk);
          received += chunk.length;
          runCtx.singleStreamDownloaded = received;
          runCtx.bytesSinceLastTick += chunk.length;

          if (buffer.length >= _writeBufferThreshold) {
            raf?.writeFromSync(buffer.takeBytes());
          }
        },
        onDone: () {
          if (!completer.isCompleted) completer.complete();
        },
        onError: (Object err, StackTrace st) {
          if (!completer.isCompleted) completer.completeError(err, st);
        },
        cancelOnError: true,
      );

      await completer.future;

      if (buffer.isNotEmpty) {
        raf.writeFromSync(buffer.takeBytes());
      }
      await raf.flush();
      await raf.close();
      raf = null;

      if (runCtx.isPaused || runCtx.isCancelled) return;

      await _moveSinglePartToFinal(id, partFile, received);
    } finally {
      await streamSub?.cancel();
      if (raf != null) {
        try {
          await raf.close();
        } catch (_) {}
      }
      yt.close();
    }
  }

  /// REAL High-Speed Multi-threaded Downloader with 256 KB buffered I/O + Dynamic Work-Stealing.
  Future<void> _downloadMultiThreaded(
    String id,
    _ActiveRunContext runCtx,
  ) async {
    var task = _tasksMap[id]!;
    runCtx.runtimeChunks.clear();
    runCtx.fallbackToSingle = false;

    if (task.chunks.isEmpty) {
      final initial = _buildChunks(
        downloadId: id,
        totalBytes: task.totalBytes,
        count: task.chunksCount,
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
      int sumDownloaded = 0;
      int maxIdx = -1;
      for (final c in task.chunks) {
        if (c.index > maxIdx) maxIdx = c.index;
        final partFile = File(_partFilePath(id, c.index));
        final diskLen = await partFile.exists() ? await partFile.length() : 0;
        final chunkTotal = c.totalBytes;
        final clampedLen = diskLen.clamp(0, chunkTotal);
        sumDownloaded += clampedLen;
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
        downloadedBytes: sumDownloaded,
        chunks: runCtx.runtimeChunks.map((rc) => rc.toImmutable()).toList(),
      );
      _tasksMap[id] = task;
      await _db.updateTaskProgress(task);
    }

    _emitTasks();

    final workerCount = task.chunksCount.clamp(2, 16);
    Object? fatalError;

    // Launch N independent parallel TCP workers with Dynamic Work-Stealing
    Future<void> runWorkerLoop() async {
      while (!runCtx.isPaused &&
          !runCtx.isCancelled &&
          !runCtx.fallbackToSingle &&
          fatalError == null) {
        final chunk = _claimOrStealNextChunk(id, runCtx);
        if (chunk == null) break;

        try {
          await _downloadSingleRuntimeChunk(
            taskId: id,
            chunk: chunk,
            runCtx: runCtx,
          );
        } catch (e) {
          chunk.isAssigned = false;
          if (!runCtx.isPaused &&
              !runCtx.isCancelled &&
              !runCtx.fallbackToSingle) {
            fatalError ??= e;
            runCtx.cancelAll('worker_error');
          }
          break;
        }
      }
    }

    await Future.wait(List.generate(workerCount, (_) => runWorkerLoop()));

    if (runCtx.fallbackToSingle && !runCtx.isPaused && !runCtx.isCancelled) {
      await _switchToSingleThreadFallback(id, runCtx);
      await _downloadSingleStream(id, runCtx);
      return;
    }

    if (runCtx.isPaused || runCtx.isCancelled) return;
    if (fatalError != null) throw fatalError!;

    _syncRuntimeChunksToTask(id, runCtx);

    final allDone = runCtx.runtimeChunks.every((c) => c.isCompleted);
    if (!allDone) {
      throw Exception('لم تكتمل جميع الأجزاء المتوازية');
    }

    await _mergeRuntimeChunks(id, runCtx);
  }

  /// Claims an unassigned chunk, or steals half of the slowest active chunk (>1 MB left)
  /// so all N connections stay saturated at 100% peak bandwidth until completion.
  _RuntimeChunk? _claimOrStealNextChunk(
    String taskId,
    _ActiveRunContext runCtx,
  ) {
    // 1. Prefer any incomplete, unassigned chunk first
    for (final c in runCtx.runtimeChunks) {
      if (!c.isCompleted && !c.isAssigned) {
        c.isAssigned = true;
        return c;
      }
    }

    // 2. Dynamic Work-Stealing: split the largest remaining active chunk in half!
    if (runCtx.runtimeChunks.length >= 48) return null;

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
    // Dynamically shrink the slow chunk's end boundary; its hot loop honors this immediately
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
    return stolenChunk;
  }

  Future<void> _downloadSingleRuntimeChunk({
    required String taskId,
    required _RuntimeChunk chunk,
    required _ActiveRunContext runCtx,
  }) async {
    int attempt = 0;
    const maxAttempts = 3;

    while (attempt < maxAttempts &&
        !runCtx.isPaused &&
        !runCtx.isCancelled &&
        !runCtx.fallbackToSingle) {
      attempt++;
      final task = _tasksMap[taskId];
      if (task == null) return;

      final partFile = File(_partFilePath(taskId, chunk.index));
      final existingLen =
          await partFile.exists() ? await partFile.length() : 0;
      chunk.downloadedBytes = existingLen;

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

        // Server ignored Range header and sent full 200 body -> immediately fall back to Single-thread
        if (response.statusCode == 200 && task.chunksCount > 1) {
          await response.data?.stream.listen((_) {}).cancel();
          if (!runCtx.fallbackToSingle) {
            runCtx.fallbackToSingle = true;
            runCtx.cancelAll('fallback_single');
          }
          return;
        }

        raf = await partFile.open(mode: FileMode.append);
        int localDownloaded = existingLen;

        await for (final data in response.data!.stream) {
          if (runCtx.isPaused ||
              runCtx.isCancelled ||
              runCtx.fallbackToSingle) {
            break;
          }

          // Re-read dynamic chunk.totalBytes in case a faster worker stole our tail!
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

          if (localDownloaded >= chunk.totalBytes) {
            // Stop socket immediately once we reach our (possibly dynamically shrunk) boundary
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
            runCtx.fallbackToSingle) {
          return;
        }

        if (localDownloaded >= chunk.totalBytes) {
          chunk.downloadedBytes = chunk.totalBytes;
          chunk.isCompleted = true;
          chunk.isAssigned = false;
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

        if (chunk.downloadedBytes >= chunk.totalBytes) {
          chunk.downloadedBytes = chunk.totalBytes;
          chunk.isCompleted = true;
          chunk.isAssigned = false;
          return;
        }

        if (runCtx.isPaused ||
            runCtx.isCancelled ||
            runCtx.fallbackToSingle) {
          return;
        }
        if (e is DioException && CancelToken.isCancel(e)) return;

        if (e is DioException) {
          final code = e.response?.statusCode;
          if (code == 403 || code == 416 || code == 400 || code == 501) {
            if (!runCtx.fallbackToSingle) {
              runCtx.fallbackToSingle = true;
              runCtx.cancelAll('fallback_single');
            }
            return;
          }
        }

        if (attempt >= maxAttempts || !_hasNetwork) {
          rethrow;
        }
        await Future<void>.delayed(Duration(milliseconds: 800 * attempt));
      } finally {
        runCtx.cancelTokens.remove(cancelToken);
      }
    }

    if (!chunk.isCompleted &&
        !runCtx.isPaused &&
        !runCtx.isCancelled &&
        !runCtx.fallbackToSingle) {
      throw Exception('تعذر إكمال الجزء رقم ${chunk.index + 1} من التحميل');
    }
  }

  Future<void> _downloadSingleStream(
    String id,
    _ActiveRunContext runCtx,
  ) async {
    final task = _tasksMap[id]!;
    final partFile = File(_partFilePath(id, 0));
    int existingBytes = await partFile.exists() ? await partFile.length() : 0;

    final cancelToken = CancelToken();
    runCtx.cancelTokens.add(cancelToken);
    RandomAccessFile? raf;
    final buffer = BytesBuilder(copy: false);

    try {
      final httpHeaders = _buildHttpHeaders(task.headers);
      Response<ResponseBody> response;

      if (existingBytes > 0 && task.supportsRange) {
        try {
          response = await _dio.get<ResponseBody>(
            task.url,
            cancelToken: cancelToken,
            options: Options(
              responseType: ResponseType.stream,
              headers: {
                ...httpHeaders,
                'Range': 'bytes=$existingBytes-',
              },
            ),
          );
          if (response.statusCode != 206) {
            await response.data?.stream.listen((_) {}).cancel();
            existingBytes = 0;
            if (await partFile.exists()) await partFile.delete();
            response = await _dio.get<ResponseBody>(
              task.url,
              cancelToken: cancelToken,
              options: Options(
                responseType: ResponseType.stream,
                headers: httpHeaders,
              ),
            );
          }
        } catch (_) {
          existingBytes = 0;
          if (await partFile.exists()) await partFile.delete();
          response = await _dio.get<ResponseBody>(
            task.url,
            cancelToken: cancelToken,
            options: Options(
              responseType: ResponseType.stream,
              headers: httpHeaders,
            ),
          );
        }
      } else {
        existingBytes = 0;
        if (await partFile.exists()) {
          await partFile.delete();
        }
        response = await _dio.get<ResponseBody>(
          task.url,
          cancelToken: cancelToken,
          options: Options(
            responseType: ResponseType.stream,
            headers: httpHeaders,
          ),
        );
      }

      final rawLen =
          int.tryParse(response.headers.value('content-length') ?? '') ?? 0;
      final expectedTotal = rawLen > 0
          ? (existingBytes + rawLen)
          : task.totalBytes;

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
      }

      if (buffer.isNotEmpty) {
        raf.writeFromSync(buffer.takeBytes());
      }
      await raf.flush();
      await raf.close();
      raf = null;

      if (runCtx.isPaused || runCtx.isCancelled) return;

      await _moveSinglePartToFinal(id, partFile, received);
    } finally {
      if (raf != null) {
        try {
          if (buffer.isNotEmpty) {
            raf.writeFromSync(buffer.takeBytes());
          }
          await raf.close();
        } catch (_) {}
      }
      runCtx.cancelTokens.remove(cancelToken);
    }
  }

  /// Downloads HLS (.m3u8) playlists using concurrent worker threads and merges segments.
  Future<void> _downloadHlsStream(String id, _ActiveRunContext runCtx) async {
    var task = _tasksMap[id]!;
    final cancelToken = CancelToken();
    runCtx.cancelTokens.add(cancelToken);
    final httpHeaders = _buildHttpHeaders(task.headers);

    final playlistResp = await _dio.get<String>(
      task.url,
      cancelToken: cancelToken,
      options: Options(
        responseType: ResponseType.plain,
        headers: httpHeaders,
      ),
    );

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
    int nextIndex = 0;

    final workerCount = math.min(math.max(task.chunksCount, 6), totalSegments);

    Future<void> worker() async {
      while (!runCtx.isPaused && !runCtx.isCancelled) {
        final segIdx = nextIndex++;
        if (segIdx >= totalSegments) break;

        final segFile = File(_partFilePath(id, segIdx));
        if (!await segFile.exists() || await segFile.length() == 0) {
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
        } else {
          totalReceivedBytes += await segFile.length();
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

    await Future.wait(List.generate(workerCount, (_) => worker()));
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
    _ActiveRunContext runCtx,
  ) async {
    var task = _tasksMap[id];
    if (task == null) return;

    task = task.copyWith(
      status: DownloadStatus.merging,
      speedBytesPerSec: 0,
      clearEta: true,
    );
    _tasksMap[id] = task;
    _emitTasks();

    final sortedChunks = List<_RuntimeChunk>.from(runCtx.runtimeChunks)
      ..sort((a, b) => a.startByte.compareTo(b.startByte));

    final outputFile = File(task.filePath);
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

    await _notificationService.showDownloadCompletedNotification(
      completedTask.fileName,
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

    await _notificationService.showDownloadCompletedNotification(
      completedTask.fileName,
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

    await _notificationService.showDownloadCompletedNotification(
      completedTask.fileName,
    );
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
      _tasksMap[id] = task.copyWith(
        downloadedBytes: sum,
        chunks: immutableChunks,
      );
    } else if (run.singleStreamDownloaded > 0 || run.singleStreamTotal > 0) {
      _tasksMap[id] = task.copyWith(
        downloadedBytes: run.singleStreamDownloaded,
        totalBytes: run.singleStreamTotal > 0
            ? run.singleStreamTotal
            : math.max(task.totalBytes, run.singleStreamDownloaded),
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
        unawaited(_db.replaceChunks(id, updated.chunks));
        unawaited(_db.updateTaskProgress(updated));
      }
    }

    if (anyChanged) {
      _emitTasks();
      unawaited(_syncForegroundNotification());
    }
  }

  Future<void> _syncForegroundNotification() async {
    final activeTasks = _tasksMap.values
        .where(
          (t) =>
              t.status == DownloadStatus.downloading ||
              t.status == DownloadStatus.merging,
        )
        .toList();

    if (activeTasks.isEmpty) {
      await _notificationService.updateActiveDownloadsNotification(
        activeCount: 0,
        overallProgress: 0,
        totalSpeedBytesPerSec: 0,
        isPausedState: false,
      );
      return;
    }

    double sumSpeed = 0;
    int sumTotal = 0;
    int sumDownloaded = 0;

    for (final t in activeTasks) {
      sumSpeed += t.speedBytesPerSec;
      sumTotal += t.totalBytes;
      sumDownloaded += t.downloadedBytes;
    }

    final progress = sumTotal > 0 ? (sumDownloaded / sumTotal) : 0.0;
    await _notificationService.updateActiveDownloadsNotification(
      activeCount: activeTasks.length,
      overallProgress: progress,
      totalSpeedBytesPerSec: sumSpeed,
      isPausedState: false,
    );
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

  Future<void> _cleanupPartFiles(String taskId) async {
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
        return 'خطأ من الخادم (HTTP ${e.response!.statusCode})';
      }
      if (e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.receiveTimeout) {
        return 'انتهت مهلة الاتصال بالخادم';
      }
      return 'تعذر الاتصال بالشبكة أثناء التحميل';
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
