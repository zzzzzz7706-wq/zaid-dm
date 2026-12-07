enum DownloadStatus {
  queued('في الانتظار'),
  downloading('جاري التحميل'),
  merging('جاري دمج الأجزاء'),
  paused('متوقف مؤقتاً'),
  waitingForWifi('بانتظار Wi-Fi'),
  retrying('إعادة المحاولة...'),
  completed('مكتمل'),
  failed('فشل التحميل');

  final String arabicLabel;
  const DownloadStatus(this.arabicLabel);

  bool get isActive =>
      this == DownloadStatus.downloading ||
      this == DownloadStatus.merging ||
      this == DownloadStatus.retrying;

  bool get isInProgressTab => this != DownloadStatus.completed;

  static DownloadStatus fromName(String? name) {
    return DownloadStatus.values.firstWhere(
      (s) => s.name == name,
      orElse: () => DownloadStatus.paused,
    );
  }
}
