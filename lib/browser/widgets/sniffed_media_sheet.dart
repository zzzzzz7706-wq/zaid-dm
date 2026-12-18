import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/utils/formatters.dart';
import '../../presentation/providers/app_providers.dart';
import '../models/sniffed_media.dart';

class SniffedMediaSheet extends ConsumerStatefulWidget {
  final List<SniffedMedia> mediaList;
  final VoidCallback onClearAll;

  const SniffedMediaSheet({
    super.key,
    required this.mediaList,
    required this.onClearAll,
  });

  @override
  ConsumerState<SniffedMediaSheet> createState() => _SniffedMediaSheetState();
}

class _SniffedMediaSheetState extends ConsumerState<SniffedMediaSheet> {
  late int _chunks;

  @override
  void initState() {
    super.initState();
    _chunks = ref.read(settingsProvider).defaultChunks;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final settings = ref.watch(settingsProvider);

    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.78,
      ),
      child: Padding(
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
                    'الملفات والوسائط الملتقطة (${widget.mediaList.length})',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                TextButton.icon(
                  onPressed: () {
                    widget.onClearAll();
                    Navigator.of(context).pop();
                  },
                  icon: const Icon(Icons.clear_all_rounded, size: 18),
                  label: const Text('مسح'),
                ),
              ],
            ),
            Container(
              margin: const EdgeInsets.only(top: 6, bottom: 10),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest
                    .withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(14),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.bolt_rounded,
                    size: 18,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    'تسريع التحميل: $_chunks أجزاء',
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  Expanded(
                    child: Slider(
                      min: 4,
                      max: 16,
                      divisions: 12,
                      label: '$_chunks أجزاء',
                      value: _chunks.toDouble(),
                      onChanged: (v) => setState(() => _chunks = v.round()),
                    ),
                  ),
                ],
              ),
            ),
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: widget.mediaList.length,
                separatorBuilder: (_, __) => const Divider(height: 1),
                itemBuilder: (context, index) {
                  final item = widget.mediaList[index];
                  return ListTile(
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 5,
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
                      '${item.extension.toUpperCase()} • ${item.category.arabicLabel} • '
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
                              chunksCount: _chunks,
                              category: item.category,
                              headers: item.headers,
                            );
                        if (context.mounted) {
                          ref.read(activeTabIndexProvider.notifier).state = 0;
                          Navigator.of(context).pop();
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                'بدأ تحميل "${item.title}" عبر $_chunks أجزاء متزامنة',
                              ),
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
      ),
    );
  }
}
