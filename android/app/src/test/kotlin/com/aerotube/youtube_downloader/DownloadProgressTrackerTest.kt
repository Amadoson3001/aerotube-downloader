package com.aerotube.youtube_downloader

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class DownloadProgressTrackerTest {

    @Test
    fun beforeDlThumbnailConversionAndDualStreamAria2cFollowExpectedPhases() {
        val tracker = DownloadProgressTracker(
            initialDualStream = true,
            audioOnly = false,
            hasPostProcessing = true,
        )

        val webpage = tracker.onLine(-1f, -1L, "[youtube] abc123: Downloading webpage")
        assertEquals(DownloadPhase.PREPARING, webpage.phase)
        assertTrue(webpage.isIndeterminate)

        val formats = tracker.onLine(-1f, -1L, "[info] abc123: Downloading 1 format(s): 137+140")
        assertEquals(2, formats.expectedStreams)
        assertEquals(DownloadPhase.PREPARING, formats.phase)

        val dlThumb = tracker.onLine(-1f, -1L, "[info] Downloading video thumbnail 41 ...")
        assertEquals(DownloadPhase.PREPARING, dlThumb.phase)

        val writeThumb = tracker.onLine(
            -1f,
            -1L,
            "[info] Writing video thumbnail 41 to: /storage/emulated/0/Download/AeroTube/.aerotube_tmp/Video.webp",
        )
        assertEquals(DownloadPhase.PREPARING, writeThumb.phase)
        assertEquals(0f, writeThumb.overallProgress, 0.0001f)

        val convertThumb = tracker.onLine(
            -1f,
            -1L,
            "[ThumbnailsConvertor] Converting thumbnail \"/storage/emulated/0/Download/AeroTube/.aerotube_tmp/Video.webp\" to jpg",
        )
        assertEquals(DownloadPhase.PREPARING, convertThumb.phase)

        val deleteWebp = tracker.onLine(
            -1f,
            -1L,
            "Deleting original file /storage/emulated/0/Download/AeroTube/.aerotube_tmp/Video.webp (pass -k to keep)",
        )
        assertEquals(DownloadPhase.PREPARING, deleteWebp.phase)
        assertEquals(0f, deleteWebp.overallProgress, 0.0001f)

        val videoDest = tracker.onLine(
            -1f,
            -1L,
            "[download] Destination: /storage/emulated/0/Download/AeroTube/.aerotube_tmp/Video.f137.mp4",
        )
        assertEquals(DownloadPhase.DOWNLOADING_VIDEO, videoDest.phase)
        assertEquals(1, videoDest.streamIndex)
        assertTrue(videoDest.isPhaseTransition)
        assertTrue(videoDest.shouldEmit)

        val video69 = tracker.onLine(
            69f,
            -1L,
            "[#abc123 69MiB/100MiB(69%) CN:8 DL:1.7MiB ETA:40s]",
        )
        assertEquals(DownloadPhase.DOWNLOADING_VIDEO, video69.phase)
        assertEquals(0.483f, video69.overallProgress, 0.002f)
        assertEquals(0.69f, video69.streamProgress, 0.001f)
        assertEquals(40L, video69.etaSeconds)
        assertEquals(1.7 * 1024.0 * 1024.0, video69.speedBytesPerSec, 1.0)
        assertEquals("Downloading · 1.7MiB/s · ETA 40s", video69.statusText)
        assertFalse(video69.isIndeterminate)

        val video100 = tracker.onLine(
            100f,
            -1L,
            "[#abc123 100MiB/100MiB(100%) CN:0]",
        )
        assertEquals(0.70f, video100.overallProgress, 0.001f)
        assertEquals(0L, video100.etaSeconds)

        val audioDest = tracker.onLine(
            -1f,
            -1L,
            "[download] Destination: /storage/emulated/0/Download/AeroTube/.aerotube_tmp/Video.f140.m4a",
        )
        assertEquals(DownloadPhase.DOWNLOADING_AUDIO, audioDest.phase)
        assertEquals(2, audioDest.streamIndex)
        assertEquals(0.70f, audioDest.overallProgress, 0.001f)
        assertTrue(audioDest.isPhaseTransition)

        val audio50 = tracker.onLine(
            50f,
            -1L,
            "[#def456 5MiB/10MiB(50%) CN:4 DL:2.5MiB ETA:2s]",
        )
        assertEquals(DownloadPhase.DOWNLOADING_AUDIO, audio50.phase)
        assertEquals(0.825f, audio50.overallProgress, 0.002f)
        assertEquals("Downloading audio · 2.5MiB/s · ETA 2s", audio50.statusText)

        val merger = tracker.onLine(
            -1f,
            -1L,
            "[Merger] Merging formats into \"/storage/emulated/0/Download/AeroTube/Video.mp4\"",
        )
        assertEquals(DownloadPhase.MERGING, merger.phase)
        assertEquals(0.95f, merger.overallProgress, 0.001f)
        assertEquals(0.0, merger.speedBytesPerSec, 0.001)
        assertEquals(0L, merger.etaSeconds)
        assertTrue(merger.isIndeterminate)
        assertTrue(merger.isPhaseTransition)
        assertEquals("Merging video & audio...", merger.statusText)

        val deleteVideo = tracker.onLine(
            -1f,
            -1L,
            "Deleting original file /storage/emulated/0/Download/AeroTube/.aerotube_tmp/Video.f137.mp4 (pass -k to keep)",
        )
        assertEquals(DownloadPhase.MERGING, deleteVideo.phase)
        assertEquals("Merging video & audio...", deleteVideo.statusText)

        val metadata = tracker.onLine(
            -1f,
            -1L,
            "[Metadata] Adding metadata to \"/storage/emulated/0/Download/AeroTube/Video.mp4\"",
        )
        assertEquals(DownloadPhase.MERGING, metadata.phase)
        assertEquals("Writing metadata...", metadata.statusText)
        assertTrue(metadata.isPhaseTransition)

        val embedThumb = tracker.onLine(
            -1f,
            -1L,
            "[EmbedThumbnail] ffmpeg: Adding thumbnail to \"/storage/emulated/0/Download/AeroTube/Video.mp4\"",
        )
        assertEquals(DownloadPhase.MERGING, embedThumb.phase)
        assertEquals("Embedding thumbnail...", embedThumb.statusText)
        assertTrue(embedThumb.isPhaseTransition)
    }

    @Test
    fun beforeDlSubtitleDownloadIsIgnoredAndDoesNotConsumeStreamIndex() {
        val tracker = DownloadProgressTracker(
            initialDualStream = true,
            audioOnly = false,
            hasPostProcessing = true,
        )

        val subDest = tracker.onLine(
            -1f,
            -1L,
            "[download] Destination: /storage/emulated/0/Download/AeroTube/.aerotube_tmp/Video.en.vtt",
        )
        assertFalse(subDest.shouldEmit)
        assertEquals(DownloadPhase.PREPARING, subDest.phase)
        assertEquals(0, subDest.streamIndex)

        val subDone = tracker.onLine(
            100f,
            0L,
            "[download] 100% of 12.00KiB in 00:00:00",
        )
        assertFalse(subDone.shouldEmit)
        assertEquals(DownloadPhase.PREPARING, subDone.phase)
        assertEquals(0, subDone.streamIndex)

        val videoDest = tracker.onLine(
            -1f,
            -1L,
            "[download] Destination: /storage/emulated/0/Download/AeroTube/.aerotube_tmp/Video.f137.mp4",
        )
        assertTrue(videoDest.shouldEmit)
        assertEquals(1, videoDest.streamIndex)
        assertEquals(DownloadPhase.DOWNLOADING_VIDEO, videoDest.phase)
    }

    @Test
    fun progressiveSingleStreamFallbackScalesPastSeventyPercent() {
        val tracker = DownloadProgressTracker(
            initialDualStream = true,
            audioOnly = false,
            hasPostProcessing = false,
        )

        val formats = tracker.onLine(-1f, -1L, "[info] vid: Downloading 1 format(s): 18")
        assertEquals(1, formats.expectedStreams)

        tracker.onLine(
            -1f,
            -1L,
            "[download] Destination: /storage/emulated/0/Download/AeroTube/Video.mp4",
        )
        val mid = tracker.onLine(
            50f,
            25L,
            "[download]  50.0% of 100.00MiB at  2.00MiB/s ETA 00:25",
        )
        assertEquals(0.495f, mid.overallProgress, 0.002f)

        val done = tracker.onLine(
            100f,
            0L,
            "[download] 100% of 100.00MiB in 00:00:50",
        )
        assertEquals(0.99f, done.overallProgress, 0.002f)
    }

    @Test
    fun audioOnlyDownloadTransitionsToConvertingAudioOnExtractAudio() {
        val tracker = DownloadProgressTracker(
            initialDualStream = false,
            audioOnly = true,
            hasPostProcessing = true,
        )

        val dest = tracker.onLine(
            -1f,
            -1L,
            "[download] Destination: /storage/emulated/0/Download/AeroTube/.aerotube_tmp/Song.m4a",
        )
        assertEquals(DownloadPhase.DOWNLOADING_AUDIO, dest.phase)

        val done = tracker.onLine(
            100f,
            0L,
            "[download] 100% of 10.00MiB in 00:00:05",
        )
        assertEquals(0.95f, done.overallProgress, 0.002f)

        val extract = tracker.onLine(
            -1f,
            -1L,
            "[ExtractAudio] Destination: /storage/emulated/0/Download/AeroTube/Song.mp3",
        )
        assertEquals(DownloadPhase.MERGING, extract.phase)
        assertEquals("Converting audio...", extract.statusText)
        assertTrue(extract.isIndeterminate)
    }

    @Test
    fun parsesMultiHourEtasAndDetectsNonMediaPaths() {
        assertEquals(
            3723L,
            DownloadProgressTracker.parseYtdlpEtaSeconds(
                "[download]  10.0% of 1GiB at 1MiB/s ETA 01:02:03",
            ),
        )
        assertEquals(
            245L,
            DownloadProgressTracker.parseYtdlpEtaSeconds(
                "[download]  10.0% of 100MiB at 1MiB/s ETA 04:05",
            ),
        )

        assertEquals(3723L, DownloadProgressTracker.parseAria2EtaSeconds("1h2m3s"))
        assertEquals(93600L, DownloadProgressTracker.parseAria2EtaSeconds("1d2h"))
        assertEquals(40L, DownloadProgressTracker.parseAria2EtaSeconds("40s"))
        assertEquals(-1L, DownloadProgressTracker.parseAria2EtaSeconds(""))

        assertTrue(
            DownloadProgressTracker.isNonMediaPath(
                "Deleting original file \"/storage/emulated/0/My Video.webp\" (pass -k to keep)",
            ),
        )
        assertTrue(
            DownloadProgressTracker.isNonMediaPath(
                "/storage/emulated/0/My Video.en.vtt.part.aria2",
            ),
        )
        assertFalse(
            DownloadProgressTracker.isNonMediaPath(
                "/storage/emulated/0/My Video.f137.mp4.part",
            ),
        )
    }

    @Test
    fun recoversStreamTransitionWhenDestinationIsMissingOnAria2cLines() {
        val tracker = DownloadProgressTracker(
            initialDualStream = true,
            audioOnly = false,
            hasPostProcessing = true,
        )

        val first = tracker.onLine(
            50f,
            -1L,
            "[#abc123 50MiB/100MiB(50%) CN:8 DL:2.0MiB ETA:25s]",
        )
        assertEquals(DownloadPhase.DOWNLOADING_VIDEO, first.phase)
        assertEquals(1, first.streamIndex)
        assertTrue(first.shouldEmit)

        tracker.onLine(
            98f,
            -1L,
            "[#abc123 98MiB/100MiB(98%) CN:8 DL:2.0MiB ETA:1s]",
        )

        val second = tracker.onLine(
            10f,
            -1L,
            "[#def456 1MiB/10MiB(10%) CN:4 DL:1.0MiB ETA:9s]",
        )
        assertEquals(2, second.streamIndex)
        assertEquals(DownloadPhase.DOWNLOADING_AUDIO, second.phase)
    }
}
