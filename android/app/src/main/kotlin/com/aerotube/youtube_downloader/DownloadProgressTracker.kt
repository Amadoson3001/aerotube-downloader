package com.aerotube.youtube_downloader

import kotlin.math.max

/**
 * Canonical download phase shared across native progress tracking,
 * [DownloadService] notifications, and Dart's EventChannel listener.
 */
enum class DownloadPhase(val wireName: String) {
    PREPARING("preparing"),
    DOWNLOADING_VIDEO("downloading_video"),
    DOWNLOADING_AUDIO("downloading_audio"),
    MERGING("merging"),
}

/**
 * Output of [DownloadProgressTracker.onLine]. Pure Kotlin (no Android types)
 * so JVM unit tests can verify full yt-dlp / aria2c transcripts directly.
 */
data class TrackedProgressUpdate(
    val phase: DownloadPhase,
    val overallProgress: Float,
    val streamProgress: Float,
    val speedBytesPerSec: Double,
    val etaSeconds: Long,
    val statusText: String,
    val isIndeterminate: Boolean,
    val isPhaseTransition: Boolean,
    val shouldEmit: Boolean,
    val streamIndex: Int,
    val expectedStreams: Int,
)

/**
 * Tracks a single yt-dlp / aria2c download attempt across `before_dl`
 * preparation, one or two media streams, and post-processing.
 *
 * Dual-stream mapping:
 * - Video stream: 0.00 -> 0.70
 * - Audio stream: 0.70 -> 0.95
 * - Post-processing / merge: 0.95 (indeterminate)
 *
 * Single-stream mapping:
 * - Media stream: 0.00 -> 0.95 (when post-processing applies) or 0.99
 */
class DownloadProgressTracker(
    initialDualStream: Boolean,
    private val audioOnly: Boolean,
    private val hasPostProcessing: Boolean,
) {
    private var expectedStreams: Int = if (!audioOnly && initialDualStream) 2 else 1
    private var streamIndex: Int = 0
    private var hasSeenMediaDownload: Boolean = false
    private var inNonMediaDownload: Boolean = false
    private var lastMediaDestination: String? = null
    private var phase: DownloadPhase = DownloadPhase.PREPARING
    private var overallProgress: Float = 0f
    private var currentStreamProgress: Float = -1f
    private var lastRawStreamProgress: Float = 0f
    private var lastSpeedBytes: Double = 0.0
    private var lastEtaSeconds: Long = -1L
    private var lastStatusText: String = "Preparing download..."

    @Suppress("UNUSED_PARAMETER")
    fun onLine(rawProgress: Float, rawEta: Long, line: String): TrackedProgressUpdate {
        if (line.isBlank()) {
            return snapshot(isPhaseTransition = false, shouldEmit = false)
        }

        val lower = line.lowercase()

        // 1. Format resolution summary: refines dual-stream vs progressive fallback.
        val formatMatch = INFO_FORMATS_REGEX.find(line)
        if (formatMatch != null) {
            val spec = formatMatch.groupValues[1].trim()
            if (!audioOnly) {
                expectedStreams = if (spec.contains('+')) 2 else 1
            }
            val nextStatus = "Resolving formats..."
            val changed = phase == DownloadPhase.PREPARING && nextStatus != lastStatusText
            if (phase == DownloadPhase.PREPARING) {
                lastStatusText = nextStatus
            }
            return snapshot(
                isPhaseTransition = changed,
                shouldEmit = changed,
                isIndeterminate = phase == DownloadPhase.PREPARING || overallProgress <= 0f,
            )
        }

        // 2. Destination announcement: distinguishes thumbnails/subtitles from media streams.
        val destIdx = lower.indexOf("[download] destination:")
        if (destIdx >= 0) {
            val destPath = line.substring(destIdx + "[download] destination:".length).trim()
            if (isNonMediaPath(destPath)) {
                inNonMediaDownload = true
                return snapshot(isPhaseTransition = false, shouldEmit = false)
            }
            inNonMediaDownload = false
            hasSeenMediaDownload = true
            val normalizedDest = destPath.lowercase()
            if (lastMediaDestination != normalizedDest) {
                if (!audioOnly && streamIndex >= 1 && expectedStreams == 1) {
                    expectedStreams = 2
                }
                streamIndex = (streamIndex + 1).coerceAtMost(expectedStreams.coerceAtLeast(1))
                lastMediaDestination = normalizedDest
            } else if (streamIndex == 0) {
                streamIndex = 1
            }

            phase = if (audioOnly || streamIndex >= 2 || isAudioOnlyMediaPath(destPath)) {
                if (!audioOnly && streamIndex >= 2) {
                    expectedStreams = 2
                }
                DownloadPhase.DOWNLOADING_AUDIO
            } else {
                DownloadPhase.DOWNLOADING_VIDEO
            }
            currentStreamProgress = 0f
            lastRawStreamProgress = 0f
            lastSpeedBytes = 0.0
            lastEtaSeconds = -1L
            if (!audioOnly && expectedStreams == 2 && streamIndex >= 2) {
                overallProgress = max(overallProgress, DUAL_VIDEO_END)
            }
            lastStatusText = if (!audioOnly && expectedStreams == 2 && phase == DownloadPhase.DOWNLOADING_AUDIO) {
                "Downloading audio..."
            } else {
                "Downloading..."
            }
            return snapshot(
                isPhaseTransition = true,
                shouldEmit = true,
                isIndeterminate = overallProgress <= 0f,
            )
        }

        // 3. Already-downloaded media or sidecar announcement.
        val alreadyIdx = lower.indexOf("has already been downloaded")
        if (alreadyIdx >= 0 && lower.contains("[download]")) {
            val dlIdx = lower.indexOf("[download]")
            val pathPart = line.substring(dlIdx + "[download]".length, alreadyIdx).trim()
            if (isNonMediaPath(pathPart)) {
                inNonMediaDownload = false
                return snapshot(isPhaseTransition = false, shouldEmit = false)
            }
            inNonMediaDownload = false
            hasSeenMediaDownload = true
            val normalizedPath = pathPart.lowercase()
            if (streamIndex == 0) {
                streamIndex = 1
                lastMediaDestination = normalizedPath
            } else if (lastMediaDestination != null &&
                lastMediaDestination != normalizedPath &&
                lastRawStreamProgress >= 0.99f
            ) {
                if (!audioOnly && expectedStreams < 2) {
                    expectedStreams = 2
                }
                streamIndex = (streamIndex + 1).coerceAtMost(expectedStreams.coerceAtLeast(1))
                lastMediaDestination = normalizedPath
            }
            phase = if (audioOnly || streamIndex >= 2 || isAudioOnlyMediaPath(pathPart)) {
                DownloadPhase.DOWNLOADING_AUDIO
            } else {
                DownloadPhase.DOWNLOADING_VIDEO
            }
            currentStreamProgress = 1.0f
            lastRawStreamProgress = 1.0f
            val mapped = if (!audioOnly && expectedStreams == 2 && streamIndex == 1) {
                DUAL_VIDEO_END
            } else if (hasPostProcessing) {
                SINGLE_POST_CAP
            } else {
                ACTIVE_MAX_PROGRESS
            }
            overallProgress = max(overallProgress, mapped)
            lastSpeedBytes = 0.0
            lastEtaSeconds = 0L
            lastStatusText = if (!audioOnly && expectedStreams == 2 && phase == DownloadPhase.DOWNLOADING_AUDIO) {
                "Downloading audio..."
            } else {
                "Downloading..."
            }
            return snapshot(
                isPhaseTransition = true,
                shouldEmit = true,
                isIndeterminate = false,
            )
        }

        // 4. Active download progress lines (aria2c and yt-dlp).
        val ariaMatch = ARIA2_LINE_REGEX.find(line)
        val ytdlpMatch = if (ariaMatch == null) YTDLP_PERCENT_REGEX.find(line) else null
        if (ariaMatch != null || ytdlpMatch != null) {
            val pctRaw = if (ariaMatch != null) {
                ariaMatch.groupValues[1].toFloatOrNull()
            } else {
                ytdlpMatch!!.groupValues[1].toFloatOrNull()
            }
            if (pctRaw == null) {
                return snapshot(isPhaseTransition = false, shouldEmit = false)
            }
            val pct = (pctRaw / 100f).coerceIn(0f, 1f)
            if (inNonMediaDownload) {
                if (pct >= 0.999f) {
                    inNonMediaDownload = false
                }
                return snapshot(isPhaseTransition = false, shouldEmit = false)
            }

            val prevPhase = phase
            val prevStreamIndex = streamIndex
            hasSeenMediaDownload = true
            if (streamIndex == 0) {
                streamIndex = 1
            }

            // Tight fallback when Destination: was missed between streams.
            if (!audioOnly &&
                expectedStreams == 2 &&
                streamIndex == 1 &&
                lastRawStreamProgress >= 0.95f &&
                pct <= 0.25f
            ) {
                streamIndex = 2
            }

            phase = if (audioOnly || streamIndex >= 2) {
                DownloadPhase.DOWNLOADING_AUDIO
            } else {
                DownloadPhase.DOWNLOADING_VIDEO
            }
            lastRawStreamProgress = pct
            currentStreamProgress = pct

            overallProgress = if (!audioOnly && expectedStreams == 2) {
                if (streamIndex == 1) {
                    max(overallProgress, (pct * DUAL_VIDEO_END).coerceIn(0f, DUAL_VIDEO_END))
                } else {
                    max(
                        overallProgress,
                        (DUAL_VIDEO_END + pct * DUAL_AUDIO_SPAN).coerceIn(DUAL_VIDEO_END, SINGLE_POST_CAP),
                    )
                }
            } else {
                val cap = if (hasPostProcessing) SINGLE_POST_CAP else ACTIVE_MAX_PROGRESS
                max(overallProgress, (pct * cap).coerceIn(0f, cap))
            }

            var speedDisplay: String? = null
            var etaDisplay: String? = null
            if (ariaMatch != null) {
                val dlNum = ariaMatch.groupValues.getOrNull(2).orEmpty()
                val dlUnit = ariaMatch.groupValues.getOrNull(3).orEmpty()
                if (dlNum.isNotEmpty()) {
                    lastSpeedBytes = parseSpeedBytesPerSec(dlNum, dlUnit)
                    speedDisplay = "${dlNum}${dlUnit}B/s"
                }
                val etaRaw = ariaMatch.groupValues.getOrNull(4).orEmpty()
                if (etaRaw.isNotEmpty()) {
                    val parsedEta = parseAria2EtaSeconds(etaRaw)
                    if (parsedEta >= 0L) {
                        lastEtaSeconds = parsedEta
                    }
                    etaDisplay = etaRaw
                } else if (pct >= 0.999f) {
                    lastEtaSeconds = 0L
                }
            } else {
                val speedMatch = YTDLP_SPEED_REGEX.find(line)
                if (speedMatch != null) {
                    val num = speedMatch.groupValues[1]
                    val unit = speedMatch.groupValues[2]
                    lastSpeedBytes = parseSpeedBytesPerSec(num, unit)
                    speedDisplay = "${num}${unit}B/s"
                }
                val etaMatch = YTDLP_ETA_DISPLAY_REGEX.find(line)
                if (etaMatch != null) {
                    etaDisplay = etaMatch.groupValues[1]
                    val parsedEta = parseYtdlpEtaSeconds(line)
                    if (parsedEta >= 0L) {
                        lastEtaSeconds = parsedEta
                    }
                } else if (pct >= 0.999f) {
                    lastEtaSeconds = 0L
                } else if (rawEta >= 0L) {
                    lastEtaSeconds = rawEta
                }
            }

            val prefix = if (!audioOnly && expectedStreams == 2 && phase == DownloadPhase.DOWNLOADING_AUDIO) {
                "Downloading audio"
            } else {
                "Downloading"
            }
            val nextStatus = buildString {
                append(prefix)
                if (!speedDisplay.isNullOrBlank()) append(" · $speedDisplay")
                if (!etaDisplay.isNullOrBlank()) append(" · ETA $etaDisplay")
            }
            lastStatusText = nextStatus
            val isTransition = phase != prevPhase || streamIndex != prevStreamIndex
            return snapshot(
                isPhaseTransition = isTransition,
                shouldEmit = true,
                isIndeterminate = false,
            )
        }

        // 5. Post-processing lines (only valid after real media download has started).
        if (hasSeenMediaDownload) {
            val postStatus = when {
                lower.contains("[merger]") || lower.contains("merging formats") -> "Merging video & audio..."
                lower.contains("[extractaudio]") -> "Converting audio..."
                lower.contains("[embedthumbnail]") -> "Embedding thumbnail..."
                lower.contains("[metadata]") -> "Writing metadata..."
                lower.contains("[embedsubtitle]") -> "Embedding subtitles..."
                lower.contains("[videoremuxer]") ||
                    lower.contains("[videoconvertor]") ||
                    lower.contains("[fixup") ||
                    lower.contains("[modifychapters]") ||
                    lower.contains("[sponsorblock]") ||
                    lower.contains("[ffmpeg]") -> if (audioOnly) "Converting audio..." else "Processing media..."
                lower.contains("deleting original file") && !isNonMediaPath(line) ->
                    if (phase == DownloadPhase.MERGING) lastStatusText else "Finalizing..."
                else -> null
            }
            if (postStatus != null) {
                val prevPhase = phase
                val prevStatus = lastStatusText
                phase = DownloadPhase.MERGING
                overallProgress = max(overallProgress, SINGLE_POST_CAP).coerceAtMost(ACTIVE_MAX_PROGRESS)
                lastSpeedBytes = 0.0
                lastEtaSeconds = 0L
                lastStatusText = postStatus
                return snapshot(
                    isPhaseTransition = phase != prevPhase || postStatus != prevStatus,
                    shouldEmit = true,
                    isIndeterminate = true,
                )
            }
            return snapshot(isPhaseTransition = false, shouldEmit = false)
        }

        // 6. before_dl preparation lines (never transition to MERGING).
        val isPrepLine =
            lower.contains("extracting url") ||
                lower.contains("downloading webpage") ||
                (lower.contains("downloading") && lower.contains("player")) ||
                lower.contains("downloading video thumbnail") ||
                lower.contains("writing video thumbnail") ||
                lower.contains("downloading m3u8") ||
                lower.contains("downloading json") ||
                lower.contains("[thumbnailsconvertor]") ||
                lower.contains("[subtitlesconvertor]") ||
                lower.contains("deleting original file") ||
                (lower.contains("[info]") && lower.contains("format"))
        if (isPrepLine) {
            val nextStatus = when {
                lower.contains("downloading m3u8") || lower.contains("downloading json") -> "Fetching stream info..."
                lower.contains("[info]") && lower.contains("format") -> "Resolving formats..."
                else -> "Preparing download..."
            }
            val changed = nextStatus != lastStatusText
            lastStatusText = nextStatus
            return snapshot(
                isPhaseTransition = changed,
                shouldEmit = changed,
                isIndeterminate = true,
            )
        }

        return snapshot(isPhaseTransition = false, shouldEmit = false)
    }

    private fun snapshot(
        isPhaseTransition: Boolean,
        shouldEmit: Boolean,
        isIndeterminate: Boolean = phase == DownloadPhase.PREPARING || phase == DownloadPhase.MERGING,
    ): TrackedProgressUpdate = TrackedProgressUpdate(
        phase = phase,
        overallProgress = overallProgress,
        streamProgress = currentStreamProgress,
        speedBytesPerSec = lastSpeedBytes,
        etaSeconds = lastEtaSeconds,
        statusText = lastStatusText,
        isIndeterminate = isIndeterminate,
        isPhaseTransition = isPhaseTransition,
        shouldEmit = shouldEmit,
        streamIndex = streamIndex,
        expectedStreams = expectedStreams,
    )

    companion object {
        private const val DUAL_VIDEO_END = 0.70f
        private const val DUAL_AUDIO_SPAN = 0.25f
        private const val SINGLE_POST_CAP = 0.95f
        private const val ACTIVE_MAX_PROGRESS = 0.99f

        private val INFO_FORMATS_REGEX = Regex(
            """\[info\]\s+\S+:\s+Downloading\s+\d+\s+format\(s\):\s+(.+)""",
            RegexOption.IGNORE_CASE,
        )
        private val ARIA2_LINE_REGEX = Regex(
            """\[#[0-9a-fA-F]{6}\s+[^\s(]+\((\d+(?:\.\d+)?)%\)(?:.*?DL:([0-9]*\.?[0-9]+)\s*([KMG]?i?)B)?(?:.*?ETA:([^\s\]]+))?""",
            RegexOption.IGNORE_CASE,
        )
        private val ARIA2_ETA_PARTS_REGEX = Regex(
            """^(?:(\d+)d)?(?:(\d+)h)?(?:(\d+)m)?(?:(\d+)s)?$""",
            RegexOption.IGNORE_CASE,
        )
        private val YTDLP_PERCENT_REGEX = Regex("""\[download\]\s+(\d+(?:\.\d+)?)%""")
        private val YTDLP_SPEED_REGEX = Regex(
            """at\s+([0-9]*\.?[0-9]+)\s*([KMG]?i?)B/s""",
            RegexOption.IGNORE_CASE,
        )
        private val YTDLP_ETA_DISPLAY_REGEX = Regex("""ETA\s+(\d+:\d+(?::\d+)?)""")
        private val YTDLP_ETA_PARTS_REGEX = Regex("""ETA\s+(?:(\d+):)?(\d+):(\d+)""")
        private val PASS_KEEP_SUFFIX_REGEX = Regex("""\s*\(pass\s+-k\s+to\s+keep\)\s*$""", RegexOption.IGNORE_CASE)
        private val DELETING_PREFIX_REGEX = Regex("""^deleting original file\s+""", RegexOption.IGNORE_CASE)

        private val NON_MEDIA_EXTENSIONS = listOf(
            ".info.json",
            ".annotations.xml",
            ".live_chat.json",
            ".description",
            ".webp",
            ".jpg",
            ".jpeg",
            ".png",
            ".gif",
            ".bmp",
            ".vtt",
            ".srt",
            ".ass",
            ".ssa",
            ".ttml",
            ".lrc",
            ".srv1",
            ".srv2",
            ".srv3",
            ".json3",
        )

        private val TEMP_SUFFIXES = listOf(".part", ".temp", ".ytdl", ".aria2")

        // Note: .webm is intentionally excluded because VP9/AV1 video streams use .webm too.
        private val AUDIO_ONLY_EXTENSIONS = listOf(
            ".m4a",
            ".mp3",
            ".opus",
            ".aac",
            ".flac",
            ".wav",
            ".ogg",
        )

        fun isNonMediaPath(text: String): Boolean {
            var cleaned = text.trim()
                .replace(DELETING_PREFIX_REGEX, "")
                .replace(PASS_KEEP_SUFFIX_REGEX, "")
                .trim()
                .trim('"', '\'')
                .lowercase()
            if (cleaned.isEmpty()) return false
            var stripped = true
            while (stripped) {
                stripped = false
                for (suffix in TEMP_SUFFIXES) {
                    if (cleaned.endsWith(suffix)) {
                        cleaned = cleaned.removeSuffix(suffix)
                        stripped = true
                    }
                }
            }
            return NON_MEDIA_EXTENSIONS.any { cleaned.endsWith(it) }
        }

        fun isAudioOnlyMediaPath(text: String): Boolean {
            var cleaned = text.trim().trim('"', '\'').lowercase()
            if (cleaned.isEmpty()) return false
            var stripped = true
            while (stripped) {
                stripped = false
                for (suffix in TEMP_SUFFIXES) {
                    if (cleaned.endsWith(suffix)) {
                        cleaned = cleaned.removeSuffix(suffix)
                        stripped = true
                    }
                }
            }
            return AUDIO_ONLY_EXTENSIONS.any { cleaned.endsWith(it) }
        }

        fun parseAria2EtaSeconds(raw: String): Long {
            val trimmed = raw.trim()
            if (trimmed.isEmpty()) return -1L
            val match = ARIA2_ETA_PARTS_REGEX.matchEntire(trimmed) ?: return -1L
            val dStr = match.groupValues[1]
            val hStr = match.groupValues[2]
            val mStr = match.groupValues[3]
            val sStr = match.groupValues[4]
            if (dStr.isEmpty() && hStr.isEmpty() && mStr.isEmpty() && sStr.isEmpty()) return -1L
            val d = dStr.toLongOrNull() ?: 0L
            val h = hStr.toLongOrNull() ?: 0L
            val m = mStr.toLongOrNull() ?: 0L
            val s = sStr.toLongOrNull() ?: 0L
            return d * 86_400L + h * 3_600L + m * 60L + s
        }

        fun parseYtdlpEtaSeconds(line: String): Long {
            val match = YTDLP_ETA_PARTS_REGEX.find(line) ?: return -1L
            val h = match.groupValues[1].toLongOrNull() ?: 0L
            val m = match.groupValues[2].toLongOrNull() ?: 0L
            val s = match.groupValues[3].toLongOrNull() ?: 0L
            return h * 3_600L + m * 60L + s
        }

        private fun parseSpeedBytesPerSec(valueStr: String, unitStr: String): Double {
            val value = valueStr.toDoubleOrNull() ?: return 0.0
            return value * when (unitStr.lowercase()) {
                "k", "ki" -> 1024.0
                "m", "mi" -> 1024.0 * 1024.0
                "g", "gi" -> 1024.0 * 1024.0 * 1024.0
                else -> 1.0
            }
        }
    }
}
