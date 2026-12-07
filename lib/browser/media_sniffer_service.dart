import '../../core/utils/formatters.dart';
import '../../domain/models/file_category.dart';
import '../../services/url_probe_service.dart';
import 'ad_blocker_rules.dart';
import 'models/sniffed_media.dart';

class MediaSnifferService {
  final UrlProbeService _probeService;

  MediaSnifferService({required UrlProbeService probeService})
      : _probeService = probeService;

  static final RegExp _mediaExtRegex = RegExp(
    r'\.(mp4|m3u8|mp3|webm|m4a|mkv|mov)(\?|#|$)',
    caseSensitive: false,
  );

  static final RegExp _mimeQueryRegex = RegExp(
    r'(mime=video%2Fmp4|mime=video/mp4|mime=audio%2Fmp4|mime=audio/mpeg|video_mp4)',
    caseSensitive: false,
  );

  static const List<String> _ignoredSegments = [
    '.ts?',
    'blank.mp4',
    'googlesyndication',
    'doubleclick',
    'favicon',
    'analytics',
  ];

  /// JavaScript snippet injected on page load to catch dynamically attached <video>/<audio> sources.
  static const String domMediaObserverScript = '''
    (function() {
      if (window.__zaidDmSnifferInstalled) return;
      window.__zaidDmSnifferInstalled = true;
      function scanMediaElements() {
        var els = document.querySelectorAll('video, audio, video source, audio source');
        for (var i = 0; i < els.length; i++) {
          var src = els[i].currentSrc || els[i].src;
          if (src && src.indexOf('http') === 0 && window.flutter_inappwebview) {
            window.flutter_inappwebview.callHandler('onMediaDetected', src, document.title || '');
          }
        }
      }
      setInterval(scanMediaElements, 1800);
      document.addEventListener('play', scanMediaElements, true);
    })();
  ''';

  SniffedMedia? inspectUrl({
    required String url,
    required String pageTitle,
    String? referer,
    String? userAgent,
  }) {
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      return null;
    }
    if (AdBlockerRules.shouldBlockUrl(url)) return null;

    final lower = url.toLowerCase();
    for (final ignored in _ignoredSegments) {
      if (lower.contains(ignored)) return null;
    }

    String? ext;
    final extMatch = _mediaExtRegex.firstMatch(lower);
    if (extMatch != null) {
      ext = extMatch.group(1)!.toLowerCase();
    } else if (_mimeQueryRegex.hasMatch(lower)) {
      ext = lower.contains('audio') ? 'm4a' : 'mp4';
    }

    if (ext == null) return null;

    final isAudio = ext == 'mp3' || ext == 'm4a';
    final category = isAudio ? FileCategory.audio : FileCategory.video;

    final cleanBaseTitle = pageTitle.trim().isNotEmpty
        ? Formatters.sanitizeFileName(pageTitle.trim())
        : _extractNameFromUrl(url);

    final fileName = cleanBaseTitle.toLowerCase().endsWith('.$ext')
        ? cleanBaseTitle
        : '$cleanBaseTitle.$ext';

    final headers = <String, String>{
      if (referer != null && referer.isNotEmpty) 'Referer': referer,
      if (userAgent != null && userAgent.isNotEmpty) 'User-Agent': userAgent,
    };

    return SniffedMedia(
      url: url,
      title: fileName,
      extension: ext,
      category: category,
      headers: headers,
      detectedAt: DateTime.now(),
    );
  }

  Future<SniffedMedia> enrichSize(SniffedMedia media) async {
    if (media.extension == 'm3u8' || media.sizeBytes > 0) return media;
    try {
      final probe = await _probeService.probeUrl(
        media.url,
        customHeaders: media.headers,
      );
      if (probe.totalBytes > 0) {
        return media.copyWith(sizeBytes: probe.totalBytes);
      }
    } catch (_) {}
    return media;
  }

  String _extractNameFromUrl(String url) {
    final uri = Uri.tryParse(url);
    if (uri != null && uri.pathSegments.isNotEmpty) {
      final last = Uri.decodeComponent(uri.pathSegments.last);
      final cleaned = Formatters.sanitizeFileName(last);
      if (cleaned.isNotEmpty) return cleaned;
    }
    return 'media_${DateTime.now().millisecondsSinceEpoch}';
  }
}
