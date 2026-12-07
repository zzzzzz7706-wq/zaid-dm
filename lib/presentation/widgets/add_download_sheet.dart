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

  const AddDownloadSheet({super.key, this.initialUrl});

  static Future<void> show(BuildContext context, {String? initialUrl}) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => AddDownloadSheet(initialUrl: initialUrl),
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
  FileCategory _category = FileCategory.other;
  late int _chunks;
  late String _saveDir;

  @override
  void initState() {
    super.initState();
    final settings = ref.read(settingsProvider);
    _chunks = settings.defaultChunks;
    _saveDir = settings.defaultSavePath;
    _urlCtrl = TextEditingController(text: widget.initialUrl ?? '');
    _nameCtrl = TextEditingController();

    if (widget.initialUrl != null && widget.initialUrl!.trim().isNotEmpty) {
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
      const Duration(milliseconds: 550),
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
      final result = await ref
          .read(urlProbeServiceProvider)
          .probeUrl(url, cancelToken: token);
      if (!mounted || token.isCancelled) return;
      setState(() {
        _probeResult = result;
        _nameCtrl.text = result.fileName;
        _category = result.category;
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
    final dir = await FilePicker.platform.getDirectoryPath(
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
        const SnackBar(content: Text('يرجى إدخال رابط صالح يبدأ بـ http أو https')),
      );
      return;
    }

    // Route social media links directly to Quality Picker Sheet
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

    await ref.read(downloadsProvider.notifier).startNewDownload(
          url: _probeResult?.resolvedUrl ?? rawUrl,
          fileName: fileName,
          saveDirectory: _saveDir,
          totalBytes: _probeResult?.totalBytes ?? 0,
          supportsRange: _probeResult?.supportsRange ?? true,
          chunksCount: _chunks,
          category: FileCategory.detect(fileName: fileName),
        );

    if (!mounted) return;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final currentUrl = _urlCtrl.text.trim();
    final isSocial = SocialPlatform.isSupportedSocialUrl(currentUrl);
    final socialPlatform = SocialPlatform.detect(currentUrl);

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
            Text(
              'إضافة تحميل جديد',
              style: theme.textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              controller: _urlCtrl,
              textDirection: TextDirection.ltr,
              keyboardType: TextInputType.url,
              onChanged: _onUrlChanged,
              decoration: InputDecoration(
                labelText: 'رابط التحميل المباشر أو رابط فيديو',
                hintText: 'https://example.com/file.zip',
                prefixIcon: const Icon(Icons.link_rounded),
                suffixIcon: TextButton.icon(
                  onPressed: _pasteFromClipboard,
                  icon: const Icon(Icons.content_paste_rounded, size: 18),
                  label: const Text('لصق'),
                ),
              ),
            ),
            const SizedBox(height: 12),
            if (isSocial)
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: socialPlatform.color.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: socialPlatform.color.withValues(alpha: 0.4),
                  ),
                ),
                child: Row(
                  children: [
                    Icon(socialPlatform.icon, color: socialPlatform.color),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'تم اكتشاف رابط ${socialPlatform.arabicName}! اضغط لاختيار الجودة أو الصيغة الصوتية.',
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ),
              )
            else ...[
              if (_isProbing)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 8),
                  child: Row(
                    children: [
                      SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      SizedBox(width: 10),
                      Text('جاري فحص الرابط واكتشاف معلومات الملف...'),
                    ],
                  ),
                )
              else if (_probeResult != null)
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: theme.colorScheme.surfaceContainerHighest
                        .withValues(alpha: 0.45),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Row(
                    children: [
                      CircleAvatar(
                        backgroundColor: _category.color.withValues(alpha: 0.15),
                        foregroundColor: _category.color,
                        child: Icon(_category.icon),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'التصنيف: ${_category.arabicLabel} • الحجم: ${_probeResult!.totalBytes > 0 ? Formatters.formatBytes(_probeResult!.totalBytes) : "غير معروف"}',
                              style: theme.textTheme.bodySmall?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              _probeResult!.supportsRange
                                  ? 'يدعم التقسيم السريع (HTTP Range ✓)'
                                  : 'اتصال متسلسل مفرد',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: _probeResult!.supportsRange
                                    ? theme.colorScheme.primary
                                    : theme.colorScheme.outline,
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
                  labelText: 'اسم الملف',
                  prefixIcon: Icon(Icons.insert_drive_file_outlined),
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  Icon(
                    Icons.bolt_rounded,
                    color: theme.colorScheme.primary,
                    size: 20,
                  ),
                  const SizedBox(width: 6),
                  Text(
                    'تقسيم الملف: $_chunks أجزاء متزامنة',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
              Slider(
                min: 4,
                max: 16,
                divisions: 12,
                label: '$_chunks أجزاء',
                value: _chunks.toDouble(),
                onChanged: (v) => setState(() => _chunks = v.round()),
              ),
              ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 6),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                leading: Icon(
                  Icons.folder_rounded,
                  color: theme.colorScheme.primary,
                ),
                title: const Text(
                  'مجلد الحفظ',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.bold),
                ),
                subtitle: Text(
                  _saveDir,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  textDirection: TextDirection.ltr,
                ),
                trailing: OutlinedButton(
                  onPressed: _pickSaveFolder,
                  child: const Text('استعراض'),
                ),
              ),
            ],
            const SizedBox(height: 14),
            FilledButton.icon(
              onPressed: _submitDownload,
              style: FilledButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              icon: Icon(
                isSocial
                    ? Icons.high_quality_rounded
                    : Icons.rocket_launch_rounded,
              ),
              label: Text(
                isSocial ? 'عرض خيارات الجودة والتحميل' : 'بدء التحميل السريع',
                style: const TextStyle(
                  fontSize: 15.5,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
