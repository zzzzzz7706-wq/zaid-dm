import 'dart:async';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/utils/formatters.dart';
import '../../presentation/providers/app_providers.dart';
import '../models/extracted_media.dart';
import '../youtube_extractor_service.dart';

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

  // Instant 0ms / ~250ms progressive preview while full stream manifest resolves
  String? _instantThumbUrl;
  String? _instantTitle;
  String? _instantAuthor;

  late int _chunksCount;
  late String _saveDir;

  @override
  void initState() {
    super.initState();
    final settings = ref.read(settingsProvider);
    _chunksCount = settings.defaultChunks;
    _saveDir = settings.defaultSavePath;

    // 0ms synchronous cache hit check!
    final extractor = ref.read(mediaExtractorProvider);
    final cached = extractor.getCached(widget.initialUrl);
    if (cached != null && cached.qualities.isNotEmpty) {
      _mediaInfo = cached;
      _selectedQuality = cached.videoQualities.isNotEmpty
          ? cached.videoQualities.first
          : cached.qualities.first;
      _loading = false;
    } else {
      _initInstantPreview();
      _extractInfo(forceRefresh: false);
    }
  }

  void _initInstantPreview() {
    final platform = SocialPlatform.detect(widget.initialUrl);
    if (platform == SocialPlatform.youtube) {
      final ytId = YoutubeExtractorService.parseYoutubeId(widget.initialUrl);
      if (ytId != null && ytId.isNotEmpty) {
        _instantThumbUrl = 'https://i.ytimg.com/vi/$ytId/hqdefault.jpg';
        unawaited(
          ref
              .read(mediaExtractorProvider)
              .youtubeExtractor
              .fetchQuickOembed(ytId)
              .then((meta) {
            if (!mounted || _mediaInfo != null) return;
            if (meta.title != null || meta.author != null) {
              setState(() {
                _instantTitle = meta.title;
                _instantAuthor = meta.author;
              });
            }
          }),
        );
      }
    }
  }

  Future<void> _extractInfo({bool forceRefresh = false}) async {
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final info = await ref.read(mediaExtractorProvider).extractMedia(
            widget.initialUrl,
            forceRefresh: forceRefresh,
          );
      if (!mounted) return;
      setState(() {
        _mediaInfo = info;
        _selectedQuality = info.videoQualities.isNotEmpty
            ? info.videoQualities.first
            : (info.qualities.isNotEmpty ? info.qualities.first : null);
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
    final chosen = await FilePicker.getDirectoryPath(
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
    final useChunks = quality.supportsMultiChunk ? _chunksCount : 1;

    await ref.read(downloadsProvider.notifier).startNewDownload(
          url: quality.directUrl,
          fileName: fileName,
          saveDirectory: _saveDir,
          totalBytes: quality.expectedBytes,
          supportsRange: quality.supportsMultiChunk,
          chunksCount: useChunks,
          category: quality.category,
          headers: quality.headers,
        );

    if (!mounted) return;
    ref.read(activeTabIndexProvider.notifier).state = 0;
    Navigator.of(context).pop();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          quality.isAudioOnly
              ? 'بدأ تحميل الصوت "$fileName" بصيغة ${quality.formatLabel}'
              : 'بدأ تحميل "$fileName" عبر $useChunks أجزاء متزامنة',
        ),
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

    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.88,
      ),
      child: Padding(
        padding: EdgeInsets.only(
          left: 18,
          right: 18,
          bottom: MediaQuery.of(context).viewInsets.bottom + 18,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: platform.color.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(13),
                    ),
                    child: Icon(platform.icon, color: platform.color),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'استخراج من ${platform.arabicName}',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        Text(
                          widget.initialUrl,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textDirection: TextDirection.ltr,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton.filledTonal(
                    visualDensity: VisualDensity.compact,
                    tooltip: 'إعادة الفحص',
                    onPressed:
                        _loading ? null : () => _extractInfo(forceRefresh: true),
                    icon: const Icon(Icons.refresh_rounded, size: 20),
                  ),
                ],
              ),
              const SizedBox(height: 14),
              if (_loading) ...[
                if (_instantThumbUrl != null || _instantTitle != null) ...[
                  _buildMediaHeaderCard(
                    theme,
                    ExtractedMediaInfo(
                      originalUrl: widget.initialUrl,
                      platform: platform,
                      title: _instantTitle ?? 'جاري جلب تفاصيل المقطع...',
                      author: _instantAuthor,
                      thumbnailUrl: _instantThumbUrl,
                      qualities: const [],
                    ),
                  ),
                  const SizedBox(height: 14),
                ],
                _buildFastLoadingSkeleton(theme),
              ] else if (_error != null)
                Container(
                  padding: const EdgeInsets.all(18),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.errorContainer
                        .withValues(alpha: 0.45),
                    borderRadius: BorderRadius.circular(18),
                  ),
                  child: Column(
                    children: [
                      Icon(
                        Icons.error_outline_rounded,
                        color: theme.colorScheme.error,
                        size: 38,
                      ),
                      const SizedBox(height: 10),
                      Text(
                        _error!,
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: theme.colorScheme.onErrorContainer,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 16),
                      FilledButton.tonalIcon(
                        onPressed: _openInSmartBrowser,
                        icon: const Icon(Icons.travel_explore_rounded),
                        label: const Text(
                          'فتح في المتصفح الذكي لالتقاط الوسائط',
                        ),
                      ),
                    ],
                  ),
                )
              else if (_mediaInfo != null) ...[
                _buildMediaHeaderCard(theme, _mediaInfo!),
                const SizedBox(height: 16),
                if (_mediaInfo!.videoQualities.isNotEmpty) ...[
                  _buildSectionTitle(
                    theme,
                    icon: Icons.videocam_rounded,
                    title: 'فيديو + صوت',
                    count: _mediaInfo!.videoQualities.length,
                    accent: theme.colorScheme.primary,
                  ),
                  const SizedBox(height: 8),
                  ..._mediaInfo!.videoQualities.map(
                    (q) => _buildQualityOptionTile(theme, q),
                  ),
                  const SizedBox(height: 10),
                ],
                if (_mediaInfo!.audioQualities.isNotEmpty) ...[
                  _buildSectionTitle(
                    theme,
                    icon: Icons.headphones_rounded,
                    title: 'صوت فقط',
                    count: _mediaInfo!.audioQualities.length,
                    accent: const Color(0xFF8E24AA),
                  ),
                  const SizedBox(height: 8),
                  ..._mediaInfo!.audioQualities.map(
                    (q) => _buildQualityOptionTile(theme, q),
                  ),
                  const SizedBox(height: 10),
                ],
                _buildSettingsAndFolderCard(theme),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed:
                      _selectedQuality == null ? null : _startSelectedDownload,
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 15),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(16),
                    ),
                  ),
                  icon: Icon(
                    _selectedQuality?.isAudioOnly == true
                        ? Icons.music_note_rounded
                        : Icons.download_rounded,
                  ),
                  label: Text(
                    _selectedQuality == null
                        ? 'اختر الجودة'
                        : 'تحميل (${_selectedQuality!.formatLabel.toUpperCase()}'
                            '${_selectedQuality!.expectedBytes > 0 ? " • ${Formatters.formatBytes(_selectedQuality!.expectedBytes)}" : ""})',
                    style: const TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w800,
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

  Widget _buildFastLoadingSkeleton(ThemeData theme) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 18),
      decoration: BoxDecoration(
        color:
            theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.28),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2.3),
              ),
              const SizedBox(width: 11),
              Text(
                'جاري التقاط الجودات السريعة...',
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
          const SizedBox(height: 14),
          ...List.generate(3, (idx) {
            return Container(
              height: 46,
              margin: EdgeInsets.only(bottom: idx == 2 ? 0 : 8),
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest
                    .withValues(alpha: 0.45),
                borderRadius: BorderRadius.circular(14),
              ),
            );
          }),
        ],
      ),
    );
  }

  Widget _buildSectionTitle(
    ThemeData theme, {
    required IconData icon,
    required String title,
    required int count,
    required Color accent,
  }) {
    return Row(
      children: [
        Icon(icon, size: 19, color: accent),
        const SizedBox(width: 7),
        Text(
          title,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w800,
            color: accent,
          ),
        ),
        const SizedBox(width: 6),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1.5),
          decoration: BoxDecoration(
            color: accent.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(10),
          ),
          child: Text(
            '$count',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w800,
              color: accent,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildQualityOptionTile(ThemeData theme, MediaQualityOption q) {
    final isSelected = _selectedQuality?.id == q.id;
    final accent =
        q.isAudioOnly ? const Color(0xFF8E24AA) : theme.colorScheme.primary;

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () => setState(() => _selectedQuality = q),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 11),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            color: isSelected
                ? accent.withValues(alpha: 0.12)
                : theme.colorScheme.surfaceContainerHighest
                    .withValues(alpha: 0.35),
            border: Border.all(
              color: isSelected
                  ? accent
                  : theme.colorScheme.outlineVariant.withValues(alpha: 0.4),
              width: isSelected ? 1.8 : 1,
            ),
          ),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 9,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Text(
                  q.formatLabel.toUpperCase(),
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w900,
                    color: accent,
                  ),
                ),
              ),
              const SizedBox(width: 11),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      q.label,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      q.badge,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 9,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surface.withValues(alpha: 0.8),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  q.expectedBytes > 0
                      ? Formatters.formatBytes(q.expectedBytes)
                      : 'مباشر',
                  style: theme.textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Icon(
                isSelected
                    ? Icons.check_circle_rounded
                    : Icons.radio_button_unchecked_rounded,
                color: isSelected ? accent : theme.colorScheme.outline,
                size: 21,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSettingsAndFolderCard(ThemeData theme) {
    final supportsChunks = _selectedQuality?.supportsMultiChunk ?? true;

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color:
            theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.35),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          if (supportsChunks)
            Row(
              children: [
                Icon(
                  Icons.bolt_rounded,
                  size: 20,
                  color: theme.colorScheme.primary,
                ),
                const SizedBox(width: 6),
                Text(
                  'الأجزاء المتزامنة: $_chunksCount',
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontWeight: FontWeight.w700,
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
            )
          else
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                children: [
                  Icon(
                    Icons.verified_rounded,
                    size: 18,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'تدفق صوتي مباشر مستقر (يتجاوز حظر 403 تلقائياً)',
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontWeight: FontWeight.w700,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: _pickFolder,
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                children: [
                  Icon(
                    Icons.folder_open_rounded,
                    size: 19,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _saveDir,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      textDirection: TextDirection.ltr,
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'تغيير المجلد',
                    style: TextStyle(
                      fontSize: 12.5,
                      color: theme.colorScheme.primary,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMediaHeaderCard(ThemeData theme, ExtractedMediaInfo info) {
    return Container(
      padding: const EdgeInsets.all(11),
      decoration: BoxDecoration(
        color:
            theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.38),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: theme.colorScheme.outlineVariant.withValues(alpha: 0.35),
        ),
      ),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(13),
            child: SizedBox(
              width: 114,
              height: 76,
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
                        child: const Icon(Icons.videocam_rounded, size: 30),
                      ),
                    )
                  else
                    Container(
                      color: theme.colorScheme.surfaceContainerHighest,
                      child: const Icon(Icons.videocam_rounded, size: 30),
                    ),
                  if (info.duration != null)
                    Positioned(
                      bottom: 5,
                      left: 5,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.78),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          Formatters.formatDuration(info.duration),
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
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
                    fontWeight: FontWeight.w800,
                    height: 1.3,
                  ),
                ),
                if (info.author != null && info.author!.isNotEmpty) ...[
                  const SizedBox(height: 5),
                  Row(
                    children: [
                      Icon(
                        Icons.person_outline_rounded,
                        size: 14,
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          info.author!,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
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
