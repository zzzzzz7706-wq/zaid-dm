import 'package:youtube_explode_dart/youtube_explode_dart.dart';

import 'models/extracted_media.dart';

class YoutubeExtractorService {
  static const String metaYtVideoIdKey = 'X-Zaid-Yt-Video-Id';
  static const String metaYtStreamTagKey = 'X-Zaid-Yt-Stream-Tag';
  static const String metaYtHeightKey = 'X-Zaid-Yt-Height';
  static const String metaYtIsAudioKey = 'X-Zaid-Yt-Is-Audio';

  /// Fetches a comprehensive StreamManifest using YoutubeExplode's most reliable
  /// non-PO-token clients (androidSdkless default -> tv -> ios -> androidVr -> androidMusic).
  static Future<StreamManifest> fetchResilientManifest(
    YoutubeExplode yt,
    dynamic videoId,
  ) async {
    final collected = <StreamInfo>[];
    final seenKeys = <String>{};

    void addStreams(Iterable<StreamInfo> streams) {
      for (final s in streams) {
        final key = '${s.runtimeType}_${s.tag}';
        if (seenKeys.add(key)) {
          collected.add(s);
        }
      }
    }

    // 1. Default library client (androidSdkless + built-in tv fallback — no PO Token / no 403)
    try {
      final primary = await yt.videos.streams.getManifest(videoId);
      addStreams(primary.streams);
    } catch (_) {}

    // 2. Fallback & enrichment clients for music, Shorts, HLS HD muxed, or restricted videos
    final extraClients = <List<YoutubeApiClient>>[
      [YoutubeApiClient.ios],
      [YoutubeApiClient.safari],
      [YoutubeApiClient.androidVr],
      [YoutubeApiClient.tv],
      [YoutubeApiClient.androidMusic],
    ];

    for (final clientList in extraClients) {
      // Stop once we already have muxed/HLS video AND audio streams from primary+iOS
      final hasAudio = collected.whereType<AudioOnlyStreamInfo>().isNotEmpty;
      final hasGoodVideo = collected.whereType<MuxedStreamInfo>().isNotEmpty &&
          (collected.whereType<HlsMuxedStreamInfo>().isNotEmpty ||
              collected.whereType<VideoOnlyStreamInfo>().any(
                    (v) => v.videoResolution.height >= 720,
                  ));
      if (hasAudio && hasGoodVideo) break;

      try {
        final extra = await yt.videos.streams.getManifest(
          videoId,
          ytClients: clientList,
        );
        addStreams(extra.streams);
      } catch (_) {}
    }

    if (collected.isEmpty) {
      throw Exception(
        'تعذر جلب روابط البث لهذا الفيديو (قد يكون خاصاً أو مقيداً بالعمر — جرّب فتحه في المتصفح الذكي)',
      );
    }

    return StreamManifest(collected);
  }

  Future<ExtractedMediaInfo> extract(String url) async {
    final yt = YoutubeExplode();
    try {
      final parsedId = VideoId.parseVideoId(url.trim()) ?? url.trim();
      final video = await yt.videos.get(parsedId);
      final manifest = await fetchResilientManifest(yt, video.id);

      final videoOptions = <MediaQualityOption>[];
      final seenVideoHeights = <int>{};

      // 1. Combined Video + Audio (Muxed MP4/WEBM)
      final muxedList = manifest.muxed.toList()
        ..sort((a, b) {
          final hCmp = b.videoResolution.height.compareTo(
            a.videoResolution.height,
          );
          if (hCmp != 0) return hCmp;
          if (a.container.name == 'mp4' && b.container.name != 'mp4') return -1;
          if (b.container.name == 'mp4' && a.container.name != 'mp4') return 1;
          return b.bitrate.bitsPerSecond.compareTo(a.bitrate.bitsPerSecond);
        });

      for (final stream in muxedList) {
        final height = stream.videoResolution.height;
        if (height <= 0 || !seenVideoHeights.add(height)) continue;

        final ext = stream.container.name.toLowerCase() == 'webm'
            ? 'webm'
            : 'mp4';

        videoOptions.add(
          MediaQualityOption(
            id: 'yt_muxed_${height}_$ext',
            label: _resolutionTitle(height),
            badge: 'فيديو + صوت • مباشر',
            formatLabel: ext.toUpperCase(),
            directUrl: stream.url.toString(),
            extension: ext,
            expectedBytes: stream.size.totalBytes,
            isAudioOnly: false,
            supportsMultiChunk: _canSafelyMultiChunkYoutube(stream.url),
            headers: _buildStreamHeaders(
              streamUrl: stream.url,
              videoId: video.id.value,
              streamTag: stream.tag,
              height: height,
              isAudio: false,
            ),
          ),
        );
      }

      // 2. HLS Muxed Streams (720p / 1080p WITH audio from iOS/Safari client!)
      final hlsMuxedList = manifest.hls.whereType<HlsMuxedStreamInfo>().toList()
        ..sort(
          (a, b) => b.videoResolution.height.compareTo(a.videoResolution.height),
        );

      for (final hls in hlsMuxedList) {
        final height = hls.videoResolution.height;
        if (height < 480 || !seenVideoHeights.add(height)) continue;

        videoOptions.add(
          MediaQualityOption(
            id: 'yt_hls_${height}_ts',
            label: _resolutionTitle(height),
            badge: 'فيديو + صوت • HLS متزامن',
            formatLabel: 'MP4/HLS',
            directUrl: hls.url.toString(),
            extension: 'm3u8',
            expectedBytes: hls.size.totalBytes,
            isAudioOnly: false,
            supportsMultiChunk: true,
            headers: _buildStreamHeaders(
              streamUrl: hls.url,
              videoId: video.id.value,
              streamTag: hls.tag,
              height: height,
              isAudio: false,
            ),
          ),
        );
      }

      // 3. Additional HD Video-only resolutions (1080p / 720p / 480p / 360p) not yet present
      const standardHeights = [1080, 720, 480, 360];
      final videoOnlyCandidates = manifest.videoOnly.toList()
        ..sort((a, b) {
          if (a.container.name == 'mp4' && b.container.name != 'mp4') return -1;
          if (b.container.name == 'mp4' && a.container.name != 'mp4') return 1;
          return b.bitrate.bitsPerSecond.compareTo(a.bitrate.bitsPerSecond);
        });

      for (final targetH in standardHeights) {
        if (seenVideoHeights.contains(targetH)) continue;
        VideoOnlyStreamInfo? match;
        for (final s in videoOnlyCandidates) {
          if (s.videoResolution.height == targetH) {
            match = s;
            break;
          }
        }
        if (match == null) continue;
        seenVideoHeights.add(targetH);

        final ext = match.container.name.toLowerCase() == 'webm'
            ? 'webm'
            : 'mp4';

        videoOptions.add(
          MediaQualityOption(
            id: 'yt_vo_${targetH}_$ext',
            label: _resolutionTitle(targetH),
            badge: targetH >= 1080
                ? 'Full HD (فيديو فقط)'
                : (targetH >= 720 ? 'HD (فيديو فقط)' : 'SD (فيديو فقط)'),
            formatLabel: ext.toUpperCase(),
            directUrl: match.url.toString(),
            extension: ext,
            expectedBytes: match.size.totalBytes,
            isAudioOnly: false,
            supportsMultiChunk: _canSafelyMultiChunkYoutube(match.url),
            headers: _buildStreamHeaders(
              streamUrl: match.url,
              videoId: video.id.value,
              streamTag: match.tag,
              height: targetH,
              isAudio: false,
            ),
          ),
        );
      }

      videoOptions.sort(
        (a, b) => _extractHeight(b.label).compareTo(_extractHeight(a.label)),
      );

      // 4. Audio-Only streams: true M4A (AAC) and WEBM (Opus) deduplicated by format + tier
      final audioStreams = manifest.audioOnly.toList()
        ..sort((a, b) {
          final aIsMp4 = a.container.name.toLowerCase() == 'mp4';
          final bIsMp4 = b.container.name.toLowerCase() == 'mp4';
          if (aIsMp4 && !bIsMp4) return -1;
          if (bIsMp4 && !aIsMp4) return 1;
          return b.bitrate.bitsPerSecond.compareTo(a.bitrate.bitsPerSecond);
        });

      final audioOptions = <MediaQualityOption>[];
      final seenAudioKeys = <String>{};

      for (final audio in audioStreams) {
        final rawContainer = audio.container.name.toLowerCase();
        final realExt = rawContainer == 'mp4' ? 'm4a' : rawContainer;
        final realFormat = realExt.toUpperCase();
        final kbps = (audio.bitrate.bitsPerSecond / 1000).round();
        final tierBucket = kbps >= 110
            ? 'high'
            : (kbps >= 65 ? 'med' : 'low');
        final dedupKey = '${realFormat}_$tierBucket';

        if (!seenAudioKeys.add(dedupKey)) continue;

        final qualityDesc = kbps >= 110
            ? 'جودة صوت عالية'
            : (kbps >= 65 ? 'جودة صوت متوسطة' : 'جودة صوت اقتصادية');

        audioOptions.add(
          MediaQualityOption(
            id: 'yt_audio_${realExt}_$kbps',
            label: '$qualityDesc ($kbps kbps)',
            badge: 'صوت نقي • $realFormat',
            formatLabel: realFormat,
            directUrl: audio.url.toString(),
            extension: realExt,
            expectedBytes: audio.size.totalBytes,
            isAudioOnly: true,
            supportsMultiChunk: false,
            headers: _buildStreamHeaders(
              streamUrl: audio.url,
              videoId: video.id.value,
              streamTag: audio.tag,
              height: 0,
              isAudio: true,
            ),
          ),
        );
      }

      final combined = [...videoOptions, ...audioOptions];
      if (combined.isEmpty) {
        throw Exception('لم يتم العثور على جودات متاحة لهذا الفيديو');
      }

      return ExtractedMediaInfo(
        originalUrl: url,
        platform: SocialPlatform.youtube,
        title: video.title,
        author: video.author,
        thumbnailUrl: video.thumbnails.highResUrl,
        duration: video.duration,
        qualities: combined,
      );
    } finally {
      yt.close();
    }
  }

  /// Android/iOS YouTube URLs accept parallel Range chunks when using matching client UA;
  /// DownloadEngine also automatically falls back to Single-thread / YoutubeExplode stream on 403.
  bool _canSafelyMultiChunkYoutube(Uri url) => true;

  Map<String, String> _buildStreamHeaders({
    required Uri streamUrl,
    required String videoId,
    required int streamTag,
    required int height,
    required bool isAudio,
  }) {
    final clientParam = (streamUrl.queryParameters['c'] ?? '').toUpperCase();
    String userAgent;
    if (clientParam.contains('IOS')) {
      userAgent =
          'com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)';
    } else if (clientParam.contains('ANDROID_VR')) {
      userAgent =
          'com.google.android.apps.youtube.vr.oculus/1.56.21 (Linux; U; Android 12; en_US; Quest 3; Build/SQ3A.220605.009.A1) gzip';
    } else if (clientParam.contains('ANDROID')) {
      userAgent =
          'com.google.android.youtube/20.10.38 (Linux; U; Android 11) gzip';
    } else if (clientParam.contains('TV')) {
      userAgent =
          'Mozilla/5.0 (ChromiumStylePlatform) Cobalt/Version,gzip(gfe)';
    } else {
      userAgent =
          'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/15.5 Safari/605.1.15';
    }

    return {
      'User-Agent': userAgent,
      'Accept': '*/*',
      'Accept-Encoding': 'identity',
      'Connection': 'keep-alive',
      metaYtVideoIdKey: videoId,
      metaYtStreamTagKey: '$streamTag',
      metaYtHeightKey: '$height',
      metaYtIsAudioKey: isAudio ? '1' : '0',
    };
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
