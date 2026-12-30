import 'package:flutter/material.dart';

import '../../domain/models/file_category.dart';

enum SocialPlatform {
  youtube('يوتيوب', Color(0xFFE53935), Icons.smart_display_rounded),
  tiktok('تيك توك', Color(0xFF00BFA5), Icons.music_video_rounded),
  facebook('فيسبوك', Color(0xFF1877F2), Icons.facebook_rounded),
  instagram('إنستغرام', Color(0xFFD81B60), Icons.camera_alt_rounded),
  unknown('رابط وسائط', Color(0xFF546E7A), Icons.public_rounded);

  final String arabicName;
  final Color color;
  final IconData icon;

  const SocialPlatform(this.arabicName, this.color, this.icon);

  static SocialPlatform detect(String url) {
    final lower = url.toLowerCase();
    if (lower.contains('youtube.com/') ||
        lower.contains('youtu.be/') ||
        lower.contains('youtube-nocookie.com/')) {
      return SocialPlatform.youtube;
    }
    if (lower.contains('tiktok.com/')) {
      return SocialPlatform.tiktok;
    }
    if (lower.contains('facebook.com/') ||
        lower.contains('fb.watch/') ||
        lower.contains('fb.com/') ||
        lower.contains('fb.gg/')) {
      return SocialPlatform.facebook;
    }
    if (lower.contains('instagram.com/') || lower.contains('instagr.am/')) {
      return SocialPlatform.instagram;
    }
    return SocialPlatform.unknown;
  }

  static bool isSupportedSocialUrl(String url) {
    return detect(url) != SocialPlatform.unknown;
  }
}

class MediaQualityOption {
  final String id;
  final String label;
  final String badge;
  final String formatLabel;
  final String directUrl;
  final String extension;
  final int expectedBytes;
  final bool isAudioOnly;
  final bool supportsMultiChunk;
  final Map<String, String> headers;

  const MediaQualityOption({
    required this.id,
    required this.label,
    required this.badge,
    String? formatLabel,
    required this.directUrl,
    required this.extension,
    this.expectedBytes = 0,
    this.isAudioOnly = false,
    this.supportsMultiChunk = true,
    this.headers = const {},
  }) : formatLabel = formatLabel ?? extension;

  FileCategory get category =>
      isAudioOnly ? FileCategory.audio : FileCategory.video;
}

class ExtractedMediaInfo {
  final String originalUrl;
  final SocialPlatform platform;
  final String title;
  final String? author;
  final String? thumbnailUrl;
  final Duration? duration;
  final List<MediaQualityOption> qualities;

  const ExtractedMediaInfo({
    required this.originalUrl,
    required this.platform,
    required this.title,
    this.author,
    this.thumbnailUrl,
    this.duration,
    required this.qualities,
  });

  List<MediaQualityOption> get videoQualities =>
      qualities.where((q) => !q.isAudioOnly).toList(growable: false);

  List<MediaQualityOption> get audioQualities =>
      qualities.where((q) => q.isAudioOnly).toList(growable: false);
}
