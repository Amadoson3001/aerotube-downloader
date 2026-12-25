package com.aerotube.youtube_downloader

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.util.Log
import androidx.core.app.NotificationCompat
import java.util.concurrent.ConcurrentHashMap
import kotlin.math.abs

/**
 * Pure notification-throttle decision (no Android types) so JVM unit tests
 * can cover the 1 Hz / 1-percentage-point policy without loading [DownloadService].
 *
 * Emit when:
 * - this is the first sample for the download,
 * - at least [minIntervalMs] has elapsed since the last emit (~1 Hz),
 * - progress jumped by at least [minDelta] (1 percentage point), or
 * - the download is complete (progress >= 1).
 */
internal fun shouldEmitProgressNotification(
    lastProgress: Float?,
    lastTimeMs: Long?,
    progress: Float,
    nowMs: Long,
    minIntervalMs: Long = 1000L,
    minDelta: Float = 0.01f,
    forceEmit: Boolean = false,
): Boolean {
    if (forceEmit) return true
    if (lastProgress == null || lastTimeMs == null) return true
    if (progress >= 1f) return true
    if (nowMs - lastTimeMs >= minIntervalMs) return true
    return abs(progress - lastProgress) >= minDelta
}

/**
 * Pure notification body formatter for a single active download.
 * Avoids appending a duplicate or misleading percentage when indeterminate
 * (e.g. preparing or merging) or when [statusText] already contains `%`.
 */
internal fun formatSingleNotificationContent(
    statusText: String,
    progress: Float,
    isIndeterminate: Boolean,
): String {
    if (isIndeterminate || statusText.contains("%")) return statusText
    return "$statusText • ${(progress.coerceIn(0f, 1f) * 100).toInt()}%"
}

/**
 * Foreground service owning notification ID 1000 and channel
 * "download_service_channel". Registers download metadata for the
 * notification; actual yt-dlp execution is owned by [YtDlpEngine].
 */
class DownloadService : Service() {
    // B26: Sole owner of foreground notification ID 1000 and channel
    // "download_service_channel" via startForeground(). Dart
    // DownloadForegroundService uses distinct ID 1001 and delegates to
    // this service on Android to avoid ID collision and the system
    // "running in background" placeholder caused by cancel(1000).
    private val CHANNEL_ID = "download_service_channel"
    private val NOTIFICATION_ID = 1000

    private lateinit var notificationManager: NotificationManager
    private var wakeLock: PowerManager.WakeLock? = null
    private var wifiLock: WifiManager.WifiLock? = null
    private val activeDownloads = ConcurrentHashMap<String, DownloadTask>()
    // Per-download last emitted progress (0..1) + timestamp (ms) used to
    // throttle updateNotification() to ~1 Hz or 1 percentage-point jumps.
    private val lastNotify = ConcurrentHashMap<String, Pair<Float, Long>>()
    private val mainHandler = Handler(Looper.getMainLooper())
    private var isForegroundStarted = false
    @Volatile
    private var stopping = false

    /** Keep the process foreground between queued items so the next
     *  startForegroundService is not required from the background. */
    private val idleStopDelayMs = 20_000L
    private val idleStopRunnable = Runnable {
        if (activeDownloads.isEmpty()) {
            stopForegroundNow()
        }
    }

    companion object {
        private const val TAG = "DownloadService"
        private const val WAKELOCK_TIMEOUT_MS = 4L * 60L * 60L * 1000L

        // Live reference so MainActivity / YtDlpEngine can forward high-frequency
        // progress without spawning an Intent per tick (background-start of
        // startForegroundService would also be restricted while app is backgrounded).
        @Volatile
        var instance: DownloadService? = null
            private set
    }

    override fun onCreate() {
        super.onCreate()
        Log.d(TAG, "DownloadService created")
        stopping = false
        instance = this

        notificationManager = getSystemService(NotificationManager::class.java)
        createNotificationChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        Log.d(TAG, "DownloadService started")

        // Create and start foreground notification FIRST (required within 5 seconds)
        startInForegroundIfNeeded("Download service active", 0)

        when (intent?.action) {
            "START_DOWNLOAD" -> {
                val downloadId = intent.getStringExtra("downloadId")
                val url = intent.getStringExtra("url")
                val outputPath = intent.getStringExtra("outputPath")
                val format = intent.getStringExtra("format")
                val cookiesPath = intent.getStringExtra("cookiesPath")
                val userAgent = intent.getStringExtra("userAgent")
                val title = intent.getStringExtra("title") ?: "Downloading..."

                // Register metadata only. Execution is owned by YtDlpEngine,
                // kicked from MainActivity's downloadVideo handler after this
                // service is ensured running (FGS contract).
                if (downloadId != null && url != null && outputPath != null) {
                    registerDownload(downloadId, url, outputPath, format, cookiesPath, userAgent, title)
                }
            }
            "CANCEL_DOWNLOAD" -> {
                val downloadId = intent.getStringExtra("downloadId")
                if (downloadId != null) {
                    cancelDownload(downloadId)
                }
            }
            "STOP_SERVICE" -> {
                stopForegroundNow()
            }
        }

        // B17 fix: START_NOT_STICKY — do not redeliver last intent on process death.
        // Previously START_REDELIVER_INTENT re-added a DownloadTask that never completes
        // (progress path is Dart-side), leaving notification stuck at "Starting download…" forever.
        return START_NOT_STICKY
    }

    override fun onBind(intent: Intent?): IBinder? {
        return null // Started service; companion [instance] is the access path
    }

    override fun onDestroy() {
        super.onDestroy()
        Log.d(TAG, "DownloadService destroyed")
        mainHandler.removeCallbacks(idleStopRunnable)
        instance = null

        // Cancel any engine jobs still registered for tracked downloads so
        // yt-dlp processes don't outlive the notification/tracking.
        for (downloadId in activeDownloads.keys.toList()) {
            try {
                YtDlpEngine.cancel(downloadId)
                Log.d(TAG, "Cancelled yt-dlp process $downloadId on service destroy")
            } catch (e: Exception) {
                Log.w(TAG, "Failed to cancel yt-dlp process $downloadId", e)
            }
        }
        activeDownloads.clear()
        lastNotify.clear()
        releaseLocks()

        notificationManager.cancel(NOTIFICATION_ID)
        isForegroundStarted = false
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                CHANNEL_ID,
                "Download Service",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "Shows download progress"
                setShowBadge(false)
                enableVibration(false)
                enableLights(false)
            }
            notificationManager.createNotificationChannel(channel)
        }
    }

    private fun createForegroundNotification(
        contentText: String,
        progress: Int,
        contentTitle: String = "Active Downloads",
        indeterminate: Boolean = false,
    ): Notification {
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setContentTitle(contentTitle)
            .setContentText(contentText)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setProgress(100, progress, indeterminate)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .build()
    }

    private fun registerDownload(
        downloadId: String,
        url: String,
        outputPath: String,
        format: String?,
        cookiesPath: String?,
        userAgent: String?,
        title: String
    ) {
        val existing = activeDownloads[downloadId]
        if (existing != null && title == "Downloading..." && existing.title != "Downloading...") {
            // Preserve the real title already registered by Dart before native enqueue.
            return
        }
        activeDownloads[downloadId] = DownloadTask(downloadId, url, outputPath, format, cookiesPath, userAgent, title)
        acquireLocks()
        updateNotification()
    }

    private fun acquireLocks() {
        try {
            if (wakeLock == null) {
                val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
                wakeLock = pm?.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "AeroTube:DownloadWakeLock")
                    ?.apply { setReferenceCounted(false) }
            }
            if (wakeLock?.isHeld == false) {
                wakeLock?.acquire(WAKELOCK_TIMEOUT_MS)
            }
        } catch (e: Throwable) {
            Log.w(TAG, "Failed to acquire WakeLock", e)
        }
        try {
            if (wifiLock == null) {
                val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
                val mode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    WifiManager.WIFI_MODE_FULL_LOW_LATENCY
                } else {
                    @Suppress("DEPRECATION")
                    WifiManager.WIFI_MODE_FULL_HIGH_PERF
                }
                wifiLock = wm?.createWifiLock(mode, "AeroTube:DownloadWifiLock")
                    ?.apply { setReferenceCounted(false) }
            }
            if (wifiLock?.isHeld == false) {
                wifiLock?.acquire()
            }
        } catch (e: Throwable) {
            Log.w(TAG, "Failed to acquire WifiLock", e)
        }
    }

    private fun releaseLocks() {
        try {
            if (wakeLock?.isHeld == true) {
                wakeLock?.release()
            }
        } catch (e: Throwable) {
            Log.w(TAG, "Failed to release WakeLock", e)
        }
        try {
            if (wifiLock?.isHeld == true) {
                wifiLock?.release()
            }
        } catch (e: Throwable) {
            Log.w(TAG, "Failed to release WifiLock", e)
        }
    }

    /**
     * Engine (and Dart compatibility path) push real progress here so the
     * foreground notification reflects percentage without a Dart round-trip.
     *
     * yt-dlp stdout can tick far faster than the notification needs; throttle
     * [updateNotification] to ~1 Hz or a 1-percentage-point jump per download.
     * Completion is always emitted.
     */
    fun reportProgress(
        downloadId: String,
        progress: Float,
        statusText: String?,
        isIndeterminate: Boolean = false,
        forceEmit: Boolean = false,
    ) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            reportProgressOnMain(downloadId, progress, statusText, isIndeterminate, forceEmit)
        } else {
            val fraction = progress
            val text = statusText
            mainHandler.post {
                reportProgressOnMain(downloadId, fraction, text, isIndeterminate, forceEmit)
            }
        }
    }

    private fun reportProgressOnMain(
        downloadId: String,
        progress: Float,
        statusText: String?,
        isIndeterminate: Boolean = false,
        forceEmit: Boolean = false,
    ) {
        val task = activeDownloads[downloadId]
        if (task == null) {
            Log.d(TAG, "reportProgress: unknown downloadId $downloadId, ignoring")
            return
        }
        val clamped = progress.coerceIn(0f, 1f)
        val modeChanged = task.isIndeterminate != isIndeterminate ||
            (isIndeterminate && statusText != null && task.statusText != statusText)
        task.updateProgress(clamped, statusText, isIndeterminate)

        val now = System.currentTimeMillis()
        val last = lastNotify[downloadId]
        if (shouldEmitProgressNotification(
                lastProgress = last?.first,
                lastTimeMs = last?.second,
                progress = clamped,
                nowMs = now,
                forceEmit = forceEmit || modeChanged,
            )
        ) {
            lastNotify[downloadId] = clamped to now
            updateNotification()
        }
    }

    private fun cancelDownload(downloadId: String) {
        try {
            YtDlpEngine.cancel(downloadId)
        } catch (_: Exception) {
        }
        activeDownloads.remove(downloadId)
        lastNotify.remove(downloadId)
        // Force-refresh: cancel must tear the notification down even if a
        // progress tick was just suppressed by the throttle.
        updateNotification()
    }

    /**
     * Drop one task when its download finished (success, error, or cancel).
     * When the map empties, updateNotification() stops foreground + self.
     */
    fun completeDownload(downloadId: String) {
        if (Looper.myLooper() == Looper.getMainLooper()) {
            completeDownloadOnMain(downloadId)
        } else {
            mainHandler.post { completeDownloadOnMain(downloadId) }
        }
    }

    private val stopLock = Any()

    /**
     * Attach a download to the already-running service. Returns false when
     * the service is in the middle of stopping, so the caller can start a
     * fresh one instead of touching a dying instance.
     */
    fun ensureRegistered(
        downloadId: String,
        url: String,
        outputPath: String,
        format: String?,
        cookiesPath: String?,
        userAgent: String?,
        title: String
    ): Boolean {
        synchronized(stopLock) {
            if (stopping) return false
            mainHandler.removeCallbacks(idleStopRunnable)
        }
        val run = Runnable {
            synchronized(stopLock) {
                if (stopping) return@Runnable
                mainHandler.removeCallbacks(idleStopRunnable)
            }
            startInForegroundIfNeeded(title, 0)
            registerDownload(downloadId, url, outputPath, format, cookiesPath, userAgent, title)
        }
        if (Looper.myLooper() == Looper.getMainLooper()) run.run() else mainHandler.post(run)
        return true
    }

    fun requestCancel(downloadId: String) {
        val run = Runnable { cancelDownload(downloadId) }
        if (Looper.myLooper() == Looper.getMainLooper()) run.run() else mainHandler.post(run)
    }

    private fun completeDownloadOnMain(downloadId: String) {
        activeDownloads.remove(downloadId)
        lastNotify.remove(downloadId)
        // Force-refresh on terminal transition regardless of throttle state.
        updateNotification()
    }

    private fun startInForegroundIfNeeded(contentText: String, progress: Int) {
        if (isForegroundStarted) return
        val notification = createForegroundNotification(
            contentText,
            progress,
            indeterminate = progress == 0,
        )
        when {
            // API 35+: declare both types so FFmpeg post-processing
            // (merge/thumbnail embed) is covered by mediaProcessing and a
            // long playlist session is not bound solely by the dataSync
            // 6-hour cap.
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.VANILLA_ICE_CREAM -> {
                startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC or
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PROCESSING
                )
            }
            Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q -> {
                startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
                )
            }
            else -> startForeground(NOTIFICATION_ID, notification)
        }
        isForegroundStarted = true
    }

    private fun stopForegroundNow() {
        synchronized(stopLock) {
            if (stopping) return
            stopping = true
            mainHandler.removeCallbacks(idleStopRunnable)
        }
        releaseLocks()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
            stopForeground(STOP_FOREGROUND_REMOVE)
        } else {
            stopForeground(true)
        }
        isForegroundStarted = false
        stopSelf()
    }

    private fun updateNotification() {
        if (activeDownloads.isEmpty()) {
            releaseLocks()
            // Stay foreground briefly. Dart dequeues the next item after this
            // terminal event; tearing the service down immediately forces a
            // background startForegroundService, which Android 12+ rejects.
            if (!stopping && isForegroundStarted) {
                val waiting = createForegroundNotification(
                    "Waiting for the next download…",
                    0,
                    indeterminate = true,
                )
                notificationManager.notify(NOTIFICATION_ID, waiting)
                mainHandler.removeCallbacks(idleStopRunnable)
                mainHandler.postDelayed(idleStopRunnable, idleStopDelayMs)
            }
            return
        }
        acquireLocks()
        mainHandler.removeCallbacks(idleStopRunnable)

        val activeCount = activeDownloads.size
        var progressSum = 0.0f
        var allIndeterminate = true
        var firstTask: DownloadTask? = null
        for (task in activeDownloads.values) {
            if (firstTask == null) firstTask = task
            progressSum += task.progress
            if (!task.isIndeterminate) allIndeterminate = false
        }
        val totalProgress = if (activeCount > 0) progressSum / activeCount else 0f
        val notification = if (activeCount == 1 && firstTask != null) {
            val indeterminate = firstTask.isIndeterminate || firstTask.progress <= 0f
            val contentTitle = firstTask.title.takeIf { it.isNotBlank() && it != "Downloading..." }
                ?: "Active Downloads"
            val contentText = formatSingleNotificationContent(
                statusText = firstTask.statusText,
                progress = firstTask.progress,
                isIndeterminate = indeterminate,
            )
            createForegroundNotification(
                contentText = contentText,
                progress = (firstTask.progress.coerceIn(0f, 1f) * 100).toInt(),
                contentTitle = contentTitle,
                indeterminate = indeterminate,
            )
        } else {
            val contentText = if (allIndeterminate) {
                "$activeCount downloads active"
            } else {
                "$activeCount downloads active • ${(totalProgress * 100).toInt()}%"
            }
            createForegroundNotification(
                contentText = contentText,
                progress = (totalProgress.coerceIn(0f, 1f) * 100).toInt(),
                contentTitle = "Active Downloads",
                indeterminate = allIndeterminate,
            )
        }
        notificationManager.notify(NOTIFICATION_ID, notification)
    }

    /** Download metadata for the foreground notification. */
    inner class DownloadTask(
        val downloadId: String,
        val url: String,
        val outputPath: String,
        val format: String?,
        val cookiesPath: String?,
        val userAgent: String?,
        val title: String
    ) {
        var progress: Float = 0.0f
        var statusText: String = "Starting download..."
        var isIndeterminate: Boolean = true

        fun updateProgress(
            newProgress: Float,
            newStatusText: String?,
            newIsIndeterminate: Boolean = false,
        ) {
            progress = newProgress
            isIndeterminate = newIsIndeterminate
            if (newStatusText != null) {
                statusText = newStatusText
            }
        }
    }
}
