import 'file_category.dart';

class UrlProbeResult {
  final String resolvedUrl;
  final String fileName;
  final int totalBytes;
  final bool supportsRange;
  final String? mimeType;
  final FileCategory category;

  const UrlProbeResult({
    required this.resolvedUrl,
    required this.fileName,
    required this.totalBytes,
    required this.supportsRange,
    this.mimeType,
    required this.category,
  });
}
