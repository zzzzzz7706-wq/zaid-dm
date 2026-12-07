import 'dart:convert';

import 'package:dio/dio.dart';

import '../services/url_probe_service.dart';
import 'models/extracted_media.dart';

class SocialExtractorService {
  final UrlProbeService _probeService;

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 18),
      receiveTimeout: const Duration(seconds: 20),
      followRedirects: true,
      maxRedirects: 8,
    ),
  );

  static const String _desktopUA =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36';
  static const String _mobileUA =
      'Mozilla/5.0 (iPhone; CPU iPhone OS 17_4 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.4 Mobile/15E148 Safari/604.1';

  SocialExtractorService({required UrlProbeService probeService})
      : _probeService = probeService;

  Future<ExtractedMediaInfo> extract(
    String url,
    SocialPlatform platform,
  ) async {
    switch (platform) {
      case SocialPlatform.tiktok:
        return _extractTikTok(url);
      case SocialPlatform.facebook:
        return _extractFacebook(url);
      case SocialPlatform.instagram:
        return _extractInstagram(url);
      default:
        return _extractGenericOpenGraph(url, platform);
    }
  }

  /// Extracts TikTok videos (HD & SD without watermark + Audio MP3).
  Future<ExtractedMediaInfo> _extractTikTok(String url) async {
    // Strategy 1: TikWM No-Watermark Resolver
    try {
      final resp = await _dio.post<Map<String, dynamic>>(
        'https://www.tikwm.com/api/',
        data: {'url': url, 'hd': 1},
        options: Options(
          contentType: Headers.formUrlEncodedContentType,
          headers: const {'User-Agent': _desktopUA, 'Accept': 'application/json'},
        ),
      );

      final body = resp.data;
      if (body != null && body['code'] == 0 && body['data'] is Map) {
        final data = body['data'] as Map<String, dynamic>;
        final title = (data['title']?.toString().trim().isNotEmpty ?? false)
            ? data['title'].toString().trim()
            : 'TikTok_${data['id'] ?? DateTime.now().millisecondsSinceEpoch}';
        final author = (data['author'] is Map)
            ? data['author']['nickname']?.toString()
            : null;
        final cover = _resolveTikwmUrl(data['cover']?.toString());
        final durationSec = (data['duration'] as num?)?.toInt();

        final hdPlay = _resolveTikwmUrl(data['hdplay']?.toString());
        final sdPlay = _resolveTikwmUrl(data['play']?.toString());
        final wmPlay = _resolveTikwmUrl(data['wmplay']?.toString());
        final musicUrl = _resolveTikwmUrl(data['music']?.toString());

        final hdSize = (data['hd_size'] as num?)?.toInt() ?? 0;
        final sdSize = (data['size'] as num?)?.toInt() ?? 0;
        final wmSize = (data['wm_size'] as num?)?.toInt() ?? 0;

        final options = <MediaQualityOption>[];
        if (hdPlay != null && hdPlay.isNotEmpty) {
          options.add(
            MediaQualityOption(
              id: 'tt_hd_nowm',
              label: 'جودة عالية HD (بدون علامة مائية)',
              badge: 'بدون علامة HD',
              directUrl: hdPlay,
              extension: 'mp4',
              expectedBytes: hdSize,
              headers: const {'User-Agent': _desktopUA},
            ),
          );
        }
        if (sdPlay != null && sdPlay.isNotEmpty && sdPlay != hdPlay) {
          options.add(
            MediaQualityOption(
              id: 'tt_sd_nowm',
              label: 'جودة قياسية MP4 (بدون علامة مائية)',
              badge: 'بدون علامة',
              directUrl: sdPlay,
              extension: 'mp4',
              expectedBytes: sdSize,
              headers: const {'User-Agent': _desktopUA},
            ),
          );
        }
        if (wmPlay != null && wmPlay.isNotEmpty) {
          options.add(
            MediaQualityOption(
              id: 'tt_wm',
              label: 'نسخة أصلية (مع علامة مائية)',
              badge: 'MP4',
              directUrl: wmPlay,
              extension: 'mp4',
              expectedBytes: wmSize,
              headers: const {'User-Agent': _desktopUA},
            ),
          );
        }
        if (musicUrl != null && musicUrl.isNotEmpty) {
          options.add(
            MediaQualityOption(
              id: 'tt_audio',
              label: 'الصوت الأصلي (MP3)',
              badge: 'صوت فقط',
              directUrl: musicUrl,
              extension: 'mp3',
              isAudioOnly: true,
              headers: const {'User-Agent': _desktopUA},
            ),
          );
        }

        if (options.isNotEmpty) {
          return ExtractedMediaInfo(
            originalUrl: url,
            platform: SocialPlatform.tiktok,
            title: title,
            author: author,
            thumbnailUrl: cover,
            duration: durationSec != null && durationSec > 0
                ? Duration(seconds: durationSec)
                : null,
            qualities: options,
          );
        }
      }
    } catch (_) {}

    // Strategy 2: Direct TikTok HTML hydration fallback
    return _extractGenericOpenGraph(url, SocialPlatform.tiktok);
  }

  String? _resolveTikwmUrl(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    if (raw.startsWith('http://') || raw.startsWith('https://')) return raw;
    return 'https://www.tikwm.com$raw';
  }

  /// Extracts Facebook Reels / Watch videos in HD and SD qualities.
  Future<ExtractedMediaInfo> _extractFacebook(String url) async {
    final resp = await _dio.get<String>(
      url,
      options: Options(
        responseType: ResponseType.plain,
        headers: const {
          'User-Agent': _desktopUA,
          'Accept':
              'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
          'Accept-Language': 'en-US,en;q=0.9,ar;q=0.8',
        },
      ),
    );

    final html = resp.data ?? '';
    final title = _extractMeta(html, 'og:title') ??
        _extractTitleTag(html) ??
        'Facebook_Video_${DateTime.now().millisecondsSinceEpoch}';
    final thumb = _unescapeHtml(_extractMeta(html, 'og:image'));

    final hdUrl = _findFirstJsonUrl(html, [
      r'"browser_native_hd_url"\s*:\s*"([^"]+)"',
      r'"playable_url_quality_hd"\s*:\s*"([^"]+)"',
      r'hd_src\s*:\s*"([^"]+)"',
      r'"hd_src_no_ratelimit"\s*:\s*"([^"]+)"',
    ]);

    final sdUrl = _findFirstJsonUrl(html, [
      r'"browser_native_sd_url"\s*:\s*"([^"]+)"',
      r'"playable_url"\s*:\s*"([^"]+)"',
      r'sd_src\s*:\s*"([^"]+)"',
      r'"sd_src_no_ratelimit"\s*:\s*"([^"]+)"',
    ]);

    final ogVideo = _unescapeHtml(_extractMeta(html, 'og:video:url') ??
        _extractMeta(html, 'og:video'));

    final options = <MediaQualityOption>[];
    const reqHeaders = {
      'User-Agent': _desktopUA,
      'Referer': 'https://www.facebook.com/',
    };

    if (hdUrl != null) {
      final probe = await _safeProbeSize(hdUrl, reqHeaders);
      options.add(
        MediaQualityOption(
          id: 'fb_hd',
          label: 'جودة عالية HD (720p/1080p MP4)',
          badge: 'HD',
          directUrl: hdUrl,
          extension: 'mp4',
          expectedBytes: probe,
          headers: reqHeaders,
        ),
      );
    }

    if (sdUrl != null && sdUrl != hdUrl) {
      final probe = await _safeProbeSize(sdUrl, reqHeaders);
      options.add(
        MediaQualityOption(
          id: 'fb_sd',
          label: 'جودة متوسطة SD (360p/480p MP4)',
          badge: 'SD',
          directUrl: sdUrl,
          extension: 'mp4',
          expectedBytes: probe,
          headers: reqHeaders,
        ),
      );
    }

    if (options.isEmpty && ogVideo != null && ogVideo.startsWith('http')) {
      final probe = await _safeProbeSize(ogVideo, reqHeaders);
      options.add(
        MediaQualityOption(
          id: 'fb_og',
          label: 'فيديو MP4 مباشر',
          badge: 'MP4',
          directUrl: ogVideo,
          extension: 'mp4',
          expectedBytes: probe,
          headers: reqHeaders,
        ),
      );
    }

    if (options.isEmpty) {
      throw Exception(
        'تعذر استخراج الرابط المباشر (قد يكون الفيديو خاصاً — جرّب فتحه في المتصفح الذكي)',
      );
    }

    return ExtractedMediaInfo(
      originalUrl: url,
      platform: SocialPlatform.facebook,
      title: _cleanSocialTitle(title),
      thumbnailUrl: thumb,
      qualities: options,
    );
  }

  /// Extracts Instagram Reels & Posts direct MP4 video links.
  Future<ExtractedMediaInfo> _extractInstagram(String url) async {
    final options = <MediaQualityOption>[];
    String? title;
    String? thumb;

    const reqHeaders = {
      'User-Agent': _mobileUA,
      'Referer': 'https://www.instagram.com/',
    };

    // Normalize shortcode for embed endpoint fallback
    final shortcodeMatch = RegExp(
      r'instagram\.com/(?:reel|reels|p|tv)/([A-Za-z0-9_-]+)',
    ).firstMatch(url);

    final candidatePages = <String>[
      if (shortcodeMatch != null)
        'https://www.instagram.com/p/${shortcodeMatch.group(1)}/embed/captioned/',
      url,
    ];

    for (final pageUrl in candidatePages) {
      try {
        final resp = await _dio.get<String>(
          pageUrl,
          options: Options(
            responseType: ResponseType.plain,
            headers: {
              'User-Agent': _mobileUA,
              'Accept-Language': 'en-US,en;q=0.9',
            },
          ),
        );
        final html = resp.data ?? '';
        title ??= _extractMeta(html, 'og:title') ?? _extractTitleTag(html);
        thumb ??= _unescapeHtml(_extractMeta(html, 'og:image'));

        final videoUrl = _findFirstJsonUrl(html, [
              r'"video_url"\s*:\s*"([^"]+)"',
              r'\\"video_url\\"\s*:\s*\\"([^\\"]+)\\"',
              r'"contentUrl"\s*:\s*"([^"]+)"',
            ]) ??
            _unescapeHtml(
              _extractMeta(html, 'og:video:secure_url') ??
                  _extractMeta(html, 'og:video'),
            );

        if (videoUrl != null && videoUrl.startsWith('http')) {
          final size = await _safeProbeSize(videoUrl, reqHeaders);
          options.add(
            MediaQualityOption(
              id: 'ig_mp4_${options.length}',
              label: 'جودة أصلية HD (MP4)',
              badge: 'MP4 HD',
              directUrl: videoUrl,
              extension: 'mp4',
              expectedBytes: size,
              headers: reqHeaders,
            ),
          );
          break;
        }
      } catch (_) {}
    }

    if (options.isEmpty) {
      throw Exception(
        'تعذر استخراج فيديو إنستغرام مباشرة — افتح الرابط في تبويب المتصفح الذكي لالتقاطه تلقائياً',
      );
    }

    return ExtractedMediaInfo(
      originalUrl: url,
      platform: SocialPlatform.instagram,
      title: _cleanSocialTitle(
        title ?? 'Instagram_Reel_${DateTime.now().millisecondsSinceEpoch}',
      ),
      thumbnailUrl: thumb,
      qualities: options,
    );
  }

  Future<ExtractedMediaInfo> _extractGenericOpenGraph(
    String url,
    SocialPlatform platform,
  ) async {
    final resp = await _dio.get<String>(
      url,
      options: Options(
        responseType: ResponseType.plain,
        headers: const {'User-Agent': _mobileUA},
      ),
    );
    final html = resp.data ?? '';
    final title = _extractMeta(html, 'og:title') ??
        _extractTitleTag(html) ??
        'Video_${DateTime.now().millisecondsSinceEpoch}';
    final thumb = _unescapeHtml(_extractMeta(html, 'og:image'));

    final videoUrl = _unescapeHtml(
          _extractMeta(html, 'og:video:secure_url') ??
              _extractMeta(html, 'og:video:url') ??
              _extractMeta(html, 'og:video'),
        ) ??
        _findFirstJsonUrl(html, [
          r'"playAddr"\s*:\s*"([^"]+)"',
          r'"downloadAddr"\s*:\s*"([^"]+)"',
          r'"contentUrl"\s*:\s*"([^"]+)"',
        ]);

    if (videoUrl == null || !videoUrl.startsWith('http')) {
      throw Exception(
        'لم يتم العثور على رابط فيديو مباشر — استخدم المتصفح الذكي المدمج لالتقاط الوسائط',
      );
    }

    final size = await _safeProbeSize(videoUrl, const {'User-Agent': _mobileUA});
    return ExtractedMediaInfo(
      originalUrl: url,
      platform: platform,
      title: _cleanSocialTitle(title),
      thumbnailUrl: thumb,
      qualities: [
        MediaQualityOption(
          id: 'og_hd',
          label: 'جودة الفيديو المباشرة (MP4)',
          badge: 'MP4',
          directUrl: videoUrl,
          extension: 'mp4',
          expectedBytes: size,
          headers: const {'User-Agent': _mobileUA},
        ),
      ],
    );
  }

  Future<int> _safeProbeSize(String url, Map<String, String> headers) async {
    try {
      final res = await _probeService.probeUrl(url, customHeaders: headers);
      return res.totalBytes;
    } catch (_) {
      return 0;
    }
  }

  String? _findFirstJsonUrl(String source, List<String> patterns) {
    for (final p in patterns) {
      final match = RegExp(p).firstMatch(source);
      if (match != null && match.group(1) != null) {
        final decoded = _decodeJsonEscapedUrl(match.group(1)!);
        if (decoded.startsWith('http')) return decoded;
      }
    }
    return null;
  }

  String _decodeJsonEscapedUrl(String raw) {
    var s = raw
        .replaceAll(r'\\/', '/')
        .replaceAll(r'\/', '/')
        .replaceAll(r'\u0025', '%')
        .replaceAll(r'\u0026', '&')
        .replaceAll(r'\u003C', '<')
        .replaceAll(r'\u003E', '>')
        .replaceAll(r'\u003D', '=')
        .replaceAll('&amp;', '&');
    try {
      if (s.contains(r'\u')) {
        s = jsonDecode('"$s"') as String;
      }
    } catch (_) {}
    return s;
  }

  String? _extractMeta(String html, String property) {
    final p1 = RegExp(
      '<meta[^>]+(?:property|name)=["\']$property["\'][^>]+content=["\']([^"\']+)["\']',
      caseSensitive: false,
    ).firstMatch(html);
    if (p1 != null) return p1.group(1);

    final p2 = RegExp(
      '<meta[^>]+content=["\']([^"\']+)["\'][^>]+(?:property|name)=["\']$property["\']',
      caseSensitive: false,
    ).firstMatch(html);
    return p2?.group(1);
  }

  String? _extractTitleTag(String html) {
    final m = RegExp(
      r'<title[^>]*>([^<]+)</title>',
      caseSensitive: false,
    ).firstMatch(html);
    return m?.group(1)?.trim();
  }

  String? _unescapeHtml(String? input) {
    if (input == null) return null;
    return input
        .replaceAll('&amp;', '&')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&#x27;', "'")
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>');
  }

  String _cleanSocialTitle(String raw) {
    final unescaped = _unescapeHtml(raw) ?? raw;
    final trimmed = unescaped.replaceAll(RegExp(r'\s+'), ' ').trim();
    return trimmed.length > 90 ? trimmed.substring(0, 90) : trimmed;
  }
}
