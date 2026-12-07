class DownloadChunk {
  final String id;
  final String downloadId;
  final int index;
  final int startByte;
  final int endByte;
  final int downloadedBytes;
  final bool isCompleted;

  const DownloadChunk({
    required this.id,
    required this.downloadId,
    required this.index,
    required this.startByte,
    required this.endByte,
    this.downloadedBytes = 0,
    this.isCompleted = false,
  });

  int get totalBytes =>
      endByte >= startByte && endByte >= 0 ? (endByte - startByte + 1) : 0;

  double get progress {
    if (isCompleted) return 1.0;
    final total = totalBytes;
    if (total <= 0) return 0.0;
    return (downloadedBytes / total).clamp(0.0, 1.0);
  }

  DownloadChunk copyWith({
    int? startByte,
    int? endByte,
    int? downloadedBytes,
    bool? isCompleted,
  }) {
    return DownloadChunk(
      id: id,
      downloadId: downloadId,
      index: index,
      startByte: startByte ?? this.startByte,
      endByte: endByte ?? this.endByte,
      downloadedBytes: downloadedBytes ?? this.downloadedBytes,
      isCompleted: isCompleted ?? this.isCompleted,
    );
  }

  Map<String, Object?> toMap() {
    return {
      'id': id,
      'download_id': downloadId,
      'chunk_index': index,
      'start_byte': startByte,
      'end_byte': endByte,
      'downloaded_bytes': downloadedBytes,
      'is_completed': isCompleted ? 1 : 0,
    };
  }

  factory DownloadChunk.fromMap(Map<String, Object?> map) {
    return DownloadChunk(
      id: map['id'] as String,
      downloadId: map['download_id'] as String,
      index: (map['chunk_index'] as num).toInt(),
      startByte: (map['start_byte'] as num).toInt(),
      endByte: (map['end_byte'] as num).toInt(),
      downloadedBytes: (map['downloaded_bytes'] as num).toInt(),
      isCompleted: ((map['is_completed'] as num?)?.toInt() ?? 0) == 1,
    );
  }
}
