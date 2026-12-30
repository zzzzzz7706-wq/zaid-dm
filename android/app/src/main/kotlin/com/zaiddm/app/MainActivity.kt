package com.zaiddm.app

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.drawable.Icon
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.nio.ByteBuffer
import kotlin.math.abs

class MainActivity : FlutterActivity() {
    companion object {
        private const val MUXER_CHANNEL = "com.zaiddm.app/muxer"
        private const val NOTIF_CHANNEL = "com.zaiddm.app/notifications"

        private const val PROGRESS_CHANNEL_ID = "zaid_dm_progress_rich_v2"
        private const val COMPLETED_CHANNEL_ID = "zaid_dm_completed_v2"
        private const val FOREGROUND_NOTIF_ID = 1024
        private const val ACTION_TOGGLE_PAUSE = "com.zaiddm.app.ACTION_TOGGLE_PAUSE"
    }

    private var notifMethodChannel: MethodChannel? = null
    private var receiverRegistered = false

    private val notifActionReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == ACTION_TOGGLE_PAUSE) {
                Handler(Looper.getMainLooper()).post {
                    notifMethodChannel?.invokeMethod("onTogglePausePressed", null)
                }
            }
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        ensureNotificationChannels()
        registerNotifReceiverIfNeeded()

        // 1. Rich Native Download Status-Bar Notification Channel
        val nChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, NOTIF_CHANNEL)
        notifMethodChannel = nChannel
        nChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "updateProgressNotification" -> {
                    val title = call.argument<String>("title") ?: "Zaid DM"
                    val subText = call.argument<String>("subText") ?: ""
                    val compactLine = call.argument<String>("compactLine") ?: ""
                    val expandedText = call.argument<String>("expandedText") ?: compactLine
                    val permille = call.argument<Int>("progressPermille") ?: 0
                    val indeterminate = call.argument<Boolean>("indeterminate") ?: false
                    val isPaused = call.argument<Boolean>("isPaused") ?: false
                    val buttonText = call.argument<String>("buttonText") ?: "إيقاف مؤقت"

                    showOrUpdateProgressNotification(
                        title = title,
                        subText = subText,
                        compactLine = compactLine,
                        expandedText = expandedText,
                        progressPermille = permille,
                        indeterminate = indeterminate,
                        isPaused = isPaused,
                        buttonText = buttonText
                    )
                    result.success(true)
                }
                "cancelProgressNotification" -> {
                    val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                    nm.cancel(FOREGROUND_NOTIF_ID)
                    result.success(true)
                }
                "showCompletedNotification" -> {
                    val fileName = call.argument<String>("fileName") ?: "ملف مكتمل"
                    val sizeText = call.argument<String>("sizeText") ?: ""
                    showCompletedDownloadNotification(fileName, sizeText)
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        // 2. Native Zero-Overhead MP4 Video+Audio MediaMuxer Channel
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

    private fun ensureNotificationChannels() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

        // DEFAULT importance with null sound & no vibration ensures the download arrow icon
        // is visible in the top Android / Samsung status bar while staying 100% silent!
        val progressChannel = NotificationChannel(
            PROGRESS_CHANNEL_ID,
            "شريط تقدم التحميل (Zaid DM)",
            NotificationManager.IMPORTANCE_DEFAULT
        ).apply {
            description = "يعرض شريط التقدم والسرعة والحجم والوقت المتبقي في شريط الحالة"
            setSound(null, null)
            enableVibration(false)
            setShowBadge(false)
        }

        val completedChannel = NotificationChannel(
            COMPLETED_CHANNEL_ID,
            "اكتمال التحميلات (Zaid DM)",
            NotificationManager.IMPORTANCE_DEFAULT
        ).apply {
            description = "إشعارات الملفات المكتملة"
        }

        nm.createNotificationChannel(progressChannel)
        nm.createNotificationChannel(completedChannel)
    }

    private fun registerNotifReceiverIfNeeded() {
        if (receiverRegistered) return
        val filter = IntentFilter(ACTION_TOGGLE_PAUSE)
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            registerReceiver(notifActionReceiver, filter, Context.RECEIVER_NOT_EXPORTED)
        } else {
            registerReceiver(notifActionReceiver, filter)
        }
        receiverRegistered = true
    }

    private fun showOrUpdateProgressNotification(
        title: String,
        subText: String,
        compactLine: String,
        expandedText: String,
        progressPermille: Int,
        indeterminate: Boolean,
        isPaused: Boolean,
        buttonText: String
    ) {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val contentPendingIntent = PendingIntent.getActivity(
            this,
            100,
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val toggleIntent = Intent(ACTION_TOGGLE_PAUSE).apply {
            setPackage(packageName)
        }
        val togglePendingIntent = PendingIntent.getBroadcast(
            this,
            101,
            toggleIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, PROGRESS_CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }

        val smallIcon = if (isPaused) {
            android.R.drawable.ic_media_pause
        } else {
            android.R.drawable.stat_sys_download
        }

        val actionIconRes = if (isPaused) {
            android.R.drawable.ic_media_play
        } else {
            android.R.drawable.ic_media_pause
        }

        val action = Notification.Action.Builder(
            Icon.createWithResource(this, actionIconRes),
            buttonText,
            togglePendingIntent
        ).build()

        builder
            .setSmallIcon(smallIcon)
            .setContentTitle(title)
            .setContentText(compactLine)
            .setSubText(subText)
            .setStyle(Notification.BigTextStyle().bigText(expandedText))
            .setProgress(1000, progressPermille.coerceIn(0, 1000), indeterminate)
            .setOngoing(!isPaused)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setCategory(Notification.CATEGORY_PROGRESS)
            .setContentIntent(contentPendingIntent)
            .addAction(action)

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        }

        nm.notify(FOREGROUND_NOTIF_ID, builder.build())
    }

    private fun showCompletedDownloadNotification(fileName: String, sizeText: String) {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val contentPendingIntent = PendingIntent.getActivity(
            this,
            102,
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
        )

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, COMPLETED_CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }

        val body = if (sizeText.isNotBlank()) "$fileName • $sizeText" else fileName

        builder
            .setSmallIcon(android.R.drawable.stat_sys_download_done)
            .setContentTitle("اكتمل التحميل بنجاح ✓")
            .setContentText(body)
            .setAutoCancel(true)
            .setContentIntent(contentPendingIntent)

        val notifId = 2000 + (abs(fileName.hashCode()) % 5000)
        nm.notify(notifId, builder.build())
    }

    override fun onDestroy() {
        if (receiverRegistered) {
            try {
                unregisterReceiver(notifActionReceiver)
            } catch (_: Throwable) {
            }
            receiverRegistered = false
        }
        super.onDestroy()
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
