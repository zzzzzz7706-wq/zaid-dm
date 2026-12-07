import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/utils/formatters.dart';
import '../../presentation/providers/app_providers.dart';
import '../models/sniffed_media.dart';

class SniffedMediaSheet extends ConsumerWidget {
  final List<SniffedMedia> mediaList;
  final VoidCallback onClearAll;

  const SniffedMediaSheet({
    super.key,
    required this.mediaList,
    required this.onClearAll,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final settings = ref.watch(settingsProvider);

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(Icons.radar_rounded, color: theme.colorScheme.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'الوسائط المكتشفة في الصفحة (${mediaList.length})',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              TextButton.icon(
                onPressed: () {
                  onClearAll();
                  Navigator.of(context).pop();
                },
                icon: const Icon(Icons.clear_all_rounded, size: 18),
                label: const Text('مسح'),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Flexible(
            child: ListView.separated(
              shrinkWrap: true,
              itemCount: mediaList.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (context, index) {
                final item = mediaList[index];
                return ListTile(
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 4,
                  ),
                  leading: CircleAvatar(
                    backgroundColor:
                        item.category.color.withValues(alpha: 0.14),
                    foregroundColor: item.category.color,
                    child: Icon(item.category.icon),
                  ),
                  title: Text(
                    item.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: Text(
                    '${item.extension.toUpperCase()} • '
                    '${item.sizeBytes > 0 ? Formatters.formatBytes(item.sizeBytes) : (item.extension == "m3u8" ? "بث متكيف HLS" : "حجم تلقائي")}',
                  ),
                  trailing: FilledButton.tonalIcon(
                    onPressed: () async {
                      await ref
                          .read(downloadsProvider.notifier)
                          .startNewDownload(
                            url: item.url,
                            fileName: item.title,
                            saveDirectory: settings.defaultSavePath,
                            totalBytes: item.sizeBytes,
                            supportsRange: item.extension != 'm3u8',
                            chunksCount: settings.defaultChunks,
                            category: item.category,
                            headers: item.headers,
                          );
                      if (context.mounted) {
                        Navigator.of(context).pop();
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text('بدأ تحميل "${item.title}"'),
                            behavior: SnackBarBehavior.floating,
                          ),
                        );
                      }
                    },
                    icon: const Icon(Icons.download_rounded, size: 18),
                    label: const Text('تحميل'),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
