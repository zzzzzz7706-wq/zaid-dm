import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/app_theme.dart';
import '../../core/utils/formatters.dart';
import '../../domain/models/download_status.dart';
import '../../domain/models/download_task.dart';
import '../providers/app_providers.dart';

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

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final pct = (task.progress * 100).clamp(0, 100).toStringAsFixed(1);
    final remainingBytes = task.totalBytes > task.downloadedBytes
        ? (task.totalBytes - task.downloadedBytes)
        : 0;
    final formatBadge = _extractFormatBadge(task.fileName);

    return RepaintBoundary(
      child: Card(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(15, 14, 15, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  Container(
                    width: 48,
                    height: 48,
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [
                          task.category.color.withValues(alpha: 0.22),
                          task.category.color.withValues(alpha: 0.09),
                        ],
                        begin: Alignment.topRight,
                        end: Alignment.bottomLeft,
                      ),
                      borderRadius: BorderRadius.circular(15),
                      border: Border.all(
                        color: task.category.color.withValues(alpha: 0.25),
                      ),
                    ),
                    child: Icon(
                      task.category.icon,
                      color: task.category.color,
                      size: 25,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          task.fileName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w800,
                            fontSize: 14.5,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            _buildStatusBadge(theme, task.status),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: task.category.color
                                    .withValues(alpha: 0.12),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                formatBadge,
                                style: TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w800,
                                  color: task.category.color,
                                ),
                              ),
                            ),
                            if (task.status != DownloadStatus.completed)
                              Text(
                                task.supportsRange
                                    ? (task.chunksCount > 1
                                        ? '${task.chunksCount} أجزاء • استئناف ✓'
                                        : 'يدعم الاستئناف ✓')
                                    : 'بث مباشر (بدون استئناف)',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: task.supportsRange
                                      ? theme.colorScheme.onSurfaceVariant
                                      : Colors.orange.shade700,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 4),
                  _buildPrimaryActionButton(context, ref),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: 'حذف',
                    onPressed: () => _confirmDelete(context, ref),
                    icon: Icon(
                      Icons.delete_outline_rounded,
                      size: 21,
                      color: theme.colorScheme.error.withValues(alpha: 0.85),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              _buildGradientProgressBar(theme),
              if (task.chunks.length > 1 &&
                  task.status != DownloadStatus.completed) ...[
                const SizedBox(height: 5),
                Row(
                  children: task.chunks.map((chunk) {
                    return Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 1),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(3),
                          child: LinearProgressIndicator(
                            value: chunk.progress,
                            minHeight: 3,
                            color: theme.colorScheme.primary
                                .withValues(alpha: 0.75),
                            backgroundColor: theme
                                .colorScheme.surfaceContainerHighest
                                .withValues(alpha: 0.4),
                          ),
                        ),
                      ),
                    );
                  }).toList(),
                ),
              ],
              const SizedBox(height: 11),
              Row(
                children: [
                  Expanded(
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Directionality(
                          textDirection: TextDirection.ltr,
                          child: Text(
                            task.totalBytes > 0
                                ? '${Formatters.formatBytes(task.downloadedBytes)} / ${Formatters.formatBytes(task.totalBytes)}'
                                : Formatters.formatBytes(task.downloadedBytes),
                            style: theme.textTheme.labelMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                              color: theme.colorScheme.onSurface,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ),
                        if (task.status != DownloadStatus.completed &&
                            remainingBytes > 0)
                          Text(
                            '• المتبقي ${Formatters.formatBytes(remainingBytes)}',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                              fontWeight: FontWeight.w600,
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
                        horizontal: 8,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color:
                            theme.colorScheme.primary.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(8),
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
                          Text(
                            Formatters.formatSpeed(task.speedBytesPerSec),
                            style: theme.textTheme.labelSmall?.copyWith(
                              fontWeight: FontWeight.w800,
                              color: theme.colorScheme.primary,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    if (task.etaSeconds != null) ...[
                      Text(
                        Formatters.formatEta(task.etaSeconds),
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                          fontWeight: FontWeight.w600,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      const SizedBox(width: 8),
                    ],
                  ],
                  Text(
                    '$pct%',
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                      color: task.status == DownloadStatus.completed
                          ? Colors.green.shade600
                          : theme.colorScheme.primary,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ],
              ),
              if (task.errorMessage != null &&
                  task.errorMessage!.isNotEmpty) ...[
                const SizedBox(height: 8),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color:
                        theme.colorScheme.errorContainer.withValues(alpha: 0.45),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    task.errorMessage!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.error,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildGradientProgressBar(ThemeData theme) {
    if (task.status == DownloadStatus.merging) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: const LinearProgressIndicator(minHeight: 8),
      );
    }

    final clamped = task.progress.clamp(0.0, 1.0);
    final isDone = task.status == DownloadStatus.completed;

    return Container(
      height: 8,
      width: double.infinity,
      decoration: BoxDecoration(
        color:
            theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(10),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final targetWidth = constraints.maxWidth * clamped;
          return Align(
            alignment: AlignmentDirectional.centerStart,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 280),
              curve: Curves.easeOutCubic,
              width: targetWidth,
              height: 8,
              decoration: BoxDecoration(
                gradient: isDone
                    ? AppTheme.completedGradient
                    : AppTheme.progressGradient,
                borderRadius: BorderRadius.circular(10),
              ),
            ),
          );
        },
      ),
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
          fontSize: 10.8,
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
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
          child: Icon(
            Icons.check_circle_rounded,
            color: Colors.green.shade600,
            size: 24,
          ),
        );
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
