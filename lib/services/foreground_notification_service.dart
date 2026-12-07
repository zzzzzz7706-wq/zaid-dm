import 'dart:io';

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
  void onNotificationPressed() {
    // Tapping the notification automatically brings the app to foreground
  }
}

class ForegroundNotificationService {
  ForegroundNotificationService._();
  static final ForegroundNotificationService instance =
      ForegroundNotificationService._();

  static const String actionTogglePause = 'toggle_pause_all';

  void Function()? onTogglePauseAllPressed;
  bool _initialized = false;

  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;

    if (Platform.isAndroid) {
      FlutterForegroundTask.init(
        androidNotificationOptions: AndroidNotificationOptions(
          channelId: 'zaid_dm_foreground_channel',
          channelName: 'خدمة التحميل في الخلفية',
          channelDescription:
              'تعرض تقدم وسرعة التحميلات النشطة في الخلفية لـ Zaid DM',
          channelImportance: NotificationChannelImportance.LOW,
          priority: NotificationPriority.LOW,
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
  }) async {
    if (!Platform.isAndroid) return;

    if (activeCount <= 0 && !isPausedState) {
      if (await FlutterForegroundTask.isRunningService) {
        await FlutterForegroundTask.stopService();
      }
      return;
    }

    final pct = (overallProgress * 100).clamp(0, 100).toStringAsFixed(0);
    final speedStr = Formatters.formatSpeed(totalSpeedBytesPerSec);

    final title = isPausedState
        ? 'Zaid DM • التحميلات متوقفة مؤقتاً'
        : 'جاري تحميل $activeCount ملف ($pct%)';
    final body = isPausedState
        ? 'اضغط استئناف لمواصلة التحميلات'
        : 'السرعة الحالية: $speedStr';
    final buttonText = isPausedState ? 'استئناف' : 'إيقاف مؤقت';

    final buttons = [
      NotificationButton(id: actionTogglePause, text: buttonText),
    ];

    if (await FlutterForegroundTask.isRunningService) {
      await FlutterForegroundTask.updateService(
        notificationTitle: title,
        notificationText: body,
        notificationButtons: buttons,
      );
    } else {
      await FlutterForegroundTask.startService(
        serviceId: 1024,
        notificationTitle: title,
        notificationText: body,
        notificationButtons: buttons,
        callback: startDownloadForegroundCallback,
      );
    }
  }

  Future<void> showDownloadCompletedNotification(String fileName) async {
    if (!Platform.isAndroid) return;
    if (await FlutterForegroundTask.isRunningService) {
      await FlutterForegroundTask.updateService(
        notificationTitle: 'اكتمل التحميل بنجاح ✓',
        notificationText: fileName,
      );
    }
  }

  Future<void> stopForegroundService() async {
    if (!Platform.isAndroid) return;
    if (await FlutterForegroundTask.isRunningService) {
      await FlutterForegroundTask.stopService();
    }
  }
}
