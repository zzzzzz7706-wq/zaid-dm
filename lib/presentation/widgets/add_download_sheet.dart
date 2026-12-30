import 'dart:async';

import 'package:dio/dio.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/utils/formatters.dart';
import '../../domain/models/file_category.dart';
import '../../domain/models/url_probe_result.dart';
import '../../extractor/models/extracted_media.dart';
import '../../extractor/widgets/quality_picker_sheet.dart';
import '../providers/app_providers.dart';

class AddDownloadSheet extends ConsumerStatefulWidget {
  final String? initialUrl;
  final String? initialFileName;
  final int? initialTotalBytes;
  final String? initialMimeType;
  final Map<String, String>? initialHeaders;

  const AddDownloadSheet({
    super.key,
    this.initialUrl,
    this.initialFileName,
    this.initialTotalBytes,
    this.initialMimeType,
    this.initialHeaders,
  });

  static Future<void> show(
    BuildContext context, {
    String? initialUrl,
    String? initialFileName,
    int? initialTotalBytes,
    String? initialMimeType,
    Map<String, String>? initialHeaders,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => AddDownloadSheet(
        initialUrl: initialUrl,
        initialFileName: initialFileName,
        initialTotalBytes: initialTotalBytes,
        initialMimeType: initialMimeType,
        initialHeaders: initialHeaders,
      ),
    );
  }

  @override
  ConsumerState<AddDownloadSheet> createState() => _AddDownloadSheetState();
}

class _AddDownloadSheetState extends ConsumerState<AddDownloadSheet> {
  late final TextEditingController _urlCtrl;
  late final TextEditingController _nameCtrl;

  Timer? _debounceTimer;
  CancelToken? _probeCancelToken;

  bool _isProbing = false;
  UrlProbeResult? _probeResult;
  Map<String, String> _resolvedHeaders = const {};
  FileCategory _category = FileCategory.other;
  late int _chunks;
  late String _saveDir;

  @override
  void initState() {
    super.initState();
    final settings = ref.read(settingsProvider);
    _chunks = settings.defaultChunks;
    _saveDir = settings.defaultSavePath;
    _resolvedHeaders = widget.initialHeaders ?? const {};
    _urlCtrl = TextEditingController(text: widget.initialUrl ?? '');
    _nameCtrl = TextEditingController(
      text: widget.initialFileName != null
          ? Formatters.sanitizeFileName(widget.initialFileName!)
          : '',
    );

    if (widget.initialFileName != null || widget.initialMimeType != null) {
      _category = FileCategory.detect(
        fileName: widget.initialFileName,
        mimeType: widget.initialMimeType,
      );
    }

    if (widget.initialUrl != null && widget.initialUrl!.trim().isNotEmpty) {
      if (widget.initialTotalBytes != null && widget.initialTotalBytes! > 0) {
        _probeResult = UrlProbeResult(
          resolvedUrl: widget.initialUrl!.trim(),
          fileName: _nameCtrl.text.isNotEmpty
              ? _nameCtrl.text
              : Formatters.sanitizeFileName(
                  Uri.tryParse(widget.initialUrl!)?.pathSegments.lastOrNull ??
                      'download.bin',
                ),
          totalBytes: widget.initialTotalBytes!,
          supportsRange: true,
          mimeType: widget.initialMimeType,
          category: _category,
        );
      }
      _triggerProbe(widget.initialUrl!);
    }
  }

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _probeCancelToken?.cancel();
    _urlCtrl.dispose();
    _nameCtrl.dispose();
    super.dispose();
  }

  void _onUrlChanged(String value) {
    _debounceTimer?.cancel();
    final url = value.trim();
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      setState(() {
        _probeResult = null;
        _isProbing = false;
      });
      return;
    }

    if (SocialPlatform.isSupportedSocialUrl(url)) {
      setState(() {
        _probeResult = null;
        _isProbing = false;
      });
      return;
    }

    _debounceTimer = Timer(
      const Duration(milliseconds: 500),
      () => _triggerProbe(url),
    );
  }

  Future<void> _triggerProbe(String url) async {
    if (SocialPlatform.isSupportedSocialUrl(url)) return;

    _probeCancelToken?.cancel();
    final token = CancelToken();
    _probeCancelToken = token;

    setState(() => _isProbing = true);

    try {
      final probeService = ref.read(urlProbeServiceProvider);
      final resolvedLanding = await probeService.resolveLandingPage(
        url,
        customHeaders: _resolvedHeaders,
        cancelToken: token,
      );
      final result = await probeService.probeUrl(
        resolvedLanding.url,
        customHeaders: resolvedLanding.extraHeaders,
        cancelToken: token,
      );
      if (!mounted || token.isCancelled) return;
      setState(() {
        _resolvedHeaders = resolvedLanding.extraHeaders;
        final currentName = _nameCtrl.text.trim();
        final shouldReplaceDummyBin = currentName.isEmpty ||
            (currentName.toLowerCase().endsWith('.bin') &&
                result.fileName.isNotEmpty &&
                !result.fileName.toLowerCase().endsWith('.bin'));
        final bestFileName =
            shouldReplaceDummyBin ? result.fileName : currentName;

        _probeResult = UrlProbeResult(
          resolvedUrl: result.resolvedUrl,
          fileName: bestFileName,
          totalBytes: result.totalBytes > 0
              ? result.totalBytes
              : (widget.initialTotalBytes ?? 0),
          supportsRange: result.supportsRange,
          mimeType: result.mimeType ?? widget.initialMimeType,
          category: result.category,
        );
        if (shouldReplaceDummyBin) {
          _nameCtrl.text = result.fileName;
        }
        _category = FileCategory.detect(
          fileName: _nameCtrl.text.trim(),
          mimeType: _probeResult!.mimeType,
        );
        _isProbing = false;
      });
    } catch (_) {
      if (!mounted || token.isCancelled) return;
      setState(() => _isProbing = false);
    }
  }

  Future<void> _pasteFromClipboard() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final raw = data?.text;
    if (raw == null || raw.trim().isEmpty) return;

    final extracted = Formatters.extractFirstUrl(raw) ?? raw.trim();
    _urlCtrl.text = extracted;
    _onUrlChanged(extracted);
  }

  Future<void> _pickSaveFolder() async {
    final dir = await FilePicker.getDirectoryPath(
      dialogTitle: 'اختر مجلد الحفظ',
    );
    if (dir != null && dir.isNotEmpty && mounted) {
      setState(() => _saveDir = dir);
    }
  }

  Future<void> _submitDownload() async {
    final rawUrl = _urlCtrl.text.trim();
    if (!rawUrl.startsWith('http://') && !rawUrl.startsWith('https://')) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('يرجى إدخال رابط صالح يبدأ بـ http أو https'),
        ),
      );
      return;
    }

    if (SocialPlatform.isSupportedSocialUrl(rawUrl)) {
      Navigator.of(context).pop();
      await QualityPickerSheet.show(context, rawUrl);
      return;
    }

    final fileName = _nameCtrl.text.trim().isNotEmpty
        ? Formatters.sanitizeFileName(_nameCtrl.text.trim())
        : (_probeResult?.fileName ??
            Formatters.sanitizeFileName(
              Uri.tryParse(rawUrl)?.pathSegments.lastOrNull ?? 'download.bin',
            ));

    final detectedCategory = FileCategory.detect(
      fileName: fileName,
      mimeType: _probeResult?.mimeType ?? widget.initialMimeType,
    );
    final supportsRange = _probeResult?.supportsRange ??
        (detectedCategory != FileCategory.audio);

    await ref.read(downloadsProvider.notifier).startNewDownload(
          url: _probeResult?.resolvedUrl ?? rawUrl,
          fileName: fileName,
          saveDirectory: _saveDir,
          totalBytes: _probeResult?.totalBytes ?? (widget.initialTotalBytes ?? 0),
          supportsRange: supportsRange,
          chunksCount: supportsRange ? _chunks : 1,
          category: detectedCategory,
          headers: _resolvedHeaders,
        );

    if (!mounted) return;
    ref.read(activeTabIndexProvider.notifier).state = 0;
    Navigator.of(context).pop();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          supportsRange
              ? 'بدأ تحميل "$fileName" عبر $_chunks أجزاء متزامنة'
              : 'بدأ تحميل "$fileName"',
        ),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final currentUrl = _urlCtrl.text.trim();
    final isSocial = SocialPlatform.isSupportedSocialUrl(currentUrl);
    final socialPlatform = SocialPlatform.detect(currentUrl);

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
                    Icons.add_link_rounded,
                    color: theme.colorScheme.primary,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        widget.initialHeaders != null
                            ? 'تحميل ملف من المتصفح'
                            : 'إضافة تحميل جديد',
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.w800,
                          fontSize: 19,
                        ),
                      ),
                      Text(
                        'رابط مباشر أو ميديا فاير أو يوتيوب وتيك توك وفيسبوك وإنستغرام',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _urlCtrl,
              textDirection: TextDirection.ltr,
              keyboardType: TextInputType.url,
              onChanged: _onUrlChanged,
              decoration: InputDecoration(
                labelText: 'رابط التحميل',
                hintText: 'https://example.com/archive.zip',
                prefixIcon: const Icon(Icons.link_rounded),
                suffixIcon: Padding(
                  padding: const EdgeInsetsDirectional.only(end: 6),
                  child: TextButton.icon(
                    onPressed: _pasteFromClipboard,
                    icon: const Icon(Icons.content_paste_rounded, size: 17),
                    label: const Text(
                      'لصق',
                      style: TextStyle(fontWeight: FontWeight.w800),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 14),
            if (isSocial)
              Container(
                padding: const EdgeInsets.all(15),
                decoration: BoxDecoration(
                  color: socialPlatform.color.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: socialPlatform.color.withValues(alpha: 0.38),
                  ),
                ),
                child: Row(
                  children: [
                    CircleAvatar(
                      backgroundColor:
                          socialPlatform.color.withValues(alpha: 0.18),
                      foregroundColor: socialPlatform.color,
                      child: Icon(socialPlatform.icon),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'تم التعرف على رابط ${socialPlatform.arabicName} — اضغط بالأسفل لاستعراض جودات الفيديو والصوت المتاحة.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.w700,
                          height: 1.35,
                        ),
                      ),
                    ),
                  ],
                ),
              )
            else ...[
              if (_isProbing)
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest
                        .withValues(alpha: 0.38),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: const Row(
                    children: [
                      SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2.2),
                      ),
                      SizedBox(width: 12),
                      Text(
                        'جاري اكتشاف اسم الملف وحجمه ودعم تقسيم السرعة...',
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                )
              else if (_probeResult != null)
                Container(
                  padding: const EdgeInsets.all(13),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest
                        .withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: theme.colorScheme.outlineVariant
                          .withValues(alpha: 0.35),
                    ),
                  ),
                  child: Row(
                    children: [
                      Container(
                        width: 44,
                        height: 44,
                        decoration: BoxDecoration(
                          color: _category.color.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(13),
                        ),
                        child: Icon(_category.icon, color: _category.color),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${_category.arabicLabel} • '
                              '${_probeResult!.totalBytes > 0 ? Formatters.formatBytes(_probeResult!.totalBytes) : "حجم تلقائي"}',
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            const SizedBox(height: 3),
                            Text(
                              _probeResult!.supportsRange
                                  ? 'يدعم تسريع وتقسيم الأجزاء الحقيقي (HTTP Range ✓)'
                                  : 'تحميل مباشر مستقر (Single-thread)',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: _probeResult!.supportsRange
                                    ? theme.colorScheme.primary
                                    : theme.colorScheme.onSurfaceVariant,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 12),
              TextField(
                controller: _nameCtrl,
                onChanged: (val) {
                  setState(() {
                    _category = FileCategory.detect(fileName: val);
                  });
                },
                decoration: const InputDecoration(
                  labelText: 'اسم الملف المحفوظ',
                  prefixIcon: Icon(Icons.insert_drive_file_outlined),
                ),
              ),
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerHighest
                      .withValues(alpha: 0.32),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Column(
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.bolt_rounded,
                          color: theme.colorScheme.primary,
                          size: 20,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          'تقسيم السرعة: $_chunks أجزاء متوازية',
                          style: theme.textTheme.bodySmall?.copyWith(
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
                            onChanged: (v) =>
                                setState(() => _chunks = v.round()),
                          ),
                        ),
                      ],
                    ),
                    InkWell(
                      borderRadius: BorderRadius.circular(10),
                      onTap: _pickSaveFolder,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(
                          children: [
                            Icon(
                              Icons.folder_rounded,
                              color: theme.colorScheme.primary,
                              size: 20,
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
                              'استعراض',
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
              ),
            ],
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _submitDownload,
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 15),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
              icon: Icon(
                isSocial
                    ? Icons.high_quality_rounded
                    : Icons.rocket_launch_rounded,
              ),
              label: Text(
                isSocial ? 'اختيار الجودة والصيغة' : 'بدء التحميل السريع',
                style: const TextStyle(
                  fontSize: 15.5,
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
