import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/utils/formatters.dart';
import '../../domain/models/download_status.dart';
import '../../domain/models/download_task.dart';
import '../providers/app_providers.dart';

class DownloadCard extends ConsumerWidget {
  final DownloadTask task;

  const DownloadCard({super.key, required this.task});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final pct = (task.progress * 100).clamp(0, 100).toStringAsFixed(1);

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: task.category.color.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(13),
                  ),
                  child: Icon(
                    task.category.icon,
                    color: task.category.color,
                    size: 24,
                  ),
                ),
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
                          fontWeight: FontWeight.w700,
                          height: 1.25,
                        ),
                      ),
                      const SizedBox(height: 5),
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          _buildStatusBadge(theme, task.status),
                          if (task.supportsRange && task.chunksCount > 1)
                            Text(
                              '${task.chunksCount} أجزاء',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
                _buildPrimaryActionButton(context, ref),
                IconButton(
                  visualDensity: VisualDensity.compact,
                  tooltip: 'حذف',
                  onPressed: () => _confirmDelete(context, ref),
                  icon: Icon(
                    Icons.delete_outline_rounded,
                    size: 21,
                    color: theme.colorScheme.error,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: LinearProgressIndicator(
                value: task.status == DownloadStatus.merging
                    ? null
                    : task.progress,
                minHeight: 7,
                backgroundColor:
                    theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.6),
              ),
            ),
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
                          minHeight: 3.5,
                          color: theme.colorScheme.secondary,
                          backgroundColor: theme
                              .colorScheme.surfaceContainerHighest
                              .withValues(alpha: 0.45),
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
            ],
            const SizedBox(height: 10),
            Row(
              children: [
                Text(
                  task.totalBytes > 0
                      ? '${Formatters.formatBytes(task.downloadedBytes)} / ${Formatters.formatBytes(task.totalBytes)}'
                      : Formatters.formatBytes(task.downloadedBytes),
                  style: theme.textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const Spacer(),
                if (task.status == DownloadStatus.downloading) ...[
                  Icon(
                    Icons.speed_rounded,
                    size: 15,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 4),
                  Text(
                    Formatters.formatSpeed(task.speedBytesPerSec),
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                      color: theme.colorScheme.primary,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    'متبقي: ${Formatters.formatEta(task.etaSeconds)}',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(width: 10),
                ],
                Text(
                  '$pct%',
                  style: theme.textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
            if (task.errorMessage != null && task.errorMessage!.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                task.errorMessage!,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ],
          ],
        ),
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
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        status.arabicLabel,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w700,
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
          onPressed: () => notifier.pause(task.id),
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
        return const Padding(
          padding: EdgeInsets.symmetric(horizontal: 6, vertical: 6),
          child: Icon(
            Icons.check_circle_rounded,
            color: Colors.green,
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
