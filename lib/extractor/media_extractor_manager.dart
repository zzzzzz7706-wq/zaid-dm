import 'dart:async';

import '../services/url_probe_service.dart';
import 'models/extracted_media.dart';
import 'social_extractor_service.dart';
import 'youtube_extractor_service.dart';

class MediaExtractorManager {
  static const Duration _cacheTtl = Duration(minutes: 15);

  final YoutubeExtractorService _youtubeExtractor = YoutubeExtractorService();
  late final SocialExtractorService _socialExtractor;

  final Map<String, ({ExtractedMediaInfo info, DateTime cachedAt})> _cache = {};
  final Map<String, Future<ExtractedMediaInfo>> _inFlight = {};

  MediaExtractorManager({required UrlProbeService probeService}) {
    _socialExtractor = SocialExtractorService(probeService: probeService);
  }

  bool isSocialMediaUrl(String url) =>
      SocialPlatform.isSupportedSocialUrl(url.trim());

  YoutubeExtractorService get youtubeExtractor => _youtubeExtractor;

  /// Returns cached media qualities synchronously in 0ms if still fresh.
  ExtractedMediaInfo? getCached(String url) {
    final key = url.trim();
    final entry = _cache[key];
    if (entry == null) return null;
    if (DateTime.now().difference(entry.cachedAt) > _cacheTtl) {
      _cache.remove(key);
      return null;
    }
    return entry.info;
  }

  /// Pre-warms extraction silently in the background (e.g. when link is detected in clipboard)
  /// so opening the Quality Picker Sheet resolves instantaneously!
  void prefetchMedia(String url) {
    final clean = url.trim();
    if (clean.isEmpty || !isSocialMediaUrl(clean)) return;
    if (getCached(clean) != null || _inFlight.containsKey(clean)) return;
    unawaited(extractMedia(clean).catchError((_) => const ExtractedMediaInfo(
          originalUrl: '',
          platform: SocialPlatform.generic,
          title: '',
          qualities: [],
        )));
  }

  Future<ExtractedMediaInfo> extractMedia(
    String url, {
    bool forceRefresh = false,
  }) {
    final cleanUrl = url.trim();
    if (!forceRefresh) {
      final cached = getCached(cleanUrl);
      if (cached != null && cached.qualities.isNotEmpty) {
        return Future.value(cached);
      }
      final active = _inFlight[cleanUrl];
      if (active != null) return active;
    } else {
      _cache.remove(cleanUrl);
    }

    final future = _performExtraction(cleanUrl);
    _inFlight[cleanUrl] = future;
    future.then((info) {
      if (info.qualities.isNotEmpty) {
        if (_cache.length >= 40) {
          _cache.remove(_cache.keys.first);
        }
        _cache[cleanUrl] = (info: info, cachedAt: DateTime.now());
      }
    }).whenComplete(() {
      _inFlight.remove(cleanUrl);
    });
    return future;
  }

  Future<ExtractedMediaInfo> _performExtraction(String cleanUrl) {
    final platform = SocialPlatform.detect(cleanUrl);
    if (platform == SocialPlatform.youtube) {
      return _youtubeExtractor.extract(cleanUrl);
    }
    return _socialExtractor.extract(cleanUrl, platform);
  }
}
