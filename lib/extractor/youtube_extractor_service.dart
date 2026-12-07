import 'package:youtube_explode_dart/youtube_explode_dart.dart';

import 'models/extracted_media.dart';

class YoutubeExtractorService {
  Future<ExtractedMediaInfo> extract(String url) async {
    final yt = YoutubeExplode();
    try {
      final parsedId = VideoId.parseVideoId(url.trim()) ?? url.trim();
      final video = await yt.videos.get(parsedId);
      final manifest = await yt.videos.streams.getManifest(video.id);

      final options = <MediaQualityOption>[];
      final targetHeights = [1080, 720, 480, 360];

      // 1. Collect Muxed streams (Video + Audio combined, typically 360p/720p)
      final muxedByHeight = <int, MuxedStreamInfo>{};
      for (final stream in manifest.muxed) {
        final h = stream.videoResolution.height;
        final existing = muxedByHeight[h];
        if (existing == null ||
            (stream.container.name == 'mp4' &&
                existing.container.name != 'mp4') ||
            stream.bitrate.bitsPerSecond > existing.bitrate.bitsPerSecond) {
          muxedByHeight[h] = stream;
        }
      }

      // 2. Collect Video-only HD streams (720p / 1080p MP4 preferred)
      final videoOnlyByHeight = <int, VideoOnlyStreamInfo>{};
      for (final stream in manifest.videoOnly) {
        final h = stream.videoResolution.height;
        if (!targetHeights.contains(h)) continue;
        final existing = videoOnlyByHeight[h];
        if (existing == null ||
            (stream.container.name == 'mp4' &&
                existing.container.name != 'mp4') ||
            stream.bitrate.bitsPerSecond > existing.bitrate.bitsPerSecond) {
          videoOnlyByHeight[h] = stream;
        }
      }

      // Build ordered video quality options (1080p, 720p, 480p, 360p)
      for (final h in targetHeights) {
        final muxed = muxedByHeight[h];
        if (muxed != null) {
          options.add(
            MediaQualityOption(
              id: 'yt_muxed_$h',
              label: '${h}p (${muxed.container.name.toUpperCase()})',
              badge: h >= 720 ? 'HD + صوت' : 'فيديو + صوت',
              directUrl: muxed.url.toString(),
              extension: muxed.container.name,
              expectedBytes: muxed.size.totalBytes,
              isAudioOnly: false,
            ),
          );
          continue;
        }

        final vo = videoOnlyByHeight[h];
        if (vo != null) {
          options.add(
            MediaQualityOption(
              id: 'yt_vo_$h',
              label: '${h}p (${vo.container.name.toUpperCase()})',
              badge: h >= 1080 ? 'Full HD' : (h >= 720 ? 'HD' : 'SD'),
              directUrl: vo.url.toString(),
              extension: vo.container.name,
              expectedBytes: vo.size.totalBytes,
              isAudioOnly: false,
            ),
          );
        }
      }

      // Fallback if video has unusual non-standard resolution
      if (options.isEmpty && manifest.muxed.isNotEmpty) {
        final fallbackMuxed = manifest.muxed.first;
        options.add(
          MediaQualityOption(
            id: 'yt_muxed_default',
            label:
                '${fallbackMuxed.qualityLabel} (${fallbackMuxed.container.name.toUpperCase()})',
            badge: 'فيديو + صوت',
            directUrl: fallbackMuxed.url.toString(),
            extension: fallbackMuxed.container.name,
            expectedBytes: fallbackMuxed.size.totalBytes,
          ),
        );
      }

      // 3. Audio-only options (M4A & MP3-compatible audio stream)
      final audioStreams = manifest.audioOnly.toList()
        ..sort(
          (a, b) => b.bitrate.bitsPerSecond.compareTo(a.bitrate.bitsPerSecond),
        );

      if (audioStreams.isNotEmpty) {
        final mp4Audio = audioStreams.where((a) => a.container.name == 'mp4');
        final bestAudio =
            mp4Audio.isNotEmpty ? mp4Audio.first : audioStreams.first;
        final kbps = (bestAudio.bitrate.bitsPerSecond / 1000).round();

        options.add(
          MediaQualityOption(
            id: 'yt_audio_m4a',
            label: 'صوت فقط M4A ($kbps kbps)',
            badge: 'صوت نقي',
            directUrl: bestAudio.url.toString(),
            extension: 'm4a',
            expectedBytes: bestAudio.size.totalBytes,
            isAudioOnly: true,
          ),
        );

        options.add(
          MediaQualityOption(
            id: 'yt_audio_mp3',
            label: 'صوت فقط MP3 ($kbps kbps)',
            badge: 'MP3',
            directUrl: bestAudio.url.toString(),
            extension: 'mp3',
            expectedBytes: bestAudio.size.totalBytes,
            isAudioOnly: true,
          ),
        );
      }

      if (options.isEmpty) {
        throw Exception('لم يتم العثور على روابط متاحة لهذا الفيديو');
      }

      return ExtractedMediaInfo(
        originalUrl: url,
        platform: SocialPlatform.youtube,
        title: video.title,
        author: video.author,
        thumbnailUrl: video.thumbnails.highResUrl,
        duration: video.duration,
        qualities: options,
      );
    } finally {
      yt.close();
    }
  }
}
