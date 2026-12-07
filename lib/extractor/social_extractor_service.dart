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
      'Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1';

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

  /// Extracts TikTok videos (HD & SD without watermark) and exact-size MP3 audio.
  Future<ExtractedMediaInfo> _extractTikTok(String url) async {
    try {
      final resp = await _dio.post<Map<String, dynamic>>(
        'https://www.tikwm.com/api/',
        data: {'url': url, 'hd': 1},
        options: Options(
          contentType: Headers.formUrlEncodedContentType,
          headers: const {
            'User-Agent': _desktopUA,
            'Accept': 'application/json, */*',
            'Referer': 'https://www.tikwm.com/',
          },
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
        final musicUrl = _resolveTikwmUrl(data['music']?.toString());

        int hdSize = (data['hd_size'] as num?)?.toInt() ?? 0;
        int sdSize = (data['size'] as num?)?.toInt() ?? 0;

        const mediaHeaders = {
          'User-Agent': _desktopUA,
          'Accept': '*/*',
          'Referer': 'https://www.tiktok.com/',
        };

        final options = <MediaQualityOption>[];
        final seenUrls = <String>{};

        if (hdPlay != null && hdPlay.isNotEmpty && seenUrls.add(hdPlay)) {
          if (hdSize <= 0) {
            hdSize = await _safeProbeSize(hdPlay, mediaHeaders);
          }
          options.add(
            MediaQualityOption(
              id: 'tt_hd_nowm',
              label: 'جودة عالية HD (بدون علامة مائية)',
              badge: 'بدون علامة • HD',
              formatLabel: 'MP4',
              directUrl: hdPlay,
              extension: 'mp4',
              expectedBytes: hdSize,
              headers: mediaHeaders,
            ),
          );
        }

        if (sdPlay != null &&
            sdPlay.isNotEmpty &&
            seenUrls.add(sdPlay) &&
            sdSize != hdSize) {
          if (sdSize <= 0) {
            sdSize = await _safeProbeSize(sdPlay, mediaHeaders);
          }
          options.add(
            MediaQualityOption(
              id: 'tt_sd_nowm',
              label: 'جودة قياسية SD (بدون علامة مائية)',
              badge: 'بدون علامة • SD',
              formatLabel: 'MP4',
              directUrl: sdPlay,
              extension: 'mp4',
              expectedBytes: sdSize,
              headers: mediaHeaders,
            ),
          );
        }

        if (musicUrl != null && musicUrl.isNotEmpty && seenUrls.add(musicUrl)) {
          final audioProbe = await _safeProbeAudio(musicUrl, mediaHeaders);
          options.add(
            MediaQualityOption(
              id: 'tt_audio_mp3',
              label: 'الصوت الأصلي المرفق',
              badge: 'صوت نقي • ${audioProbe.format}',
              formatLabel: audioProbe.format,
              directUrl: musicUrl,
              extension: audioProbe.ext,
              expectedBytes: audioProbe.bytes,
              isAudioOnly: true,
              supportsMultiChunk: false,
              headers: mediaHeaders,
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

    return _extractGenericOpenGraph(url, SocialPlatform.tiktok);
  }

  String? _resolveTikwmUrl(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    if (raw.startsWith('http://') || raw.startsWith('https://')) return raw;
    return 'https://www.tikwm.com$raw';
  }

  /// Extracts Facebook Reels / Watch videos in deduplicated HD and SD qualities.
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

    final ogVideo = _unescapeHtml(
      _extractMeta(html, 'og:video:url') ?? _extractMeta(html, 'og:video'),
    );

    final options = <MediaQualityOption>[];
    final seenUrls = <String>{};
    const reqHeaders = {
      'User-Agent': _desktopUA,
      'Accept': '*/*',
      'Referer': 'https://www.facebook.com/',
    };

    if (hdUrl != null && seenUrls.add(hdUrl)) {
      final probe = await _safeProbeSize(hdUrl, reqHeaders);
      options.add(
        MediaQualityOption(
          id: 'fb_hd',
          label: 'جودة عالية HD (720p/1080p)',
          badge: 'فيديو + صوت • HD',
          formatLabel: 'MP4',
          directUrl: hdUrl,
          extension: 'mp4',
          expectedBytes: probe,
          headers: reqHeaders,
        ),
      );
    }

    if (sdUrl != null && seenUrls.add(sdUrl)) {
      final probe = await _safeProbeSize(sdUrl, reqHeaders);
      options.add(
        MediaQualityOption(
          id: 'fb_sd',
          label: 'جودة متوسطة SD (360p/480p)',
          badge: 'فيديو + صوت • SD',
          formatLabel: 'MP4',
          directUrl: sdUrl,
          extension: 'mp4',
          expectedBytes: probe,
          headers: reqHeaders,
        ),
      );
    }

    if (options.isEmpty &&
        ogVideo != null &&
        ogVideo.startsWith('http') &&
        seenUrls.add(ogVideo)) {
      final probe = await _safeProbeSize(ogVideo, reqHeaders);
      options.add(
        MediaQualityOption(
          id: 'fb_og',
          label: 'جودة الفيديو الأصلية',
          badge: 'فيديو + صوت',
          formatLabel: 'MP4',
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
      'Accept': '*/*',
      'Referer': 'https://www.instagram.com/',
    };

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
            headers: const {
              'User-Agent': _mobileUA,
              'Accept': 'text/html,application/xhtml+xml,*/*',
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
              id: 'ig_mp4_hd',
              label: 'جودة أصلية HD',
              badge: 'فيديو + صوت • HD',
              formatLabel: 'MP4',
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
    const headers = {
      'User-Agent': _mobileUA,
      'Accept': '*/*',
    };

    final resp = await _dio.get<String>(
      url,
      options: Options(
        responseType: ResponseType.plain,
        headers: headers,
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

    final size = await _safeProbeSize(videoUrl, headers);
    return ExtractedMediaInfo(
      originalUrl: url,
      platform: platform,
      title: _cleanSocialTitle(title),
      thumbnailUrl: thumb,
      qualities: [
        MediaQualityOption(
          id: 'og_hd',
          label: 'جودة الفيديو المباشرة',
          badge: 'فيديو + صوت',
          formatLabel: 'MP4',
          directUrl: videoUrl,
          extension: 'mp4',
          expectedBytes: size,
          headers: headers,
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

  Future<({int bytes, String ext, String format})> _safeProbeAudio(
    String url,
    Map<String, String> headers,
  ) async {
    try {
      final res = await _probeService.probeUrl(url, customHeaders: headers);
      final mime = (res.mimeType ?? '').toLowerCase();
      if (mime.contains('mp4') || mime.contains('m4a') || url.contains('.m4a')) {
        return (bytes: res.totalBytes, ext: 'm4a', format: 'M4A');
      }
      return (bytes: res.totalBytes, ext: 'mp3', format: 'MP3');
    } catch (_) {
      final isM4a = url.toLowerCase().contains('.m4a');
      return (
        bytes: 0,
        ext: isM4a ? 'm4a' : 'mp3',
        format: isM4a ? 'M4A' : 'MP3',
      );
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
