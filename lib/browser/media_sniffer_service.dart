import '../../core/utils/formatters.dart';
import '../../domain/models/file_category.dart';
import '../../services/url_probe_service.dart';
import 'ad_blocker_rules.dart';
import 'models/sniffed_media.dart';

class MediaSnifferService {
  final UrlProbeService _probeService;

  MediaSnifferService({required UrlProbeService probeService})
      : _probeService = probeService;

  static final RegExp _downloadableExtRegex = RegExp(
    r'\.(mp4|m3u8|mpd|webm|mkv|mov|avi|flv|3gp|m4v|'
    r'mp3|m4a|aac|flac|ogg|opus|wav|wma|'
    r'apk|xapk|apks|apkm|obb|exe|msi|dmg|deb|ipa|'
    r'zip|rar|7z|tar|gz|bz2|xz|iso|tgz|'
    r'pdf|doc|docx|xls|xlsx|ppt|pptx|epub|csv)(\?|#|&|$)',
    caseSensitive: false,
  );

  static final RegExp _directHostOrQueryRegex = RegExp(
    r'(download\d*\.mediafire\.com/|'
    r'drive\.usercontent\.google\.com/download|'
    r'dropboxusercontent\.com/|'
    r'pixeldrain\.com/api/file/|'
    r'content-disposition=attachment|'
    r'response-content-disposition=attachment|'
    r'mime=video%2F|mime=video/|mime=audio%2F|mime=audio/|'
    r'video_mp4|tiktokcdn[^/]*/video|fbcdn\.net/.*\.mp4|cdninstagram\.com/.*\.mp4)',
    caseSensitive: false,
  );

  static const List<String> _ignoredSegments = [
    '.ts?',
    '.m4s',
    '.vtt',
    '.srt',
    '.js?',
    '.css?',
    '.png',
    '.jpg',
    '.jpeg',
    '.webp',
    '.svg',
    '.woff',
    'blank.mp4',
    'googlesyndication',
    'doubleclick',
    'favicon',
    'analytics',
    'google-analytics',
    'pixel.',
  ];

  /// Injected JS that catches HTML5 <video>/<audio>, dynamic fetch()/XHR streams,
  /// MediaFire #downloadButton links, <a download>, and direct file hyperlinks in the page.
  static const String domMediaObserverScript = r'''
    (function() {
      function report(src, title) {
        if (!src || typeof src !== 'string') return;
        if (src.indexOf('http://') !== 0 && src.indexOf('https://') !== 0) return;
        if (window.flutter_inappwebview) {
          window.flutter_inappwebview.callHandler('onMediaDetected', src, title || document.title || '');
        }
      }

      function scanDom() {
        // 1. HTML5 Video & Audio elements
        var mediaEls = document.querySelectorAll('video, audio, video source, audio source');
        for (var i = 0; i < mediaEls.length; i++) {
          var src = mediaEls[i].currentSrc || mediaEls[i].src || mediaEls[i].getAttribute('data-src');
          report(src, document.title || '');
        }

        // 2. MediaFire direct download button & explicit [download] links
        var mfBtn = document.querySelector('#downloadButton, a[aria-label="Download file"], a[href*="download"][href*="mediafire.com"]');
        if (mfBtn && mfBtn.href) {
          var mfName = (document.querySelector('.dl-btn-label, .filename') || {}).textContent || document.title || '';
          report(mfBtn.href, mfName.trim());
        }

        // 3. Anchor links pointing to downloadable files or carrying download attribute
        var extRe = /\.(mp4|m3u8|webm|mkv|mov|mp3|m4a|aac|flac|apk|xapk|apks|obb|zip|rar|7z|tar|gz|iso|pdf|docx?|xlsx?|pptx?|exe|msi|dmg|epub)(\?|#|$)/i;
        var links = document.querySelectorAll('a[href]');
        for (var j = 0; j < links.length; j++) {
          var a = links[j];
          var href = a.href || '';
          if (a.hasAttribute('download') || extRe.test(href) || /download\d*\.mediafire\.com\//i.test(href)) {
            var label = (a.getAttribute('download') || a.textContent || '').trim();
            report(href, label.length > 2 && label.length < 90 ? label : (document.title || ''));
          }
        }
      }

      if (!window.__zaidDmSnifferInstalled) {
        window.__zaidDmSnifferInstalled = true;

        // Hook window.fetch to capture dynamic media/file URLs (HLS, MP4, signed CDN links)
        if (window.fetch) {
          var origFetch = window.fetch;
          window.fetch = function(input, init) {
            try {
              var u = typeof input === 'string' ? input : (input && input.url);
              if (u) report(u, document.title || '');
            } catch (e) {}
            return origFetch.apply(this, arguments);
          };
        }

        // Hook XMLHttpRequest.open to catch dynamic video/file requests
        if (window.XMLHttpRequest && window.XMLHttpRequest.prototype.open) {
          var origOpen = window.XMLHttpRequest.prototype.open;
          window.XMLHttpRequest.prototype.open = function(method, url) {
            try {
              if (typeof url === 'string') {
                var abs = new URL(url, window.location.href).href;
                report(abs, document.title || '');
              }
            } catch (e) {}
            return origOpen.apply(this, arguments);
          };
        }

        setInterval(scanDom, 2000);
        document.addEventListener('play', scanDom, true);
        document.addEventListener('loadedmetadata', scanDom, true);
      }

      scanDom();
    })();
  ''';

  /// Returns true when a clicked navigation URL is a direct downloadable file
  /// that should be handed directly to Zaid DM instead of rendered as HTML.
  bool isDirectDownloadNavigation(String url) {
    final lower = url.toLowerCase();
    if (!lower.startsWith('http://') && !lower.startsWith('https://')) {
      return false;
    }
    if (AdBlockerRules.shouldBlockUrl(url)) return false;

    if (RegExp(r'https?://download\d*\.mediafire\.com/').hasMatch(lower)) {
      return true;
    }
    if (lower.contains('content-disposition=attachment') ||
        lower.contains('response-content-disposition=attachment')) {
      return true;
    }

    final uri = Uri.tryParse(url);
    final path = (uri?.path ?? '').toLowerCase();
    return RegExp(
      r'\.(apk|xapk|apks|apkm|obb|zip|rar|7z|tar|gz|bz2|xz|iso|exe|msi|dmg|deb|ipa|pdf|mp3|m4a|flac|mp4|mkv|webm|mov|avi)$',
    ).hasMatch(path);
  }

  SniffedMedia? inspectUrl({
    required String url,
    required String pageTitle,
    String? referer,
    String? userAgent,
    String? cookieHeader,
    String? suggestedFileName,
    String? mimeType,
    int knownSizeBytes = 0,
    bool forceAccept = false,
  }) {
    if (!url.startsWith('http://') && !url.startsWith('https://')) {
      return null;
    }
    if (!forceAccept && AdBlockerRules.shouldBlockUrl(url)) return null;

    final lower = url.toLowerCase();
    if (!forceAccept) {
      for (final ignored in _ignoredSegments) {
        if (lower.contains(ignored)) return null;
      }
    }

    String? ext;
    final extMatch = _downloadableExtRegex.firstMatch(lower);
    if (extMatch != null) {
      ext = extMatch.group(1)!.toLowerCase();
    } else if (suggestedFileName != null && suggestedFileName.contains('.')) {
      ext = suggestedFileName.split('.').last.toLowerCase().trim();
    } else if (_directHostOrQueryRegex.hasMatch(lower)) {
      ext = _guessExtensionFromUrlOrMime(lower, mimeType);
    } else if (forceAccept) {
      ext = _guessExtensionFromUrlOrMime(lower, mimeType);
    }

    if (ext == null || ext.isEmpty) return null;

    final rawNameFromUrl = _extractNameFromUrl(url);
    String finalName;
    if (suggestedFileName != null && suggestedFileName.trim().isNotEmpty) {
      finalName = Formatters.sanitizeFileName(suggestedFileName.trim());
    } else if (rawNameFromUrl.contains('.') && rawNameFromUrl.length > 4) {
      finalName = rawNameFromUrl;
    } else if (pageTitle.trim().isNotEmpty) {
      finalName = Formatters.sanitizeFileName(pageTitle.trim());
    } else {
      finalName = rawNameFromUrl;
    }

    if (!finalName.toLowerCase().endsWith('.$ext') && !finalName.contains('.')) {
      finalName = '$finalName.$ext';
    }

    final category = FileCategory.detect(
      fileName: finalName,
      mimeType: mimeType,
    );

    final headers = <String, String>{
      'Accept': '*/*',
      if (referer != null && referer.isNotEmpty) 'Referer': referer,
      if (userAgent != null && userAgent.isNotEmpty) 'User-Agent': userAgent,
      if (cookieHeader != null && cookieHeader.isNotEmpty)
        'Cookie': cookieHeader,
    };

    return SniffedMedia(
      url: url,
      title: finalName,
      extension: ext,
      category: category,
      sizeBytes: knownSizeBytes,
      headers: headers,
      detectedAt: DateTime.now(),
    );
  }

  String _guessExtensionFromUrlOrMime(String lowerUrl, String? mimeType) {
    final mime = (mimeType ?? '').toLowerCase();
    if (mime.contains('android.package-archive')) return 'apk';
    if (mime.contains('pdf')) return 'pdf';
    if (mime.contains('zip')) return 'zip';
    if (mime.contains('rar')) return 'rar';
    if (mime.contains('7z')) return '7z';
    if (mime.contains('audio/mpeg') || mime.contains('audio/mp3')) return 'mp3';
    if (mime.contains('audio/mp4') || mime.contains('m4a')) return 'm4a';
    if (mime.contains('video/webm')) return 'webm';
    if (mime.contains('mpegurl')) return 'm3u8';
    if (mime.startsWith('video/')) return 'mp4';
    if (mime.startsWith('audio/')) return 'mp3';

    final urlName = _extractNameFromUrl(lowerUrl);
    if (urlName.contains('.')) {
      final candidate = urlName.split('.').last.toLowerCase();
      if (candidate.length >= 2 && candidate.length <= 5) {
        return candidate;
      }
    }
    if (lowerUrl.contains('audio')) return 'm4a';
    if (lowerUrl.contains('video') || lowerUrl.contains('mp4')) return 'mp4';
    return 'bin';
  }

  Future<SniffedMedia> enrichSize(SniffedMedia media) async {
    if (media.extension == 'm3u8' || media.sizeBytes > 0) return media;
    try {
      final probe = await _probeService.probeUrl(
        media.url,
        customHeaders: media.headers,
      );
      if (probe.totalBytes > 0) {
        return media.copyWith(
          sizeBytes: probe.totalBytes,
          title: (media.title.endsWith('.bin') && probe.fileName.isNotEmpty)
              ? probe.fileName
              : null,
        );
      }
    } catch (_) {}
    return media;
  }

  String _extractNameFromUrl(String url) {
    final uri = Uri.tryParse(url);
    if (uri != null && uri.pathSegments.isNotEmpty) {
      for (int i = uri.pathSegments.length - 1; i >= 0; i--) {
        final seg = Uri.decodeComponent(uri.pathSegments[i]);
        if (seg.trim().isNotEmpty && seg != 'file' && seg != 'download') {
          final cleaned = Formatters.sanitizeFileName(seg);
          if (cleaned.isNotEmpty) return cleaned;
        }
      }
    }
    return 'file_${DateTime.now().millisecondsSinceEpoch}';
  }
}
