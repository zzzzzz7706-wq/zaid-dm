import 'dart:convert';
import 'package:path/path.dart' as p;

import 'download_chunk.dart';
import 'download_status.dart';
import 'file_category.dart';

class DownloadTask {
  final String id;
  final String url;
  final String fileName;
  final String saveDirectory;
  final int totalBytes;
  final int downloadedBytes;
  final int chunksCount;
  final bool supportsRange;
  final FileCategory category;
  final DownloadStatus status;
  final double speedBytesPerSec;
  final int? etaSeconds;
  final String? errorMessage;
  final Map<String, String> headers;
  final DateTime createdAt;
  final DateTime? completedAt;
  final List<DownloadChunk> chunks;

  const DownloadTask({
    required this.id,
    required this.url,
    required this.fileName,
    required this.saveDirectory,
    required this.totalBytes,
    this.downloadedBytes = 0,
    this.chunksCount = 8,
    this.supportsRange = true,
    this.category = FileCategory.other,
    this.status = DownloadStatus.queued,
    this.speedBytesPerSec = 0.0,
    this.etaSeconds,
    this.errorMessage,
    this.headers = const {},
    required this.createdAt,
    this.completedAt,
    this.chunks = const [],
  });

  String get filePath => p.join(saveDirectory, fileName);

  double get progress {
    if (status == DownloadStatus.completed) return 1.0;
    if (totalBytes <= 0) return 0.0;
    return (downloadedBytes / totalBytes).clamp(0.0, 1.0);
  }

  DownloadTask copyWith({
    String? url,
    String? fileName,
    String? saveDirectory,
    int? totalBytes,
    int? downloadedBytes,
    int? chunksCount,
    bool? supportsRange,
    FileCategory? category,
    DownloadStatus? status,
    double? speedBytesPerSec,
    int? etaSeconds,
    bool clearEta = false,
    String? errorMessage,
    bool clearError = false,
    Map<String, String>? headers,
    DateTime? completedAt,
    List<DownloadChunk>? chunks,
  }) {
    return DownloadTask(
      id: id,
      url: url ?? this.url,
      fileName: fileName ?? this.fileName,
      saveDirectory: saveDirectory ?? this.saveDirectory,
      totalBytes: totalBytes ?? this.totalBytes,
      downloadedBytes: downloadedBytes ?? this.downloadedBytes,
      chunksCount: chunksCount ?? this.chunksCount,
      supportsRange: supportsRange ?? this.supportsRange,
      category: category ?? this.category,
      status: status ?? this.status,
      speedBytesPerSec: speedBytesPerSec ?? this.speedBytesPerSec,
      etaSeconds: clearEta ? null : (etaSeconds ?? this.etaSeconds),
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      headers: headers ?? this.headers,
      createdAt: createdAt,
      completedAt: completedAt ?? this.completedAt,
      chunks: chunks ?? this.chunks,
    );
  }

  Map<String, Object?> toMap() {
    return {
      'id': id,
      'url': url,
      'file_name': fileName,
      'save_directory': saveDirectory,
      'total_bytes': totalBytes,
      'downloaded_bytes': downloadedBytes,
      'chunks_count': chunksCount,
      'supports_range': supportsRange ? 1 : 0,
      'category': category.name,
      'status': status.name,
      'error_message': errorMessage,
      'headers_json': headers.isEmpty ? null : jsonEncode(headers),
      'created_at': createdAt.millisecondsSinceEpoch,
      'completed_at': completedAt?.millisecondsSinceEpoch,
    };
  }

  factory DownloadTask.fromMap(
    Map<String, Object?> map, {
    List<DownloadChunk> chunks = const [],
  }) {
    Map<String, String> parsedHeaders = {};
    final rawHeaders = map['headers_json'] as String?;
    if (rawHeaders != null && rawHeaders.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawHeaders) as Map<String, dynamic>;
        parsedHeaders = decoded.map((k, v) => MapEntry(k, v.toString()));
      } catch (_) {}
    }

    return DownloadTask(
      id: map['id'] as String,
      url: map['url'] as String,
      fileName: map['file_name'] as String,
      saveDirectory: map['save_directory'] as String,
      totalBytes: (map['total_bytes'] as num).toInt(),
      downloadedBytes: (map['downloaded_bytes'] as num).toInt(),
      chunksCount: (map['chunks_count'] as num).toInt(),
      supportsRange: ((map['supports_range'] as num?)?.toInt() ?? 0) == 1,
      category: FileCategory.fromName(map['category'] as String?),
      status: DownloadStatus.fromName(map['status'] as String?),
      errorMessage: map['error_message'] as String?,
      headers: parsedHeaders,
      createdAt: DateTime.fromMillisecondsSinceEpoch(
        (map['created_at'] as num).toInt(),
      ),
      completedAt: map['completed_at'] != null
          ? DateTime.fromMillisecondsSinceEpoch(
              (map['completed_at'] as num).toInt(),
            )
          : null,
      chunks: chunks,
    );
  }
}
