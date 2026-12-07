import '../../domain/models/file_category.dart';

class SniffedMedia {
  final String url;
  final String title;
  final String extension;
  final FileCategory category;
  final int sizeBytes;
  final Map<String, String> headers;
  final DateTime detectedAt;

  const SniffedMedia({
    required this.url,
    required this.title,
    required this.extension,
    required this.category,
    this.sizeBytes = 0,
    this.headers = const {},
    required this.detectedAt,
  });

  SniffedMedia copyWith({
    String? title,
    int? sizeBytes,
  }) {
    return SniffedMedia(
      url: url,
      title: title ?? this.title,
      extension: extension,
      category: category,
      sizeBytes: sizeBytes ?? this.sizeBytes,
      headers: headers,
      detectedAt: detectedAt,
    );
  }
}
