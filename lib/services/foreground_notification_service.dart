import 'dart:io';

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

  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;

    if (Platform.isAndroid) {
      FlutterForegroundTask.init(
        androidNotificationOptions: AndroidNotificationOptions(
          channelId: 'zaid_dm_progress_rich_v2',
          channelName: 'شريط تقدم التحميل (Zaid DM)',
          channelDescription:
              'يعرض شريط التقدم والسرعة والحجم والوقت المتبقي في شريط الحالة',
          channelImportance: NotificationChannelImportance.DEFAULT,
          priority: NotificationPriority.DEFAULT,
          onlyAlertOnce: true,
        ),
        iosNotificationOptions: const IOSNotificationOptions(
          showNotification: false,
          playSound: false,
        ),
        foregroundTaskOptions: ForegroundTaskOptions(
          eventAction: ForegroundTaskEventAction.repeat(5000),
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

    // Throttle progress-bar notification updates to ~750ms so Android SystemUI never drops updates
    final now = DateTime.now();
    if (!forceImmediate &&
        !isPausedState &&
        now.difference(_lastNativeUpdate).inMilliseconds < 750) {
      return;
    }
    _lastNativeUpdate = now;

    final clampedProgress = overallProgress.clamp(0.0, 1.0);
    final permille = (clampedProgress * 1000).round().clamp(0, 1000);
    final pct = (clampedProgress * 100).toStringAsFixed(1);
    final speedStr = Formatters.formatSpeed(totalSpeedBytesPerSec);
    final downloadedStr = Formatters.formatBytes(downloadedBytes);
    final totalStr =
        totalBytes > 0 ? Formatters.formatBytes(totalBytes) : 'غير محدد';
    final remainingBytes =
        totalBytes > downloadedBytes ? (totalBytes - downloadedBytes) : 0;
    final remainingSizeStr =
        remainingBytes > 0 ? Formatters.formatBytes(remainingBytes) : '';
    final etaStr = etaSeconds != null ? Formatters.formatEta(etaSeconds) : '';

    final displayTitle = isPausedState
        ? 'التحميل متوقف مؤقتاً${primaryFileName != null ? " • $primaryFileName" : ""}'
        : (activeCount == 1 && primaryFileName != null
            ? primaryFileName
            : (primaryFileName != null
                ? '$primaryFileName (+${activeCount - 1} ملفات)'
                : 'جاري تحميل $activeCount ملفات'));

    final String subText;
    final String compactLine;
    final String expandedText;

    if (isPausedState) {
      subText = '$pct% • متوقف';
      compactLine = totalBytes > 0
          ? '$downloadedStr / $totalStr • اضغط استئناف للمتابعة'
          : '$downloadedStr • اضغط استئناف للمتابعة';
      expandedText = compactLine;
    } else if (isMerging) {
      subText = 'جاري الدمج...';
      compactLine = 'جاري دمج الأجزاء وحفظ الملف النهائي...';
      expandedText = compactLine;
    } else if (isRetrying) {
      subText = '$pct% • إعادة اتصال تلقائي';
      compactLine =
          'جاري إعادة الاتصال والاستئناف تلقائياً... ($downloadedStr / $totalStr)';
      expandedText = compactLine;
    } else {
      subText = totalBytes > 0 ? '$pct% • $speedStr' : speedStr;
      final remParts = <String>[
        if (remainingSizeStr.isNotEmpty) 'المتبقي $remainingSizeStr',
        if (etaStr.isNotEmpty) etaStr,
      ];
      final remSummary = remParts.join(' • ');
      compactLine = remSummary.isNotEmpty
          ? '$speedStr • $remSummary'
          : '$speedStr • $downloadedStr / $totalStr';
      expandedText = totalBytes > 0
          ? 'المحمّل: $downloadedStr من $totalStr ($pct%)\n'
              'السرعة: $speedStr${remSummary.isNotEmpty ? " • $remSummary" : ""}'
          : 'المحمّل: $downloadedStr • السرعة: $speedStr';
    }

    final buttonText = isPausedState ? 'استئناف' : 'إيقاف مؤقت';

    // Ensure background foreground service (WakeLock + WifiLock) is running
    if (!isPausedState && !(await FlutterForegroundTask.isRunningService)) {
      await FlutterForegroundTask.startService(
        serviceId: 1024,
        notificationTitle: displayTitle,
        notificationText: compactLine,
        notificationButtons: [
          NotificationButton(id: actionTogglePause, text: buttonText),
        ],
        callback: startDownloadForegroundCallback,
      );
    } else if (isPausedState && await FlutterForegroundTask.isRunningService) {
      await FlutterForegroundTask.stopService();
    }

    // Post rich native Android Notification.Builder with horizontal progress bar onto ID 1024
    try {
      await _nativeNotifChannel.invokeMethod<bool>(
        'updateProgressNotification',
        {
          'title': displayTitle,
          'subText': subText,
          'compactLine': compactLine,
          'expandedText': expandedText,
          'progressPermille': permille,
          'indeterminate': isMerging || isRetrying || (totalBytes <= 0 && !isPausedState),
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
