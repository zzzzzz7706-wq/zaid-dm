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
import android.media.MediaScannerConnection
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.os.StatFs
import android.webkit.MimeTypeMap
import android.widget.RemoteViews
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.nio.ByteBuffer
import java.util.Locale
import kotlin.math.abs

class MainActivity : FlutterActivity() {
    companion object {
        private const val MUXER_CHANNEL = "com.zaiddm.app/muxer"
        private const val NOTIF_CHANNEL = "com.zaiddm.app/notifications"
        private const val FILES_CHANNEL = "com.zaiddm.app/files"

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
                    val percentText = call.argument<String>("percentText") ?: "0.0%"
                    val metaLine = call.argument<String>("metaLine") ?: ""
                    val speedText = call.argument<String>("speedText") ?: ""
                    val permille = call.argument<Int>("progressPermille") ?: 0
                    val indeterminate = call.argument<Boolean>("indeterminate") ?: false
                    val isPaused = call.argument<Boolean>("isPaused") ?: false
                    val buttonText = call.argument<String>("buttonText") ?: "إيقاف مؤقت"

                    showOrUpdateProgressNotification(
                        title = title,
                        percentText = percentText,
                        metaLine = metaLine,
                        speedText = speedText,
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
                    val filePath = call.argument<String>("filePath")
                    showCompletedDownloadNotification(fileName, sizeText, filePath)
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }

        // 2. File Open, APK Install, Share, MediaStore Scan, Storage Info & External URL Channel
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, FILES_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "openFile" -> {
                        val filePath = call.argument<String>("filePath") ?: ""
                        result.success(openDownloadedFile(filePath))
                    }
                    "shareFile" -> {
                        val filePath = call.argument<String>("filePath") ?: ""
                        result.success(shareDownloadedFile(filePath))
                    }
                    "scanMediaFile" -> {
                        val filePath = call.argument<String>("filePath") ?: ""
                        if (filePath.isNotBlank() && File(filePath).exists()) {
                            MediaScannerConnection.scanFile(
                                applicationContext,
                                arrayOf(filePath),
                                null,
                                null
                            )
                        }
                        result.success(true)
                    }
                    "getStorageInfo" -> {
                        val dirPath = call.argument<String>("dirPath")
                        result.success(queryStorageInfo(dirPath))
                    }
                    "openExternalUri" -> {
                        val uriStr = call.argument<String>("uri") ?: ""
                        result.success(launchExternalUri(uriStr))
                    }
                    else -> result.notImplemented()
                }
            }

        // 3. Native Zero-Overhead MP4 Video+Audio MediaMuxer Channel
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

    private fun resolveMimeType(file: File): String {
        val ext = file.extension.lowercase(Locale.ROOT)
        if (ext == "apk") return "application/vnd.android.package-archive"
        if (ext == "mp4" || ext == "m4v") return "video/mp4"
        if (ext == "mkv") return "video/x-matroska"
        if (ext == "webm") return "video/webm"
        if (ext == "mp3") return "audio/mpeg"
        if (ext == "m4a") return "audio/mp4"
        if (ext == "aac") return "audio/aac"
        if (ext == "pdf") return "application/pdf"
        if (ext == "zip") return "application/zip"
        if (ext == "rar") return "application/vnd.rar"
        if (ext == "7z") return "application/x-7z-compressed"
        val mapped = MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext)
        return mapped ?: "*/*"
    }

    private fun openDownloadedFile(filePath: String): Boolean {
        val file = File(filePath)
        if (!file.exists()) return false
        return try {
            val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
            val mime = resolveMimeType(file)
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, mime)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            try {
                startActivity(intent)
            } catch (_: Throwable) {
                val fallback = Intent(Intent.ACTION_VIEW).apply {
                    setDataAndType(uri, "*/*")
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                startActivity(Intent.createChooser(fallback, "فتح الملف بواسطة"))
            }
            true
        } catch (_: Throwable) {
            false
        }
    }

    private fun shareDownloadedFile(filePath: String): Boolean {
        val file = File(filePath)
        if (!file.exists()) return false
        return try {
            val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
            val mime = resolveMimeType(file)
            val shareIntent = Intent(Intent.ACTION_SEND).apply {
                type = mime
                putExtra(Intent.EXTRA_STREAM, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            startActivity(Intent.createChooser(shareIntent, "مشاركة ${file.name}"))
            true
        } catch (_: Throwable) {
            false
        }
    }

    private fun queryStorageInfo(dirPath: String?): Map<String, Long> {
        return try {
            val target = if (!dirPath.isNullOrBlank() && File(dirPath).exists()) {
                File(dirPath)
            } else {
                Environment.getExternalStorageDirectory()
            }
            val stat = StatFs(target.absolutePath)
            mapOf(
                "freeBytes" to stat.availableBytes,
                "totalBytes" to stat.totalBytes
            )
        } catch (_: Throwable) {
            mapOf("freeBytes" to 0L, "totalBytes" to 0L)
        }
    }

    private fun launchExternalUri(uriStr: String): Boolean {
        if (uriStr.isBlank()) return false
        return try {
            val intent = Intent(Intent.ACTION_VIEW, Uri.parse(uriStr)).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
            true
        } catch (_: Throwable) {
            false
        }
    }

    private fun ensureNotificationChannels() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

        val progressChannel = NotificationChannel(
            PROGRESS_CHANNEL_ID,
            "شريط تقدم التحميل (Zaid DM)",
            NotificationManager.IMPORTANCE_LOW
        ).apply {
            description = "يعرض شريط التقدم المخصص والسرعة والحجم والوقت المتبقي في شريط الحالة"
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
        percentText: String,
        metaLine: String,
        speedText: String,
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
            R.drawable.ic_stat_zaid_bolt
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

        // Explicit reference ensures R8 resource shrinker keeps custom progress drawable
        val keepDrawableRef = R.drawable.notif_progress_bar
        val safePermille = if (keepDrawableRef != 0) progressPermille.coerceIn(0, 1000) else 0

        val customView = RemoteViews(packageName, R.layout.notif_download_progress).apply {
            setTextViewText(R.id.notif_title, title)
            setTextViewText(R.id.notif_percent, percentText)
            setTextViewText(R.id.notif_meta, metaLine)
            setTextViewText(R.id.notif_speed, speedText)
            setProgressBar(R.id.notif_progress, 1000, safePermille, indeterminate)
        }

        builder
            .setSmallIcon(smallIcon)
            .setColor(0xFF0066FF.toInt())
            .setContentTitle(title)
            .setContentText("$percentText • $metaLine")
            .setSubText(speedText)
            .setCustomContentView(customView)
            .setCustomBigContentView(customView)
            .setStyle(Notification.DecoratedCustomViewStyle())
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

    private fun showCompletedDownloadNotification(
        fileName: String,
        sizeText: String,
        filePath: String?
    ) {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val notifId = 2000 + (abs(fileName.hashCode()) % 5000)

        var contentPendingIntent: PendingIntent? = null
        if (!filePath.isNullOrBlank() && File(filePath).exists()) {
            try {
                val file = File(filePath)
                val uri = FileProvider.getUriForFile(this, "$packageName.fileprovider", file)
                val mime = resolveMimeType(file)
                val viewFileIntent = Intent(Intent.ACTION_VIEW).apply {
                    setDataAndType(uri, mime)
                    addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
                }
                contentPendingIntent = PendingIntent.getActivity(
                    this,
                    notifId,
                    viewFileIntent,
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
                )
            } catch (_: Throwable) {
            }
        }

        if (contentPendingIntent == null) {
            val openAppIntent = Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
            }
            contentPendingIntent = PendingIntent.getActivity(
                this,
                notifId,
                openAppIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            )
        }

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, COMPLETED_CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }

        val body = if (sizeText.isNotBlank()) {
            "$fileName • $sizeText (اضغط لفتح الملف)"
        } else {
            "$fileName (اضغط لفتح الملف)"
        }

        builder
            .setSmallIcon(android.R.drawable.stat_sys_download_done)
            .setContentTitle("اكتمل التحميل بنجاح ✓")
            .setContentText(body)
            .setAutoCancel(true)
            .setContentIntent(contentPendingIntent)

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
