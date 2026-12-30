package com.zaiddm.app

import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.nio.ByteBuffer

class MainActivity : FlutterActivity() {
    companion object {
        private const val MUXER_CHANNEL = "com.zaiddm.app/muxer"
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, MUXER_CHANNEL)
            .setMethodCallHandler { call, result ->
                if (call.method == "muxVideoAndAudio") {
                    val videoPath = call.argument<String>("videoPath")
                    val audioPath = call.argument<String>("audioPath")
                    val outputPath = call.argument<String>("outputPath")

                    if (videoPath.isNullOrBlank() || audioPath.isNullOrBlank() || outputPath.isNullOrBlank()) {
                        result.error("INVALID_ARGS", "Missing videoPath, audioPath, or outputPath", null)
                        return@setMethodCallHandler
                    }

                    val mainHandler = Handler(Looper.getMainLooper())
                    Thread {
                        try {
                            muxMp4Streams(videoPath, audioPath, outputPath)
                            mainHandler.post { result.success(true) }
                        } catch (e: Throwable) {
                            mainHandler.post {
                                result.error("MUX_FAILED", e.message ?: "Failed to mux video and audio", null)
                            }
                        }
                    }.start()
                } else {
                    result.notImplemented()
                }
            }
    }

    private fun muxMp4Streams(videoPath: String, audioPath: String, outputPath: String) {
        val outFile = File(outputPath)
        if (outFile.exists()) {
            outFile.delete()
        }
        outFile.parentFile?.mkdirs()

        val videoExtractor = MediaExtractor()
        val audioExtractor = MediaExtractor()
        var muxer: MediaMuxer? = null
        var muxerStarted = false

        try {
            videoExtractor.setDataSource(videoPath)
            audioExtractor.setDataSource(audioPath)

            var videoTrackIndex = -1
            var videoFormat: MediaFormat? = null
            for (i in 0 until videoExtractor.trackCount) {
                val format = videoExtractor.getTrackFormat(i)
                val mime = format.getString(MediaFormat.KEY_MIME) ?: ""
                if (mime.startsWith("video/")) {
                    videoTrackIndex = i
                    videoFormat = format
                    break
                }
            }
            if (videoTrackIndex < 0 || videoFormat == null) {
                throw IllegalStateException("No compatible video track found in $videoPath")
            }

            var audioTrackIndex = -1
            var audioFormat: MediaFormat? = null
            for (i in 0 until audioExtractor.trackCount) {
                val format = audioExtractor.getTrackFormat(i)
                val mime = format.getString(MediaFormat.KEY_MIME) ?: ""
                if (mime.startsWith("audio/")) {
                    audioTrackIndex = i
                    audioFormat = format
                    break
                }
            }
            if (audioTrackIndex < 0 || audioFormat == null) {
                throw IllegalStateException("No compatible audio track found in $audioPath")
            }

            videoExtractor.selectTrack(videoTrackIndex)
            audioExtractor.selectTrack(audioTrackIndex)

            muxer = MediaMuxer(outputPath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            if (videoFormat.containsKey(MediaFormat.KEY_ROTATION)) {
                muxer.setOrientationHint(videoFormat.getInteger(MediaFormat.KEY_ROTATION))
            }

            val dstVideoTrack = muxer.addTrack(videoFormat)
            val dstAudioTrack = muxer.addTrack(audioFormat)
            muxer.start()
            muxerStarted = true

            val vMax = if (videoFormat.containsKey(MediaFormat.KEY_MAX_INPUT_SIZE)) {
                videoFormat.getInteger(MediaFormat.KEY_MAX_INPUT_SIZE)
            } else {
                0
            }
            val aMax = if (audioFormat.containsKey(MediaFormat.KEY_MAX_INPUT_SIZE)) {
                audioFormat.getInteger(MediaFormat.KEY_MAX_INPUT_SIZE)
            } else {
                0
            }
            val bufCapacity = maxOf(2 * 1024 * 1024, vMax, aMax)
            val buffer = ByteBuffer.allocate(bufCapacity)
            val bufferInfo = MediaCodec.BufferInfo()

            copySamples(videoExtractor, muxer, dstVideoTrack, buffer, bufferInfo)
            copySamples(audioExtractor, muxer, dstAudioTrack, buffer, bufferInfo)

            muxer.stop()
            muxerStarted = false
        } finally {
            try {
                if (muxerStarted) {
                    muxer?.stop()
                }
            } catch (_: Throwable) {
            }
            try {
                muxer?.release()
            } catch (_: Throwable) {
            }
            try {
                videoExtractor.release()
            } catch (_: Throwable) {
            }
            try {
                audioExtractor.release()
            } catch (_: Throwable) {
            }
        }
    }

    private fun copySamples(
        extractor: MediaExtractor,
        muxer: MediaMuxer,
        muxerTrackIndex: Int,
        buffer: ByteBuffer,
        info: MediaCodec.BufferInfo
    ) {
        var lastPtsUs = 0L
        while (true) {
            buffer.clear()
            val sampleSize = extractor.readSampleData(buffer, 0)
            if (sampleSize < 0) break

            val rawPts = extractor.sampleTime
            val safePts = if (rawPts >= lastPtsUs) rawPts else lastPtsUs
            lastPtsUs = safePts

            var codecFlags = 0
            val sampleFlags = extractor.sampleFlags
            if ((sampleFlags and MediaExtractor.SAMPLE_FLAG_SYNC) != 0) {
                codecFlags = codecFlags or MediaCodec.BUFFER_FLAG_KEY_FRAME
            }

            info.set(0, sampleSize, safePts, codecFlags)
            muxer.writeSampleData(muxerTrackIndex, buffer, info)
            extractor.advance()
        }
    }
}
