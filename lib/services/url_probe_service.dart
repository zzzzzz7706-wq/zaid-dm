import 'package:dio/dio.dart';

import '../core/utils/formatters.dart';
import '../domain/models/file_category.dart';
import '../domain/models/url_probe_result.dart';

class UrlProbeService {
  static const String defaultUserAgent =
      'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36';

  final Dio _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 14),
      receiveTimeout: const Duration(seconds: 14),
      followRedirects: true,
      maxRedirects: 8,
      headers: const {
        'User-Agent': defaultUserAgent,
        'Accept': '*/*',
        'Connection': 'keep-alive',
      },
    ),
  );

  Map<String, dynamic> _sanitizeHttpHeaders(Map<String, String>? raw) {
    final map = <String, dynamic>{
      'User-Agent': defaultUserAgent,
      'Accept': '*/*',
    };
    if (raw != null) {
      for (final entry in raw.entries) {
        if (!entry.key.toLowerCase().startsWith('x-zaid-')) {
          map[entry.key] = entry.value;
        }
      }
    }
    return map;
  }

  /// Resolves indirect file-hosting landing pages (e.g. MediaFire) into their direct CDN download URL.
  Future<({String url, Map<String, String> extraHeaders})> resolveLandingPage(
    String rawUrl, {
    Map<String, String>? customHeaders,
    CancelToken? cancelToken,
  }) async {
    final trimmed = rawUrl.trim();
    final lower = trimmed.toLowerCase();

    // MediaFire landing page: https://www.mediafire.com/file/<key>/<name>/file
    if ((lower.contains('mediafire.com/file/') ||
            lower.contains('mediafire.com/download/') ||
            lower.contains('mediafire.com/?')) &&
        !RegExp(r'https?://download\d*\.mediafire\.com/').hasMatch(lower)) {
      try {
        final resp = await _dio.get<String>(
          trimmed,
          cancelToken: cancelToken,
          options: Options(
            responseType: ResponseType.plain,
            headers: {
              ..._sanitizeHttpHeaders(customHeaders),
              'Accept':
                  'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
            },
          ),
        );

        final html = resp.data ?? '';
        final directMatch = RegExp(
          r'href="(https?://download\d*\.mediafire\.com/[^"]+)"',
          caseSensitive: false,
        ).firstMatch(html);

        if (directMatch != null && directMatch.group(1) != null) {
          final directUrl = directMatch.group(1)!.replaceAll('&amp;', '&');
          final setCookies = resp.headers['set-cookie'] ?? const <String>[];
          final cookieStr = setCookies
              .map((c) => c.split(';').first.trim())
              .where((c) => c.isNotEmpty)
              .join('; ');

          final extra = <String, String>{
            if (customHeaders != null) ...customHeaders,
            'Referer': trimmed,
            'X-Zaid-Source-Url': trimmed,
            if (cookieStr.isNotEmpty &&
                !(customHeaders?.containsKey('Cookie') ?? false))
              'Cookie': cookieStr,
          };
          return (url: directUrl, extraHeaders: extra);
        }
      } catch (_) {}
    }

    return (url: trimmed, extraHeaders: customHeaders ?? const {});
  }

  /// Ultra-fast (<2.6s max) lightweight size & mime peek used by social media quality sheets
  /// so quality lists appear immediately without waiting through multi-tier 14s timeouts.
  Future<({int totalBytes, String? mimeType})> fastProbeSize(
    String rawUrl, {
    Map<String, String>? customHeaders,
  }) async {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) return (totalBytes: 0, mimeType: null);
    final baseHeaders = _sanitizeHttpHeaders(customHeaders);

    try {
      final headResp = await _dio
          .head<void>(
            trimmed,
            options: Options(
              headers: baseHeaders,
              sendTimeout: const Duration(milliseconds: 2400),
              receiveTimeout: const Duration(milliseconds: 2600),
              validateStatus: (s) => s != null && s < 400,
            ),
          )
          .timeout(const Duration(milliseconds: 2700));
      final len =
          int.tryParse(headResp.headers.value('content-length') ?? '') ?? 0;
      final mime =
          headResp.headers.value('content-type')?.split(';').first.trim();
      if (len > 0) {
        return (totalBytes: len, mimeType: mime);
      }
    } catch (_) {}

    try {
      final rangeResp = await _dio
          .get<ResponseBody>(
            trimmed,
            options: Options(
              responseType: ResponseType.stream,
              sendTimeout: const Duration(milliseconds: 2400),
              receiveTimeout: const Duration(milliseconds: 2600),
              headers: {
                ...baseHeaders,
                'Range': 'bytes=0-0',
              },
              validateStatus: (s) => s != null && s < 400,
            ),
          )
          .timeout(const Duration(milliseconds: 2700));
      await rangeResp.data?.stream.listen((_) {}).cancel();
      final contentRange = rangeResp.headers.value('content-range');
      final mime =
          rangeResp.headers.value('content-type')?.split(';').first.trim();
      if (contentRange != null && contentRange.contains('/')) {
        final total = int.tryParse(contentRange.split('/').last.trim()) ?? 0;
        if (total > 0) return (totalBytes: total, mimeType: mime);
      }
      final len =
          int.tryParse(rangeResp.headers.value('content-length') ?? '') ?? 0;
      return (totalBytes: len, mimeType: mime);
    } catch (_) {
      return (totalBytes: 0, mimeType: null);
    }
  }

  Future<UrlProbeResult> probeUrl(
    String rawUrl, {
    Map<String, String>? customHeaders,
    CancelToken? cancelToken,
  }) async {
    final resolvedLanding = await resolveLandingPage(
      rawUrl,
      customHeaders: customHeaders,
      cancelToken: cancelToken,
    );

    final trimmedUrl = resolvedLanding.url;
    String resolvedUrl = trimmedUrl;
    int totalBytes = 0;
    bool supportsRange = false;
    String? mimeType;
    String? dispositionName;
    bool gotMetadata = false;

    final baseHeaders = _sanitizeHttpHeaders(resolvedLanding.extraHeaders);

    // Tier 1: Probe with open-ended Range: bytes=0- (accepted by servers that reject bytes=0-0)
    try {
      final response = await _dio.get<ResponseBody>(
        trimmedUrl,
        cancelToken: cancelToken,
        options: Options(
          responseType: ResponseType.stream,
          headers: {
            ...baseHeaders,
            'Range': 'bytes=0-',
          },
          validateStatus: (status) => status != null && status < 400,
        ),
      );

      await response.data?.stream.listen((_) {}).cancel();

      resolvedUrl = response.realUri.toString();
      final headers = response.headers;
      mimeType = headers.value('content-type')?.split(';').first.trim();
      dispositionName = _parseContentDisposition(
        headers.value('content-disposition'),
      );

      final contentRange = headers.value('content-range');
      final acceptRanges = headers.value('accept-ranges')?.toLowerCase();
      final contentLen =
          int.tryParse(headers.value('content-length') ?? '') ?? 0;

      if (response.statusCode == 206 || contentRange != null) {
        supportsRange = true;
        if (contentRange != null && contentRange.contains('/')) {
          final totalPart = contentRange.split('/').last.trim();
          totalBytes = int.tryParse(totalPart) ?? contentLen;
        } else {
          totalBytes = contentLen;
        }
      } else {
        supportsRange = acceptRanges == 'bytes';
        totalBytes = contentLen;
      }
      gotMetadata = true;
    } catch (_) {}

    // Tier 2: Fallback to HEAD request (many audio/file CDNs reject Range with 403/416)
    if (!gotMetadata) {
      try {
        final headResp = await _dio.head<void>(
          trimmedUrl,
          cancelToken: cancelToken,
          options: Options(
            headers: baseHeaders,
            validateStatus: (status) => status != null && status < 400,
          ),
        );
        resolvedUrl = headResp.realUri.toString();
        final headers = headResp.headers;
        mimeType = headers.value('content-type')?.split(';').first.trim();
        dispositionName = _parseContentDisposition(
          headers.value('content-disposition'),
        );
        supportsRange =
            headers.value('accept-ranges')?.toLowerCase() == 'bytes';
        totalBytes =
            int.tryParse(headers.value('content-length') ?? '') ?? 0;
        gotMetadata = true;
      } catch (_) {}
    }

    // Tier 3: Plain GET stream header peek without Range
    if (!gotMetadata) {
      try {
        final getResp = await _dio.get<ResponseBody>(
          trimmedUrl,
          cancelToken: cancelToken,
          options: Options(
            responseType: ResponseType.stream,
            headers: baseHeaders,
            validateStatus: (status) => status != null && status < 400,
          ),
        );
        await getResp.data?.stream.listen((_) {}).cancel();

        resolvedUrl = getResp.realUri.toString();
        final headers = getResp.headers;
        mimeType = headers.value('content-type')?.split(';').first.trim();
        dispositionName = _parseContentDisposition(
          headers.value('content-disposition'),
        );
        supportsRange =
            headers.value('accept-ranges')?.toLowerCase() == 'bytes';
        totalBytes =
            int.tryParse(headers.value('content-length') ?? '') ?? 0;
      } catch (_) {}
    }

    final fileName = _deriveFileName(
      resolvedUrl: resolvedUrl,
      dispositionName: dispositionName,
      mimeType: mimeType,
    );
    final category = FileCategory.detect(
      fileName: fileName,
      mimeType: mimeType,
    );

    return UrlProbeResult(
      resolvedUrl: resolvedUrl,
      fileName: fileName,
      totalBytes: totalBytes,
      supportsRange: supportsRange,
      mimeType: mimeType,
      category: category,
    );
  }

  String? _parseContentDisposition(String? header) {
    if (header == null || header.isEmpty) return null;

    final utf8Match = RegExp(
      r"filename\*=UTF-8''([^;\s]+)",
      caseSensitive: false,
    ).firstMatch(header);
    if (utf8Match != null) {
      return Uri.decodeFull(utf8Match.group(1)!);
    }

    final quotedMatch = RegExp(
      r'filename="([^"]+)"',
      caseSensitive: false,
    ).firstMatch(header);
    if (quotedMatch != null) {
      return quotedMatch.group(1);
    }

    final plainMatch = RegExp(
      r'filename=([^;\s]+)',
      caseSensitive: false,
    ).firstMatch(header);
    return plainMatch?.group(1);
  }

  String _deriveFileName({
    required String resolvedUrl,
    String? dispositionName,
    String? mimeType,
  }) {
    String candidate = dispositionName ?? '';
    if (candidate.isEmpty) {
      final uri = Uri.tryParse(resolvedUrl);
      if (uri != null && uri.pathSegments.isNotEmpty) {
        candidate = Uri.decodeComponent(uri.pathSegments.last);
      }
    }

    candidate = Formatters.sanitizeFileName(candidate);
    if (!candidate.contains('.')) {
      final ext = _extensionFromMime(mimeType);
      if (ext != null) {
        candidate = '$candidate.$ext';
      }
    }
    return candidate;
  }

  String? _extensionFromMime(String? mime) {
    if (mime == null) return null;
    const map = {
      'video/mp4': 'mp4',
      'video/webm': 'webm',
      'video/x-matroska': 'mkv',
      'application/vnd.apple.mpegurl': 'm3u8',
      'audio/mpeg': 'mp3',
      'audio/mp3': 'mp3',
      'audio/mp4': 'm4a',
      'audio/x-m4a': 'm4a',
      'audio/aac': 'aac',
      'audio/ogg': 'ogg',
      'audio/webm': 'webm',
      'application/vnd.android.package-archive': 'apk',
      'application/pdf': 'pdf',
      'application/zip': 'zip',
      'application/x-rar-compressed': 'rar',
      'application/x-7z-compressed': '7z',
      'application/gzip': 'gz',
      'application/octet-stream': 'bin',
    };
    return map[mime.toLowerCase()];
  }
}
