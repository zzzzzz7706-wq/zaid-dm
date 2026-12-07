import 'package:youtube_explode_dart/youtube_explode_dart.dart';

import 'models/extracted_media.dart';

class YoutubeExtractorService {
  static const String metaYtVideoIdKey = 'X-Zaid-Yt-Video-Id';
  static const String metaYtStreamTagKey = 'X-Zaid-Yt-Stream-Tag';

  Future<ExtractedMediaInfo> extract(String url) async {
    final yt = YoutubeExplode();
    try {
      final parsedId = VideoId.parseVideoId(url.trim()) ?? url.trim();
      final video = await yt.videos.get(parsedId);

      StreamManifest manifest;
      try {
        manifest = await yt.videos.streams.getManifest(
          video.id,
          ytClients: [
            YoutubeApiClient.androidVr,
            YoutubeApiClient.safari,
          ],
        );
      } catch (_) {
        manifest = await yt.videos.streams.getManifest(video.id);
      }

      final options = <MediaQualityOption>[];
      final seenVideoHeights = <int>{};

      // 1. Combined Video + Audio (Muxed) streams sorted highest to lowest resolution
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
        if (height <= 0 || seenVideoHeights.contains(height)) continue;
        seenVideoHeights.add(height);

        final ext = stream.container.name.toLowerCase() == 'webm'
            ? 'webm'
            : 'mp4';
        final fmt = ext.toUpperCase();

        options.add(
          MediaQualityOption(
            id: 'yt_muxed_${height}_$ext',
            label: _resolutionTitle(height),
            badge: 'فيديو + صوت',
            formatLabel: fmt,
            directUrl: stream.url.toString(),
            extension: ext,
            expectedBytes: stream.size.totalBytes,
            isAudioOnly: false,
            supportsMultiChunk: true,
            headers: _buildStreamHeaders(
              streamUrl: stream.url,
              videoId: video.id.value,
              streamTag: stream.tag,
            ),
          ),
        );
      }

      // 2. Additional HD Video resolutions not present in muxed (1080p / 720p / 480p / 360p)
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
        final fmt = ext.toUpperCase();

        options.add(
          MediaQualityOption(
            id: 'yt_hd_${targetH}_$ext',
            label: _resolutionTitle(targetH),
            badge: targetH >= 1080 ? 'Full HD' : (targetH >= 720 ? 'HD' : 'SD'),
            formatLabel: fmt,
            directUrl: match.url.toString(),
            extension: ext,
            expectedBytes: match.size.totalBytes,
            isAudioOnly: false,
            supportsMultiChunk: true,
            headers: _buildStreamHeaders(
              streamUrl: match.url,
              videoId: video.id.value,
              streamTag: match.tag,
            ),
          ),
        );
      }

      // Sort video options strictly from highest resolution to lowest
      final videoOptions = options.where((o) => !o.isAudioOnly).toList()
        ..sort((a, b) => _extractHeight(b.label).compareTo(_extractHeight(a.label)));

      // 3. Audio-Only streams: true format (M4A for mp4 AAC, WEBM for Opus), deduplicated by format + bitrate tier
      final audioStreams = manifest.audioOnly.toList()
        ..sort((a, b) {
          // Prefer M4A (mp4 container) first for universal Android media player support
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
        // Bucket bitrates (e.g. 128-165 -> High, 60-96 -> Medium, <60 -> Low) to prevent near-identical duplicates
        final tierBucket = kbps >= 110
            ? 'high'
            : (kbps >= 65 ? 'med' : 'low');
        final dedupKey = '${realFormat}_$tierBucket';

        if (seenAudioKeys.contains(dedupKey)) continue;
        seenAudioKeys.add(dedupKey);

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
            // Audio streams use direct stream / single-thread to avoid HTTP 403 Range blocks
            supportsMultiChunk: false,
            headers: _buildStreamHeaders(
              streamUrl: audio.url,
              videoId: video.id.value,
              streamTag: audio.tag,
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

  Map<String, String> _buildStreamHeaders({
    required Uri streamUrl,
    required String videoId,
    required int streamTag,
  }) {
    final clientParam = (streamUrl.queryParameters['c'] ?? '').toUpperCase();
    String userAgent;
    if (clientParam.contains('IOS') || clientParam.contains('SAFARI')) {
      userAgent =
          'Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1';
    } else if (clientParam.contains('ANDROID_VR')) {
      userAgent =
          'com.google.android.apps.youtube.vr.oculus/1.56.21 (Linux; U; Android 12; en_US; Quest 3; Build/SQ3A.220605.009.A1) gzip';
    } else if (clientParam.contains('ANDROID')) {
      userAgent =
          'com.google.android.youtube/19.29.37 (Linux; U; Android 14; en_US) gzip';
    } else {
      userAgent =
          'Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36';
    }

    return {
      'User-Agent': userAgent,
      'Accept': '*/*',
      'Accept-Encoding': 'identity',
      'Connection': 'keep-alive',
      'Origin': 'https://www.youtube.com',
      'Referer': 'https://www.youtube.com/',
      metaYtVideoIdKey: videoId,
      metaYtStreamTagKey: '$streamTag',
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
