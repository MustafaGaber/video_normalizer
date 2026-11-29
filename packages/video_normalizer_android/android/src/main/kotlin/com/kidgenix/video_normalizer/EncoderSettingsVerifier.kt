package com.kidgenix.video_normalizer

import android.media.MediaCodecInfo
import android.media.MediaCodecInfo.CodecProfileLevel
import android.media.MediaFormat
import androidx.media3.common.MimeTypes
import androidx.media3.transformer.EncoderUtil
import java.util.Locale

/** Video settings that a concrete encoder on this device has confirmed. */
internal data class VerifiedVideoSettings(
    val encoder: MediaCodecInfo,
    /** Upright output dimensions. */
    val width: Int,
    val height: Int,
    /**
     * Whether a portrait picture is encoded upright. When false, the encoder
     * rejected the portrait size and the picture is encoded in landscape with
     * rotation metadata instead.
     */
    val portraitEncoding: Boolean,
    /** `CodecProfileLevel.AVCProfile*`. */
    val profile: Int,
    val profileToken: String,
    /** `CodecProfileLevel.AVCLevel*`. */
    val level: Int,
    val levelTimesTen: Int,
    val bitrate: Int,
    val warnings: List<PlatformWarning>,
)

/**
 * Confirms the resolved settings against the live encoders before any
 * decoding starts.
 *
 * Nothing is substituted silently. The only adjustments made are the two the
 * design allows, and both are reported as warnings:
 *
 *  * the highest supported H.264 level below the requested one, and
 *  * landscape encoding with rotation metadata when the encoder rejects an
 *    upright portrait size.
 *
 * Everything else that does not fit raises `encoder_configuration_unsupported`.
 */
internal object EncoderSettingsVerifier {
    fun verifyVideo(spec: PlatformJobSpec): VerifiedVideoSettings {
        val width = spec.width?.toInt()
        val height = spec.height?.toInt()
        val bitrate = spec.videoBitrate?.toInt()
        val profileToken = spec.h264Profile
        val levelTimesTen = spec.h264Level?.toInt()
        if (width == null || height == null || bitrate == null || profileToken == null || levelTimesTen == null) {
            throw unsupported("The job specification is incomplete: dimensions, bitrate, profile and level are required.")
        }
        val requestedLevel =
            MediaAnalyzer.avcLevelConstant(levelTimesTen)
                ?: throw unsupported("H.264 level ${formatLevel(levelTimesTen)} is not a level this plugin can request.")
        val frameRate = (spec.expectedFrameRate ?: spec.frameRateCap ?: spec.sourceFrameRate ?: 30.0)

        val encoders = CapabilityProbe.h264Encoders()
        if (encoders.isEmpty()) {
            throw unsupported("This device has no H.264 encoder.")
        }

        val rejections = ArrayList<String>()
        var fallback: VerifiedVideoSettings? = null
        for (encoder in encoders) {
            val capabilities =
                try {
                    encoder.getCapabilitiesForType(MimeTypes.VIDEO_H264)
                } catch (e: IllegalArgumentException) {
                    rejections.add("${encoder.name}: ${e.message}")
                    continue
                }
            val video = capabilities.videoCapabilities
            if (video == null) {
                rejections.add("${encoder.name}: no video capabilities")
                continue
            }

            val portraitEncoding =
                when {
                    video.isSizeSupported(width, height) -> {
                        true
                    }

                    height > width && video.isSizeSupported(height, width) -> {
                        false
                    }

                    else -> {
                        rejections.add("${encoder.name}: size ${width}x$height is not supported")
                        continue
                    }
                }
            if (!video.bitrateRange.contains(bitrate)) {
                rejections.add("${encoder.name}: bitrate $bitrate is outside ${video.bitrateRange}")
                continue
            }
            val (encodeWidth, encodeHeight) = if (portraitEncoding) width to height else height to width
            if (!video.areSizeAndRateSupported(encodeWidth, encodeHeight, frameRate)) {
                rejections.add(
                    "${encoder.name}: ${encodeWidth}x$encodeHeight at " +
                        "${String.format(Locale.ROOT, "%.2f", frameRate)} fps is not supported",
                )
                continue
            }

            val profile = selectProfile(capabilities, profileToken)
            if (profile == null) {
                rejections.add("${encoder.name}: profile $profileToken is not supported")
                continue
            }
            val maxLevel =
                capabilities.profileLevels
                    .filter { it.profile == profile }
                    .maxOfOrNull { it.level }
            if (maxLevel == null) {
                rejections.add("${encoder.name}: no level declared for profile $profileToken")
                continue
            }

            val warnings = ArrayList<PlatformWarning>()
            if (!portraitEncoding) {
                warnings.add(
                    PlatformWarning(
                        "rotation_metadata_used",
                        "${encoder.name} does not support the upright size ${width}x$height. The video was " +
                            "encoded as ${height}x$width with rotation metadata; it still plays upright.",
                    ),
                )
            }

            if (maxLevel >= requestedLevel) {
                val exact =
                    VerifiedVideoSettings(
                        encoder,
                        width,
                        height,
                        portraitEncoding,
                        profile,
                        profileToken,
                        requestedLevel,
                        levelTimesTen,
                        bitrate,
                        warnings,
                    )
                if (portraitEncoding) return exact // Nothing had to be adjusted.
                if (fallback == null) fallback = exact
                continue
            }

            // The encoder tops out below the requested level: use its highest one.
            val loweredTimesTen = MediaAnalyzer.avcLevelTimesTen(maxLevel)
            if (loweredTimesTen == null) {
                rejections.add("${encoder.name}: highest level for $profileToken is not a known level")
                continue
            }
            warnings.add(
                PlatformWarning(
                    "encoder_level_lowered",
                    "${encoder.name} supports H.264 $profileToken only up to level ${formatLevel(loweredTimesTen)}; " +
                        "that level was used instead of ${formatLevel(levelTimesTen)}.",
                ),
            )
            if (fallback == null) {
                fallback =
                    VerifiedVideoSettings(
                        encoder,
                        width,
                        height,
                        portraitEncoding,
                        profile,
                        profileToken,
                        maxLevel,
                        loweredTimesTen,
                        bitrate,
                        warnings,
                    )
            }
        }

        return fallback ?: throw unsupported(
            "No H.264 encoder on this device supports ${width}x$height, $bitrate bit/s, " +
                "$profileToken profile. ${rejections.joinToString("; ")}",
            mapOf(
                "width" to width,
                "height" to height,
                "bitrate" to bitrate,
                "profile" to profileToken,
                "level" to levelTimesTen,
                "encoders" to rejections,
            ),
        )
    }

    /**
     * Confirms that an AAC encoder accepts the requested audio format and
     * returns its name.
     */
    fun verifyAudio(spec: PlatformJobSpec): String {
        val sampleRate = spec.audioSampleRate?.toInt()
        val channels = spec.audioChannels?.toInt()
        val bitrate = spec.audioBitrate?.toInt()
        if (sampleRate == null || channels == null || bitrate == null) {
            throw unsupported("The job specification is incomplete: audio sample rate, channels and bitrate are required.")
        }
        val encoders = CapabilityProbe.aacEncoders()
        if (encoders.isEmpty()) {
            throw unsupported("This device has no AAC encoder.")
        }
        val rejections = ArrayList<String>()
        for (encoder in encoders) {
            val audio =
                try {
                    encoder.getCapabilitiesForType(MimeTypes.AUDIO_AAC).audioCapabilities
                } catch (e: IllegalArgumentException) {
                    rejections.add("${encoder.name}: ${e.message}")
                    continue
                }
            if (audio == null) {
                rejections.add("${encoder.name}: no audio capabilities")
                continue
            }
            when {
                !audio.isSampleRateSupported(sampleRate) -> {
                    rejections.add("${encoder.name}: sample rate $sampleRate is not supported")
                }

                channels > audio.maxInputChannelCount -> {
                    rejections.add("${encoder.name}: $channels channels exceed ${audio.maxInputChannelCount}")
                }

                !audio.bitrateRange.contains(bitrate) -> {
                    rejections.add("${encoder.name}: bitrate $bitrate is outside ${audio.bitrateRange}")
                }

                else -> {
                    return encoder.name
                }
            }
        }
        throw unsupported(
            "No AAC encoder on this device supports $sampleRate Hz, $channels channel(s), $bitrate bit/s. " +
                rejections.joinToString("; "),
            mapOf("sampleRate" to sampleRate, "channels" to channels, "bitrate" to bitrate, "encoders" to rejections),
        )
    }

    /**
     * Picks the platform profile constant for [token]. Constrained Baseline
     * is a subset of Baseline and Constrained High of High, so an encoder
     * that only declares the constrained variant still satisfies the request.
     */
    private fun selectProfile(
        capabilities: MediaCodecInfo.CodecCapabilities,
        token: String,
    ): Int? {
        val declared = capabilities.profileLevels.map { it.profile }.toSet()
        val candidates =
            when (token) {
                "baseline" -> {
                    listOf(
                        CodecProfileLevel.AVCProfileBaseline,
                        CodecProfileLevel.AVCProfileConstrainedBaseline,
                    )
                }

                "main" -> {
                    listOf(CodecProfileLevel.AVCProfileMain)
                }

                "high" -> {
                    listOf(CodecProfileLevel.AVCProfileHigh, CodecProfileLevel.AVCProfileConstrainedHigh)
                }

                else -> {
                    emptyList()
                }
            }
        return candidates.firstOrNull { it in declared }
    }

    /** Builds the format an encoder would be configured with, for diagnostics. */
    fun describe(
        settings: VerifiedVideoSettings,
        frameRate: Double,
        keyframeIntervalSeconds: Double,
    ): MediaFormat {
        val (w, h) =
            if (settings.portraitEncoding) {
                settings.width to settings.height
            } else {
                settings.height to settings.width
            }
        return MediaFormat.createVideoFormat(MimeTypes.VIDEO_H264, w, h).apply {
            setInteger(MediaFormat.KEY_BIT_RATE, settings.bitrate)
            setFloat(MediaFormat.KEY_FRAME_RATE, frameRate.toFloat())
            setFloat(MediaFormat.KEY_I_FRAME_INTERVAL, keyframeIntervalSeconds.toFloat())
            setInteger(MediaFormat.KEY_PROFILE, settings.profile)
            setInteger(MediaFormat.KEY_LEVEL, settings.level)
            setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
        }
    }

    private fun formatLevel(levelTimesTen: Int): String =
        if (levelTimesTen % 10 == 0) "${levelTimesTen / 10}" else "${levelTimesTen / 10}.${levelTimesTen % 10}"

    private fun unsupported(
        message: String,
        details: Map<String, Any?> = emptyMap(),
    ) = NormalizerException(ErrorCodes.ENCODER_CONFIGURATION_UNSUPPORTED, message, details)

    /** Whether [info] is hardware accelerated. */
    fun isHardware(info: MediaCodecInfo): Boolean = EncoderUtil.isHardwareAccelerated(info, MimeTypes.VIDEO_H264)
}
