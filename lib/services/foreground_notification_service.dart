import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_foreground_task/flutter_foreground_task.dart';

import '../core/utils/formatters.dart';

@pragma('vm:entry-point')
void startDownloadForegroundCallback() {
  FlutterForegroundTask.setTaskHandler(_DownloadForegroundTaskHandler());
}

class _DownloadForegroundTaskHandler extends TaskHandler {
  @override
  Future<void> onStart(DateTime timestamp, TaskStarter starter) async {}

  @override
  void onRepeatEvent(DateTime timestamp) {}

  @override
  Future<void> onDestroy(DateTime timestamp, bool isTimeout) async {}

  @override
  void onNotificationButtonPressed(String id) {
    FlutterForegroundTask.sendDataToMain({'action': id});
  }

  @override
  void onNotificationPressed() {}
}

class ForegroundNotificationService {
  ForegroundNotificationService._();
  static final ForegroundNotificationService instance =
      ForegroundNotificationService._();

  static const String actionTogglePause = 'toggle_pause_all';
  static const MethodChannel _nativeNotifChannel =
      MethodChannel('com.zaiddm.app/notifications');

  void Function()? onTogglePauseAllPressed;
  bool _initialized = false;
  DateTime _lastNativeUpdate = DateTime.fromMillisecondsSinceEpoch(0);
  int _highWaterPermille = 0;

  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;

    if (Platform.isAndroid) {
      FlutterForegroundTask.init(
        androidNotificationOptions: AndroidNotificationOptions(
          channelId: 'zaid_dm_progress_rich_v2',
          channelName: 'شريط تقدم التحميل (Zaid DM)',
          channelDescription:
              'يعرض شريط التقدم المخصص والسرعة والحجم والوقت المتبقي في شريط الحالة',
          channelImportance: NotificationChannelImportance.LOW,
          priority: NotificationPriority.LOW,
          onlyAlertOnce: true,
        ),
        iosNotificationOptions: const IOSNotificationOptions(
          showNotification: false,
          playSound: false,
        ),
        foregroundTaskOptions: ForegroundTaskOptions(
          // Use nothing() so FlutterForegroundTask never overwrites our custom RemoteViews notification!
          eventAction: ForegroundTaskEventAction.nothing(),
          autoRunOnBoot: false,
          allowWakeLock: true,
          allowWifiLock: true,
        ),
      );

      FlutterForegroundTask.addTaskDataCallback(_handleTaskData);

      _nativeNotifChannel.setMethodCallHandler((call) async {
        if (call.method == 'onTogglePausePressed') {
          onTogglePauseAllPressed?.call();
        }
      });
    }
  }

  Future<void> requestPermissionsIfNeeded() async {
    if (!Platform.isAndroid) return;
    final perm = await FlutterForegroundTask.checkNotificationPermission();
    if (perm != NotificationPermission.granted) {
      await FlutterForegroundTask.requestNotificationPermission();
    }
  }

  void _handleTaskData(Object data) {
    if (data is Map && data['action'] == actionTogglePause) {
      onTogglePauseAllPressed?.call();
    }
  }

  Future<void> updateActiveDownloadsNotification({
    required int activeCount,
    required double overallProgress,
    required double totalSpeedBytesPerSec,
    required bool isPausedState,
    String? primaryFileName,
    int downloadedBytes = 0,
    int totalBytes = 0,
    int? etaSeconds,
    bool isMerging = false,
    bool isRetrying = false,
    bool forceImmediate = false,
  }) async {
    if (!Platform.isAndroid) return;

    if (activeCount <= 0 && !isPausedState) {
      _highWaterPermille = 0;
      if (await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.stopService();
      }
      try {
        await _nativeNotifChannel.invokeMethod<bool>(
          'cancelProgressNotification',
        );
      } catch (_) {}
      return;
    }

    final now = DateTime.now();
    if (!forceImmediate &&
        !isPausedState &&
        now.difference(_lastNativeUpdate).inMilliseconds < 600) {
      return;
    }
    _lastNativeUpdate = now;

    if (downloadedBytes <= 0) {
      _highWaterPermille = 0;
    }

    final rawPermille =
        (overallProgress.clamp(0.0, 1.0) * 1000).round().clamp(0, 1000);
    final permille = activeCount == 1
        ? math.max(_highWaterPermille, rawPermille)
        : rawPermille;
    if (activeCount == 1) {
      _highWaterPermille = permille;
    }

    final pct = (permille / 10.0).toStringAsFixed(1);
    final speedStr = Formatters.formatSpeed(totalSpeedBytesPerSec);
    final downloadedStr = Formatters.formatBytes(downloadedBytes);
    final totalStr =
        totalBytes > 0 ? Formatters.formatBytes(totalBytes) : '';
    final remainingBytes =
        totalBytes > downloadedBytes ? (totalBytes - downloadedBytes) : 0;
    final remainingSizeStr =
        remainingBytes > 0 ? Formatters.formatBytes(remainingBytes) : '';
    final etaStr = etaSeconds != null ? Formatters.formatEta(etaSeconds) : '';

    final displayTitle = (activeCount == 1 && primaryFileName != null)
        ? primaryFileName
        : (primaryFileName != null
            ? '$primaryFileName (+${activeCount - 1})'
            : 'جاري تحميل $activeCount ملفات');

    final String percentText;
    final String metaLine;
    final String speedBadge;

    if (isPausedState) {
      percentText = totalBytes > 0 ? '$pct%' : 'متوقف';
      metaLine = totalBytes > 0
          ? '$downloadedStr / $totalStr • متوقف مؤقتاً'
          : '$downloadedStr • متوقف مؤقتاً';
      speedBadge = 'متوقف';
    } else if (isMerging) {
      percentText = '100%';
      metaLine = 'جاري دمج الأجزاء وحفظ الملف...';
      speedBadge = 'دمج ⚡';
    } else if (isRetrying) {
      // Keep exact determinate progress steady — NEVER switch to coiling indeterminate bar!
      percentText = totalBytes > 0 ? '$pct%' : 'اتصال...';
      metaLine = totalBytes > 0
          ? '$downloadedStr / $totalStr • إعادة اتصال تلقائي'
          : 'جاري إعادة الاتصال تلقائياً...';
      speedBadge = 'استئناف...';
    } else {
      percentText = totalBytes > 0 ? '$pct%' : 'مباشر';
      final parts = <String>[
        totalBytes > 0 ? '$downloadedStr / $totalStr' : downloadedStr,
        if (remainingSizeStr.isNotEmpty) 'متبقي $remainingSizeStr',
        if (etaStr.isNotEmpty) etaStr,
      ];
      metaLine = parts.join(' • ');
      speedBadge = '⚡ $speedStr';
    }

    final buttonText = isPausedState ? 'استئناف' : 'إيقاف مؤقت';

    // Ensure background foreground service (WakeLock + WifiLock) is running
    if (!isPausedState && !(await FlutterForegroundTask.isRunningService)) {
      await FlutterForegroundTask.startService(
        serviceId: 1024,
        notificationTitle: displayTitle,
        notificationText: metaLine,
        callback: startDownloadForegroundCallback,
      );
    } else if (isPausedState && await FlutterForegroundTask.isRunningService) {
      await FlutterForegroundTask.stopService();
    }

    // Only use indeterminate animation when totalBytes is completely unknown (0) and actively streaming
    final useIndeterminate =
        !isPausedState && !isRetrying && !isMerging && totalBytes <= 0;

    try {
      await _nativeNotifChannel.invokeMethod<bool>(
        'updateProgressNotification',
        {
          'title': displayTitle,
          'percentText': percentText,
          'metaLine': metaLine,
          'speedText': speedBadge,
          'progressPermille': isMerging ? 1000 : permille,
          'indeterminate': useIndeterminate,
          'isPaused': isPausedState,
          'buttonText': buttonText,
        },
      );
    } catch (_) {}
  }

  Future<void> showDownloadCompletedNotification(
    String fileName, {
    int totalBytes = 0,
    String? filePath,
  }) async {
    if (!Platform.isAndroid) return;
    _highWaterPermille = 0;
    try {
      await _nativeNotifChannel.invokeMethod<bool>(
        'showCompletedNotification',
        {
          'fileName': fileName,
          'sizeText': totalBytes > 0 ? Formatters.formatBytes(totalBytes) : '',
          'filePath': filePath,
        },
      );
    } catch (_) {}
  }

  Future<void> stopForegroundService() async {
    if (!Platform.isAndroid) return;
    _highWaterPermille = 0;
    if (await FlutterForegroundTask.isRunningService) {
      await FlutterForegroundTask.stopService();
    }
    try {
      await _nativeNotifChannel.invokeMethod<bool>(
        'cancelProgressNotification',
      );
    } catch (_) {}
  }
}
