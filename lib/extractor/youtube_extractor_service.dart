import 'package:dio/dio.dart';
import 'package:youtube_explode_dart/youtube_explode_dart.dart';

import 'models/extracted_media.dart';

class _InnerTubeClientSpec {
  final String key;
  final String clientIdHeader;
  final String userAgent;
  final Map<String, dynamic> clientContext;

  const _InnerTubeClientSpec({
    required this.key,
    required this.clientIdHeader,
    required this.userAgent,
    required this.clientContext,
  });
}

class _RawYtStream {
  final int itag;
  final String url;
  final String mimeType;
  final String codecs;
  final int bitrate;
  final int contentLength;
  final int width;
  final int height;
  final bool isMuxed;
  final bool isAudioOnly;
  final bool isVideoOnly;
  final String userAgent;

  const _RawYtStream({
    required this.itag,
    required this.url,
    required this.mimeType,
    required this.codecs,
    required this.bitrate,
    required this.contentLength,
    required this.width,
    required this.height,
    required this.isMuxed,
    required this.isAudioOnly,
    required this.isVideoOnly,
    required this.userAgent,
  });

  bool get isMp4Container => mimeType.toLowerCase().contains('mp4');
  bool get isWebmContainer => mimeType.toLowerCase().contains('webm');
  bool get isAvcVideo =>
      codecs.toLowerCase().contains('avc1') ||
      codecs.toLowerCase().contains('h264');
  bool get isMp4aAudio => codecs.toLowerCase().contains('mp4a');
}

class YoutubeExtractorService {
  static const String metaSourceUrlKey = 'X-Zaid-Source-Url';
  static const String metaQualityIdKey = 'X-Zaid-Quality-Id';
  static const String metaYtVideoIdKey = 'X-Zaid-Yt-Video-Id';
  static const String metaYtStreamTagKey = 'X-Zaid-Yt-Stream-Tag';
  static const String metaYtHeightKey = 'X-Zaid-Yt-Height';
  static const String metaYtIsAudioKey = 'X-Zaid-Yt-Is-Audio';
  static const String metaMuxAudioUrlKey = 'X-Zaid-Mux-Audio-Url';
  static const String metaMuxAudioSizeKey = 'X-Zaid-Mux-Audio-Size';
  static const String metaMuxAudioUaKey = 'X-Zaid-Mux-Audio-Ua';

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 18),
      followRedirects: true,
    ),
  );

  /// Live-verified 2026 InnerTube mobile clients that require neither PO Token nor JS solver.
  static const List<_InnerTubeClientSpec> _clients = [
    _InnerTubeClientSpec(
      key: 'android_sdkless',
      clientIdHeader: '3',
      userAgent:
          'com.google.android.youtube/21.26.364 (Linux; U; Android 11) gzip',
      clientContext: {
        'clientName': 'ANDROID',
        'clientVersion': '21.26.364',
        'userAgent':
            'com.google.android.youtube/21.26.364 (Linux; U; Android 11) gzip',
        'osName': 'Android',
        'osVersion': '11',
        'hl': 'en',
        'gl': 'US',
        'utcOffsetMinutes': 0,
      },
    ),
    _InnerTubeClientSpec(
      key: 'ios',
      clientIdHeader: '5',
      userAgent:
          'com.google.ios.youtube/21.26.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)',
      clientContext: {
        'clientName': 'IOS',
        'clientVersion': '21.26.4',
        'deviceMake': 'Apple',
        'deviceModel': 'iPhone16,2',
        'userAgent':
            'com.google.ios.youtube/21.26.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)',
        'osName': 'iPhone',
        'osVersion': '18.3.2.22D82',
        'hl': 'en',
        'gl': 'US',
        'utcOffsetMinutes': 0,
      },
    ),
    _InnerTubeClientSpec(
      key: 'ios_producer',
      clientIdHeader: '92',
      userAgent:
          'com.google.ios.youtubeproducer/0.147.945 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)',
      clientContext: {
        'clientName': 'IOS_PRODUCER',
        'clientVersion': '0.147.945',
        'deviceMake': 'Apple',
        'deviceModel': 'iPhone16,2',
        'userAgent':
            'com.google.ios.youtubeproducer/0.147.945 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)',
        'osName': 'iPhone',
        'osVersion': '18.3.2.22D82',
        'hl': 'en',
        'gl': 'US',
        'utcOffsetMinutes': 0,
      },
    ),
    _InnerTubeClientSpec(
      key: 'android_vr',
      clientIdHeader: '28',
      userAgent:
          'com.google.android.apps.youtube.vr.oculus/1.60.19 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip',
      clientContext: {
        'clientName': 'ANDROID_VR',
        'clientVersion': '1.60.19',
        'deviceMake': 'Oculus',
        'deviceModel': 'Quest 3',
        'androidSdkVersion': 32,
        'userAgent':
            'com.google.android.apps.youtube.vr.oculus/1.60.19 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip',
        'osName': 'Android',
        'osVersion': '12L',
        'hl': 'en',
        'gl': 'US',
        'utcOffsetMinutes': 0,
      },
    ),
  ];

  /// Robustly extracts the 11-character YouTube video ID from watch, youtu.be, shorts, live, music, or embed URLs.
  static String? parseYoutubeId(String rawUrl) {
    final trimmed = rawUrl.trim();
    final patterns = <RegExp>[
      RegExp(r'(?:youtu\.be/|youtube(?:-nocookie)?\.com/(?:shorts|live|embed|v)/)([A-Za-z0-9_-]{11})'),
      RegExp(r'[?&]v=([A-Za-z0-9_-]{11})'),
      RegExp(r'^([A-Za-z0-9_-]{11})$'),
    ];
    for (final re in patterns) {
      final m = re.firstMatch(trimmed);
      if (m != null && m.group(1) != null) {
        return m.group(1)!;
      }
    }
    return VideoId.parseVideoId(trimmed);
  }

  Future<ExtractedMediaInfo> extract(String url) async {
    final videoId = parseYoutubeId(url);
    if (videoId == null || videoId.isEmpty) {
      throw Exception('رابط يوتيوب غير صالح — تأكد من نسخ رابط المقطع بشكل صحيح');
    }

    String? title;
    String? author;
    String? thumbnailUrl;
    Duration? duration;
    String? lastReason;

    final collectedStreams = <_RawYtStream>[];
    final seenItags = <int>{};

    // 1. Direct InnerTube Multi-Client Extraction (fast, no WatchPage crash, no deno needed)
    for (final spec in _clients) {
      try {
        final resp = await _dio.post<Map<String, dynamic>>(
          'https://www.youtube.com/youtubei/v1/player?prettyPrint=false',
          data: {
            'context': {'client': spec.clientContext},
            'videoId': videoId,
            'contentCheckOk': true,
            'racyCheckOk': true,
          },
          options: Options(
            responseType: ResponseType.json,
            headers: {
              'Content-Type': 'application/json',
              'Accept': 'application/json',
              'User-Agent': spec.userAgent,
              'X-YouTube-Client-Name': spec.clientIdHeader,
              'Origin': 'https://www.youtube.com',
            },
          ),
        );

        final body = resp.data;
        if (body == null) continue;

        final playability = body['playabilityStatus'];
        final status =
            (playability is Map) ? playability['status']?.toString() : null;
        if (status != 'OK') {
          if (playability is Map && playability['reason'] != null) {
            lastReason ??= playability['reason'].toString();
          }
          continue;
        }

        final vd = body['videoDetails'];
        if (vd is Map) {
          final rawTitle = vd['title']?.toString().trim();
          if (rawTitle != null && rawTitle.isNotEmpty) {
            title ??= rawTitle;
          }
          final rawAuthor = vd['author']?.toString().trim();
          if (rawAuthor != null && rawAuthor.isNotEmpty) {
            author ??= rawAuthor;
          }
          final lenSec = int.tryParse('${vd['lengthSeconds'] ?? 0}') ?? 0;
          if (lenSec > 0) {
            duration ??= Duration(seconds: lenSec);
          }
          final thumbList = (vd['thumbnail'] is Map)
              ? (vd['thumbnail'] as Map)['thumbnails']
              : null;
          if (thumbList is List && thumbList.isNotEmpty) {
            final lastThumb = thumbList.last;
            if (lastThumb is Map && lastThumb['url'] != null) {
              thumbnailUrl ??= lastThumb['url'].toString();
            }
          }
        }

        final sd = body['streamingData'];
        if (sd is Map) {
          final formats = sd['formats'];
          if (formats is List) {
            for (final f in formats) {
              final parsed =
                  _parseFormatJson(f, userAgent: spec.userAgent, muxed: true);
              if (parsed != null && seenItags.add(parsed.itag)) {
                collectedStreams.add(parsed);
              }
            }
          }
          final adaptive = sd['adaptiveFormats'];
          if (adaptive is List) {
            for (final f in adaptive) {
              final parsed =
                  _parseFormatJson(f, userAgent: spec.userAgent, muxed: false);
              if (parsed != null && seenItags.add(parsed.itag)) {
                collectedStreams.add(parsed);
              }
            }
          }
        }

        // Stop early once we have muxed + HD video + mp4a audio!
        final hasMuxed = collectedStreams.any((s) => s.isMuxed);
        final hasHdVideo =
            collectedStreams.any((s) => s.isVideoOnly && s.height >= 720);
        final hasMp4Audio =
            collectedStreams.any((s) => s.isAudioOnly && s.isMp4aAudio);
        if (hasMuxed && hasHdVideo && hasMp4Audio) {
          break;
        }
      } catch (_) {}
    }

    // 2. Fallback to YoutubeExplode if InnerTube returned nothing
    if (collectedStreams.isEmpty) {
      await _fallbackViaYoutubeExplode(
        videoId: videoId,
        collectedStreams: collectedStreams,
        seenItags: seenItags,
        onMeta: (t, a, d, th) {
          title ??= t;
          author ??= a;
          duration ??= d;
          thumbnailUrl ??= th;
        },
      );
    }

    if (collectedStreams.isEmpty) {
      throw Exception(
        lastReason != null && lastReason.isNotEmpty
            ? 'تعذر استخراج الفيديو ($lastReason) — جرّب فتحه في المتصفح الذكي'
            : 'تعذر جلب روابط البث لهذا الفيديو — قد يكون خاصاً أو مقيداً بالعمر',
      );
    }

    // Fallback metadata from oEmbed if title was missing
    if (title == null || title!.isEmpty) {
      final oembed = await _fetchOembedMeta(videoId);
      title = oembed.title ?? 'YouTube_$videoId';
      author ??= oembed.author;
    }
    thumbnailUrl ??= 'https://i.ytimg.com/vi/$videoId/hqdefault.jpg';

    final qualities = _buildQualityOptions(
      sourceUrl: url.trim(),
      videoId: videoId,
      streams: collectedStreams,
    );

    if (qualities.isEmpty) {
      throw Exception('لم يتم العثور على جودات متاحة لهذا المقطع');
    }

    return ExtractedMediaInfo(
      originalUrl: url,
      platform: SocialPlatform.youtube,
      title: title!,
      author: author,
      thumbnailUrl: thumbnailUrl,
      duration: duration,
      qualities: qualities,
    );
  }

  _RawYtStream? _parseFormatJson(
    dynamic raw, {
    required String userAgent,
    required bool muxed,
  }) {
    if (raw is! Map) return null;
    final directUrl = raw['url']?.toString() ?? '';
    if (!directUrl.startsWith('http')) return null;

    final itag = (raw['itag'] as num?)?.toInt() ?? 0;
    if (itag <= 0) return null;

    final rawMime = raw['mimeType']?.toString() ?? '';
    final mimePart = rawMime.split(';').first.trim().toLowerCase();
    final codecsMatch = RegExp(r'codecs="([^"]+)"').firstMatch(rawMime);
    final codecs = codecsMatch?.group(1) ?? '';

    final bitrate = (raw['bitrate'] as num?)?.toInt() ??
        (raw['averageBitrate'] as num?)?.toInt() ??
        0;
    final contentLen = int.tryParse('${raw['contentLength'] ?? 0}') ?? 0;
    final width = (raw['width'] as num?)?.toInt() ?? 0;
    int height = (raw['height'] as num?)?.toInt() ?? 0;
    if (height <= 0 && raw['qualityLabel'] != null) {
      final m = RegExp(r'(\d+)p').firstMatch(raw['qualityLabel'].toString());
      height = int.tryParse(m?.group(1) ?? '0') ?? 0;
    }

    final isAudio = mimePart.startsWith('audio/') && !muxed;
    final isVideoOnly = mimePart.startsWith('video/') && !muxed;

    return _RawYtStream(
      itag: itag,
      url: directUrl,
      mimeType: mimePart,
      codecs: codecs,
      bitrate: bitrate,
      contentLength: contentLen,
      width: width,
      height: height,
      isMuxed: muxed,
      isAudioOnly: isAudio,
      isVideoOnly: isVideoOnly,
      userAgent: userAgent,
    );
  }

  List<MediaQualityOption> _buildQualityOptions({
    required String sourceUrl,
    required String videoId,
    required List<_RawYtStream> streams,
  }) {
    final videoOptions = <MediaQualityOption>[];
    final seenHeights = <int>{};

    // Best M4A (AAC) audio stream for pairing with 1080p/720p/480p H.264 MP4 video
    final mp4aAudios = streams
        .where((s) => s.isAudioOnly && (s.isMp4Container || s.isMp4aAudio))
        .toList()
      ..sort((a, b) => b.bitrate.compareTo(a.bitrate));
    final bestMuxAudio = mp4aAudios.isNotEmpty
        ? mp4aAudios.firstWhere(
            (a) => a.itag == 140,
            orElse: () => mp4aAudios.first,
          )
        : null;

    // 1. Progressive Muxed streams (e.g. 360p / 720p direct MP4 with audio)
    final muxedStreams = streams.where((s) => s.isMuxed && s.height > 0).toList()
      ..sort((a, b) {
        final hCmp = b.height.compareTo(a.height);
        if (hCmp != 0) return hCmp;
        if (a.isMp4Container && !b.isMp4Container) return -1;
        if (b.isMp4Container && !a.isMp4Container) return 1;
        return b.bitrate.compareTo(a.bitrate);
      });

    for (final s in muxedStreams) {
      if (!seenHeights.add(s.height)) continue;
      final ext = s.isWebmContainer ? 'webm' : 'mp4';
      final qId = 'yt_muxed_${s.height}_$ext';
      videoOptions.add(
        MediaQualityOption(
          id: qId,
          label: _resolutionTitle(s.height),
          badge: 'فيديو + صوت • مباشر',
          formatLabel: ext.toUpperCase(),
          directUrl: s.url,
          extension: ext,
          expectedBytes: s.contentLength,
          isAudioOnly: false,
          supportsMultiChunk: true,
          headers: {
            'User-Agent': s.userAgent,
            'Accept': '*/*',
            'Accept-Encoding': 'identity',
            metaSourceUrlKey: sourceUrl,
            metaQualityIdKey: qId,
            metaYtVideoIdKey: videoId,
            metaYtStreamTagKey: '${s.itag}',
            metaYtHeightKey: '${s.height}',
            metaYtIsAudioKey: '0',
          },
        ),
      );
    }

    // 2. HD Video + Audio (1080p / 720p / 480p / 240p) losslessly muxed via Android MediaMuxer
    const targetHeights = [1080, 720, 480, 360, 240];
    final avcVideoOnly = streams
        .where((s) => s.isVideoOnly && s.isMp4Container && s.isAvcVideo)
        .toList()
      ..sort((a, b) => b.bitrate.compareTo(a.bitrate));

    for (final h in targetHeights) {
      if (seenHeights.contains(h)) continue;
      _RawYtStream? vMatch;
      for (final s in avcVideoOnly) {
        if (s.height == h) {
          vMatch = s;
          break;
        }
      }
      if (vMatch == null) continue;
      seenHeights.add(h);

      if (bestMuxAudio != null) {
        final combinedBytes = (vMatch.contentLength > 0 &&
                bestMuxAudio.contentLength > 0)
            ? (vMatch.contentLength + bestMuxAudio.contentLength)
            : vMatch.contentLength;
        final qId = 'yt_hd_mux_${h}_mp4';
        videoOptions.add(
          MediaQualityOption(
            id: qId,
            label: _resolutionTitle(h),
            badge: 'فيديو + صوت • HD كامل',
            formatLabel: 'MP4',
            directUrl: vMatch.url,
            extension: 'mp4',
            expectedBytes: combinedBytes,
            isAudioOnly: false,
            supportsMultiChunk: true,
            headers: {
              'User-Agent': vMatch.userAgent,
              'Accept': '*/*',
              'Accept-Encoding': 'identity',
              metaSourceUrlKey: sourceUrl,
              metaQualityIdKey: qId,
              metaYtVideoIdKey: videoId,
              metaYtStreamTagKey: '${vMatch.itag}',
              metaYtHeightKey: '$h',
              metaYtIsAudioKey: '0',
              metaMuxAudioUrlKey: bestMuxAudio.url,
              metaMuxAudioSizeKey: '${bestMuxAudio.contentLength}',
              metaMuxAudioUaKey: bestMuxAudio.userAgent,
            },
          ),
        );
      } else {
        final qId = 'yt_vo_${h}_mp4';
        videoOptions.add(
          MediaQualityOption(
            id: qId,
            label: _resolutionTitle(h),
            badge: 'فيديو بدون صوت • MP4',
            formatLabel: 'MP4',
            directUrl: vMatch.url,
            extension: 'mp4',
            expectedBytes: vMatch.contentLength,
            isAudioOnly: false,
            supportsMultiChunk: true,
            headers: {
              'User-Agent': vMatch.userAgent,
              'Accept': '*/*',
              'Accept-Encoding': 'identity',
              metaSourceUrlKey: sourceUrl,
              metaQualityIdKey: qId,
              metaYtVideoIdKey: videoId,
              metaYtStreamTagKey: '${vMatch.itag}',
              metaYtHeightKey: '$h',
              metaYtIsAudioKey: '0',
            },
          ),
        );
      }
    }

    videoOptions.sort(
      (a, b) => _extractHeight(b.label).compareTo(_extractHeight(a.label)),
    );

    // 3. Audio-Only Options (True M4A AAC & WEBM Opus — full HTTP Range + Pause/Resume!)
    final audioStreams = streams.where((s) => s.isAudioOnly).toList()
      ..sort((a, b) {
        if (a.isMp4Container && !b.isMp4Container) return -1;
        if (b.isMp4Container && !a.isMp4Container) return 1;
        return b.bitrate.compareTo(a.bitrate);
      });

    final audioOptions = <MediaQualityOption>[];
    final seenAudioKeys = <String>{};

    for (final audio in audioStreams) {
      final realExt = audio.isMp4Container ? 'm4a' : 'webm';
      final realFormat = realExt.toUpperCase();
      final kbps = (audio.bitrate > 0 ? (audio.bitrate / 1000).round() : 128);
      final tier = kbps >= 110 ? 'high' : (kbps >= 65 ? 'med' : 'low');
      if (!seenAudioKeys.add('${realFormat}_$tier')) continue;

      final qualityDesc = kbps >= 110
          ? 'جودة صوت عالية'
          : (kbps >= 65 ? 'جودة صوت متوسطة' : 'جودة صوت اقتصادية');
      final qId = 'yt_audio_${realExt}_$tier';

      audioOptions.add(
        MediaQualityOption(
          id: qId,
          label: '$qualityDesc ($kbps kbps)',
          badge: 'صوت نقي • $realFormat',
          formatLabel: realFormat,
          directUrl: audio.url,
          extension: realExt,
          expectedBytes: audio.contentLength,
          isAudioOnly: true,
          supportsMultiChunk: true,
          headers: {
            'User-Agent': audio.userAgent,
            'Accept': '*/*',
            'Accept-Encoding': 'identity',
            metaSourceUrlKey: sourceUrl,
            metaQualityIdKey: qId,
            metaYtVideoIdKey: videoId,
            metaYtStreamTagKey: '${audio.itag}',
            metaYtHeightKey: '0',
            metaYtIsAudioKey: '1',
          },
        ),
      );
    }

    return [...videoOptions, ...audioOptions];
  }

  Future<void> _fallbackViaYoutubeExplode({
    required String videoId,
    required List<_RawYtStream> collectedStreams,
    required Set<int> seenItags,
    required void Function(
      String? title,
      String? author,
      Duration? duration,
      String? thumb,
    ) onMeta,
  }) async {
    final yt = YoutubeExplode();
    try {
      try {
        final v = await yt.videos.get(videoId);
        onMeta(v.title, v.author, v.duration, v.thumbnails.highResUrl);
      } catch (_) {}

      StreamManifest? manifest;
      try {
        manifest = await yt.videos.streams.getManifest(
          videoId,
          ytClients: [YoutubeApiClient.androidSdkless, YoutubeApiClient.ios],
          requireWatchPage: false,
        );
      } catch (_) {
        try {
          manifest = await yt.videos.streams.getManifest(videoId);
        } catch (_) {}
      }

      if (manifest == null) return;

      for (final s in manifest.muxed) {
        if (!seenItags.add(s.tag)) continue;
        collectedStreams.add(
          _RawYtStream(
            itag: s.tag,
            url: s.url.toString(),
            mimeType: 'video/${s.container.name.toLowerCase()}',
            codecs: s.videoCodec,
            bitrate: s.bitrate.bitsPerSecond,
            contentLength: s.size.totalBytes,
            width: s.videoResolution.width,
            height: s.videoResolution.height,
            isMuxed: true,
            isAudioOnly: false,
            isVideoOnly: false,
            userAgent: _uaForStreamUrl(s.url),
          ),
        );
      }
      for (final s in manifest.videoOnly) {
        if (!seenItags.add(s.tag)) continue;
        collectedStreams.add(
          _RawYtStream(
            itag: s.tag,
            url: s.url.toString(),
            mimeType: 'video/${s.container.name.toLowerCase()}',
            codecs: s.videoCodec,
            bitrate: s.bitrate.bitsPerSecond,
            contentLength: s.size.totalBytes,
            width: s.videoResolution.width,
            height: s.videoResolution.height,
            isMuxed: false,
            isAudioOnly: false,
            isVideoOnly: true,
            userAgent: _uaForStreamUrl(s.url),
          ),
        );
      }
      for (final s in manifest.audioOnly) {
        if (!seenItags.add(s.tag)) continue;
        collectedStreams.add(
          _RawYtStream(
            itag: s.tag,
            url: s.url.toString(),
            mimeType: 'audio/${s.container.name.toLowerCase()}',
            codecs: s.audioCodec,
            bitrate: s.bitrate.bitsPerSecond,
            contentLength: s.size.totalBytes,
            width: 0,
            height: 0,
            isMuxed: false,
            isAudioOnly: true,
            isVideoOnly: false,
            userAgent: _uaForStreamUrl(s.url),
          ),
        );
      }
    } finally {
      yt.close();
    }
  }

  String _uaForStreamUrl(Uri url) {
    final full = url.toString().toUpperCase();
    if (full.contains('C=IOS_PRODUCER') || full.contains('/C/IOS_PRODUCER/')) {
      return 'com.google.ios.youtubeproducer/0.147.945 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)';
    }
    if (full.contains('C=IOS') || full.contains('/C/IOS/')) {
      return 'com.google.ios.youtube/21.26.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)';
    }
    if (full.contains('ANDROID_VR')) {
      return 'com.google.android.apps.youtube.vr.oculus/1.60.19 (Linux; U; Android 12L; eureka-user Build/SQ3A.220605.009.A1) gzip';
    }
    return 'com.google.android.youtube/21.26.364 (Linux; U; Android 11) gzip';
  }

  Future<({String? title, String? author})> _fetchOembedMeta(
    String videoId,
  ) async {
    try {
      final resp = await _dio.get<Map<String, dynamic>>(
        'https://www.youtube.com/oembed',
        queryParameters: {
          'url': 'https://www.youtube.com/watch?v=$videoId',
          'format': 'json',
        },
      );
      return (
        title: resp.data?['title']?.toString(),
        author: resp.data?['author_name']?.toString(),
      );
    } catch (_) {
      return (title: null, author: null);
    }
  }

  String _resolutionTitle(int height) {
    if (height >= 1080) return '1080p Full HD';
    if (height >= 720) return '720p HD';
    if (height >= 480) return '480p SD';
    if (height >= 360) return '360p قياسية';
    return '${height}p';
  }

  int _extractHeight(String label) {
    final m = RegExp(r'(\d+)p').firstMatch(label);
    return int.tryParse(m?.group(1) ?? '0') ?? 0;
  }
}
