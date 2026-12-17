package com.aerotube.youtube_downloader

import android.app.Application
import android.os.Process
import android.util.Log
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

class YtDlpApplication : Application() {
    companion object {
        private const val TAG = "YtDlpApplication"
        private const val WARMUP_DELAY_MS = 600L
    }

    private val appScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    override fun onCreate() {
        super.onCreate()
        // Delay background warmup briefly and lower thread priority so
        // unpacking/verifying yt-dlp & FFmpeg payloads doesn't contend with
        // FlutterEngine startup and first-frame rendering. Any method-channel
        // call arriving sooner invokes YtDlpEngine.ensureInit directly.
        appScope.launch {
            delay(WARMUP_DELAY_MS)
            try {
                Process.setThreadPriority(Process.THREAD_PRIORITY_BACKGROUND)
            } catch (_: Throwable) {
                // Best-effort thread priority hint.
            }
            try {
                Log.d(TAG, "Warming youtubedl-android via YtDlpEngine...")
                YtDlpEngine.ensureInit(applicationContext)
                Log.d(TAG, "YtDlpEngine init complete (yt-dlp + ffmpeg flags set)")
            } catch (e: Throwable) {
                Log.e(TAG, "Failed to initialize youtubedl-android", e)
            }
        }
    }
}
