import 'package:flutter/material.dart';

enum FileCategory {
  video('فيديو', Icons.movie_rounded, Color(0xFFE53935)),
  audio('صوت', Icons.music_note_rounded, Color(0xFF8E24AA)),
  apk('تطبيقات', Icons.android_rounded, Color(0xFF43A047)),
  document('مستندات', Icons.description_rounded, Color(0xFF1E88E5)),
  compressed('مضغوط', Icons.folder_zip_rounded, Color(0xFFFB8C00)),
  other('أخرى', Icons.insert_drive_file_rounded, Color(0xFF546E7A));

  final String arabicLabel;
  final IconData icon;
  final Color color;

  const FileCategory(this.arabicLabel, this.icon, this.color);

  static const Set<String> _videoExts = {
    'mp4', 'mkv', 'webm', 'avi', 'mov', 'flv', 'wmv', 'm4v', '3gp', 'ts', 'm3u8'
  };
  static const Set<String> _audioExts = {
    'mp3', 'm4a', 'aac', 'wav', 'flac', 'ogg', 'opus', 'wma'
  };
  static const Set<String> _apkExts = {
    'apk', 'apks', 'xapk', 'apkm', 'aab', 'exe', 'msi', 'dmg', 'deb'
  };
  static const Set<String> _docExts = {
    'pdf', 'doc', 'docx', 'xls', 'xlsx', 'ppt', 'pptx', 'txt', 'csv', 'epub', 'rtf'
  };
  static const Set<String> _compressedExts = {
    'zip', 'rar', '7z', 'tar', 'gz', 'bz2', 'xz', 'iso', 'tgz'
  };

  static FileCategory detect({String? fileName, String? mimeType}) {
    if (fileName != null && fileName.contains('.')) {
      final ext = fileName.split('.').last.toLowerCase().trim();
      if (_videoExts.contains(ext)) return FileCategory.video;
      if (_audioExts.contains(ext)) return FileCategory.audio;
      if (_apkExts.contains(ext)) return FileCategory.apk;
      if (_docExts.contains(ext)) return FileCategory.document;
      if (_compressedExts.contains(ext)) return FileCategory.compressed;
    }

    if (mimeType != null && mimeType.isNotEmpty) {
      final mime = mimeType.toLowerCase();
      if (mime.startsWith('video/') || mime.contains('mpegurl')) {
        return FileCategory.video;
      }
      if (mime.startsWith('audio/')) return FileCategory.audio;
      if (mime.contains('vnd.android.package-archive')) {
        return FileCategory.apk;
      }
      if (mime.contains('pdf') ||
          mime.contains('msword') ||
          mime.contains('officedocument') ||
          mime.startsWith('text/')) {
        return FileCategory.document;
      }
      if (mime.contains('zip') ||
          mime.contains('rar') ||
          mime.contains('7z') ||
          mime.contains('compressed') ||
          mime.contains('tar') ||
          mime.contains('gzip')) {
        return FileCategory.compressed;
      }
    }

    return FileCategory.other;
  }

  static FileCategory fromName(String? value) {
    return FileCategory.values.firstWhere(
      (c) => c.name == value,
      orElse: () => FileCategory.other,
    );
  }
}
