import 'dart:convert';

import 'package:dio/dio.dart';

import '../services/url_probe_service.dart';
import 'models/extracted_media.dart';
import 'youtube_extractor_service.dart';

class SocialExtractorService {
  final UrlProbeService _probeService;

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 18),
      receiveTimeout: const Duration(seconds: 22),
      followRedirects: true,
      maxRedirects: 10,
    ),
  );

  static const String _desktopUA =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
  static const String _mobileUA =
      'Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1';
  static const String _androidMobileUA =
      'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36';

  SocialExtractorService({required UrlProbeService probeService})
      : _probeService = probeService;

  Future<ExtractedMediaInfo> extract(
    String url,
    SocialPlatform platform,
  ) async {
    final ExtractedMediaInfo rawInfo;
    switch (platform) {
      case SocialPlatform.tiktok:
        rawInfo = await _extractTikTok(url);
        break;
      case SocialPlatform.facebook:
        rawInfo = await _extractFacebook(url);
        break;
      case SocialPlatform.instagram:
        rawInfo = await _extractInstagram(url);
        break;
      default:
        rawInfo = await _extractGenericOpenGraph(url, platform);
        break;
    }

    // Stamp original source URL & quality ID so paused downloads can refresh expired CDN tokens on resume
    final stampedQualities = rawInfo.qualities
        .map(
          (q) => MediaQualityOption(
            id: q.id,
            label: q.label,
            badge: q.badge,
            formatLabel: q.formatLabel,
            directUrl: q.directUrl,
            extension: q.extension,
            expectedBytes: q.expectedBytes,
            isAudioOnly: q.isAudioOnly,
            supportsMultiChunk: q.supportsMultiChunk,
            headers: {
              ...q.headers,
              YoutubeExtractorService.metaSourceUrlKey: url.trim(),
              YoutubeExtractorService.metaQualityIdKey: q.id,
            },
          ),
        )
        .toList(growable: false);

    return ExtractedMediaInfo(
      originalUrl: rawInfo.originalUrl,
      platform: rawInfo.platform,
      title: rawInfo.title,
      author: rawInfo.author,
      thumbnailUrl: rawInfo.thumbnailUrl,
      duration: rawInfo.duration,
      qualities: stampedQualities,
    );
  }

  /// Bulletproof 4-Strategy TikTok Extractor (Direct TikWM fast path -> Short-link resolution ->
  /// Direct TikTok Web Hydration with captured tt_chain_token cookies -> Embed v2 API -> OpenGraph).
  Future<ExtractedMediaInfo> _extractTikTok(String rawUrl) async {
    // Strategy 1: TikWM API directly on rawUrl (natively resolves vm.tiktok.com/vt.tiktok.com in 1 hop!)
    final tikwmResult = await _tryTikwmExtraction(rawUrl.trim());
    if (tikwmResult != null) return tikwmResult;

    final canonicalUrl = await _resolveRedirectUrl(rawUrl);
    final videoId = _extractTikTokVideoId(canonicalUrl) ??
        _extractTikTokVideoId(rawUrl);

    // Strategy 2: Direct TikTok Web Hydration (__UNIVERSAL_DATA_FOR_REHYDRATION__ / SIGI_STATE)
    final webHydrationResult = await _tryTikTokWebHydration(canonicalUrl);
    if (webHydrationResult != null) return webHydrationResult;

    // Strategy 3: TikTok Embed v2 Endpoint
    if (videoId != null) {
      final embedResult = await _tryTikTokEmbed(canonicalUrl, videoId);
      if (embedResult != null) return embedResult;
    }

    // Strategy 4: Generic OpenGraph fallback
    return _extractGenericOpenGraph(canonicalUrl, SocialPlatform.tiktok);
  }

  Future<String> _resolveRedirectUrl(String url) async {
    try {
      final resp = await _dio.get<ResponseBody>(
        url,
        options: Options(
          responseType: ResponseType.stream,
          headers: const {
            'User-Agent': _mobileUA,
            'Accept': 'text/html,*/*',
          },
          validateStatus: (s) => s != null && s < 400,
        ),
      );
      await resp.data?.stream.listen((_) {}).cancel();
      final resolved = resp.realUri.toString();
      if (resolved.startsWith('http')) {
        final uri = Uri.tryParse(resolved);
        if (uri != null && uri.host.contains('tiktok.com')) {
          return '${uri.scheme}://${uri.host}${uri.path}';
        }
        return resolved;
      }
    } catch (_) {}
    return url;
  }

  String? _extractTikTokVideoId(String url) {
    final m = RegExp(r'/(?:video|photo)/(\d{10,25})').firstMatch(url);
    return m?.group(1);
  }

  Future<ExtractedMediaInfo?> _tryTikwmExtraction(String url) async {
    for (int attempt = 0; attempt < 2; attempt++) {
      try {
        final resp = await _dio.get<dynamic>(
          'https://www.tikwm.com/api/',
          queryParameters: {'url': url, 'hd': 1},
          options: Options(
            responseType: ResponseType.json,
            sendTimeout: const Duration(seconds: 7),
            receiveTimeout: const Duration(seconds: 8),
            headers: const {
              'User-Agent': _desktopUA,
              'Accept': 'application/json, text/plain, */*',
              'Referer': 'https://www.tikwm.com/',
            },
          ),
        );

        final dynamic rawBody = resp.data is String
            ? jsonDecode(resp.data as String)
            : resp.data;
        if (rawBody is! Map) continue;

        final code = rawBody['code'];
        if (code == -1 && attempt == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 1100));
          continue;
        }

        if (code == 0 && rawBody['data'] is Map) {
          final data = Map<String, dynamic>.from(rawBody['data'] as Map);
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

          int hdSize = (data['hd_size'] as num?)?.toInt() ?? 0;
          int sdSize = (data['size'] as num?)?.toInt() ?? 0;

          // Probe any missing sizes concurrently in parallel (<2.7s max total instead of sequential 40s!)
          final hdFuture = (hdPlay != null && hdPlay.isNotEmpty && hdSize <= 0)
              ? _safeProbeSize(hdPlay, _headersForTikTokCdn(hdPlay))
              : Future.value(hdSize);
          final sdFuture = (sdPlay != null && sdPlay.isNotEmpty && sdSize <= 0)
              ? _safeProbeSize(sdPlay, _headersForTikTokCdn(sdPlay))
              : Future.value(sdSize);
          final audioFuture = (musicUrl != null && musicUrl.isNotEmpty)
              ? _safeProbeAudio(musicUrl, _headersForTikTokCdn(musicUrl))
              : Future.value((bytes: 0, ext: 'mp3', format: 'MP3'));

          final results = await Future.wait<Object>([
            hdFuture,
            sdFuture,
            audioFuture,
          ]);
          hdSize = results[0] as int;
          sdSize = results[1] as int;
          final audioProbe =
              results[2] as ({int bytes, String ext, String format});

          final options = <MediaQualityOption>[];
          final seenUrls = <String>{};

          if (hdPlay != null && hdPlay.isNotEmpty && seenUrls.add(hdPlay)) {
            options.add(
              MediaQualityOption(
                id: 'tt_hd_nowm',
                label: 'جودة عالية HD (بدون علامة مائية)',
                badge: 'بدون علامة • HD',
                formatLabel: 'MP4',
                directUrl: hdPlay,
                extension: 'mp4',
                expectedBytes: hdSize,
                headers: _headersForTikTokCdn(hdPlay),
              ),
            );
          }

          if (sdPlay != null &&
              sdPlay.isNotEmpty &&
              seenUrls.add(sdPlay) &&
              (sdSize == 0 || sdSize != hdSize)) {
            options.add(
              MediaQualityOption(
                id: 'tt_sd_nowm',
                label: 'جودة قياسية SD (بدون علامة مائية)',
                badge: 'بدون علامة • SD',
                formatLabel: 'MP4',
                directUrl: sdPlay,
                extension: 'mp4',
                expectedBytes: sdSize,
                headers: _headersForTikTokCdn(sdPlay),
              ),
            );
          }

          if (options.isEmpty &&
              wmPlay != null &&
              wmPlay.isNotEmpty &&
              seenUrls.add(wmPlay)) {
            final headers = _headersForTikTokCdn(wmPlay);
            final wmSize = (data['wm_size'] as num?)?.toInt() ??
                await _safeProbeSize(wmPlay, headers);
            options.add(
              MediaQualityOption(
                id: 'tt_wm',
                label: 'فيديو MP4',
                badge: 'فيديو + صوت',
                formatLabel: 'MP4',
                directUrl: wmPlay,
                extension: 'mp4',
                expectedBytes: wmSize,
                headers: headers,
              ),
            );
          }

          if (musicUrl != null &&
              musicUrl.isNotEmpty &&
              seenUrls.add(musicUrl)) {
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
                headers: _headersForTikTokCdn(musicUrl),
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
    }
    return null;
  }

  /// Parses TikTok's official web hydration JSON and binds the exact session Cookie header.
  Future<ExtractedMediaInfo?> _tryTikTokWebHydration(String url) async {
    try {
      final resp = await _dio.get<String>(
        url,
        options: Options(
          responseType: ResponseType.plain,
          headers: const {
            'User-Agent': _desktopUA,
            'Accept':
                'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
            'Accept-Language': 'en-US,en;q=0.9',
          },
        ),
      );

      final html = resp.data ?? '';
      final cookies = (resp.headers['set-cookie'] ?? const <String>[])
          .map((c) => c.split(';').first.trim())
          .where((c) => c.isNotEmpty)
          .join('; ');

      final jsonMatch = RegExp(
        r'<script[^>]+id="__UNIVERSAL_DATA_FOR_REHYDRATION__"[^>]*>(.*?)</script>',
        dotAll: true,
      ).firstMatch(html);

      if (jsonMatch == null) return null;
      final decoded = jsonDecode(jsonMatch.group(1)!) as Map<String, dynamic>;
      final defaultScope =
          decoded['__DEFAULT_SCOPE__'] as Map<String, dynamic>?;
      final videoDetail =
          defaultScope?['webapp.video-detail'] as Map<String, dynamic>?;
      final itemStruct =
          (videoDetail?['itemInfo'] as Map<String, dynamic>?)?['itemStruct']
              as Map<String, dynamic>?;

      if (itemStruct == null) return null;

      final desc = (itemStruct['desc']?.toString().trim().isNotEmpty ?? false)
          ? itemStruct['desc'].toString().trim()
          : 'TikTok_${itemStruct['id'] ?? DateTime.now().millisecondsSinceEpoch}';
      final author = (itemStruct['author'] is Map)
          ? itemStruct['author']['nickname']?.toString()
          : null;
      final videoObj = itemStruct['video'] as Map<String, dynamic>?;
      final musicObj = itemStruct['music'] as Map<String, dynamic>?;
      final cover = videoObj?['originCover']?.toString() ??
          videoObj?['cover']?.toString();
      final durationSec = (videoObj?['duration'] as num?)?.toInt();

      final cdnHeaders = <String, String>{
        'User-Agent': _desktopUA,
        'Accept': '*/*',
        'Referer': 'https://www.tiktok.com/',
        if (cookies.isNotEmpty) 'Cookie': cookies,
      };

      final options = <MediaQualityOption>[];
      final seenUrls = <String>{};

      // Check bitrateInfo list for highest quality MP4 stream
      final bitrateInfo = videoObj?['bitrateInfo'];
      if (bitrateInfo is List) {
        final candidates = <({String url, int size, String gear})>[];
        for (final entry in bitrateInfo) {
          if (entry is! Map) continue;
          final playAddr = entry['PlayAddr'];
          if (playAddr is! Map) continue;
          final urlList = playAddr['UrlList'];
          if (urlList is! List || urlList.isEmpty) continue;
          final streamUrl = urlList.first.toString();
          final size = int.tryParse('${playAddr['DataSize'] ?? 0}') ?? 0;
          final gear = entry['GearName']?.toString() ?? '';
          if (streamUrl.startsWith('http')) {
            candidates.add((url: streamUrl, size: size, gear: gear));
          }
        }
        candidates.sort((a, b) => b.size.compareTo(a.size));

        if (candidates.isNotEmpty && seenUrls.add(candidates.first.url)) {
          final best = candidates.first;
          final size = best.size > 0
              ? best.size
              : await _safeProbeSize(best.url, cdnHeaders);
          options.add(
            MediaQualityOption(
              id: 'tt_direct_hd',
              label: 'جودة عالية HD (مباشر)',
              badge: 'فيديو + صوت • HD',
              formatLabel: 'MP4',
              directUrl: best.url,
              extension: 'mp4',
              expectedBytes: size,
              headers: cdnHeaders,
            ),
          );
        }
      }

      final playAddr = videoObj?['playAddr']?.toString();
      if (playAddr != null &&
          playAddr.startsWith('http') &&
          seenUrls.add(playAddr)) {
        final size = await _safeProbeSize(playAddr, cdnHeaders);
        options.add(
          MediaQualityOption(
            id: 'tt_direct_sd',
            label: 'جودة قياسية MP4',
            badge: 'فيديو + صوت',
            formatLabel: 'MP4',
            directUrl: playAddr,
            extension: 'mp4',
            expectedBytes: size,
            headers: cdnHeaders,
          ),
        );
      }

      final musicPlayUrl = musicObj?['playUrl']?.toString();
      if (musicPlayUrl != null &&
          musicPlayUrl.startsWith('http') &&
          seenUrls.add(musicPlayUrl)) {
        final audioProbe = await _safeProbeAudio(musicPlayUrl, cdnHeaders);
        options.add(
          MediaQualityOption(
            id: 'tt_direct_audio',
            label: 'الصوت الأصلي المرفق',
            badge: 'صوت نقي • ${audioProbe.format}',
            formatLabel: audioProbe.format,
            directUrl: musicPlayUrl,
            extension: audioProbe.ext,
            expectedBytes: audioProbe.bytes,
            isAudioOnly: true,
            supportsMultiChunk: false,
            headers: cdnHeaders,
          ),
        );
      }

      if (options.isEmpty) return null;

      return ExtractedMediaInfo(
        originalUrl: url,
        platform: SocialPlatform.tiktok,
        title: _cleanSocialTitle(desc),
        author: author,
        thumbnailUrl: cover,
        duration: durationSec != null && durationSec > 0
            ? Duration(seconds: durationSec)
            : null,
        qualities: options,
      );
    } catch (_) {
      return null;
    }
  }

  /// TikTok public embed endpoint fallback.
  Future<ExtractedMediaInfo?> _tryTikTokEmbed(
    String originalUrl,
    String videoId,
  ) async {
    try {
      final resp = await _dio.get<String>(
        'https://www.tiktok.com/embed/v2/$videoId',
        options: Options(
          responseType: ResponseType.plain,
          headers: const {
            'User-Agent': _mobileUA,
            'Accept': 'text/html,*/*',
          },
        ),
      );
      final html = resp.data ?? '';
      final cookies = (resp.headers['set-cookie'] ?? const <String>[])
          .map((c) => c.split(';').first.trim())
          .where((c) => c.isNotEmpty)
          .join('; ');

      final match = RegExp(
        r'<script[^>]+id="__FRONTITY_CONNECT_STATE__"[^>]*>(.*?)</script>',
        dotAll: true,
      ).firstMatch(html);
      if (match == null) return null;

      final decoded = jsonDecode(match.group(1)!) as Map<String, dynamic>;
      final sourceData =
          (decoded['source'] as Map<String, dynamic>?)?['data']
              as Map<String, dynamic>?;
      if (sourceData == null) return null;

      Map<String, dynamic>? videoData;
      for (final val in sourceData.values) {
        if (val is Map && val['videoData'] is Map) {
          videoData = Map<String, dynamic>.from(val['videoData'] as Map);
          break;
        }
      }
      if (videoData == null) return null;

      final itemInfos = videoData['itemInfos'] as Map<String, dynamic>?;
      final urls = (itemInfos?['video'] as Map<String, dynamic>?)?['urls'];
      if (urls is! List || urls.isEmpty) return null;

      final videoUrl = urls.first.toString();
      if (!videoUrl.startsWith('http')) return null;

      final cdnHeaders = <String, String>{
        'User-Agent': _mobileUA,
        'Accept': '*/*',
        'Referer': 'https://www.tiktok.com/',
        if (cookies.isNotEmpty) 'Cookie': cookies,
      };

      final size = await _safeProbeSize(videoUrl, cdnHeaders);
      final title = itemInfos?['text']?.toString().trim() ??
          'TikTok_$videoId';
      final covers = itemInfos?['covers'];
      final cover = (covers is List && covers.isNotEmpty)
          ? covers.first.toString()
          : null;

      return ExtractedMediaInfo(
        originalUrl: originalUrl,
        platform: SocialPlatform.tiktok,
        title: _cleanSocialTitle(title),
        thumbnailUrl: cover,
        qualities: [
          MediaQualityOption(
            id: 'tt_embed_mp4',
            label: 'جودة الفيديو المباشرة',
            badge: 'فيديو + صوت',
            formatLabel: 'MP4',
            directUrl: videoUrl,
            extension: 'mp4',
            expectedBytes: size,
            headers: cdnHeaders,
          ),
        ],
      );
    } catch (_) {
      return null;
    }
  }

  Map<String, String> _headersForTikTokCdn(String targetUrl) {
    final lower = targetUrl.toLowerCase();
    if (lower.contains('tikwm.com')) {
      return const {
        'User-Agent': _desktopUA,
        'Accept': '*/*',
        'Referer': 'https://www.tikwm.com/',
      };
    }
    return const {
      'User-Agent': _desktopUA,
      'Accept': '*/*',
    };
  }

  String? _resolveTikwmUrl(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    if (raw.startsWith('http://') || raw.startsWith('https://')) return raw;
    return 'https://www.tikwm.com$raw';
  }

  /// Bulletproof Facebook Video & Reel Extractor:
  /// Handles /reel/, /share/v/, /share/r/, fb.watch, /videos/, /watch/ with Sec-Fetch-*
  /// browser navigation headers, /__rd_verify challenge cookie solver, Relay progressive_urls,
  /// legacy playable_url/browser_native_*_url, mbasic /video_redirect/ fallback, and
  /// non-rate-limited `facebookexternalhit/1.1` CDN download headers.
  Future<ExtractedMediaInfo> _extractFacebook(String rawUrl) async {
    final cookieJar = <String, String>{};
    final trimmedRaw = rawUrl.trim();
    final directIdFromRaw = _extractFacebookVideoId(trimmedRaw);

    // Fast path: if numeric ID is ALREADY in URL (/reel/<id>, /videos/<id>, /watch/?v=<id>),
    // jump straight to watch?_rdr on the VERY FIRST request instead of wasting a round-trip!
    final firstTargetUrl = directIdFromRaw != null
        ? 'https://www.facebook.com/watch/?v=$directIdFromRaw&_rdr'
        : trimmedRaw;

    final initialFetch = await _fetchFacebookPage(
      firstTargetUrl,
      cookieJar: cookieJar,
    );

    String resolvedUrl = initialFetch.finalUrl;
    String firstHtml = initialFetch.html;

    final ogUrl = _unescapeHtml(_extractMeta(firstHtml, 'og:url'));
    if (ogUrl != null &&
        ogUrl.contains('facebook.com/') &&
        !ogUrl.contains('/share/')) {
      resolvedUrl = ogUrl;
    }

    final videoId = directIdFromRaw ??
        _extractFacebookVideoId(resolvedUrl) ??
        _extractFacebookVideoIdFromHtml(firstHtml);

    final candidateUrls = <String>[];
    if (videoId != null) {
      final watchRdr = 'https://www.facebook.com/watch/?v=$videoId&_rdr';
      if (watchRdr != firstTargetUrl) candidateUrls.add(watchRdr);
    }
    final normalizedDesktop = resolvedUrl
        .replaceFirst('://m.facebook.com/', '://www.facebook.com/')
        .replaceFirst('://mbasic.facebook.com/', '://www.facebook.com/');
    if (!candidateUrls.contains(normalizedDesktop) &&
        normalizedDesktop != firstTargetUrl) {
      candidateUrls.add(normalizedDesktop);
    }
    if (videoId != null) {
      candidateUrls.add('https://www.facebook.com/video/video.php?v=$videoId');
    }

    String? title;
    String? thumb;
    String? hdUrl;
    String? sdUrl;

    if (firstHtml.isNotEmpty) {
      title ??= _extractFacebookTitle(firstHtml);
      thumb ??= _extractFacebookThumb(firstHtml);
      final parsed = _parseFacebookStreamsFromHtml(firstHtml);
      hdUrl ??= parsed.hd;
      sdUrl ??= parsed.sd;
    }

    for (final targetUrl in candidateUrls) {
      if (hdUrl != null && sdUrl != null) break;
      if (targetUrl == initialFetch.finalUrl && firstHtml.isNotEmpty) continue;

      try {
        final page = await _fetchFacebookPage(
          targetUrl,
          cookieJar: cookieJar,
        );
        if (page.html.isEmpty) continue;

        title ??= _extractFacebookTitle(page.html);
        thumb ??= _extractFacebookThumb(page.html);
        final parsed = _parseFacebookStreamsFromHtml(page.html);
        hdUrl ??= parsed.hd;
        sdUrl ??= parsed.sd;
      } catch (_) {}
    }

    // 3. Fallback to mbasic.facebook.com (/video_redirect/?src=... direct MP4 link)
    if (hdUrl == null && sdUrl == null) {
      final mbasicTargets = <String>[
        if (videoId != null) 'https://mbasic.facebook.com/watch/?v=$videoId',
        resolvedUrl
            .replaceFirst('://www.facebook.com/', '://mbasic.facebook.com/')
            .replaceFirst('://m.facebook.com/', '://mbasic.facebook.com/'),
      ];
      for (final mbUrl in mbasicTargets) {
        try {
          final page = await _fetchFacebookPage(
            mbUrl,
            cookieJar: cookieJar,
            useMobileUA: true,
          );
          if (page.html.isEmpty) continue;
          title ??= _extractFacebookTitle(page.html);
          thumb ??= _extractFacebookThumb(page.html);

          final redirMatch = RegExp(
            r'/video_redirect/\?src=([^"&' "'" r'\s>]+)',
          ).firstMatch(page.html);
          if (redirMatch != null && redirMatch.group(1) != null) {
            final rawSrc = _unescapeHtml(redirMatch.group(1)!)!;
            final decodedSrc = Uri.decodeComponent(rawSrc);
            if (decodedSrc.startsWith('http')) {
              sdUrl ??= decodedSrc;
              break;
            }
          }
          final parsed = _parseFacebookStreamsFromHtml(page.html);
          hdUrl ??= parsed.hd;
          sdUrl ??= parsed.sd;
          if (hdUrl != null || sdUrl != null) break;
        } catch (_) {}
      }
    }

    const cdnHeaders = <String, String>{
      'User-Agent': 'facebookexternalhit/1.1',
      'Accept': '*/*',
      'Accept-Encoding': 'identity',
    };

    // Probe HD & SD file sizes concurrently in parallel (<2.7s max total)
    final probePair = await Future.wait<int>([
      hdUrl != null ? _safeProbeSize(hdUrl, cdnHeaders) : Future.value(0),
      (sdUrl != null && sdUrl != hdUrl)
          ? _safeProbeSize(sdUrl, cdnHeaders)
          : Future.value(0),
    ]);

    final options = <MediaQualityOption>[];
    final seenUrls = <String>{};

    if (hdUrl != null && seenUrls.add(hdUrl)) {
      options.add(
        MediaQualityOption(
          id: 'fb_hd',
          label: 'جودة عالية HD (720p/1080p)',
          badge: 'فيديو + صوت • HD',
          formatLabel: 'MP4',
          directUrl: hdUrl,
          extension: 'mp4',
          expectedBytes: probePair[0],
          supportsMultiChunk: true,
          headers: cdnHeaders,
        ),
      );
    }

    if (sdUrl != null && seenUrls.add(sdUrl)) {
      options.add(
        MediaQualityOption(
          id: 'fb_sd',
          label: hdUrl == null
              ? 'جودة الفيديو المباشرة MP4'
              : 'جودة متوسطة SD (360p/480p)',
          badge: 'فيديو + صوت • MP4',
          formatLabel: 'MP4',
          directUrl: sdUrl,
          extension: 'mp4',
          expectedBytes: probePair[1],
          supportsMultiChunk: true,
          headers: cdnHeaders,
        ),
      );
    }

    if (options.isEmpty) {
      throw Exception(
        'تعذر استخراج فيديو فيسبوك مباشرة (قد يكون الحساب خاصاً أو يتطلب تسجيل دخول — افتحه في تبويب المتصفح الذكي لالتقاطه فوراً)',
      );
    }

    return ExtractedMediaInfo(
      originalUrl: rawUrl,
      platform: SocialPlatform.facebook,
      title: _cleanSocialTitle(
        title ??
            'Facebook_Video_${videoId ?? DateTime.now().millisecondsSinceEpoch}',
      ),
      thumbnailUrl: thumb,
      qualities: options,
    );
  }

  Future<({String html, String finalUrl})> _fetchFacebookPage(
    String targetUrl, {
    required Map<String, String> cookieJar,
    bool useMobileUA = false,
  }) async {
    Map<String, String> buildNavHeaders() {
      final cookieHeader = cookieJar.entries
          .map((e) => '${e.key}=${e.value}')
          .join('; ');
      return {
        'User-Agent': useMobileUA ? _androidMobileUA : _desktopUA,
        'Accept':
            'text/html,application/xhtml+xml,application/xml;q=0.9,image/avif,image/webp,*/*;q=0.8',
        'Accept-Language': 'en-US,en;q=0.9,ar;q=0.8',
        'Sec-Fetch-Dest': 'document',
        'Sec-Fetch-Mode': 'navigate',
        'Sec-Fetch-Site': 'none',
        'Sec-Fetch-User': '?1',
        'Upgrade-Insecure-Requests': '1',
        if (cookieHeader.isNotEmpty) 'Cookie': cookieHeader,
      };
    }

    void absorbCookies(Headers headers) {
      final rawCookies = headers['set-cookie'] ?? const <String>[];
      for (final c in rawCookies) {
        final pair = c.split(';').first.trim();
        final eq = pair.indexOf('=');
        if (eq > 0) {
          cookieJar[pair.substring(0, eq).trim()] =
              pair.substring(eq + 1).trim();
        }
      }
    }

    var resp = await _dio.get<String>(
      targetUrl,
      options: Options(
        responseType: ResponseType.plain,
        headers: buildNavHeaders(),
        validateStatus: (s) => s != null && s < 500,
      ),
    );
    absorbCookies(resp.headers);
    var html = resp.data ?? '';
    var finalUrl = resp.realUri.toString();

    // Handle Facebook's 2025/2026 `/__rd_verify` anti-bot client challenge automatically
    if (resp.statusCode == 403 || html.contains('/__rd_verify')) {
      final challengeMatch = RegExp(
        r'''fetch\s*\(\s*["'](/__rd_verify[^"']+)["']''',
      ).firstMatch(html);
      if (challengeMatch != null && challengeMatch.group(1) != null) {
        final verifyUri = resp.realUri.resolve(challengeMatch.group(1)!);
        final verifyResp = await _dio.post<String>(
          verifyUri.toString(),
          data: '',
          options: Options(
            responseType: ResponseType.plain,
            headers: buildNavHeaders(),
            validateStatus: (s) => s != null && s < 500,
          ),
        );
        absorbCookies(verifyResp.headers);

        resp = await _dio.get<String>(
          finalUrl,
          options: Options(
            responseType: ResponseType.plain,
            headers: buildNavHeaders(),
            validateStatus: (s) => s != null && s < 500,
          ),
        );
        absorbCookies(resp.headers);
        html = resp.data ?? '';
        finalUrl = resp.realUri.toString();
      }
    }

    return (html: html, finalUrl: finalUrl);
  }

  String? _extractFacebookVideoId(String url) {
    final patterns = <RegExp>[
      RegExp(r'/(?:reel|reels)/(\d{8,25})'),
      RegExp(r'/videos/(?:[^/]+/)?(\d{8,25})'),
      RegExp(r'[?&](?:v|video_id|story_fbid)=(\d{8,25})'),
      RegExp(r'/posts/(\d{8,25})'),
    ];
    for (final re in patterns) {
      final m = re.firstMatch(url);
      if (m != null && m.group(1) != null) return m.group(1);
    }
    return null;
  }

  String? _extractFacebookVideoIdFromHtml(String html) {
    final m = RegExp(
      r'"(?:video_id|videoId)"\s*:\s*"?(\d{8,25})"?',
    ).firstMatch(html);
    return m?.group(1);
  }

  String? _extractFacebookTitle(String html) {
    final raw = _extractMeta(html, 'og:title') ??
        _extractMeta(html, 'twitter:title') ??
        _extractTitleTag(html);
    if (raw == null) return null;
    final cleaned = raw
        .replaceAll(RegExp(r'\s*\|\s*Facebook\s*$', caseSensitive: false), '')
        .trim();
    if (cleaned.isEmpty ||
        cleaned.toLowerCase() == 'facebook' ||
        cleaned.toLowerCase().contains('log in')) {
      return null;
    }
    return cleaned;
  }

  String? _extractFacebookThumb(String html) {
    final raw = _unescapeHtml(
      _extractMeta(html, 'og:image') ?? _extractMeta(html, 'twitter:image'),
    );
    if (raw == null || raw.contains('lookaside.fbsbx.com')) return null;
    return raw;
  }

  ({String? hd, String? sd}) _parseFacebookStreamsFromHtml(String html) {
    String? hd;
    String? sd;

    // 1. Modern Relay `videoDeliveryResponseResult.progressive_urls` schema
    final progMatches = RegExp(
      r'\{[^{}]*"progressive_url"\s*:\s*"([^"]+)"[^{}]*(?:\{[^{}]*\}[^{}]*)*\}',
    ).allMatches(html);
    for (final m in progMatches) {
      final objText = m.group(0) ?? '';
      final decodedUrl = _decodeJsonEscapedUrl(m.group(1)!);
      if (!decodedUrl.startsWith('http') || decodedUrl.contains('.mpd')) {
        continue;
      }
      final isHd = RegExp(
        r'"quality"\s*:\s*"HD"',
        caseSensitive: false,
      ).hasMatch(objText);
      if (isHd) {
        hd ??= decodedUrl;
      } else {
        sd ??= decodedUrl;
      }
    }

    // 2. Classic & Comet HD fields
    hd ??= _findFirstJsonUrl(html, [
      r'"browser_native_hd_url"\s*:\s*"([^"]+)"',
      r'"playable_url_quality_hd"\s*:\s*"([^"]+)"',
      r'"hd_src_no_ratelimit"\s*:\s*"([^"]+)"',
      r'"?hd_src"?\s*:\s*"([^"]+)"',
      r'"video_hd_url"\s*:\s*"([^"]+)"',
    ]);

    // 3. Classic & Comet SD fields
    sd ??= _findFirstJsonUrl(html, [
      r'"browser_native_sd_url"\s*:\s*"([^"]+)"',
      r'"playable_url"\s*:\s*"([^"]+)"',
      r'"sd_src_no_ratelimit"\s*:\s*"([^"]+)"',
      r'"?sd_src"?\s*:\s*"([^"]+)"',
      r'"video_sd_url"\s*:\s*"([^"]+)"',
    ]);

    // 4. OpenGraph video meta tag fallback
    if (hd == null && sd == null) {
      final ogVideo = _unescapeHtml(
        _extractMeta(html, 'og:video:secure_url') ??
            _extractMeta(html, 'og:video:url') ??
            _extractMeta(html, 'og:video'),
      );
      if (ogVideo != null &&
          ogVideo.startsWith('http') &&
          !ogVideo.contains('facebook.com/plugins/')) {
        sd = ogVideo;
      }
    }

    if (hd != null && hd.contains('.mpd')) hd = null;
    if (sd != null && sd.contains('.mpd')) sd = null;

    return (hd: hd, sd: sd);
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
        'لم يتم العثور على رابط فيديو مباشر — افتح الرابط في المتصفح الذكي لالتقاط الفيديو تلقائياً',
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
      final res =
          await _probeService.fastProbeSize(url, customHeaders: headers);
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
      final res =
          await _probeService.fastProbeSize(url, customHeaders: headers);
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
