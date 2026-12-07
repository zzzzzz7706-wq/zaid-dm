import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../extractor/models/extracted_media.dart';
import '../../extractor/widgets/quality_picker_sheet.dart';
import '../../presentation/providers/app_providers.dart';
import '../ad_blocker_rules.dart';
import '../media_sniffer_service.dart';
import '../models/sniffed_media.dart';
import '../widgets/sniffed_media_sheet.dart';

class SmartBrowserTab extends ConsumerStatefulWidget {
  const SmartBrowserTab({super.key});

  @override
  ConsumerState<SmartBrowserTab> createState() => _SmartBrowserTabState();
}

class _SmartBrowserTabState extends ConsumerState<SmartBrowserTab>
    with SingleTickerProviderStateMixin, AutomaticKeepAliveClientMixin {
  InAppWebViewController? _webController;
  final TextEditingController _urlController = TextEditingController(
    text: 'https://www.google.com',
  );

  late final AnimationController _pulseController;
  late final Animation<double> _pulseScale;

  final Map<String, SniffedMedia> _sniffedMap = {};
  double _loadProgress = 0;
  String _currentTitle = '';
  String _currentUrl = 'https://www.google.com';
  bool _canGoBack = false;
  bool _canGoForward = false;

  static const String _browserUserAgent =
      'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36';

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 950),
    )..repeat(reverse: true);

    _pulseScale = Tween<double>(begin: 1.0, end: 1.10).animate(
      CurvedAnimation(parent: _pulseController, curve: Curves.easeInOut),
    );
  }

  @override
  void dispose() {
    _pulseController.dispose();
    _urlController.dispose();
    super.dispose();
  }

  void _navigateToInput(String rawInput) {
    final trimmed = rawInput.trim();
    if (trimmed.isEmpty) return;

    String target;
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      target = trimmed;
    } else if (trimmed.contains('.') && !trimmed.contains(' ')) {
      target = 'https://$trimmed';
    } else {
      target =
          'https://www.google.com/search?q=${Uri.encodeQueryComponent(trimmed)}';
    }

    _urlController.text = target;
    _webController?.loadUrl(urlRequest: URLRequest(url: WebUri(target)));
  }

  void _recordCandidateUrl(String candidateUrl, {String? customTitle}) {
    if (_sniffedMap.containsKey(candidateUrl)) return;

    final sniffer = ref.read(mediaSnifferServiceProvider);
    final detected = sniffer.inspectUrl(
      url: candidateUrl,
      pageTitle: customTitle?.isNotEmpty == true ? customTitle! : _currentTitle,
      referer: _currentUrl,
      userAgent: _browserUserAgent,
    );

    if (detected != null && mounted) {
      setState(() {
        _sniffedMap[candidateUrl] = detected;
      });
      sniffer.enrichSize(detected).then((enriched) {
        if (mounted && _sniffedMap.containsKey(candidateUrl)) {
          setState(() {
            _sniffedMap[candidateUrl] = enriched;
          });
        }
      });
    }
  }

  Future<void> _refreshNavState() async {
    if (_webController == null) return;
    final back = await _webController!.canGoBack();
    final forward = await _webController!.canGoForward();
    if (mounted) {
      setState(() {
        _canGoBack = back;
        _canGoForward = forward;
      });
    }
  }

  void _openSniffedSheet() {
    if (_sniffedMap.isEmpty) {
      if (SocialPlatform.isSupportedSocialUrl(_currentUrl)) {
        QualityPickerSheet.show(context, _currentUrl);
      }
      return;
    }

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => SniffedMediaSheet(
        mediaList: _sniffedMap.values.toList().reversed.toList(),
        onClearAll: () {
          if (mounted) setState(_sniffedMap.clear);
        },
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final theme = Theme.of(context);
    final settings = ref.watch(settingsProvider);

    // Listen to external requests to open a link in Smart Browser
    ref.listen<String?>(browserTargetUrlProvider, (prev, next) {
      if (next != null && next.isNotEmpty) {
        _navigateToInput(next);
        Future.microtask(
          () => ref.read(browserTargetUrlProvider.notifier).state = null,
        );
      }
    });

    final isSocialPage = SocialPlatform.isSupportedSocialUrl(_currentUrl);
    final detectedCount = _sniffedMap.length;

    return Scaffold(
      body: Column(
        children: [
          _buildBrowserToolbar(theme, settings.adBlockEnabled),
          _buildQuickShortcutsRow(theme),
          if (_loadProgress > 0 && _loadProgress < 1.0)
            LinearProgressIndicator(value: _loadProgress, minHeight: 2.5),
          Expanded(
            child: InAppWebView(
              initialUrlRequest: URLRequest(
                url: WebUri(_currentUrl),
              ),
              initialSettings: InAppWebViewSettings(
                javaScriptEnabled: true,
                mediaPlaybackRequiresUserGesture: false,
                allowsInlineMediaPlayback: true,
                useShouldInterceptRequest: true,
                useOnLoadResource: true,
                userAgent: _browserUserAgent,
                contentBlockers: settings.adBlockEnabled
                    ? AdBlockerRules.buildContentBlockers()
                    : const [],
              ),
              onWebViewCreated: (controller) {
                _webController = controller;
                controller.addJavaScriptHandler(
                  handlerName: 'onMediaDetected',
                  callback: (args) {
                    if (args.isNotEmpty) {
                      final src = args[0]?.toString() ?? '';
                      final title = args.length > 1 ? args[1]?.toString() : '';
                      if (src.isNotEmpty) {
                        _recordCandidateUrl(src, customTitle: title);
                      }
                    }
                  },
                );
              },
              onLoadStart: (controller, url) {
                final urlStr = url?.toString() ?? '';
                if (mounted) {
                  setState(() {
                    if (urlStr != _currentUrl) {
                      _sniffedMap.clear();
                    }
                    _currentUrl = urlStr;
                    _urlController.text = urlStr;
                  });
                }
              },
              onTitleChanged: (controller, title) {
                _currentTitle = title ?? '';
              },
              onProgressChanged: (controller, progress) {
                if (mounted) {
                  setState(() => _loadProgress = progress / 100.0);
                }
              },
              onLoadStop: (controller, url) async {
                if (url != null) {
                  _currentUrl = url.toString();
                  _urlController.text = _currentUrl;
                }
                await controller.evaluateJavascript(
                  source: MediaSnifferService.domMediaObserverScript,
                );
                await _refreshNavState();
              },
              onUpdateVisitedHistory: (controller, url, isReload) {
                if (url != null && mounted) {
                  setState(() {
                    _currentUrl = url.toString();
                    _urlController.text = _currentUrl;
                  });
                }
                _refreshNavState();
              },
              onLoadResource: (controller, resource) {
                _recordCandidateUrl(resource.url.toString());
              },
              shouldInterceptRequest: (controller, request) async {
                final reqUrl = request.url.toString();
                if (ref.read(settingsProvider).adBlockEnabled &&
                    AdBlockerRules.shouldBlockUrl(reqUrl)) {
                  return WebResourceResponse(
                    contentType: 'text/plain',
                    data: null,
                  );
                }
                _recordCandidateUrl(reqUrl);
                return null;
              },
            ),
          ),
        ],
      ),
      floatingActionButton: (detectedCount > 0 || isSocialPage)
          ? ScaleTransition(
              scale: _pulseScale,
              child: FloatingActionButton.extended(
                heroTag: 'browser_sniffer_fab',
                backgroundColor: detectedCount > 0
                    ? theme.colorScheme.primary
                    : SocialPlatform.detect(_currentUrl).color,
                foregroundColor: Colors.white,
                onPressed: () {
                  if (isSocialPage && detectedCount == 0) {
                    QualityPickerSheet.show(context, _currentUrl);
                  } else if (isSocialPage && detectedCount > 0) {
                    _showChoiceBetweenExtractorAndSniffer();
                  } else {
                    _openSniffedSheet();
                  }
                },
                icon: const Icon(Icons.downloading_rounded),
                label: Text(
                  detectedCount > 0
                      ? 'تحميل الفيديو ($detectedCount)'
                      : 'اختيار الجودة',
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
            )
          : null,
    );
  }

  void _showChoiceBetweenExtractorAndSniffer() {
    showModalBottomSheet<void>(
      context: context,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.high_quality_rounded),
              title: const Text('استخراج الجودات الذكي (360p / 720p / 1080p / صوت)'),
              subtitle: const Text('جلب جميع الجودات المتاحة بدون علامة مائية'),
              onTap: () {
                Navigator.pop(ctx);
                QualityPickerSheet.show(context, _currentUrl);
              },
            ),
            ListTile(
              leading: const Icon(Icons.radar_rounded),
              title: Text('الروابط الملتقطة مباشرة (${_sniffedMap.length})'),
              subtitle: const Text('عرض ملفات الفيديو والصوت المكتشفة في الشبكة'),
              onTap: () {
                Navigator.pop(ctx);
                _openSniffedSheet();
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBrowserToolbar(ThemeData theme, bool adBlockOn) {
    return Container(
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
      color: theme.scaffoldBackgroundColor,
      child: Row(
        children: [
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: 'رجوع',
            onPressed: _canGoBack ? () => _webController?.goBack() : null,
            icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 18),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: 'تقدم',
            onPressed: _canGoForward ? () => _webController?.goForward() : null,
            icon: const Icon(Icons.arrow_forward_ios_rounded, size: 18),
          ),
          Expanded(
            child: SizedBox(
              height: 42,
              child: TextField(
                controller: _urlController,
                textInputAction: TextInputAction.go,
                textDirection: TextDirection.ltr,
                style: const TextStyle(fontSize: 13.5),
                decoration: InputDecoration(
                  hintText: 'ابحث أو أدخل رابط موقع...',
                  contentPadding: const EdgeInsets.symmetric(horizontal: 12),
                  prefixIcon: const Icon(Icons.lock_outline_rounded, size: 17),
                  suffixIcon: IconButton(
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    onPressed: () => _webController?.reload(),
                  ),
                ),
                onSubmitted: _navigateToInput,
              ),
            ),
          ),
          const SizedBox(width: 4),
          IconButton(
            visualDensity: VisualDensity.compact,
            tooltip: adBlockOn ? 'مانع الإعلانات مفعّل' : 'مانع الإعلانات متوقف',
            onPressed: () {
              ref.read(settingsProvider.notifier).updateAdBlock(!adBlockOn);
            },
            icon: Icon(
              adBlockOn ? Icons.shield_rounded : Icons.shield_outlined,
              color: adBlockOn
                  ? theme.colorScheme.primary
                  : theme.colorScheme.outline,
              size: 21,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildQuickShortcutsRow(ThemeData theme) {
    const sites = [
      ('يوتيوب', 'https://m.youtube.com', Color(0xFFE53935)),
      ('تيك توك', 'https://www.tiktok.com', Color(0xFF00BFA5)),
      ('فيسبوك', 'https://m.facebook.com', Color(0xFF1877F2)),
      ('إنستغرام', 'https://www.instagram.com', Color(0xFFD81B60)),
    ];

    return SizedBox(
      height: 38,
      child: ListView.separated(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        scrollDirection: Axis.horizontal,
        itemCount: sites.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (context, index) {
          final site = sites[index];
          return ActionChip(
            visualDensity: VisualDensity.compact,
            avatar: CircleAvatar(
              backgroundColor: site.$3,
              radius: 6,
            ),
            label: Text(site.$1, style: const TextStyle(fontSize: 12)),
            onPressed: () => _navigateToInput(site.$2),
          );
        },
      ),
    );
  }
}
