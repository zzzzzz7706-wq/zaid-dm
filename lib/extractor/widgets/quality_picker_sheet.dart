import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/utils/formatters.dart';
import '../../presentation/providers/app_providers.dart';
import '../models/extracted_media.dart';

class QualityPickerSheet extends ConsumerStatefulWidget {
  final String initialUrl;

  const QualityPickerSheet({super.key, required this.initialUrl});

  static Future<void> show(BuildContext context, String url) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => QualityPickerSheet(initialUrl: url),
    );
  }

  @override
  ConsumerState<QualityPickerSheet> createState() => _QualityPickerSheetState();
}

class _QualityPickerSheetState extends ConsumerState<QualityPickerSheet> {
  bool _loading = true;
  String? _error;
  ExtractedMediaInfo? _mediaInfo;
  MediaQualityOption? _selectedQuality;
  late int _chunksCount;
  late String _saveDir;

  @override
  void initState() {
    super.initState();
    final settings = ref.read(settingsProvider);
    _chunksCount = settings.defaultChunks;
    _saveDir = settings.defaultSavePath;
    _extractInfo();
  }

  Future<void> _extractInfo() async {
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final info = await ref
          .read(mediaExtractorProvider)
          .extractMedia(widget.initialUrl);
      if (!mounted) return;
      setState(() {
        _mediaInfo = info;
        _selectedQuality =
            info.qualities.isNotEmpty ? info.qualities.first : null;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.toString().replaceFirst('Exception: ', '');
        _loading = false;
      });
    }
  }

  Future<void> _pickFolder() async {
    final chosen = await FilePicker.platform.getDirectoryPath(
      dialogTitle: 'اختر مجلد الحفظ',
    );
    if (chosen != null && chosen.isNotEmpty && mounted) {
      setState(() => _saveDir = chosen);
    }
  }

  Future<void> _startSelectedDownload() async {
    final info = _mediaInfo;
    final quality = _selectedQuality;
    if (info == null || quality == null) return;

    final rawTitle = Formatters.sanitizeFileName(info.title);
    final fileName = '$rawTitle.${quality.extension}';

    await ref.read(downloadsProvider.notifier).startNewDownload(
          url: quality.directUrl,
          fileName: fileName,
          saveDirectory: _saveDir,
          totalBytes: quality.expectedBytes,
          supportsRange: true,
          chunksCount: _chunksCount,
          category: quality.category,
          headers: quality.headers,
        );

    if (!mounted) return;
    ref.read(activeTabIndexProvider.notifier).state = 0;
    Navigator.of(context).pop();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('بدأ تحميل "$fileName" عبر $_chunksCount أجزاء متزامنة'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  void _openInSmartBrowser() {
    ref.read(browserTargetUrlProvider.notifier).state = widget.initialUrl;
    ref.read(activeTabIndexProvider.notifier).state = 3;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final platform = SocialPlatform.detect(widget.initialUrl);

    return Padding(
      padding: EdgeInsets.only(
        left: 18,
        right: 18,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                CircleAvatar(
                  backgroundColor: platform.color.withValues(alpha: 0.15),
                  foregroundColor: platform.color,
                  child: Icon(platform.icon),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'تحميل من ${platform.arabicName}',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      Text(
                        widget.initialUrl,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: 'إعادة الفحص',
                  onPressed: _loading ? null : _extractInfo,
                  icon: const Icon(Icons.refresh_rounded),
                ),
              ],
            ),
            const SizedBox(height: 16),
            if (_loading)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 36),
                child: Column(
                  children: [
                    CircularProgressIndicator(),
                    SizedBox(height: 14),
                    Text('جاري تحليل الفيديو واستخراج الجودات المتاحة...'),
                  ],
                ),
              )
            else if (_error != null)
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: theme.colorScheme.errorContainer.withValues(alpha: 0.5),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Column(
                  children: [
                    Icon(
                      Icons.error_outline_rounded,
                      color: theme.colorScheme.error,
                      size: 36,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      _error!,
                      textAlign: TextAlign.center,
                      style: TextStyle(color: theme.colorScheme.onErrorContainer),
                    ),
                    const SizedBox(height: 14),
                    FilledButton.tonalIcon(
                      onPressed: _openInSmartBrowser,
                      icon: const Icon(Icons.travel_explore_rounded),
                      label: const Text(
                        'فتح في المتصفح الذكي لالتقاط الفيديو تلقائياً',
                      ),
                    ),
                  ],
                ),
              )
            else if (_mediaInfo != null) ...[
              _buildMediaHeaderCard(theme, _mediaInfo!),
              const SizedBox(height: 16),
              Text(
                'اختر الجودة أو الصيغة:',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              ..._mediaInfo!.qualities.map((q) {
                final isSelected = _selectedQuality?.id == q.id;
                return Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(14),
                    onTap: () => setState(() => _selectedQuality = q),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 180),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(14),
                        color: isSelected
                            ? theme.colorScheme.primaryContainer
                                .withValues(alpha: 0.55)
                            : theme.colorScheme.surfaceContainerHighest
                                .withValues(alpha: 0.35),
                        border: Border.all(
                          color: isSelected
                              ? theme.colorScheme.primary
                              : theme.colorScheme.outlineVariant
                                  .withValues(alpha: 0.4),
                          width: isSelected ? 1.8 : 1,
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            q.isAudioOnly
                                ? Icons.headphones_rounded
                                : Icons.hd_rounded,
                            color: isSelected
                                ? theme.colorScheme.primary
                                : theme.colorScheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  q.label,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                Text(
                                  q.badge,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: theme.colorScheme.primary,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Text(
                            q.expectedBytes > 0
                                ? Formatters.formatBytes(q.expectedBytes)
                                : 'حجم تلقائي',
                            style: theme.textTheme.labelLarge?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Icon(
                            isSelected
                                ? Icons.radio_button_checked_rounded
                                : Icons.radio_button_off_rounded,
                            color: isSelected
                                ? theme.colorScheme.primary
                                : theme.colorScheme.outline,
                            size: 20,
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              }),
              const SizedBox(height: 8),
              Row(
                children: [
                  const Icon(Icons.bolt_rounded, size: 20),
                  const SizedBox(width: 6),
                  Text(
                    'عدد الأجزاء المتزامنة: $_chunksCount',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Expanded(
                    child: Slider(
                      min: 4,
                      max: 16,
                      divisions: 12,
                      label: '$_chunksCount جزء',
                      value: _chunksCount.toDouble(),
                      onChanged: (v) =>
                          setState(() => _chunksCount = v.round()),
                    ),
                  ),
                ],
              ),
              InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: _pickFolder,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(
                    children: [
                      Icon(
                        Icons.folder_open_rounded,
                        size: 20,
                        color: theme.colorScheme.primary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _saveDir,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                      Text(
                        'تغيير',
                        style: TextStyle(
                          color: theme.colorScheme.primary,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 14),
              FilledButton.icon(
                onPressed: _selectedQuality == null
                    ? null
                    : _startSelectedDownload,
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                icon: const Icon(Icons.download_rounded),
                label: const Text(
                  'بدء التحميل السريع',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildMediaHeaderCard(ThemeData theme, ExtractedMediaInfo info) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color:
            theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.4),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: SizedBox(
              width: 110,
              height: 74,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  if (info.thumbnailUrl != null &&
                      info.thumbnailUrl!.isNotEmpty)
                    Image.network(
                      info.thumbnailUrl!,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => Container(
                        color: theme.colorScheme.surfaceContainerHighest,
                        child: const Icon(Icons.videocam_rounded, size: 32),
                      ),
                    )
                  else
                    Container(
                      color: theme.colorScheme.surfaceContainerHighest,
                      child: const Icon(Icons.videocam_rounded, size: 32),
                    ),
                  if (info.duration != null)
                    Positioned(
                      bottom: 4,
                      left: 4,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.75),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          Formatters.formatDuration(info.duration),
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  info.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (info.author != null && info.author!.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    info.author!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
