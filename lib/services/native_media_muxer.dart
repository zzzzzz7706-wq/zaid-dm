import 'dart:io';

import 'package:flutter/services.dart';

class NativeMediaMuxer {
  static const MethodChannel _channel = MethodChannel('com.zaiddm.app/muxer');

  /// Losslessly muxes an H.264 MP4 video track and an AAC M4A audio track
  /// into a single playable `.mp4` using Android's built-in `MediaMuxer`.
  static Future<void> muxVideoAndAudio({
    required String videoPath,
    required String audioPath,
    required String outputPath,
  }) async {
    if (!Platform.isAndroid) {
      await File(videoPath).copy(outputPath);
      return;
    }

    await _channel.invokeMethod<bool>('muxVideoAndAudio', {
      'videoPath': videoPath,
      'audioPath': audioPath,
      'outputPath': outputPath,
    });
  }
}
