import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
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

class _ActiveRunContext {
  final List<CancelToken> cancelTokens = [];
  final List<Future<void> Function()> abortCallbacks = [];
  bool isPaused = false;
  bool isCancelled = false;
  int bytesSinceLastTick = 0;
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
      'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36';

  final DatabaseHelper _db;
  final UrlProbeService _probeService;
  final ForegroundNotificationService _notificationService;
  final void Function(List<DownloadTask> tasks) onTasksUpdated;

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 25),
      receiveTimeout: const Duration(seconds: 45),
      followRedirects: true,
      maxRedirects: 8,
      headers: const {
        'User-Agent': _defaultUserAgent,
        'Accept': '*/*',
        'Connection': 'keep-alive',
      },
    ),
  );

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
        _notificationService = notificationService;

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
      const Duration(milliseconds: 450),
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

  /// Builds clean HTTP headers with User-Agent & Accept while stripping internal X-Zaid-* metadata.
  Map<String, String> _buildHttpHeaders(Map<String, String> rawHeaders) {
    final headers = <String, String>{
      'User-Agent': _defaultUserAgent,
      'Accept': '*/*',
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

    final effectiveSupportsRange =
        supportsRange && detectedCategory != FileCategory.audio
            ? true
            : supportsRange;

    final selectedChunks = !effectiveSupportsRange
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
      supportsRange: effectiveSupportsRange,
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
    }

    final updated = task.copyWith(
      status: DownloadStatus.paused,
      speedBytesPerSec: 0,
      clearEta: true,
    );
    _tasksMap[id] = updated;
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

      // 1. HLS (.m3u8) stream handler
      if (_isHlsUrl(task.url, task.fileName)) {
        await _downloadHlsStream(id, runCtx);
        return;
      }

      final ytVideoId = task.headers[YoutubeExtractorService.metaYtVideoIdKey];

      // 2. YouTube Audio streams: stream directly via YoutubeExplode first to avoid 403 Range blocks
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
        } catch (multiErr) {
          if (runCtx.isPaused || runCtx.isCancelled || !_hasNetwork) {
            rethrow;
          }
          // Automatic fallback: multi-part Range rejected (403/416/etc.) -> Single-thread direct download
          await _switchToSingleThreadFallback(id);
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

  Future<void> _switchToSingleThreadFallback(String id) async {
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

  /// Direct extractor stream fallback using YoutubeExplode (eliminates HTTP 403 on YouTube audio & video).
  Future<void> _downloadViaYoutubeExplodeStream(
    String id,
    _ActiveRunContext runCtx,
  ) async {
    var task = _tasksMap[id]!;
    final videoId = task.headers[YoutubeExtractorService.metaYtVideoIdKey];
    if (videoId == null || videoId.isEmpty) {
      throw Exception('معرّف البث غير متوفر');
    }
    final desiredTag = int.tryParse(
      task.headers[YoutubeExtractorService.metaYtStreamTagKey] ?? '',
    );

    // Ensure UI shows single-stream clean state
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
    IOSink? sink;
    StreamSubscription<List<int>>? streamSub;

    runCtx.abortCallbacks.add(() async {
      await streamSub?.cancel();
      yt.close();
    });

    try {
      StreamManifest manifest;
      try {
        manifest = await yt.videos.streams.getManifest(
          videoId,
          ytClients: [
            YoutubeApiClient.androidVr,
            YoutubeApiClient.safari,
          ],
        );
      } catch (_) {
        manifest = await yt.videos.streams.getManifest(videoId);
      }

      if (runCtx.isPaused || runCtx.isCancelled) return;

      StreamInfo? chosen;
      final allStreams = <StreamInfo>[
        ...manifest.audioOnly,
        ...manifest.muxed,
        ...manifest.videoOnly,
      ];

      if (desiredTag != null) {
        for (final s in allStreams) {
          if (s.tag == desiredTag) {
            chosen = s;
            break;
          }
        }
      }

      if (chosen == null) {
        if (task.category == FileCategory.audio &&
            manifest.audioOnly.isNotEmpty) {
          final sortedAudio = manifest.audioOnly.toList()
            ..sort(
              (a, b) =>
                  b.bitrate.bitsPerSecond.compareTo(a.bitrate.bitsPerSecond),
            );
          final mp4Audio = sortedAudio.where(
            (a) => a.container.name.toLowerCase() == 'mp4',
          );
          chosen = mp4Audio.isNotEmpty ? mp4Audio.first : sortedAudio.first;
        } else if (manifest.muxed.isNotEmpty) {
          final sortedMuxed = manifest.muxed.toList()
            ..sort(
              (a, b) => b.videoResolution.height.compareTo(
                a.videoResolution.height,
              ),
            );
          chosen = sortedMuxed.first;
        }
      }

      if (chosen == null) {
        throw Exception('تعذر العثور على مسار البث الصوتي المطلوب');
      }

      final expectedSize = chosen.size.totalBytes;
      if (expectedSize > 0) {
        task = _tasksMap[id]!.copyWith(totalBytes: expectedSize);
        _tasksMap[id] = task;
      }

      final partFile = File(_partFilePath(id, 0));
      if (await partFile.exists()) {
        await partFile.delete();
      }

      sink = partFile.openWrite(mode: FileMode.writeOnly);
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
          sink?.add(chunk);
          received += chunk.length;
          runCtx.bytesSinceLastTick += chunk.length;

          final cur = _tasksMap[id];
          if (cur != null) {
            _tasksMap[id] = cur.copyWith(
              totalBytes: expectedSize > 0 ? expectedSize : received,
              downloadedBytes: received,
            );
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

      await sink.flush();
      await sink.close();
      sink = null;

      if (runCtx.isPaused || runCtx.isCancelled) return;

      await _moveSinglePartToFinal(id, partFile, received);
    } finally {
      await streamSub?.cancel();
      if (sink != null) {
        try {
          await sink.close();
        } catch (_) {}
      }
      yt.close();
    }
  }

  Future<void> _downloadMultiThreaded(
    String id,
    _ActiveRunContext runCtx,
  ) async {
    var task = _tasksMap[id]!;
    List<DownloadChunk> chunks = List<DownloadChunk>.from(task.chunks);

    if (chunks.isEmpty || chunks.length != task.chunksCount) {
      chunks = _buildChunks(
        downloadId: id,
        totalBytes: task.totalBytes,
        count: task.chunksCount,
      );
      task = task.copyWith(chunks: chunks);
      _tasksMap[id] = task;
      await _db.replaceChunks(id, chunks);
    } else {
      int sumDownloaded = 0;
      for (int i = 0; i < chunks.length; i++) {
        final partFile = File(_partFilePath(id, chunks[i].index));
        final diskLen = await partFile.exists() ? await partFile.length() : 0;
        final chunkTotal = chunks[i].totalBytes;
        final clampedLen = diskLen.clamp(0, chunkTotal);
        chunks[i] = chunks[i].copyWith(
          downloadedBytes: clampedLen,
          isCompleted: clampedLen >= chunkTotal,
        );
        sumDownloaded += clampedLen;
      }
      task = task.copyWith(
        chunks: chunks,
        downloadedBytes: sumDownloaded,
      );
      _tasksMap[id] = task;
      await _db.updateTaskProgress(task);
    }

    _emitTasks();

    bool fallbackToSingle = false;

    final futures = <Future<void>>[];
    for (int i = 0; i < chunks.length; i++) {
      if (chunks[i].isCompleted) continue;
      futures.add(
        _downloadSingleChunk(
          taskId: id,
          chunkIndex: i,
          runCtx: runCtx,
          onRangeUnsupported: () {
            if (!fallbackToSingle) {
              fallbackToSingle = true;
              runCtx.cancelAll('fallback_single');
            }
          },
        ),
      );
    }

    await Future.wait(futures);

    if (fallbackToSingle && !runCtx.isPaused && !runCtx.isCancelled) {
      await _switchToSingleThreadFallback(id);
      await _downloadSingleStream(id, runCtx);
      return;
    }

    if (runCtx.isPaused || runCtx.isCancelled) return;

    final latestTask = _tasksMap[id];
    if (latestTask == null) return;

    final allDone = latestTask.chunks.every((c) => c.isCompleted);
    if (!allDone) {
      throw Exception('لم تكتمل جميع الأجزاء المتوازية');
    }

    await _mergePartFiles(id);
  }

  Future<void> _downloadSingleChunk({
    required String taskId,
    required int chunkIndex,
    required _ActiveRunContext runCtx,
    required void Function() onRangeUnsupported,
  }) async {
    int attempt = 0;
    const maxAttempts = 3;

    while (attempt < maxAttempts && !runCtx.isPaused && !runCtx.isCancelled) {
      attempt++;
      final task = _tasksMap[taskId];
      if (task == null) return;

      final chunk = task.chunks[chunkIndex];
      final partFile = File(_partFilePath(taskId, chunk.index));
      final existingLen =
          await partFile.exists() ? await partFile.length() : 0;

      if (existingLen >= chunk.totalBytes) {
        _updateChunkState(taskId, chunkIndex, chunk.totalBytes, true);
        return;
      }

      final rangeStart = chunk.startByte + existingLen;
      final rangeEnd = chunk.endByte;
      final cancelToken = CancelToken();
      runCtx.cancelTokens.add(cancelToken);

      final httpHeaders = _buildHttpHeaders(task.headers);
      httpHeaders['Range'] = 'bytes=$rangeStart-$rangeEnd';

      IOSink? sink;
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

        if (response.statusCode == 200 && task.chunks.length > 1) {
          await response.data?.stream.listen((_) {}).cancel();
          onRangeUnsupported();
          return;
        }

        sink = partFile.openWrite(mode: FileMode.append);
        int localDownloaded = existingLen;
        final maxExpected = chunk.totalBytes;

        await for (final data in response.data!.stream) {
          if (runCtx.isPaused || runCtx.isCancelled) break;

          final remaining = maxExpected - localDownloaded;
          if (remaining <= 0) break;

          final slice =
              data.length > remaining ? data.sublist(0, remaining) : data;
          sink.add(slice);
          localDownloaded += slice.length;
          runCtx.bytesSinceLastTick += slice.length;

          _updateChunkState(
            taskId,
            chunkIndex,
            localDownloaded,
            localDownloaded >= maxExpected,
          );
        }

        await sink.flush();
        await sink.close();
        sink = null;

        if (runCtx.isPaused || runCtx.isCancelled) return;

        if (localDownloaded >= maxExpected) {
          _updateChunkState(taskId, chunkIndex, maxExpected, true);
          return;
        }
      } catch (e) {
        if (sink != null) {
          try {
            await sink.flush();
            await sink.close();
          } catch (_) {}
          sink = null;
        }
        if (runCtx.isPaused || runCtx.isCancelled) return;
        if (e is DioException && CancelToken.isCancel(e)) return;

        // Immediately trigger Single-thread fallback if server returned 403 / 416 / 400 on Range request
        if (e is DioException) {
          final code = e.response?.statusCode;
          if (code == 403 || code == 416 || code == 400 || code == 501) {
            onRangeUnsupported();
            return;
          }
        }

        if (attempt >= maxAttempts || !_hasNetwork) {
          rethrow;
        }
        await Future<void>.delayed(Duration(seconds: 1 << attempt));
      } finally {
        runCtx.cancelTokens.remove(cancelToken);
      }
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
    IOSink? sink;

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

      sink = partFile.openWrite(
        mode: existingBytes > 0 ? FileMode.append : FileMode.writeOnly,
      );
      int received = existingBytes;

      await for (final bytes in response.data!.stream) {
        if (runCtx.isPaused || runCtx.isCancelled) break;
        sink.add(bytes);
        received += bytes.length;
        runCtx.bytesSinceLastTick += bytes.length;

        final cur = _tasksMap[id];
        if (cur != null) {
          _tasksMap[id] = cur.copyWith(
            totalBytes: expectedTotal > 0 ? expectedTotal : received,
            downloadedBytes: received,
          );
        }
      }

      await sink.flush();
      await sink.close();
      sink = null;

      if (runCtx.isPaused || runCtx.isCancelled) return;

      await _moveSinglePartToFinal(id, partFile, received);
    } finally {
      if (sink != null) {
        try {
          await sink.close();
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

    final workerCount = math.min(math.max(task.chunksCount, 4), totalSegments);

    Future<void> worker() async {
      while (!runCtx.isPaused && !runCtx.isCancelled) {
        final segIdx = nextIndex++;
        if (segIdx >= totalSegments) break;

        final segFile = File(_partFilePath(id, segIdx));
        if (!await segFile.exists() || await segFile.length() == 0) {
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
          } finally {
            runCtx.cancelTokens.remove(segToken);
          }
        } else {
          totalReceivedBytes += await segFile.length();
        }

        completedSegments++;
        final cur = _tasksMap[id];
        if (cur != null) {
          final estimatedTotal = completedSegments > 0
              ? ((totalReceivedBytes / completedSegments) * totalSegments)
                  .round()
              : totalReceivedBytes;
          _tasksMap[id] = cur.copyWith(
            downloadedBytes: totalReceivedBytes,
            totalBytes: math.max(estimatedTotal, totalReceivedBytes),
          );
        }
      }
    }

    await Future.wait(List.generate(workerCount, (_) => worker()));
    if (runCtx.isPaused || runCtx.isCancelled) return;

    task = _tasksMap[id]!;
    var finalName = task.fileName;
    if (finalName.toLowerCase().endsWith('.m3u8')) {
      finalName = '${finalName.substring(0, finalName.length - 5)}.ts';
      task = task.copyWith(fileName: finalName);
      _tasksMap[id] = task;
    }

    await _mergeSequentialFiles(id, totalSegments);
  }

  Future<void> _mergePartFiles(String id) async {
    final task = _tasksMap[id];
    if (task == null) return;
    await _mergeSequentialFiles(id, task.chunks.length);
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

    final sink = outputFile.openWrite(mode: FileMode.writeOnly);
    int totalWritten = 0;

    try {
      for (int i = 0; i < partsCount; i++) {
        final partFile = File(_partFilePath(id, i));
        if (!await partFile.exists()) {
          throw Exception('ملف الجزء رقم $i مفقود أثناء الدمج');
        }
        await for (final block in partFile.openRead()) {
          sink.add(block);
          totalWritten += block.length;
        }
      }
      await sink.flush();
    } finally {
      await sink.close();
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

  void _updateChunkState(
    String taskId,
    int chunkIndex,
    int downloadedBytes,
    bool completed,
  ) {
    final task = _tasksMap[taskId];
    if (task == null || chunkIndex >= task.chunks.length) return;

    final updatedChunks = List<DownloadChunk>.from(task.chunks);
    updatedChunks[chunkIndex] = updatedChunks[chunkIndex].copyWith(
      downloadedBytes: downloadedBytes,
      isCompleted: completed,
    );

    int totalDownloaded = 0;
    for (final c in updatedChunks) {
      totalDownloaded += c.downloadedBytes;
    }

    _tasksMap[taskId] = task.copyWith(
      chunks: updatedChunks,
      downloadedBytes: totalDownloaded,
    );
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

      final elapsedMs = now.difference(run.lastTickTime).inMilliseconds;
      if (elapsedMs <= 0) continue;

      final instantSpeed = (run.bytesSinceLastTick * 1000.0) / elapsedMs;
      final smoothedSpeed = task.speedBytesPerSec <= 0
          ? instantSpeed
          : (task.speedBytesPerSec * 0.65) + (instantSpeed * 0.35);

      run.bytesSinceLastTick = 0;
      run.lastTickTime = now;

      int? eta;
      if (smoothedSpeed > 64 && task.totalBytes > task.downloadedBytes) {
        eta = ((task.totalBytes - task.downloadedBytes) / smoothedSpeed)
            .ceil();
      }

      final updated = task.copyWith(
        speedBytesPerSec: smoothedSpeed,
        etaSeconds: eta,
        clearEta: eta == null,
      );
      _tasksMap[id] = updated;
      anyChanged = true;

      if (now.difference(run.lastDbSyncTime).inSeconds >= 2) {
        run.lastDbSyncTime = now;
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
      run?.isPaused = true;
      run?.cancelAll('wifi_only');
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
