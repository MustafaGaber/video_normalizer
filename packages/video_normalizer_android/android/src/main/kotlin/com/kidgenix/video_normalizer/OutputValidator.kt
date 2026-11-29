package com.kidgenix.video_normalizer

import android.content.Context
import java.io.File
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.max

/**
 * Reopens a finished output with the platform's own readers and compares it
 * with what was asked for.
 *
 * Validation is never skipped. A job reports success only after this class
 * has confirmed that the file is a readable, fast-start MP4 whose streams
 * match the resolved settings. Every difference is collected, so a failure
 * names all mismatching fields at once.
 */
internal class OutputValidator(
    context: Context,
) {
    private val analyzer = MediaAnalyzer(context)

    /**
     * Validates [output] and returns what was read from it.
     *
     * @param video the verified encoder settings, or null for a remux.
     * @param sourceFrameCount the number of video frames in the source, when
     *   the container index provided it.
     * @throws NormalizerException with `output_validation_failed` and the
     *   map of mismatches in its details.
     */
    fun validate(
        output: File,
        spec: PlatformJobSpec,
        sourceInfo: PlatformVideoInfo,
        video: VerifiedVideoSettings?,
        hdr: HdrHandling,
        sourceFrameCount: Long?,
    ): PlatformVideoInfo {
        val mismatches = LinkedHashMap<String, Map<String, Any?>>()

        fun expect(
            field: String,
            expected: Any?,
            actual: Any?,
            matches: Boolean = expected == actual,
        ) {
            if (!matches) mismatches[field] = mapOf("expected" to expected, "actual" to actual)
        }

        if (!output.isFile || output.length() <= 0L) {
            throw failure(mapOf("file" to mapOf("expected" to "a non-empty file", "actual" to "missing or empty")))
        }

        val analysis =
            try {
                analyzer.analyzeDetailed(InputSource.from(PlatformInput(PlatformInputKind.FILE_PATH, output.path)))
            } catch (e: NormalizerException) {
                throw failure(
                    mapOf("readable" to mapOf("expected" to true, "actual" to "${e.code}: ${e.message}")),
                    e,
                )
            }
        val info = analysis.info
        val outputFrameCount = analysis.videoFrameCount

        // ---- container ----
        expect("container", "mp4", info.container)
        expect("isFastStart", true, info.isFastStart)
        expect("videoTrackCount", 1L, info.videoTrackCount)
        expect("otherTrackCount", 0L, info.otherTrackCount)

        // ---- video ----
        expect("videoCodec", "h264", info.videoCodec)
        val displayWidth = if ((info.rotationDegrees ?: 0L) % 180L != 0L) info.height else info.width
        val displayHeight = if ((info.rotationDegrees ?: 0L) % 180L != 0L) info.width else info.height

        if (video != null) {
            // Constrained Baseline is a subset of Baseline, so it satisfies it.
            val profileMatches =
                info.videoProfile == video.profileToken ||
                    (video.profileToken == "baseline" && info.videoProfile == "constrained_baseline")
            expect("videoProfile", video.profileToken, info.videoProfile, profileMatches)

            // The stream may declare a lower level than requested, never a higher one.
            val level = info.videoLevel
            expect("videoLevel", "<= ${video.levelTimesTen}", level, level != null && level <= video.levelTimesTen)

            expect("displayWidth", video.width.toLong(), displayWidth)
            expect("displayHeight", video.height.toLong(), displayHeight)
            if (video.portraitEncoding) {
                // Upright pixels: no rotation metadata is needed or expected.
                expect("rotationDegrees", 0L, info.rotationDegrees)
            }

            expect("bitDepth", 8L, info.bitDepth)
            if (hdr != HdrHandling.INTERPRET_AS_SDR) {
                expect("hdrFormat", "sdr", info.hdrFormat)
            }
            validateFrameRate(spec, info, sourceFrameCount, outputFrameCount, ::expect)
        } else {
            // Remux: the streams must be exactly the source's.
            expect("videoProfile", sourceInfo.videoProfile, info.videoProfile)
            expect("videoLevel", sourceInfo.videoLevel, info.videoLevel)
            val sourceSideways = (sourceInfo.rotationDegrees ?: 0L) % 180L != 0L
            expect("displayWidth", if (sourceSideways) sourceInfo.height else sourceInfo.width, displayWidth)
            expect("displayHeight", if (sourceSideways) sourceInfo.width else sourceInfo.height, displayHeight)
            if (sourceFrameCount != null) {
                validateFrameCount(sourceFrameCount, outputFrameCount, ::expect)
            }
        }

        // ---- audio ----
        when (spec.audioMode) {
            PlatformAudioMode.NONE -> {
                expect("hasAudio", false, info.hasAudio)
                expect("audioTrackCount", 0L, info.audioTrackCount)
            }

            PlatformAudioMode.PASSTHROUGH -> {
                expect("hasAudio", true, info.hasAudio)
                expect("audioTrackCount", 1L, info.audioTrackCount)
                expect("audioCodec", sourceInfo.audioCodec, info.audioCodec)
                expect("audioProfile", sourceInfo.audioProfile, info.audioProfile)
                expect("audioSampleRate", sourceInfo.audioSampleRate, info.audioSampleRate)
                expect("audioChannels", sourceInfo.audioChannels, info.audioChannels)
            }

            PlatformAudioMode.ENCODE -> {
                expect("hasAudio", true, info.hasAudio)
                expect("audioTrackCount", 1L, info.audioTrackCount)
                expect("audioCodec", "aac", info.audioCodec)
                expect("audioProfile", "lc", info.audioProfile)
                expect("audioSampleRate", spec.audioSampleRate, info.audioSampleRate)
                expect("audioChannels", spec.audioChannels, info.audioChannels)
            }
        }

        // ---- duration ----
        val sourceDurationUs = sourceInfo.durationUs
        val outputDurationUs = info.durationUs
        if (sourceDurationUs != null && outputDurationUs != null) {
            val toleranceUs = durationToleranceUs(spec, info)
            expect(
                "durationUs",
                "$sourceDurationUs +/- $toleranceUs",
                outputDurationUs,
                abs(outputDurationUs - sourceDurationUs) <= toleranceUs,
            )
        }

        // ---- metadata ----
        if (spec.stripLocationMetadata) {
            expect("hasLocationMetadata", false, info.hasLocationMetadata)
            expect("hasDeviceMetadata", false, info.hasDeviceMetadata)
        }

        if (mismatches.isNotEmpty()) throw failure(mismatches)
        return info
    }

    /**
     * Checks the frame rate through the frame count, which is exact, when the
     * source's count is known; otherwise through the average rate.
     */
    private fun validateFrameRate(
        spec: PlatformJobSpec,
        info: PlatformVideoInfo,
        sourceFrameCount: Long?,
        outputFrameCount: Long?,
        expect: (String, Any?, Any?, Boolean) -> Unit,
    ) {
        val average = info.averageFrameRate
        val cap = spec.frameRateCap
        val factor = spec.frameDecimationFactor?.toInt() ?: 1

        if (cap != null) {
            // Dropping by timestamp: the result is bounded, not predictable.
            expect(
                "averageFrameRate",
                "<= $cap",
                average,
                average != null && average <= cap * (1 + FRAME_RATE_TOLERANCE),
            )
            return
        }
        if (sourceFrameCount != null) {
            val expectedFrames = if (factor > 1) ceil(sourceFrameCount / factor.toDouble()).toLong() else sourceFrameCount
            validateFrameCount(expectedFrames, outputFrameCount, expect)
            return
        }
        val expectedRate = spec.expectedFrameRate ?: return
        expect(
            "averageFrameRate",
            expectedRate,
            average,
            average != null && abs(average - expectedRate) <= max(0.5, expectedRate * FRAME_RATE_TOLERANCE),
        )
    }

    private fun validateFrameCount(
        expectedFrames: Long,
        actualFrames: Long?,
        expect: (String, Any?, Any?, Boolean) -> Unit,
    ) {
        if (actualFrames == null) return
        // The first or last frame may be dropped or repeated at the edges.
        val tolerance = max(2L, expectedFrames / 100L)
        expect("frameCount", expectedFrames, actualFrames, abs(actualFrames - expectedFrames) <= tolerance)
    }

    /**
     * How far the output's duration may be from the source's: one output
     * frame, and never less than 40 ms.
     */
    private fun durationToleranceUs(
        spec: PlatformJobSpec,
        info: PlatformVideoInfo,
    ): Long {
        val rate = spec.expectedFrameRate ?: info.averageFrameRate ?: info.frameRate
        val frameUs = if (rate != null && rate > 0) (1_000_000.0 / rate).toLong() else 0L
        return max(MIN_DURATION_TOLERANCE_US, frameUs)
    }

    private fun failure(
        mismatches: Map<String, Map<String, Any?>>,
        cause: Throwable? = null,
    ) = NormalizerException(
        ErrorCodes.OUTPUT_VALIDATION_FAILED,
        "The output does not match the resolved settings: " +
            mismatches.entries.joinToString("; ") { (field, values) ->
                "$field expected ${values["expected"]}, was ${values["actual"]}"
            },
        mapOf("mismatches" to mismatches),
        cause,
    )

    private companion object {
        const val MIN_DURATION_TOLERANCE_US = 40_000L
        const val FRAME_RATE_TOLERANCE = 0.02
    }
}
