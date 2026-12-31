import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/utils/formatters.dart';
import '../../domain/models/download_task.dart';
import '../../extractor/youtube_extractor_service.dart';
import '../providers/app_providers.dart';

/// 1DM-style Task Properties & Link Refresher Sheet:
/// Displays exact thread/chunk progress, save path, server Range support,
/// and allows updating an expired download URL without losing downloaded .part progress!
class TaskDetailsSheet extends ConsumerStatefulWidget {
  final String taskId;

  const TaskDetailsSheet({super.key, required this.taskId});

  static Future<void> show(BuildContext context, String taskId) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => TaskDetailsSheet(taskId: taskId),
    );
  }

  @override
  ConsumerState<TaskDetailsSheet> createState() => _TaskDetailsSheetState();
}

class _TaskDetailsSheetState extends ConsumerState<TaskDetailsSheet> {
  bool _editingUrl = false;
  final TextEditingController _newUrlCtrl = TextEditingController();

  @override
  void dispose() {
    _newUrlCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tasks = ref.watch(downloadsProvider);
    DownloadTask? task;
    for (final t in tasks) {
      if (t.id == widget.taskId) {
        task = t;
        break;
      }
    }
    if (task == null) {
      return const SizedBox.shrink();
    }

    final activeTask = task;
    final sourceUrl =
        activeTask.headers[YoutubeExtractorService.metaSourceUrlKey];

    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: activeTask.category.color.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(13),
                  ),
                  child: Icon(
                    activeTask.category.icon,
                    color: activeTask.category.color,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        activeTask.fileName,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${activeTask.status.arabicLabel} • ${activeTask.supportsRange ? "يدعم الاستئناف (HTTP Range ✓)" : "بث مباشر"}',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.primary,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            _infoRow(
              theme,
              icon: Icons.data_usage_rounded,
              title: 'الحجم المحمّل / الكلي',
              value: activeTask.totalBytes > 0
                  ? '${Formatters.formatBytes(activeTask.downloadedBytes)} / ${Formatters.formatBytes(activeTask.totalBytes)} (${(activeTask.progress * 100).toStringAsFixed(1)}%)'
                  : Formatters.formatBytes(activeTask.downloadedBytes),
              ltr: true,
            ),
            _infoRow(
              theme,
              icon: Icons.folder_open_rounded,
              title: 'مسار الحفظ الكامل',
              value: activeTask.filePath,
              ltr: true,
              onCopy: () {
                Clipboard.setData(ClipboardData(text: activeTask.filePath));
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('تم نسخ مسار الملف')),
                );
              },
            ),
            _infoRow(
              theme,
              icon: Icons.link_rounded,
              title: 'رابط التحميل',
              value: sourceUrl ?? activeTask.url,
              ltr: true,
              onCopy: () {
                Clipboard.setData(
                  ClipboardData(text: sourceUrl ?? activeTask.url),
                );
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text('تم نسخ رابط التحميل')),
                );
              },
            ),
            if (activeTask.chunks.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(
                'خريطة الأجزاء المتوازية (${activeTask.chunks.length} اتصال):',
                style: theme.textTheme.labelLarge?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 160),
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: activeTask.chunks.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 6),
                  itemBuilder: (context, idx) {
                    final c = activeTask.chunks[idx];
                    final pPct = (c.progress * 100).toStringAsFixed(0);
                    return Row(
                      children: [
                        SizedBox(
                          width: 58,
                          child: Text(
                            'جزء #${idx + 1}',
                            style: theme.textTheme.labelSmall?.copyWith(
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                        Expanded(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(6),
                            child: LinearProgressIndicator(
                              value: c.progress,
                              minHeight: 7,
                              color: c.isCompleted
                                  ? Colors.green.shade600
                                  : theme.colorScheme.primary,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        SizedBox(
                          width: 42,
                          child: Text(
                            '$pPct%',
                            textAlign: TextAlign.end,
                            style: theme.textTheme.labelSmall?.copyWith(
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ],
            const SizedBox(height: 14),
            if (_editingUrl) ...[
              TextField(
                controller: _newUrlCtrl,
                textDirection: TextDirection.ltr,
                decoration: InputDecoration(
                  labelText: 'الصق الرابط المجدّد هنا للاستكمال من نفس النقطة',
                  hintText: 'https://...',
                  suffixIcon: IconButton(
                    icon: const Icon(Icons.content_paste_rounded),
                    onPressed: () async {
                      final d = await Clipboard.getData(Clipboard.kTextPlain);
                      if (d?.text != null) {
                        _newUrlCtrl.text = d!.text!.trim();
                      }
                    },
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => setState(() => _editingUrl = false),
                      child: const Text('إلغاء'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: () async {
                        final fresh = _newUrlCtrl.text.trim();
                        if (!fresh.startsWith('http')) return;
                        await ref
                            .read(downloadsProvider.notifier)
                            .updateTaskUrlAndResume(activeTask.id, fresh);
                        if (context.mounted) {
                          Navigator.pop(context);
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text(
                                'تم تحديث الرابط واستئناف التحميل من نفس البايت ✓',
                              ),
                            ),
                          );
                        }
                      },
                      icon: const Icon(Icons.play_arrow_rounded),
                      label: const Text('تحديث واستئناف'),
                    ),
                  ),
                ],
              ),
            ] else
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                onPressed: () {
                  setState(() {
                    _newUrlCtrl.text = activeTask.url;
                    _editingUrl = true;
                  });
                },
                icon: const Icon(Icons.sync_rounded, size: 19),
                label: const Text(
                  'تجديد رابط التحميل (ميزة 1DM للاستكمال عند انتهاء الصلاحية)',
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 12.5),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _infoRow(
    ThemeData theme, {
    required IconData icon,
    required String title,
    required String value,
    bool ltr = false,
    VoidCallback? onCopy,
  }) {
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color:
            theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        children: [
          Icon(icon, size: 19, color: theme.colorScheme.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 2),
                Directionality(
                  textDirection: ltr ? TextDirection.ltr : TextDirection.rtl,
                  child: Text(
                    value,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (onCopy != null)
            IconButton(
              visualDensity: VisualDensity.compact,
              onPressed: onCopy,
              icon: const Icon(Icons.copy_rounded, size: 17),
            ),
        ],
      ),
    );
  }
}
