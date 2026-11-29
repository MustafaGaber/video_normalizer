package com.kidgenix.video_normalizer

import android.content.Context
import android.media.MediaCodecInfo.CodecProfileLevel
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.os.Build
import java.io.IOException
import java.nio.ByteBuffer

/**
 * Everything the platform can tell about a video without decoding it.
 *
 * Sources of truth, in this order: the streams' own configuration records
 * (parsed by [CodecConfigParser]), the container's box structure (read by
 * [Mp4BoxScanner]), `MediaExtractor` track formats, and
 * `MediaMetadataRetriever`. The file extension is never consulted. A value
 * that none of them provides stays null; nothing is defaulted.
 */
internal data class MediaAnalysis(
    val info: PlatformVideoInfo,
    /** The number of video samples, from the retriever or the sample table. */
    val videoFrameCount: Long?,
    /** The duration of the video track alone, in microseconds. */
    val videoDurationUs: Long?,
)

/**
 * Analyzes video sources. See [MediaAnalysis] for what comes back.
 */
internal class MediaAnalyzer(
    private val context: Context,
) {
    /**
     * Analyzes [source].
     *
     * @throws NormalizerException with `invalid_input` when the source is
     *   missing, unreadable, empty, has no video track or no duration, and
     *   with `permission_denied` or `uri_access_failed` when it cannot be
     *   opened.
     */
    fun analyze(source: InputSource): PlatformVideoInfo = analyzeDetailed(source).info

    /** As [analyze], and also returns the exact video frame count when the index provides it. */
    fun analyzeDetailed(source: InputSource): MediaAnalysis {
        val fileSize = source.requireReadable(context)
        val scan =
            try {
                source.withChannel(context) { channel -> Mp4BoxScanner.scan(ChannelByteSource(channel)) }
            } catch (e: NormalizerException) {
                throw e
            } catch (_: IOException) {
                null
            }

        if (scan?.isTruncated == true) {
            // The index promises media data that the file does not contain.
            // Processing it would yield a shorter video without saying so.
            throw NormalizerException(
                ErrorCodes.INVALID_INPUT,
                "The file is incomplete (it ends before its declared size): ${source.description}",
                mapOf("reason" to "truncated", "source" to source.description),
            )
        }

        val extractor = MediaExtractor()
        try {
            try {
                source.applyTo(context, extractor)
            } catch (e: IOException) {
                throw notAVideo(source, e)
            } catch (e: IllegalArgumentException) {
                throw notAVideo(source, e)
            } catch (e: SecurityException) {
                throw NormalizerException(
                    ErrorCodes.PERMISSION_DENIED,
                    "Access to ${source.description} was denied: ${e.message}",
                    mapOf("source" to source.description),
                    e,
                )
            }
            return describe(source, extractor, scan, fileSize)
        } finally {
            extractor.release()
        }
    }

    private fun notAVideo(
        source: InputSource,
        cause: Exception,
    ) = NormalizerException(
        ErrorCodes.INVALID_INPUT,
        "The file is not a readable video: ${source.description} (${cause.message ?: cause.javaClass.simpleName})",
        mapOf("reason" to "not_a_video", "source" to source.description),
        cause,
    )

    private fun describe(
        source: InputSource,
        extractor: MediaExtractor,
        scan: ContainerScan?,
        fileSize: Long?,
    ): MediaAnalysis {
        var videoIndex = -1
        var audioIndex = -1
        var videoTracks = 0
        var audioTracks = 0
        var otherTracks = 0
        var longestTrackUs = 0L
        for (index in 0 until extractor.trackCount) {
            val format = extractor.getTrackFormat(index)
            val mime = format.getString(MediaFormat.KEY_MIME).orEmpty()
            when {
                mime.startsWith("video/") -> {
                    videoTracks++
                    if (videoIndex < 0) videoIndex = index
                }

                mime.startsWith("audio/") -> {
                    audioTracks++
                    if (audioIndex < 0) audioIndex = index
                }

                else -> {
                    otherTracks++
                }
            }
            longestTrackUs = maxOf(longestTrackUs, format.longOrNull(MediaFormat.KEY_DURATION) ?: 0L)
        }
        if (videoIndex < 0) {
            throw NormalizerException(
                ErrorCodes.INVALID_INPUT,
                "The file has no video track: ${source.description}",
                mapOf("reason" to "no_video_track", "source" to source.description),
            )
        }

        val retriever = MediaMetadataRetriever()
        val retrieved =
            try {
                source.applyTo(context, retriever)
                Retrieved(
                    durationMs = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)?.toLongOrNull(),
                    rotation = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)?.toIntOrNull(),
                    frameCount =
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                            retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_FRAME_COUNT)?.toLongOrNull()
                        } else {
                            null
                        },
                    hasLocation = !retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_LOCATION).isNullOrBlank(),
                    mimeType = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_MIMETYPE),
                )
            } catch (_: RuntimeException) {
                // The retriever is a second opinion; the extractor already opened the file.
                null
            } finally {
                try {
                    retriever.release()
                } catch (_: Exception) {
                    // release() declares IOException on newer API levels.
                }
            }

        val video = extractor.getTrackFormat(videoIndex)
        val videoMime = video.getString(MediaFormat.KEY_MIME).orEmpty()
        val videoStats = scan?.firstTrack("vide")
        val videoDurationUs = video.longOrNull(MediaFormat.KEY_DURATION)?.takeIf { it > 0 }
        val durationUs =
            longestTrackUs.takeIf { it > 0 }
                ?: retrieved?.durationMs?.takeIf { it > 0 }?.let { it * 1000L }
        if (durationUs == null) {
            throw NormalizerException(
                ErrorCodes.INVALID_INPUT,
                "The video has no duration: ${source.description}",
                mapOf("reason" to "zero_duration", "source" to source.description),
            )
        }

        val config = parseVideoConfig(video, videoMime)
        val frameCount = retrieved?.frameCount?.takeIf { it > 0 } ?: videoStats?.sampleCount?.takeIf { it > 0 }
        val averageFrameRate =
            if (frameCount != null && videoDurationUs != null) {
                frameCount * 1_000_000.0 / videoDurationUs
            } else {
                null
            }
        val nominalFrameRate =
            measureNominalFrameRate(extractor, videoIndex)
                ?: video.numberOrNull(MediaFormat.KEY_FRAME_RATE)?.toDouble()?.takeIf { it > 0 }

        val transfer = video.intOrNull(MediaFormat.KEY_COLOR_TRANSFER)
        val bitDepth = config?.bitDepth
        val hdrFormat =
            when {
                videoMime == MIME_DOLBY_VISION -> "dolby_vision"

                transfer == MediaFormat.COLOR_TRANSFER_ST2084 -> "hdr10"

                transfer == MediaFormat.COLOR_TRANSFER_HLG -> "hlg"

                transfer != null -> "sdr"

                // No transfer function is signalled. An 8-bit stream is SDR; for a
                // deeper stream the dynamic range is genuinely unknown.
                bitDepth == 8 -> "sdr"

                else -> null
            }

        val audio = if (audioIndex >= 0) extractor.getTrackFormat(audioIndex) else null
        val audioMime = audio?.getString(MediaFormat.KEY_MIME)
        val audioStats = scan?.firstTrack("soun")

        val info =
            PlatformVideoInfo(
                container = scan?.container ?: containerFromMime(retrieved?.mimeType),
                majorBrand = scan?.majorBrand,
                isFastStart = scan?.isFastStart,
                durationUs = durationUs,
                fileSizeBytes = fileSize,
                videoTrackCount = videoTracks.toLong(),
                audioTrackCount = audioTracks.toLong(),
                otherTrackCount = otherTracks.toLong(),
                videoCodec = videoCodecToken(videoMime),
                videoCodecRaw = videoMime,
                videoProfile = config?.profile,
                videoLevel = config?.levelTimesTen?.toLong(),
                width = video.intOrNull(MediaFormat.KEY_WIDTH)?.toLong(),
                height = video.intOrNull(MediaFormat.KEY_HEIGHT)?.toLong(),
                // Both readers parse the track header, so a missing key means the
                // track is not rotated; that is a reading, not a guess.
                rotationDegrees = (video.intOrNull(MediaFormat.KEY_ROTATION) ?: retrieved?.rotation ?: 0).toLong(),
                frameRate = nominalFrameRate,
                averageFrameRate = averageFrameRate,
                videoBitrate = videoStats?.bitrate ?: video.intOrNull(MediaFormat.KEY_BIT_RATE)?.toLong()?.takeIf { it > 0 },
                bitDepth = bitDepth?.toLong(),
                colorPrimaries = colorStandardToken(video.intOrNull(MediaFormat.KEY_COLOR_STANDARD)),
                colorTransfer = colorTransferToken(transfer),
                colorRange = colorRangeToken(video.intOrNull(MediaFormat.KEY_COLOR_RANGE)),
                hdrFormat = hdrFormat,
                hasAudio = audio != null,
                audioCodec = audioMime?.let(::audioCodecToken),
                audioCodecRaw = audioMime,
                audioProfile = if (audio != null && audioMime == MediaFormat.MIMETYPE_AUDIO_AAC) aacProfile(audio) else null,
                audioSampleRate = audio?.intOrNull(MediaFormat.KEY_SAMPLE_RATE)?.toLong(),
                audioChannels = audio?.intOrNull(MediaFormat.KEY_CHANNEL_COUNT)?.toLong(),
                audioBitrate = audioStats?.bitrate ?: audio?.intOrNull(MediaFormat.KEY_BIT_RATE)?.toLong()?.takeIf { it > 0 },
                // The box scan sees every location entry; the retriever covers
                // containers the scan does not understand. Unknown stays null.
                hasLocationMetadata =
                    when {
                        scan?.container != null && scan.moovOffset != null -> {
                            scan.hasLocationMetadata || retrieved?.hasLocation == true
                        }

                        retrieved != null -> {
                            retrieved.hasLocation
                        }

                        else -> {
                            null
                        }
                    },
                hasDeviceMetadata =
                    if (scan?.container != null && scan.moovOffset != null) {
                        scan.hasDeviceMetadata
                    } else if (scan?.container == "webm" || scan?.container == "matroska") {
                        false
                    } else {
                        null
                    },
            )
        return MediaAnalysis(info, frameCount, videoDurationUs)
    }

    private data class Retrieved(
        val durationMs: Long?,
        val rotation: Int?,
        val frameCount: Long?,
        val hasLocation: Boolean,
        val mimeType: String?,
    )

    private fun parseVideoConfig(
        format: MediaFormat,
        mime: String,
    ): VideoConfig? {
        val csd = format.getByteBuffer("csd-0")?.toByteArray()
        val parsed =
            when (mime) {
                MediaFormat.MIMETYPE_VIDEO_AVC -> csd?.let(CodecConfigParser::parseAvc)
                MediaFormat.MIMETYPE_VIDEO_HEVC -> csd?.let(CodecConfigParser::parseHevc)
                else -> null
            }
        if (parsed != null) return parsed

        // Fall back to the optional format keys.
        val profile = format.intOrNull(MediaFormat.KEY_PROFILE) ?: return null
        val level = format.intOrNull(MediaFormat.KEY_LEVEL)
        return when (mime) {
            MediaFormat.MIMETYPE_VIDEO_AVC -> {
                VideoConfig(avcProfileToken(profile), level?.let(::avcLevelTimesTen), null)
            }

            MediaFormat.MIMETYPE_VIDEO_HEVC -> {
                when (profile) {
                    CodecProfileLevel.HEVCProfileMain -> VideoConfig("main", null, 8)

                    CodecProfileLevel.HEVCProfileMain10,
                    CodecProfileLevel.HEVCProfileMain10HDR10,
                    CodecProfileLevel.HEVCProfileMain10HDR10Plus,
                    -> VideoConfig("main10", null, 10)

                    else -> null
                }
            }

            MediaFormat.MIMETYPE_VIDEO_VP9 -> {
                when (profile) {
                    CodecProfileLevel.VP9Profile0 -> VideoConfig("profile0", null, 8)
                    CodecProfileLevel.VP9Profile1 -> VideoConfig("profile1", null, 8)
                    CodecProfileLevel.VP9Profile2, CodecProfileLevel.VP9Profile2HDR -> VideoConfig("profile2", null, 10)
                    CodecProfileLevel.VP9Profile3, CodecProfileLevel.VP9Profile3HDR -> VideoConfig("profile3", null, 10)
                    else -> null
                }
            }

            else -> {
                null
            }
        }
    }

    private fun aacProfile(format: MediaFormat): String? {
        format
            .getByteBuffer("csd-0")
            ?.toByteArray()
            ?.let(CodecConfigParser::parseAacProfile)
            ?.let { return it }
        return format.intOrNull(MediaFormat.KEY_AAC_PROFILE)?.let(CodecConfigParser::aacProfileToken)
    }

    /**
     * Measures the nominal frame rate as the median distance between the
     * presentation times of the first frames.
     *
     * Only the sample index is walked; no media data is read. The median makes
     * the result robust against a few irregular frames, which is what
     * distinguishes a nominal rate from the average rate of a
     * variable-frame-rate recording.
     */
    private fun measureNominalFrameRate(
        extractor: MediaExtractor,
        videoIndex: Int,
    ): Double? {
        return try {
            extractor.selectTrack(videoIndex)
            val times = ArrayList<Long>(NOMINAL_RATE_SAMPLES)
            while (times.size < NOMINAL_RATE_SAMPLES) {
                val time = extractor.sampleTime
                if (time < 0) break
                times.add(time)
                if (!extractor.advance()) break
            }
            extractor.unselectTrack(videoIndex)
            if (times.size < 3) return null
            times.sort() // Decode order differs from presentation order with B-frames.
            val deltas = (1 until times.size).map { times[it] - times[it - 1] }.filter { it > 0 }.sorted()
            if (deltas.isEmpty()) return null
            1_000_000.0 / deltas[deltas.size / 2]
        } catch (_: RuntimeException) {
            null
        }
    }

    internal companion object {
        const val MIME_DOLBY_VISION = "video/dolby-vision"
        private const val NOMINAL_RATE_SAMPLES = 240

        fun videoCodecToken(mime: String): String =
            when (mime) {
                MediaFormat.MIMETYPE_VIDEO_AVC -> "h264"
                MediaFormat.MIMETYPE_VIDEO_HEVC -> "hevc"
                MediaFormat.MIMETYPE_VIDEO_VP8 -> "vp8"
                MediaFormat.MIMETYPE_VIDEO_VP9 -> "vp9"
                "video/av01" -> "av1"
                MediaFormat.MIMETYPE_VIDEO_MPEG4 -> "mpeg4"
                MediaFormat.MIMETYPE_VIDEO_H263 -> "h263"
                MIME_DOLBY_VISION -> "dolby_vision"
                else -> mime.substringAfter('/').lowercase(java.util.Locale.ROOT)
            }

        fun audioCodecToken(mime: String): String =
            when (mime) {
                MediaFormat.MIMETYPE_AUDIO_AAC -> "aac"
                MediaFormat.MIMETYPE_AUDIO_MPEG -> "mp3"
                MediaFormat.MIMETYPE_AUDIO_OPUS -> "opus"
                MediaFormat.MIMETYPE_AUDIO_VORBIS -> "vorbis"
                MediaFormat.MIMETYPE_AUDIO_RAW -> "pcm"
                MediaFormat.MIMETYPE_AUDIO_AMR_NB -> "amr_nb"
                MediaFormat.MIMETYPE_AUDIO_AMR_WB -> "amr_wb"
                MediaFormat.MIMETYPE_AUDIO_AC3 -> "ac3"
                MediaFormat.MIMETYPE_AUDIO_EAC3 -> "eac3"
                MediaFormat.MIMETYPE_AUDIO_FLAC -> "flac"
                "audio/alac" -> "alac"
                else -> mime.substringAfter('/').lowercase(java.util.Locale.ROOT)
            }

        fun containerFromMime(mime: String?): String? =
            when (mime) {
                null -> null
                "video/mp4", "audio/mp4" -> "mp4"
                "video/quicktime" -> "mov"
                "video/webm", "audio/webm" -> "webm"
                "video/x-matroska", "audio/x-matroska" -> "matroska"
                "video/3gpp", "video/3gpp2", "audio/3gpp" -> "3gp"
                else -> mime.substringAfter('/').lowercase(java.util.Locale.ROOT)
            }

        fun colorStandardToken(standard: Int?): String? =
            when (standard) {
                null -> null
                MediaFormat.COLOR_STANDARD_BT709 -> "bt709"
                MediaFormat.COLOR_STANDARD_BT601_PAL -> "bt601_625"
                MediaFormat.COLOR_STANDARD_BT601_NTSC -> "bt601_525"
                MediaFormat.COLOR_STANDARD_BT2020 -> "bt2020"
                else -> "standard_$standard"
            }

        fun colorTransferToken(transfer: Int?): String? =
            when (transfer) {
                null -> null
                MediaFormat.COLOR_TRANSFER_SDR_VIDEO -> "bt709"
                MediaFormat.COLOR_TRANSFER_LINEAR -> "linear"
                MediaFormat.COLOR_TRANSFER_ST2084 -> "pq"
                MediaFormat.COLOR_TRANSFER_HLG -> "hlg"
                else -> "transfer_$transfer"
            }

        fun colorRangeToken(range: Int?): String? =
            when (range) {
                null -> null
                MediaFormat.COLOR_RANGE_LIMITED -> "limited"
                MediaFormat.COLOR_RANGE_FULL -> "full"
                else -> "range_$range"
            }

        fun avcProfileToken(profile: Int): String =
            when (profile) {
                CodecProfileLevel.AVCProfileBaseline -> "baseline"
                CodecProfileLevel.AVCProfileConstrainedBaseline -> "constrained_baseline"
                CodecProfileLevel.AVCProfileMain -> "main"
                CodecProfileLevel.AVCProfileExtended -> "extended"
                CodecProfileLevel.AVCProfileHigh, CodecProfileLevel.AVCProfileConstrainedHigh -> "high"
                CodecProfileLevel.AVCProfileHigh10 -> "high10"
                CodecProfileLevel.AVCProfileHigh422 -> "high422"
                CodecProfileLevel.AVCProfileHigh444 -> "high444"
                else -> "profile_$profile"
            }

        /** Maps a `CodecProfileLevel.AVCLevel*` constant to level times ten. */
        fun avcLevelTimesTen(level: Int): Int? = AVC_LEVELS.firstOrNull { it.first == level }?.second

        /** Maps level times ten to the `CodecProfileLevel.AVCLevel*` constant. */
        fun avcLevelConstant(levelTimesTen: Int): Int? = AVC_LEVELS.firstOrNull { it.second == levelTimesTen }?.first

        /** Every modelled H.264 level as (platform constant, level times ten), ascending. */
        val AVC_LEVELS: List<Pair<Int, Int>> =
            listOf(
                CodecProfileLevel.AVCLevel1 to 10,
                CodecProfileLevel.AVCLevel11 to 11,
                CodecProfileLevel.AVCLevel12 to 12,
                CodecProfileLevel.AVCLevel13 to 13,
                CodecProfileLevel.AVCLevel2 to 20,
                CodecProfileLevel.AVCLevel21 to 21,
                CodecProfileLevel.AVCLevel22 to 22,
                CodecProfileLevel.AVCLevel3 to 30,
                CodecProfileLevel.AVCLevel31 to 31,
                CodecProfileLevel.AVCLevel32 to 32,
                CodecProfileLevel.AVCLevel4 to 40,
                CodecProfileLevel.AVCLevel41 to 41,
                CodecProfileLevel.AVCLevel42 to 42,
                CodecProfileLevel.AVCLevel5 to 50,
                CodecProfileLevel.AVCLevel51 to 51,
                CodecProfileLevel.AVCLevel52 to 52,
            )
    }
}

internal fun MediaFormat.intOrNull(key: String): Int? =
    try {
        if (containsKey(key)) getInteger(key) else null
    } catch (_: RuntimeException) {
        // The key holds a value of another type.
        null
    }

internal fun MediaFormat.longOrNull(key: String): Long? =
    try {
        if (containsKey(key)) getLong(key) else null
    } catch (_: RuntimeException) {
        null
    }

/** Reads a key that some extractors store as an integer and others as a float. */
internal fun MediaFormat.numberOrNull(key: String): Number? {
    if (!containsKey(key)) return null
    return try {
        getInteger(key)
    } catch (_: RuntimeException) {
        try {
            getFloat(key)
        } catch (_: RuntimeException) {
            null
        }
    }
}

internal fun ByteBuffer.toByteArray(): ByteArray {
    val copy = duplicate()
    copy.rewind()
    val bytes = ByteArray(copy.remaining())
    copy.get(bytes)
    return bytes
}
