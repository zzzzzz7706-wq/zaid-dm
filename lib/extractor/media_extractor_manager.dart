import '../services/url_probe_service.dart';
import 'models/extracted_media.dart';
import 'social_extractor_service.dart';
import 'youtube_extractor_service.dart';

class MediaExtractorManager {
  final YoutubeExtractorService _youtubeExtractor = YoutubeExtractorService();
  late final SocialExtractorService _socialExtractor;

  MediaExtractorManager({required UrlProbeService probeService}) {
    _socialExtractor = SocialExtractorService(probeService: probeService);
  }

  bool isSocialMediaUrl(String url) =>
      SocialPlatform.isSupportedSocialUrl(url.trim());

  Future<ExtractedMediaInfo> extractMedia(String url) async {
    final cleanUrl = url.trim();
    final platform = SocialPlatform.detect(cleanUrl);
    if (platform == SocialPlatform.youtube) {
      return _youtubeExtractor.extract(cleanUrl);
    }
    return _socialExtractor.extract(cleanUrl, platform);
  }
}
