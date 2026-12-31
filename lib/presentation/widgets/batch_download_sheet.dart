import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/utils/formatters.dart';
import '../../domain/models/file_category.dart';
import '../providers/app_providers.dart';

/// 1DM-style Batch Downloader: paste multiple links (one per line) and queue all of them simultaneously.
class BatchDownloadSheet extends ConsumerStatefulWidget {
  const BatchDownloadSheet({super.key});

  static Future<void> show(BuildContext context) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => const BatchDownloadSheet(),
    );
  }

  @override
  ConsumerState<BatchDownloadSheet> createState() => _BatchDownloadSheetState();
}

class _BatchDownloadSheetState extends ConsumerState<BatchDownloadSheet> {
  final TextEditingController _linksCtrl = TextEditingController();
  late int _chunks;

  @override
  void initState() {
    super.initState();
    _chunks = ref.read(settingsProvider).defaultChunks;
  }

  @override
  void dispose() {
    _linksCtrl.dispose();
    super.dispose();
  }

  List<String> _parseValidUrls(String text) {
    final regex = RegExp(r'https?://[^\s<>"]+', caseSensitive: false);
    final urls = <String>[];
    final seen = <String>{};
    for (final m in regex.allMatches(text)) {
      final u = m.group(0)!.trim();
      if (seen.add(u)) urls.add(u);
    }
    return urls;
  }

  Future<void> _pasteClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final txt = data?.text?.trim() ?? '';
    if (txt.isEmpty) return;
    setState(() {
      _linksCtrl.text = _linksCtrl.text.trim().isEmpty
          ? txt
          : '${_linksCtrl.text.trim()}\n$txt';
    });
  }

  Future<void> _startBatch() async {
    final urls = _parseValidUrls(_linksCtrl.text);
    if (urls.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('لم يتم العثور على روابط صالحة تبدأ بـ http أو https'),
        ),
      );
      return;
    }

    final settings = ref.read(settingsProvider);
    final downloads = ref.read(downloadsProvider.notifier);

    int index = 1;
    for (final url in urls) {
      final uri = Uri.tryParse(url);
      final rawLast = (uri != null && uri.pathSegments.isNotEmpty)
          ? Uri.decodeComponent(uri.pathSegments.last)
          : '';
      final name = (rawLast.isNotEmpty && rawLast.contains('.'))
          ? Formatters.sanitizeFileName(rawLast)
          : 'batch_file_${DateTime.now().millisecondsSinceEpoch}_$index.bin';
      index++;

      await downloads.startNewDownload(
        url: url,
        fileName: name,
        saveDirectory: settings.defaultSavePath,
        supportsRange: true,
        chunksCount: _chunks,
        category: FileCategory.detect(fileName: name),
      );
    }

    if (!mounted) return;
    ref.read(activeTabIndexProvider.notifier).state = 0;
    Navigator.of(context).pop();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('تمت جدولة ${urls.length} ملفات للتحميل السريع المتزامن'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final detectedCount = _parseValidUrls(_linksCtrl.text).length;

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
                  padding: const EdgeInsets.all(9),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.primaryContainer,
                    borderRadius: BorderRadius.circular(13),
                  ),
                  child: Icon(
                    Icons.playlist_add_check_rounded,
                    color: theme.colorScheme.primary,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'تحميل دفعة روابط (1DM Batch)',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w900,
                        ),
                      ),
                      Text(
                        'الصق عدة روابط مباشرة (رابط في كل سطر) لتحميلها تباعاً',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                TextButton.icon(
                  onPressed: _pasteClipboard,
                  icon: const Icon(Icons.content_paste_rounded, size: 17),
                  label: const Text('لصق'),
                ),
              ],
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _linksCtrl,
              maxLines: 5,
              minLines: 4,
              textDirection: TextDirection.ltr,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                hintText:
                    'https://site.com/file1.zip\nhttps://site.com/file2.apk\nhttps://site.com/video3.mp4',
                alignLabelWithHint: true,
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Icon(
                  Icons.bolt_rounded,
                  size: 19,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 6),
                Text(
                  'عدد الأجزاء لكل ملف: $_chunks',
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                Expanded(
                  child: Slider(
                    min: 4,
                    max: 16,
                    divisions: 12,
                    value: _chunks.toDouble(),
                    onChanged: (v) => setState(() => _chunks = v.round()),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
              onPressed: _startBatch,
              icon: const Icon(Icons.downloading_rounded),
              label: Text(
                detectedCount > 0
                    ? 'بدء تحميل الدفعة ($detectedCount روابط)'
                    : 'بدء تحميل الدفعة',
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
