import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_theme.dart';
import '../../core/utils/formatters.dart';
import '../../domain/models/download_chunk.dart';
import '../../domain/models/download_status.dart';
import '../../domain/models/download_task.dart';
import '../../domain/models/file_category.dart';
import '../../extractor/youtube_extractor_service.dart';
import '../../services/native_file_service.dart';
import '../providers/app_providers.dart';
import 'task_details_sheet.dart';

class DownloadCard extends ConsumerWidget {
  final DownloadTask task;

  const DownloadCard({super.key, required this.task});

  String _extractFormatBadge(String fileName) {
    final dot = fileName.lastIndexOf('.');
    if (dot > 0 && dot < fileName.length - 1) {
      final ext = fileName.substring(dot + 1).trim().toUpperCase();
      if (ext.length <= 5) return ext;
    }
    return task.category.arabicLabel;
  }

  Future<void> _openCompletedFile(BuildContext context) async {
    final file = File(task.filePath);
    if (!await file.exists()) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('الملف غير موجود في المسار: ${task.filePath}'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
      return;
    }

    final opened = await NativeFileService.openFile(task.filePath);
    if (!opened && context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content:
              Text('لا يوجد تطبيق مناسب على جهازك لفتح هذا النوع من الملفات'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  Future<void> _shareCompletedFile(BuildContext context) async {
    final file = File(task.filePath);
    if (!await file.exists()) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('الملف لم يعد موجوداً في ذاكرة الجهاز'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
      return;
    }
    await NativeFileService.shareFile(task.filePath);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final isCompleted = task.status == DownloadStatus.completed;
    final remainingBytes = task.totalBytes > task.downloadedBytes
        ? (task.totalBytes - task.downloadedBytes)
        : 0;
    final formatBadge = _extractFormatBadge(task.fileName);

    return RepaintBoundary(
      child: Card(
        margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(22),
          side: BorderSide(
            color: task.status == DownloadStatus.downloading
                ? theme.colorScheme.primary.withValues(alpha: 0.38)
                : (isCompleted
                    ? Colors.green.withValues(alpha: 0.30)
                    : theme.colorScheme.outlineVariant.withValues(
                        alpha: isDark ? 0.25 : 0.45,
                      )),
            width: task.status == DownloadStatus.downloading ? 1.25 : 0.9,
          ),
        ),
        child: InkWell(
          onTap: isCompleted
              ? () => _openCompletedFile(context)
              : () => TaskDetailsSheet.show(context, task.id),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 13, 12, 13),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Header Row: Category Badge | File Name & Status | Control Button & Menu
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildCategoryAvatar(formatBadge),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            task.fileName,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w800,
                              fontSize: 14.2,
                              height: 1.25,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              _buildStatusBadge(theme, task.status),
                              if (!isCompleted && task.supportsRange)
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 7,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: theme.colorScheme.primary
                                        .withValues(alpha: 0.10),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    task.chunks.length > 1
                                        ? '${task.chunks.length} قنوات متوازية ⚡'
                                        : (task.chunksCount > 1
                                            ? '${task.chunksCount} قنوات متوازية ⚡'
                                            : 'استئناف آمن ✓'),
                                    style: TextStyle(
                                      fontSize: 10.4,
                                      fontWeight: FontWeight.w800,
                                      color: theme.colorScheme.primary,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 4),
                    if (!isCompleted) _buildPrimaryActionButton(context, ref),
                    _buildMoreMenu(context, ref, isCompleted),
                  ],
                ),

                const SizedBox(height: 12),

                // Pro Custom-Engineered 1DM Progress Cockpit (100% Lock-Step Bar + Counter!)
                _Pro1DmProgressCockpit(
                  task: task,
                  remainingBytes: remainingBytes,
                ),

                // Completed File Action Bar: Open / Install APK + Share
                if (isCompleted) ...[
                  const SizedBox(height: 11),
                  Row(
                    children: [
                      Expanded(
                        flex: 3,
                        child: FilledButton.tonalIcon(
                          style: FilledButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(vertical: 10),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          onPressed: () => _openCompletedFile(context),
                          icon: Icon(
                            task.category == FileCategory.apk
                                ? Icons.install_mobile_rounded
                                : (task.category == FileCategory.video ||
                                        task.category == FileCategory.audio
                                    ? Icons.play_arrow_rounded
                                    : Icons.open_in_new_rounded),
                            size: 19,
                          ),
                          label: Text(
                            task.category == FileCategory.apk
                                ? 'تثبيت التطبيق'
                                : (task.category == FileCategory.video ||
                                        task.category == FileCategory.audio
                                    ? 'تشغيل / فتح الملف'
                                    : 'فتح الملف'),
                            style: const TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 13,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        flex: 2,
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(vertical: 10),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          onPressed: () => _shareCompletedFile(context),
                          icon: const Icon(Icons.share_rounded, size: 17),
                          label: const Text(
                            'مشاركة',
                            style: TextStyle(
                              fontWeight: FontWeight.w800,
                              fontSize: 12.5,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],

                // Error / Auto-Retry Banner
                if (task.errorMessage != null &&
                    task.errorMessage!.isNotEmpty) ...[
                  const SizedBox(height: 9),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: task.status == DownloadStatus.retrying
                          ? Colors.orange.withValues(alpha: 0.14)
                          : theme.colorScheme.errorContainer
                              .withValues(alpha: 0.45),
                      borderRadius: BorderRadius.circular(11),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          task.status == DownloadStatus.retrying
                              ? Icons.autorenew_rounded
                              : Icons.error_outline_rounded,
                          size: 16,
                          color: task.status == DownloadStatus.retrying
                              ? Colors.orange.shade800
                              : theme.colorScheme.error,
                        ),
                        const SizedBox(width: 7),
                        Expanded(
                          child: Text(
                            task.errorMessage!,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: task.status == DownloadStatus.retrying
                                  ? Colors.orange.shade800
                                  : theme.colorScheme.error,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildCategoryAvatar(String formatBadge) {
    return SizedBox(
      width: 50,
      height: 52,
      child: Stack(
        alignment: Alignment.topCenter,
        children: [
          Container(
            width: 48,
            height: 46,
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [
                  task.category.color.withValues(alpha: 0.24),
                  task.category.color.withValues(alpha: 0.08),
                ],
                begin: Alignment.topRight,
                end: Alignment.bottomLeft,
              ),
              borderRadius: BorderRadius.circular(15),
              border: Border.all(
                color: task.category.color.withValues(alpha: 0.28),
              ),
            ),
            child: Icon(
              task.category.icon,
              color: task.category.color,
              size: 25,
            ),
          ),
          Positioned(
            bottom: 0,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
              decoration: BoxDecoration(
                color: task.category.color,
                borderRadius: BorderRadius.circular(6),
                boxShadow: [
                  BoxShadow(
                    color: task.category.color.withValues(alpha: 0.3),
                    blurRadius: 4,
                    offset: const Offset(0, 1),
                  ),
                ],
              ),
              child: Text(
                formatBadge,
                style: const TextStyle(
                  fontSize: 9.2,
                  fontWeight: FontWeight.w900,
                  color: Colors.white,
                  letterSpacing: 0.3,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMoreMenu(
    BuildContext context,
    WidgetRef ref,
    bool isCompleted,
  ) {
    return PopupMenuButton<String>(
      tooltip: 'خيارات إضافية',
      padding: EdgeInsets.zero,
      icon: const Icon(Icons.more_vert_rounded, size: 21),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      onSelected: (action) {
        switch (action) {
          case 'open':
            _openCompletedFile(context);
            break;
          case 'share':
            _shareCompletedFile(context);
            break;
          case 'details':
            TaskDetailsSheet.show(context, task.id);
            break;
          case 'copy_url':
            final url =
                task.headers[YoutubeExtractorService.metaSourceUrlKey] ??
                    task.url;
            Clipboard.setData(ClipboardData(text: url));
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('تم نسخ رابط التحميل'),
                behavior: SnackBarBehavior.floating,
              ),
            );
            break;
          case 'delete':
            _confirmDelete(context, ref);
            break;
        }
      },
      itemBuilder: (ctx) => [
        if (isCompleted) ...[
          const PopupMenuItem(
            value: 'open',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.open_in_new_rounded),
              title: Text('فتح الملف'),
            ),
          ),
          const PopupMenuItem(
            value: 'share',
            child: ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.share_rounded),
              title: Text('مشاركة الملف'),
            ),
          ),
        ],
        PopupMenuItem(
          value: 'details',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.tune_rounded),
            title: Text(
              isCompleted
                  ? 'تفاصيل ومسار الملف'
                  : 'تفاصيل الأجزاء وتجديد الرابط',
            ),
          ),
        ),
        const PopupMenuItem(
          value: 'copy_url',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.copy_rounded),
            title: Text('نسخ رابط المصدر'),
          ),
        ),
        const PopupMenuDivider(),
        PopupMenuItem(
          value: 'delete',
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              Icons.delete_outline_rounded,
              color: Theme.of(ctx).colorScheme.error,
            ),
            title: Text(
              'حذف التحميل',
              style: TextStyle(
                color: Theme.of(ctx).colorScheme.error,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildStatusBadge(ThemeData theme, DownloadStatus status) {
    Color bg;
    Color fg;
    switch (status) {
      case DownloadStatus.downloading:
      case DownloadStatus.merging:
        bg = theme.colorScheme.primaryContainer;
        fg = theme.colorScheme.onPrimaryContainer;
        break;
      case DownloadStatus.completed:
        bg = Colors.green.withValues(alpha: 0.16);
        fg = Colors.green.shade700;
        break;
      case DownloadStatus.failed:
        bg = theme.colorScheme.errorContainer;
        fg = theme.colorScheme.onErrorContainer;
        break;
      case DownloadStatus.waitingForWifi:
      case DownloadStatus.retrying:
        bg = Colors.orange.withValues(alpha: 0.18);
        fg = Colors.orange.shade800;
        break;
      case DownloadStatus.paused:
      case DownloadStatus.queued:
        bg = theme.colorScheme.surfaceContainerHighest;
        fg = theme.colorScheme.onSurfaceVariant;
        break;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2.5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(7),
      ),
      child: Text(
        status.arabicLabel,
        style: TextStyle(
          fontSize: 10.6,
          fontWeight: FontWeight.w800,
          color: fg,
        ),
      ),
    );
  }

  Widget _buildPrimaryActionButton(BuildContext context, WidgetRef ref) {
    final notifier = ref.read(downloadsProvider.notifier);

    switch (task.status) {
      case DownloadStatus.downloading:
      case DownloadStatus.queued:
      case DownloadStatus.retrying:
        return IconButton.filledTonal(
          visualDensity: VisualDensity.compact,
          tooltip: 'إيقاف مؤقت',
          onPressed: () async {
            if (!task.supportsRange && task.downloadedBytes > 512 * 1024) {
              final proceed = await showDialog<bool>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: const Text('تنبيه الاستئناف'),
                  content: const Text(
                    'خادم هذا الرابط لا يدعم الاستئناف الجزئي (HTTP Range)، وقد يضطر لإعادة التحميل من البداية عند الاستئناف. هل تريد الإيقاف المؤقت رغم ذلك؟',
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('مواصلة التحميل'),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: const Text('إيقاف مؤقت'),
                    ),
                  ],
                ),
              );
              if (proceed != true) return;
            }
            await notifier.pause(task.id);
          },
          icon: const Icon(Icons.pause_rounded, size: 20),
        );
      case DownloadStatus.paused:
      case DownloadStatus.waitingForWifi:
        return IconButton.filled(
          visualDensity: VisualDensity.compact,
          tooltip: 'استئناف',
          onPressed: () => notifier.resume(task.id),
          icon: const Icon(Icons.play_arrow_rounded, size: 20),
        );
      case DownloadStatus.failed:
        return IconButton.filled(
          visualDensity: VisualDensity.compact,
          tooltip: 'إعادة المحاولة',
          onPressed: () => notifier.resume(task.id),
          icon: const Icon(Icons.refresh_rounded, size: 20),
        );
      case DownloadStatus.merging:
        return const Padding(
          padding: EdgeInsets.all(8),
          child: SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2.2),
          ),
        );
      case DownloadStatus.completed:
        return const SizedBox.shrink();
    }
  }

  Future<void> _confirmDelete(BuildContext context, WidgetRef ref) async {
    bool removeDiskFile = task.status == DownloadStatus.completed;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('حذف التحميل'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('هل تريد إزالة "${task.fileName}" من القائمة؟'),
              if (task.status == DownloadStatus.completed) ...[
                const SizedBox(height: 10),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: removeDiskFile,
                  onChanged: (v) =>
                      setDialogState(() => removeDiskFile = v ?? false),
                  title: const Text(
                    'حذف الملف المحمّل من ذاكرة الجهاز أيضاً',
                    style: TextStyle(fontSize: 13.5),
                  ),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('حذف'),
            ),
          ],
        ),
      ),
    );

    if (confirmed == true) {
      await ref
          .read(downloadsProvider.notifier)
          .delete(task.id, deleteFile: removeDiskFile);
    }
  }
}

/// Custom-crafted 1DM Telemetry Cockpit:
/// Uses a SINGLE linear TweenAnimationBuilder + monotonic high-water guard to drive BOTH
/// the sculpted neon bar fill AND the tabular percentage badge in 100% mathematical lock-step
/// (ZERO lag behind counter, ZERO overshoot ahead of counter, ZERO indeterminate coiling!).
class _Pro1DmProgressCockpit extends StatefulWidget {
  final DownloadTask task;
  final int remainingBytes;

  const _Pro1DmProgressCockpit({
    required this.task,
    required this.remainingBytes,
  });

  @override
  State<_Pro1DmProgressCockpit> createState() => _Pro1DmProgressCockpitState();
}

class _Pro1DmProgressCockpitState extends State<_Pro1DmProgressCockpit> {
  double _highWaterProgress = 0.0;

  @override
  void initState() {
    super.initState();
    _highWaterProgress = widget.task.progress.clamp(0.0, 1.0);
  }

  @override
  void didUpdateWidget(covariant _Pro1DmProgressCockpit oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.task.id != widget.task.id ||
        widget.task.downloadedBytes == 0) {
      _highWaterProgress = widget.task.progress.clamp(0.0, 1.0);
    } else {
      final next = widget.task.progress.clamp(0.0, 1.0);
      if (next > _highWaterProgress) {
        _highWaterProgress = next;
      }
    }
  }

  LinearGradient _resolveBarGradient(DownloadStatus status) {
    switch (status) {
      case DownloadStatus.completed:
        return AppTheme.completedGradient;
      case DownloadStatus.retrying:
      case DownloadStatus.waitingForWifi:
        return const LinearGradient(
          colors: [Color(0xFFD97706), Color(0xFFF59E0B), Color(0xFFFBBF24)],
        );
      case DownloadStatus.paused:
      case DownloadStatus.queued:
        return const LinearGradient(
          colors: [Color(0xFF475569), Color(0xFF64748B), Color(0xFF94A3B8)],
        );
      case DownloadStatus.failed:
        return const LinearGradient(
          colors: [Color(0xFFB91C1C), Color(0xFFEF4444)],
        );
      case DownloadStatus.downloading:
      case DownloadStatus.merging:
        return const LinearGradient(
          colors: [Color(0xFF0047FF), Color(0xFF0088FF), Color(0xFF00E0FF)],
        );
    }
  }

  Color _resolveAccentColor(ThemeData theme, DownloadStatus status) {
    switch (status) {
      case DownloadStatus.completed:
        return const Color(0xFF10B981);
      case DownloadStatus.retrying:
      case DownloadStatus.waitingForWifi:
        return const Color(0xFFF59E0B);
      case DownloadStatus.failed:
        return theme.colorScheme.error;
      case DownloadStatus.paused:
      case DownloadStatus.queued:
        return const Color(0xFF64748B);
      case DownloadStatus.downloading:
      case DownloadStatus.merging:
        return theme.colorScheme.primary;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final task = widget.task;
    final status = task.status;
    final isCompleted = status == DownloadStatus.completed;
    final isMerging = status == DownloadStatus.merging;
    final targetProgress =
        isCompleted || isMerging ? 1.0 : _highWaterProgress.clamp(0.0, 1.0);
    final accent = _resolveAccentColor(theme, status);

    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: isDark
            ? const Color(0xFF0E151F).withValues(alpha: 0.72)
            : const Color(0xFFF2F6FC),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: accent.withValues(alpha: isDark ? 0.24 : 0.18),
          width: 0.9,
        ),
      ),
      child: TweenAnimationBuilder<double>(
        key: ValueKey<String>(task.id),
        tween: Tween<double>(end: targetProgress),
        duration: const Duration(milliseconds: 230),
        curve: Curves.linear,
        builder: (context, animProg, _) {
          final syncedPct = isCompleted
              ? '100%'
              : (task.totalBytes <= 0 && status == DownloadStatus.downloading
                  ? 'مباشر'
                  : '${(animProg * 100).clamp(0.0, 100.0).toStringAsFixed(1)}%');

          // Synchronize displayed downloaded bytes with animProg when actively downloading so numbers & bar match 1:1
          final syncedBytes = (task.totalBytes > 0 && !isCompleted)
              ? (task.totalBytes * animProg).round().clamp(
                    0,
                    task.totalBytes,
                  )
              : task.downloadedBytes;

          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Top Telemetry Row: Downloaded / Total + Speed & ETA + Exact Synchronized % Pill
              Row(
                children: [
                  Expanded(
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 2,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Directionality(
                          textDirection: TextDirection.ltr,
                          child: Text(
                            task.totalBytes > 0
                                ? (isCompleted
                                    ? Formatters.formatBytes(task.totalBytes)
                                    : '${Formatters.formatBytes(math.max(syncedBytes, task.downloadedBytes))} / ${Formatters.formatBytes(task.totalBytes)}')
                                : Formatters.formatBytes(task.downloadedBytes),
                            style: theme.textTheme.labelMedium?.copyWith(
                              fontWeight: FontWeight.w800,
                              fontSize: 12,
                              color: theme.colorScheme.onSurface,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                        if (!isCompleted && widget.remainingBytes > 0)
                          Text(
                            '• متبقي ${Formatters.formatBytes(widget.remainingBytes)}',
                            style: theme.textTheme.labelSmall?.copyWith(
                              fontSize: 10.8,
                              color: theme.colorScheme.onSurfaceVariant,
                              fontWeight: FontWeight.w700,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (status == DownloadStatus.downloading &&
                      task.speedBytesPerSec > 0) ...[
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 7,
                        vertical: 2.5,
                      ),
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.13),
                        borderRadius: BorderRadius.circular(7),
                      ),
                      child: Directionality(
                        textDirection: TextDirection.ltr,
                        child: Text(
                          '⚡ ${Formatters.formatSpeed(task.speedBytesPerSec)}',
                          style: TextStyle(
                            fontSize: 10.8,
                            fontWeight: FontWeight.w900,
                            color: accent,
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                  ],
                  // Synchronized Percentage Badge (driven by the EXACT same animProg!)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2.5,
                    ),
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.16),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Directionality(
                      textDirection: TextDirection.ltr,
                      child: Text(
                        isMerging ? 'دمج...' : syncedPct,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w900,
                          color: accent,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ),
                ],
              ),

              const SizedBox(height: 8),

              // Sculpted Neon Dual-Layer Progress Bar (Strictly Clipped, Zero Overshoot, Zero Coiling!)
              Container(
                height: 13,
                decoration: BoxDecoration(
                  color: isDark
                      ? const Color(0xFF1E293B)
                      : const Color(0xFFDCE5F2),
                  borderRadius: BorderRadius.circular(99),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(99),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final effectiveFraction = (task.totalBytes <= 0 &&
                              status == DownloadStatus.downloading)
                          ? 0.35
                          : animProg.clamp(0.0, 1.0);
                      final exactWidth =
                          constraints.maxWidth * effectiveFraction;

                      return Align(
                        alignment: AlignmentDirectional.centerStart,
                        child: SizedBox(
                          width: exactWidth,
                          height: 13,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              gradient: _resolveBarGradient(status),
                              borderRadius: BorderRadius.circular(99),
                              boxShadow: status == DownloadStatus.downloading
                                  ? [
                                      BoxShadow(
                                        color: accent.withValues(alpha: 0.45),
                                        blurRadius: 8,
                                      ),
                                    ]
                                  : null,
                            ),
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                // Top glass specular sheen (strictly contained inside exactWidth)
                                Align(
                                  alignment: Alignment.topCenter,
                                  child: Container(
                                    height: 4.5,
                                    decoration: BoxDecoration(
                                      gradient: LinearGradient(
                                        begin: Alignment.topCenter,
                                        end: Alignment.bottomCenter,
                                        colors: [
                                          Colors.white.withValues(alpha: 0.34),
                                          Colors.white.withValues(alpha: 0.0),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                                // Leading-edge crisp laser tip indicator at the exact progress point
                                if (!isCompleted && exactWidth >= 10)
                                  Align(
                                    alignment: AlignmentDirectional.centerEnd,
                                    child: Container(
                                      width: 6,
                                      height: 13,
                                      decoration: BoxDecoration(
                                        color:
                                            Colors.white.withValues(alpha: 0.7),
                                        borderRadius: BorderRadius.circular(99),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),

              // Stable Equal-Slot 1DM Parallel Channels LED Bar + ETA footer
              if (!isCompleted &&
                  (task.chunks.length > 1 || task.etaSeconds != null)) ...[
                const SizedBox(height: 7),
                Row(
                  children: [
                    if (task.chunks.length > 1)
                      Expanded(
                        child: _Stable1DmChannelCells(
                          chunks: task.chunks,
                          accent: accent,
                        ),
                      )
                    else
                      const Spacer(),
                    if (status == DownloadStatus.downloading &&
                        task.etaSeconds != null) ...[
                      const SizedBox(width: 8),
                      Text(
                        'الوقت المتبقي: ${Formatters.formatEta(task.etaSeconds)}',
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontSize: 10.5,
                          fontWeight: FontWeight.w800,
                          color: theme.colorScheme.onSurfaceVariant,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}

/// Fixed equal-width 1DM channel cells: never jumps or shifts layout when work-stealing splits ranges!
class _Stable1DmChannelCells extends StatelessWidget {
  final List<DownloadChunk> chunks;
  final Color accent;

  const _Stable1DmChannelCells({
    required this.chunks,
    required this.accent,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // Cap visual LED cells to 16 fixed equal-width slots for crisp, rock-steady 1DM telemetry
    final displayChunks =
        chunks.length <= 16 ? chunks : chunks.sublist(0, 16);

    return SizedBox(
      height: 4.5,
      child: Row(
        children: displayChunks.map((chunk) {
          return Expanded(
            child: Container(
              margin: const EdgeInsets.symmetric(horizontal: 1),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest
                    .withValues(alpha: 0.55),
                borderRadius: BorderRadius.circular(3),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(3),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: FractionallySizedBox(
                    widthFactor: chunk.progress.clamp(0.0, 1.0),
                    heightFactor: 1.0,
                    child: ColoredBox(
                      color: chunk.isCompleted
                          ? const Color(0xFF10B981)
                          : accent.withValues(alpha: 0.85),
                    ),
                  ),
                ),
              ),
            ),
          );
        }).toList(),
      ),
    );
  }
}
