class Formatters {
  static String formatBytes(int bytes, {int decimals = 1}) {
    if (bytes <= 0) return '0 B';
    const suffixes = ['B', 'KB', 'MB', 'GB', 'TB'];
    int i = 0;
    double size = bytes.toDouble();
    while (size >= 1024 && i < suffixes.length - 1) {
      size /= 1024;
      i++;
    }
    final formatted = i == 0
        ? size.toStringAsFixed(0)
        : size.toStringAsFixed(decimals);
    return '$formatted ${suffixes[i]}';
  }

  static String formatSpeed(double bytesPerSec) {
    if (bytesPerSec <= 0) return '0 KB/s';
    if (bytesPerSec < 1024) {
      return '${bytesPerSec.toStringAsFixed(0)} B/s';
    }
    if (bytesPerSec < 1024 * 1024) {
      return '${(bytesPerSec / 1024).toStringAsFixed(1)} KB/s';
    }
    return '${(bytesPerSec / (1024 * 1024)).toStringAsFixed(2)} MB/s';
  }

  static String formatEta(int? seconds) {
    if (seconds == null || seconds < 0 || seconds > 86400 * 7) {
      return '--:--';
    }
    if (seconds == 0) return 'لحظات';
    final hrs = seconds ~/ 3600;
    final mins = (seconds % 3600) ~/ 60;
    final secs = seconds % 60;

    if (hrs > 0) {
      return '${hrs}س ${mins}د';
    }
    if (mins > 0) {
      return '${mins}د ${secs}ث';
    }
    return '${secs}ث';
  }

  static String formatDuration(Duration? duration) {
    if (duration == null) return '';
    final h = duration.inHours;
    final m = duration.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }

  static String sanitizeFileName(String raw) {
    var cleaned = raw
        .replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1F]'), '_')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    if (cleaned.isEmpty) {
      cleaned = 'download_${DateTime.now().millisecondsSinceEpoch}';
    }
    if (cleaned.length > 140) {
      final dotIndex = cleaned.lastIndexOf('.');
      if (dotIndex > 0 && cleaned.length - dotIndex <= 10) {
        final ext = cleaned.substring(dotIndex);
        cleaned = '${cleaned.substring(0, 130)}$ext';
      } else {
        cleaned = cleaned.substring(0, 140);
      }
    }
    return cleaned;
  }

  /// Extracts the first valid HTTP/HTTPS URL from shared text or clipboard content.
  static String? extractFirstUrl(String text) {
    final match = RegExp(
      r'https?://[^\s<>"]+',
      caseSensitive: false,
    ).firstMatch(text.trim());
    if (match == null) return null;
    var url = match.group(0)!;
    // Strip trailing punctuation sometimes attached in chat messages
    url = url.replaceAll(RegExp(r'[.,;!?)]+$'), '');
    return url;
  }
}
