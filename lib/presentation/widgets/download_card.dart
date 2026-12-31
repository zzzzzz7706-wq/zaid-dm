import 'dart:io';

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
          content: Text('لا يوجد تطبيق مناسب على جهازك لفتح هذا النوع من الملفات'),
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
    final pct = (task.progress * 100).clamp(0, 100).toStringAsFixed(1);
    final remainingBytes = task.totalBytes > task.downloadedBytes
        ? (task.totalBytes - task.downloadedBytes)
        : 0;
    final formatBadge = _extractFormatBadge(task.fileName);

    return RepaintBoundary(
      child: Card(
        margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: BorderSide(
            color: task.status == DownloadStatus.downloading
                ? theme.colorScheme.primary.withValues(alpha: 0.35)
                : (isCompleted
                    ? Colors.green.withValues(alpha: 0.28)
                    : theme.colorScheme.outlineVariant.withValues(
                        alpha: isDark ? 0.25 : 0.45,
                      )),
            width: task.status == DownloadStatus.downloading ? 1.2 : 0.9,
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
                // Top Row: File Icon + Format Tag | Title & Badges | Quick Control + 1DM Menu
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
                                        ? '${task.chunks.length} أجزاء ⚡'
                                        : (task.chunksCount > 1
                                            ? '${task.chunksCount} أجزاء ⚡'
                                            : 'استئناف ✓'),
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w800,
                                      color: theme.colorScheme.primary,
                                    ),
                                  ),
                                ),
                              if (!isCompleted && !task.supportsRange)
                                Text(
                                  'بث مباشر',
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: Colors.orange.shade700,
                                    fontWeight: FontWeight.w700,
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

                const SizedBox(height: 13),

                // Professional 1DM Progress Visualizer + Shimmer + Segment Map
                _Pro1DmProgressBar(
                  task: task,
                  percentLabel: isCompleted ? '100%' : '$pct%',
                ),

                if (task.chunks.length > 1 && !isCompleted) ...[
                  const SizedBox(height: 6),
                  _OneDmSegmentMapStrip(chunks: task.chunks),
                ],

                const SizedBox(height: 10),

                // Live Metrics Row: Size / Remaining | Speed Pill & ETA
                Row(
                  children: [
                    Expanded(
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 3,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Directionality(
                            textDirection: TextDirection.ltr,
                            child: Text(
                              task.totalBytes > 0
                                  ? (isCompleted
                                      ? Formatters.formatBytes(task.totalBytes)
                                      : '${Formatters.formatBytes(task.downloadedBytes)} / ${Formatters.formatBytes(task.totalBytes)}')
                                  : Formatters.formatBytes(task.downloadedBytes),
                              style: theme.textTheme.labelMedium?.copyWith(
                                fontWeight: FontWeight.w800,
                                color: theme.colorScheme.onSurface,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                          if (!isCompleted && remainingBytes > 0)
                            Text(
                              '• متبقي ${Formatters.formatBytes(remainingBytes)}',
                              style: theme.textTheme.labelSmall?.copyWith(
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
                    if (task.status == DownloadStatus.downloading) ...[
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 9,
                          vertical: 3.5,
                        ),
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            colors: [
                              theme.colorScheme.primary.withValues(alpha: 0.16),
                              theme.colorScheme.secondary
                                  .withValues(alpha: 0.10),
                            ],
                          ),
                          borderRadius: BorderRadius.circular(9),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.bolt_rounded,
                              size: 14,
                              color: theme.colorScheme.primary,
                            ),
                            const SizedBox(width: 2),
                            Directionality(
                              textDirection: TextDirection.ltr,
                              child: Text(
                                Formatters.formatSpeed(task.speedBytesPerSec),
                                style: theme.textTheme.labelSmall?.copyWith(
                                  fontWeight: FontWeight.w900,
                                  color: theme.colorScheme.primary,
                                  fontFeatures: const [
                                    FontFeature.tabularFigures(),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (task.etaSeconds != null) ...[
                        const SizedBox(width: 7),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 3.5,
                          ),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.surfaceContainerHighest
                                .withValues(alpha: 0.6),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            '⏱ ${Formatters.formatEta(task.etaSeconds)}',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                              fontWeight: FontWeight.w700,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ],
                  ],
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

/// Flagship 1DM-style multi-layered progress bar with live glossy shimmer sweep & integrated % pill.
class _Pro1DmProgressBar extends StatefulWidget {
  final DownloadTask task;
  final String percentLabel;

  const _Pro1DmProgressBar({
    required this.task,
    required this.percentLabel,
  });

  @override
  State<_Pro1DmProgressBar> createState() => _Pro1DmProgressBarState();
}

class _Pro1DmProgressBarState extends State<_Pro1DmProgressBar>
    with SingleTickerProviderStateMixin {
  late final AnimationController _shimmerCtrl;

  @override
  void initState() {
    super.initState();
    _shimmerCtrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1450),
    );
    _syncAnimation();
  }

  @override
  void didUpdateWidget(covariant _Pro1DmProgressBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.task.status != widget.task.status) {
      _syncAnimation();
    }
  }

  void _syncAnimation() {
    final active = widget.task.status == DownloadStatus.downloading ||
        widget.task.status == DownloadStatus.retrying;
    if (active && !_shimmerCtrl.isAnimating) {
      _shimmerCtrl.repeat();
    } else if (!active && _shimmerCtrl.isAnimating) {
      _shimmerCtrl.stop();
    }
  }

  @override
  void dispose() {
    _shimmerCtrl.dispose();
    super.dispose();
  }

  LinearGradient _resolveGradient() {
    switch (widget.task.status) {
      case DownloadStatus.completed:
        return AppTheme.completedGradient;
      case DownloadStatus.retrying:
      case DownloadStatus.waitingForWifi:
        return const LinearGradient(
          colors: [Color(0xFFF59E0B), Color(0xFFF97316)],
        );
      case DownloadStatus.paused:
      case DownloadStatus.queued:
        return const LinearGradient(
          colors: [Color(0xFF64748B), Color(0xFF94A3B8)],
        );
      case DownloadStatus.failed:
        return const LinearGradient(
          colors: [Color(0xFFDC2626), Color(0xFFEF4444)],
        );
      case DownloadStatus.downloading:
      case DownloadStatus.merging:
        return const LinearGradient(
          colors: [Color(0xFF0052FF), Color(0xFF0088FF), Color(0xFF00D4FF)],
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final status = widget.task.status;

    if (status == DownloadStatus.merging) {
      return Row(
        children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: const LinearProgressIndicator(minHeight: 12),
            ),
          ),
          const SizedBox(width: 10),
          Text(
            'دمج...',
            style: theme.textTheme.labelSmall?.copyWith(
              fontWeight: FontWeight.w900,
              color: theme.colorScheme.primary,
            ),
          ),
        ],
      );
    }

    final clamped = widget.task.progress.clamp(0.0, 1.0);
    final isUnknownSizeDownloading =
        status == DownloadStatus.downloading && widget.task.totalBytes <= 0;

    return Row(
      children: [
        Expanded(
          child: Container(
            height: 12,
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest
                  .withValues(alpha: 0.65),
              borderRadius: BorderRadius.circular(99),
              border: Border.all(
                color:
                    theme.colorScheme.outlineVariant.withValues(alpha: 0.30),
                width: 0.7,
              ),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(99),
              child: isUnknownSizeDownloading
                  ? const LinearProgressIndicator(minHeight: 12)
                  : LayoutBuilder(
                      builder: (context, constraints) {
                        final fillWidth = constraints.maxWidth * clamped;
                        return Stack(
                          alignment: AlignmentDirectional.centerStart,
                          children: [
                            AnimatedContainer(
                              duration: const Duration(milliseconds: 260),
                              curve: Curves.easeOutCubic,
                              width: fillWidth,
                              height: 12,
                              decoration: BoxDecoration(
                                gradient: _resolveGradient(),
                                borderRadius: BorderRadius.circular(99),
                              ),
                            ),
                            if (status == DownloadStatus.downloading &&
                                fillWidth > 18)
                              AnimatedBuilder(
                                animation: _shimmerCtrl,
                                builder: (context, _) {
                                  final sweepOffset =
                                      (_shimmerCtrl.value * (fillWidth + 70)) -
                                          50;
                                  return PositionedDirectional(
                                    start: sweepOffset,
                                    child: IgnorePointer(
                                      child: Container(
                                        width: 48,
                                        height: 12,
                                        decoration: BoxDecoration(
                                          gradient: LinearGradient(
                                            colors: [
                                              Colors.white
                                                  .withValues(alpha: 0.0),
                                              Colors.white
                                                  .withValues(alpha: 0.42),
                                              Colors.white
                                                  .withValues(alpha: 0.0),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                          ],
                        );
                      },
                    ),
            ),
          ),
        ),
        const SizedBox(width: 10),
        SizedBox(
          width: 46,
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: Text(
              isUnknownSizeDownloading ? 'LIVE' : widget.percentLabel,
              textAlign: TextAlign.end,
              style: theme.textTheme.labelMedium?.copyWith(
                fontWeight: FontWeight.w900,
                fontSize: 12.2,
                color: status == DownloadStatus.completed
                    ? Colors.green.shade600
                    : (status == DownloadStatus.failed
                        ? theme.colorScheme.error
                        : theme.colorScheme.primary),
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Authentic 1DM Multi-Thread Segment Visualizer: shows live fill of every parallel range segment!
class _OneDmSegmentMapStrip extends StatelessWidget {
  final List<DownloadChunk> chunks;

  const _OneDmSegmentMapStrip({required this.chunks});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      height: 5,
      padding: const EdgeInsets.all(0.6),
      decoration: BoxDecoration(
        color:
            theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Row(
        children: chunks.map((chunk) {
          final weight = (chunk.totalBytes ~/ 1024).clamp(1, 100000);
          return Expanded(
            flex: weight,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 0.7),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: FractionallySizedBox(
                  alignment: AlignmentDirectional.centerStart,
                  widthFactor: chunk.progress.clamp(0.0, 1.0),
                  child: Container(
                    color: chunk.isCompleted
                        ? const Color(0xFF10B981)
                        : theme.colorScheme.secondary,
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
