package com.aerotube.youtube_downloader

import java.io.File

/**
 * Immutable download job description. Pure data — no Android types — so the
 * request factory can be unit-tested on the JVM.
 */
data class DownloadJob(
    val url: String,
    val outputPath: String,
    val format: String?,
    val cookiesPath: String?,
    val userAgent: String?,
    val archivePath: String?,
    val subtitleLanguages: List<String>?,
    val embedSubs: Boolean,
    val sponsorBlock: Boolean,
    val embedThumbnail: Boolean,
    val embedMetadata: Boolean,
    val ffmpegAvailable: Boolean,
    val audioOnly: Boolean = false,
    val targetHeight: Int? = null,
    /** yt-dlp --audio-quality scale, or '0' for best. */
    val audioQuality: String? = null,
    /** null → omit --concurrent-fragments. */
    val concurrentFragments: Int? = null,
    /** null → omit --paths. */
    val tempDir: String? = null,
    /** null → omit --print-to-file. */
    val printToFile: String? = null,
    /** Preferred merge container ("mp4", "mkv", "webm", etc.); null defaults to "mp4". */
    val mergeOutputFormat: String? = null,
    /** true when bundled libaria2c.so is initialized and ready for direct HTTP(S) acceleration. */
    val aria2cAvailable: Boolean = false,
    /** Optional path to bundled CA certificate bundle for aria2c HTTPS verification. */
    val aria2cCaCertPath: String? = null,
)

/**
 * Typed yt-dlp option. Replaces the old List<String> + startsWith("-")
 * pairing heuristic, which mis-handled negative-looking values.
 *
 * Engine conversion:
 * - [YtDlpArg.Flag] → `request.addOption(name)`
 * - [YtDlpArg.Opt] → `request.addOption(name, value)`
 * - [YtDlpArg.OptN] → `request.addOption(name)` then `addOption(v)` for each value
 *   (nargs>1 flags such as `--print-to-file WHEN:TEMPLATE FILE`)
 */
sealed class YtDlpArg {
    data class Flag(val name: String) : YtDlpArg()
    data class Opt(val name: String, val value: String) : YtDlpArg()
    data class OptN(val name: String, val values: List<String>) : YtDlpArg()
}

/**
 * A fully built request: positional [url] plus typed [options].
 * The URL is NOT part of [options] — pass it separately when constructing
 * the YoutubeDLRequest.
 *
 * Engine (another agent) converts this via:
 * ```
 * val request = YoutubeDLRequest(built.url)
 * built.options.forEach { arg ->
 *     when (arg) {
 *         is YtDlpArg.Flag -> request.addOption(arg.name)
 *         is YtDlpArg.Opt -> request.addOption(arg.name, arg.value)
 *     }
 * }
 * ```
 */
data class BuiltRequest(
    val url: String,
    val options: List<YtDlpArg>,
)

/** Flatten typed options to yt-dlp argv tokens (tests / logging). */
fun List<YtDlpArg>.toArgv(): List<String> = flatMap { arg ->
    when (arg) {
        is YtDlpArg.Flag -> listOf(arg.name)
        is YtDlpArg.Opt -> listOf(arg.name, arg.value)
        is YtDlpArg.OptN -> listOf(arg.name) + arg.values
    }
}

enum class PlayerClient { Default, Fallback }

/**
 * Pure yt-dlp argument builder. No Android framework, no YoutubeDLRequest.
 *
 * Callers receive a [BuiltRequest] of typed [YtDlpArg] pairs and convert it
 * to YoutubeDLRequest via `addOption(name)` / `addOption(name, value)`.
 *
 * NEVER force android/ios Innertube clients — they cap ~360p progressive
 * formats. Default = yt-dlp web defaults (full adaptive ladder). Fallback
 * uses web,tv,mweb which still expose adaptive formats.
 *
 * Play Integrity / PO-token note: high-res adaptive ladders
 * (bestvideo+bestaudio) require web clients that are subject to PO-token
 * gating. Do not "fix" that by forcing android/ios player clients (those
 * silently cap ~360p). Only the existing Fallback path may append
 * `youtube:player_client=web,tv,mweb`.
 */
object YtDlpRequestFactory {

    private const val DUAL_STREAM_DEFAULT = "bestvideo+bestaudio/best"
    private val ALLOWED_MERGE_CONTAINERS = setOf("mp4", "mkv", "webm", "ogg", "flv")

    /**
     * Args for a download. [client] = [PlayerClient.Default] uses yt-dlp web
     * defaults; [PlayerClient.Fallback] adds web/tv/mweb extractor args for
     * auth/bot failures.
     */
    fun downloadArgs(
        job: DownloadJob,
        client: PlayerClient = PlayerClient.Default,
        extractorCachePath: String? = null,
        pluginDirPath: String? = null,
    ): BuiltRequest {
        val options = mutableListOf<YtDlpArg>()
        val format = resolveFormat(job)

        // Ignore any packaged/user yt-dlp config so our args fully own the run.
        // android/app/src/main/assets/config.txt was dead (never loaded) but a
        // leftover ~/.config/yt-dlp/config could still inject -o/-f overrides.
        options += YtDlpArg.Flag("--ignore-config")
        if (!extractorCachePath.isNullOrBlank()) {
            options += YtDlpArg.Opt("--cache-dir", extractorCachePath)
        }
        if (!pluginDirPath.isNullOrBlank()) {
            options += YtDlpArg.Opt("--plugin-dirs", pluginDirPath)
        }

        options += YtDlpArg.Opt("-o", "${job.outputPath}/%(title).200B.%(ext)s")
        options += YtDlpArg.Opt("-f", format)

        // Cookies guard: only emit when path is non-empty AND the file exists.
        // yt-dlp hard-fails on a missing --cookies path.
        val cookies = job.cookiesPath
        if (!cookies.isNullOrEmpty() && File(cookies).exists()) {
            options += YtDlpArg.Opt("--cookies", cookies)
        }
        if (!job.userAgent.isNullOrEmpty()) {
            options += YtDlpArg.Opt("--user-agent", job.userAgent)
        }

        // Reliability flags (see historical MainActivity download path)
        options += YtDlpArg.Flag("--force-ipv4")
        options += YtDlpArg.Opt("--socket-timeout", "15")
        options += YtDlpArg.Opt("--retries", "10")
        options += YtDlpArg.Opt("--fragment-retries", "10")
        options += YtDlpArg.Opt("--file-access-retries", "3")
        options += YtDlpArg.Opt("--extractor-retries", "3")
        options += YtDlpArg.Opt("--retry-sleep", "exp=1:30")
        options += YtDlpArg.Flag("--no-playlist")
        options += YtDlpArg.Flag("--no-warnings")
        options += YtDlpArg.Flag("--newline")
        // Pause/resume continues partial (.part) files after the process is killed.
        options += YtDlpArg.Flag("--continue")
        // Throughput: larger HTTP chunks + 64K buffer (4x fewer syscalls vs 16K)
        // keep the pipe full on fast links (matches Windows desktop path).
        options += YtDlpArg.Opt("--http-chunk-size", "10M")
        options += YtDlpArg.Opt("--buffer-size", "64K")

        val concurrent = job.concurrentFragments
        if (concurrent != null && concurrent > 0) {
            options += YtDlpArg.Opt("--concurrent-fragments", concurrent.toString())
        }

        // Scope aria2c strictly to direct HTTP(S)/FTP(S) streams — never HLS/DASH
        // manifests (avoids manifest quirks and GHSA-vx4q-3cr2-7cg2).
        // yt-dlp accepts keys http|ftp|m3u8|dash|rtmp (http covers https, ftp covers ftps).
        if (job.aria2cAvailable) {
            val ariaConnections = (job.concurrentFragments ?: 8).coerceIn(2, 8)
            val cert = job.aria2cCaCertPath?.takeIf { it.isNotBlank() }
            val certArg = if (cert != null) {
                if (cert.any { it.isWhitespace() || it == '"' }) {
                    val escaped = cert.replace("\\", "\\\\").replace("\"", "\\\"")
                    " --ca-certificate=\"$escaped\""
                } else {
                    " --ca-certificate=$cert"
                }
            } else {
                ""
            }
            options += YtDlpArg.Opt("--downloader", "http,ftp:libaria2c.so")
            options += YtDlpArg.Opt(
                "--downloader-args",
                "aria2c:-x $ariaConnections -s $ariaConnections -k 1M --file-allocation=none --max-tries=5 --retry-wait=2 --summary-interval=1 --console-log-level=warn$certArg"
            )
        }

        // Keep .part files out of public Gallery via a private temp dir.
        val temp = job.tempDir
        if (!temp.isNullOrEmpty()) {
            options += YtDlpArg.Opt("--paths", "temp:$temp")
        }

        // Path oracle: --print-to-file is nargs=2 ([WHEN:]TEMPLATE + FILE).
        // after_move writes the exact final path after post-processing/rename.
        // Emit as three argv tokens — a single Opt would drop the FILE token.
        val printTo = job.printToFile
        if (!printTo.isNullOrEmpty()) {
            options += YtDlpArg.OptN(
                "--print-to-file",
                listOf("after_move:filepath", printTo)
            )
        }

        val langs = job.subtitleLanguages?.filter { it.isNotEmpty() }

        // Post-processing requires FFmpeg. Skip merge/extract/embed when
        // unavailable so the download itself completes instead of dying in
        // post-processing.
        if (job.ffmpegAvailable) {
            if (job.audioOnly) {
                // --extract-audio replaces --merge-output-format.
                options += YtDlpArg.Flag("--extract-audio")
                options += YtDlpArg.Opt("--audio-format", "m4a")
                options += YtDlpArg.Opt("--audio-quality", job.audioQuality ?: "0")
            } else {
                // Format-aware merge: only dual-stream (+) selections need
                // FFmpeg merge. Progressive/single-stream files are already
                // muxed — omit --merge-output-format entirely.
                val needsMerge = format.contains('+')
                if (needsMerge) {
                    val requested = job.mergeOutputFormat?.lowercase()
                    var container = if (requested != null && requested in ALLOWED_MERGE_CONTAINERS) {
                        requested
                    } else if (requested == null && job.targetHeight != null && job.targetHeight > 1080) {
                        "mkv"
                    } else {
                        "mp4"
                    }
                    // WebM cannot embed thumbnails or arbitrary subtitle tracks cleanly.
                    if (container == "webm" && (job.embedThumbnail || (job.embedSubs && !langs.isNullOrEmpty()))) {
                        container = "mkv"
                    }
                    options += YtDlpArg.Opt("--merge-output-format", container)
                    if (container == "mp4") {
                        options += YtDlpArg.Opt("--postprocessor-args", "Merger+ffmpeg_o:-movflags +faststart")
                    }
                }
            }
        }

        if (!job.archivePath.isNullOrEmpty()) {
            options += YtDlpArg.Opt("--download-archive", job.archivePath)
        }

        if (!langs.isNullOrEmpty()) {
            options += YtDlpArg.Opt("--sub-langs", langs.joinToString(","))
            options += YtDlpArg.Flag("--write-subs")
            if (job.embedSubs && job.ffmpegAvailable) {
                options += YtDlpArg.Flag("--embed-subs")
            }
        }

        if (job.sponsorBlock) {
            options += YtDlpArg.Opt("--sponsorblock-remove", "all")
        }

        // Embeds may apply to progressive files too; gate only on ffmpeg.
        if (job.embedThumbnail && job.ffmpegAvailable) {
            options += YtDlpArg.Flag("--write-thumbnail")
            options += YtDlpArg.Opt("--convert-thumbnails", "jpg")
            options += YtDlpArg.Flag("--embed-thumbnail")
        }

        if (job.embedMetadata && job.ffmpegAvailable) {
            options += YtDlpArg.Flag("--embed-metadata")
        }

        if (client == PlayerClient.Fallback) {
            options += YtDlpArg.Opt("--extractor-args", "youtube:player_client=web,tv,mweb")
        }

        return BuiltRequest(url = job.url, options = options)
    }

    /**
     * Common args for metadata queries (-j / -J are appended by the caller).
     * [fallback] adds web/tv/mweb extractor args for auth/bot retries.
     */
    fun infoArgs(
        url: String,
        cookiesPath: String?,
        userAgent: String?,
        fallback: Boolean = false,
        extractorCachePath: String? = null,
        pluginDirPath: String? = null,
    ): BuiltRequest {
        val options = mutableListOf<YtDlpArg>()

        options += YtDlpArg.Flag("--ignore-config")
        if (!extractorCachePath.isNullOrBlank()) {
            options += YtDlpArg.Opt("--cache-dir", extractorCachePath)
        }
        if (!pluginDirPath.isNullOrBlank()) {
            options += YtDlpArg.Opt("--plugin-dirs", pluginDirPath)
        }

        val cookies = cookiesPath
        if (!cookies.isNullOrEmpty() && File(cookies).exists()) {
            options += YtDlpArg.Opt("--cookies", cookies)
        }
        if (!userAgent.isNullOrEmpty()) {
            options += YtDlpArg.Opt("--user-agent", userAgent)
        }

        options += YtDlpArg.Flag("--force-ipv4")
        if (fallback) {
            options += YtDlpArg.Opt("--socket-timeout", "15")
            options += YtDlpArg.Opt("--retries", "3")
            options += YtDlpArg.Opt("--extractor-retries", "3")
        } else {
            // Fast primary settings for interactive metadata; fallback restores
            // patient retries when primary hits a flaky/auth path.
            options += YtDlpArg.Opt("--socket-timeout", "10")
            options += YtDlpArg.Opt("--retries", "1")
            options += YtDlpArg.Opt("--extractor-retries", "1")
        }
        // Listing formats doesn't need to download probe fragments. The actual
        // download still re-extracts and validates the selected streams.
        options += YtDlpArg.Flag("--no-check-formats")
        options += YtDlpArg.Flag("--no-warnings")

        if (fallback) {
            options += YtDlpArg.Opt("--extractor-args", "youtube:player_client=web,tv,mweb")
        }

        return BuiltRequest(url = url, options = options)
    }

    /**
     * Resolve the effective -f format string.
     *
     * - audioOnly → caller format, else non-HLS m4a-preferring `bestaudio`.
     * - !ffmpegAvailable → progressive mp4 fallback (never emit `+`).
     * - ffmpegAvailable with targetHeight/auto → non-HLS adaptive ladder
     *   (H.264+AAC up to 1080p, VP9+Opus above 1080p).
     * - explicit formatId is left alone (caller owns it).
     */
    private fun resolveFormat(job: DownloadJob): String {
        val raw = job.format?.takeIf { it.isNotEmpty() }

        if (job.audioOnly) {
            return raw ?: "bestaudio[ext=m4a][protocol^=http]/bestaudio[protocol^=http]/bestaudio"
        }

        val height = job.targetHeight
        if (!job.ffmpegAvailable) {
            var resolved = raw
            if (resolved != null && resolved.contains('+')) {
                // Do not pass merge format through when ffmpeg is unavailable.
                resolved = "best[ext=mp4]/best"
            }
            if (height != null && height > 0 && isAutoOrDefaultFormat(raw)) {
                return "best[height<=$height][ext=mp4]/best[height<=$height]/best[ext=mp4]/best"
            }
            return resolved ?: "best"
        }

        if (height != null && height > 0 && isAutoOrDefaultFormat(raw)) {
            return if (height <= 1080) {
                "bestvideo[height<=$height][vcodec^=avc1][protocol^=http]+bestaudio[ext=m4a][protocol^=http]/bestvideo[height<=$height][ext=mp4][protocol^=http]+bestaudio[ext=m4a][protocol^=http]/bestvideo[height<=$height][protocol^=http]+bestaudio[protocol^=http]/best[height<=$height][ext=mp4]/best[height<=$height]/best"
            } else {
                "bestvideo[height<=$height][vcodec^=vp9][protocol^=http]+bestaudio[ext=webm][protocol^=http]/bestvideo[height<=$height][protocol^=http]+bestaudio[protocol^=http]/best[height<=$height]/best"
            }
        }

        if (raw == null) {
            return "bestvideo[height<=1080][vcodec^=avc1][protocol^=http]+bestaudio[ext=m4a][protocol^=http]/bestvideo[protocol^=http]+bestaudio[protocol^=http]/best[ext=mp4]/best"
        }

        return raw
    }

    /** null/empty, factory default "best", or the dual-stream default. */
    private fun isAutoOrDefaultFormat(format: String?): Boolean {
        if (format.isNullOrEmpty()) return true
        return format == "best" || format == DUAL_STREAM_DEFAULT
    }

    private val aria2cDlRegex = Regex("""DL:([^\s\]]+)""")
    private val aria2cEtaRegex = Regex("""ETA:([^\s\]]+)""")
    private val ytdlpSpeedRegex = Regex("""at\s+([0-9.]+\s*[KMG]?i?B/s)""", RegexOption.IGNORE_CASE)
    private val ytdlpEtaRegex = Regex("""ETA\s+(\d+:\d+(?::\d+)?)""")

    /** Formats a raw yt-dlp / aria2c stdout line for foreground notifications. */
    fun formatNotificationStatus(line: String): String? {
        if (line.isBlank()) return null
        val lower = line.lowercase()
        return when {
            lower.contains("[merger]") || lower.contains("merging formats") -> "Merging video & audio..."
            lower.contains("[extractaudio]") -> "Converting audio..."
            lower.contains("[embedthumbnail]") || lower.contains("writing thumbnail") -> "Embedding thumbnail..."
            lower.contains("[metadata]") -> "Writing metadata..."
            line.contains("[#") && (line.contains("DL:") || line.contains("%)")) -> {
                val dl = aria2cDlRegex.find(line)?.groupValues?.getOrNull(1)
                val eta = aria2cEtaRegex.find(line)?.groupValues?.getOrNull(1)
                buildString {
                    append("Downloading")
                    if (!dl.isNullOrBlank()) append(" · $dl/s")
                    if (!eta.isNullOrBlank()) append(" · ETA $eta")
                }
            }
            lower.contains("[download]") && lower.contains("%") -> {
                val speed = ytdlpSpeedRegex.find(line)?.groupValues?.getOrNull(1)
                val eta = ytdlpEtaRegex.find(line)?.groupValues?.getOrNull(1)
                buildString {
                    append("Downloading")
                    if (!speed.isNullOrBlank()) append(" · $speed")
                    if (!eta.isNullOrBlank()) append(" · ETA $eta")
                }
            }
            else -> null
        }
    }
}
