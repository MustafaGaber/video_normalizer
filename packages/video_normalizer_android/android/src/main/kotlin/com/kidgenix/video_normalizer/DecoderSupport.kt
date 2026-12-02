package com.kidgenix.video_normalizer

import android.media.MediaCodecInfo.CodecProfileLevel
import android.media.MediaCodecList
import android.media.MediaFormat
import java.util.Locale

/**
 * Explains a video decoder's failure when the decoder never claimed to
 * handle the source.
 *
 * A decoder is tried even if its declared capabilities do not cover the
 * source, because many decode more than they declare. When it then fails
 * part-way, the error it reports says nothing ("UNKNOWN_ERROR"). Comparing
 * the source with what the decoder declares turns that into a statement the
 * app can act on: this device cannot decode this video, and trying again
 * will not help.
 */
internal object DecoderSupport {
    /** What a decoder declares, reduced to what is compared with the source. */
    data class Declared(
        val sizeSupported: Boolean,
        val sizeAndRateSupported: Boolean,
        /** Whether it is an HEVC decoder at all. */
        val isHevc: Boolean,
        /** Whether it declares one of the 10-bit HEVC profiles. */
        val tenBitHevc: Boolean,
    )

    /**
     * Why the decoder called [decoderName] cannot be expected to decode the
     * source described by [source], or null if its declared capabilities
     * cover the source or cannot be read.
     */
    fun unsupportedReason(
        decoderName: String,
        source: PlatformVideoInfo,
    ): String? {
        val width = source.width?.toInt() ?: return null
        val height = source.height?.toInt() ?: return null
        val frameRate = source.frameRate ?: source.averageFrameRate
        val declared =
            try {
                declared(decoderName, width, height, frameRate)
            } catch (_: RuntimeException) {
                null
            } ?: return null
        return unsupportedReason(decoderName, width, height, frameRate, isTenBitHevc(source), declared)
    }

    /** The decision itself, free of platform calls. */
    fun unsupportedReason(
        decoderName: String,
        width: Int,
        height: Int,
        frameRate: Double?,
        sourceIsTenBitHevc: Boolean,
        declared: Declared,
    ): String? =
        when {
            sourceIsTenBitHevc && declared.isHevc && !declared.tenBitHevc -> {
                "$decoderName does not declare support for 10-bit HEVC (Main 10)"
            }

            !declared.sizeSupported -> {
                "$decoderName does not declare support for ${width}x$height"
            }

            frameRate != null && !declared.sizeAndRateSupported -> {
                "$decoderName does not declare support for ${width}x$height at " +
                    "${String.format(Locale.ROOT, "%.2f", frameRate)} frames per second"
            }

            else -> {
                null
            }
        }

    /**
     * Whether the source's picture is a 10-bit HEVC stream. A Dolby Vision
     * stream that an HEVC decoder is given is one: every Dolby Vision profile
     * with an HEVC base layer is 10-bit.
     */
    private fun isTenBitHevc(source: PlatformVideoInfo): Boolean =
        when (source.videoCodecRaw) {
            MediaFormat.MIMETYPE_VIDEO_HEVC -> source.bitDepth == 10L
            MediaAnalyzer.MIME_DOLBY_VISION -> source.bitDepth != 8L
            else -> false
        }

    private fun declared(
        decoderName: String,
        width: Int,
        height: Int,
        frameRate: Double?,
    ): Declared? {
        val codec =
            MediaCodecList(MediaCodecList.REGULAR_CODECS)
                .codecInfos
                .firstOrNull { !it.isEncoder && it.name == decoderName } ?: return null
        val type = codec.supportedTypes.firstOrNull { it.startsWith("video/") } ?: return null
        val capabilities = codec.getCapabilitiesForType(type)
        val video = capabilities.videoCapabilities ?: return null
        val sizeSupported = video.isSizeSupported(width, height)
        val isHevc = type.equals(MediaFormat.MIMETYPE_VIDEO_HEVC, ignoreCase = true)
        return Declared(
            sizeSupported = sizeSupported,
            sizeAndRateSupported = frameRate == null || (sizeSupported && video.areSizeAndRateSupported(width, height, frameRate)),
            isHevc = isHevc,
            tenBitHevc = isHevc && capabilities.profileLevels.any { it.profile in TEN_BIT_HEVC_PROFILES },
        )
    }

    private val TEN_BIT_HEVC_PROFILES =
        setOf(
            CodecProfileLevel.HEVCProfileMain10,
            CodecProfileLevel.HEVCProfileMain10HDR10,
            CodecProfileLevel.HEVCProfileMain10HDR10Plus,
        )
}
