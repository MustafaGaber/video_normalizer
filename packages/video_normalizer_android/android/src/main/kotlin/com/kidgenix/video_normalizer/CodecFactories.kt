package com.kidgenix.video_normalizer

import android.content.Context
import android.media.MediaCodecInfo
import android.media.MediaFormat
import android.media.metrics.LogSessionId
import android.os.Build
import android.view.Surface
import androidx.media3.common.Format
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.MediaFormatUtil
import androidx.media3.exoplayer.mediacodec.MediaCodecSelector
import androidx.media3.exoplayer.mediacodec.MediaCodecUtil
import androidx.media3.transformer.Codec
import androidx.media3.transformer.DefaultCodec
import androidx.media3.transformer.DefaultDecoderFactory
import kotlin.math.floor
import kotlin.math.roundToInt

/**
 * Creates the video encoder with exactly the verified settings.
 *
 * Media3's `DefaultEncoderFactory` cannot be used for this. After it has put
 * the requested profile and level into the encoder's format, it replaces the
 * profile with High on every device whose encoder offers High (API 26 and
 * up; `adjustMediaFormatForH264EncoderSettings` in Media3 1.11.1). A request
 * for Main then produces a High stream, which output validation rejects, and
 * rightly so: the profile is part of what was asked for.
 *
 * This factory therefore builds the encoder's format itself. Everything that
 * does not concern the profile is set the way Media3 sets it, so that speed
 * and rate control stay what they were. Audio encoding is left to [delegate].
 *
 * It also tells the encoder the frame rate it will really be fed. Media3
 * passes the frame rate of the *source*. When frames are dropped on the way
 * (60 fps in, 30 fps out) the encoder would be told 60 fps: it would budget
 * bits for twice as many frames as arrive, and derive the H.264 level from a
 * macroblock rate that is twice the real one.
 */
internal class VerifiedVideoEncoderFactory(
    private val context: Context,
    private val delegate: Codec.EncoderFactory,
    private val video: VerifiedVideoSettings,
    private val frameRate: Float,
    private val keyframeIntervalSeconds: Float,
    private val maxBFrames: Int?,
) : Codec.EncoderFactory {
    override fun createForAudioEncoding(
        format: Format,
        logSessionId: LogSessionId?,
    ): Codec = delegate.createForAudioEncoding(format, logSessionId)

    override fun createForVideoEncoding(
        format: Format,
        logSessionId: LogSessionId?,
    ): Codec {
        // Media3 has already swapped the dimensions if the picture is encoded
        // sideways, so the size is taken from the requested format.
        val encoderFormat =
            format
                .buildUpon()
                .setSampleMimeType(MimeTypes.VIDEO_H264)
                .setFrameRate(frameRate)
                .setAverageBitrate(video.bitrate)
                .build()
        val mediaFormat = MediaFormatUtil.createMediaFormatFromFormat(encoderFormat)
        applyEncoderSettings(
            mediaFormat,
            EncoderFormatValues(
                bitrate = video.bitrate,
                frameRate = frameRate,
                profile = video.profile,
                level = video.level,
                keyframeIntervalSeconds = keyframeIntervalSeconds,
                maxBFrames = maxBFrames,
                sdkInt = Build.VERSION.SDK_INT,
                socModel = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) Build.SOC_MODEL else null,
            ),
        )
        // The constructor configures and starts the codec, and reports a
        // failure as an ExportException that names the encoder.
        return DefaultCodec(context, encoderFormat, mediaFormat, video.encoder.name, false, null)
    }

    override fun audioNeedsEncoding(): Boolean = delegate.audioNeedsEncoding()

    override fun videoNeedsEncoding(): Boolean = delegate.videoNeedsEncoding()

    override fun isVideoFormatSupported(format: Format): Boolean = delegate.isVideoFormatSupported(format)

    companion object {
        private const val KEY_IMPORTANCE = "importance"
        private const val PRIORITY_BEST_EFFORT = 1

        // Chipsets on which an unlimited operating rate overflows inside the
        // encoder (Android 12 to 14); the list is Media3's.
        private val LOWER_OPERATING_RATE_SOCS = setOf("SM8550", "SM7450", "SM6450", "SC9863A", "T612", "T606", "T603")
        private const val LOWER_OPERATING_RATE = 1000

        /** Writes [values] into [target]. Kept free of device state so that it can be unit tested. */
        fun applyEncoderSettings(
            target: MediaFormat,
            values: EncoderFormatValues,
        ) {
            for ((key, value) in encoderSettings(values)) {
                when (value) {
                    is Int -> target.setInteger(key, value)
                    is Float -> target.setFloat(key, value)
                    else -> error("Unexpected type for $key")
                }
            }
        }

        /**
         * The keys an H.264 encoder is configured with, besides the ones that
         * describe the picture (size, colour).
         */
        fun encoderSettings(values: EncoderFormatValues): Map<String, Any> {
            val settings = LinkedHashMap<String, Any>()
            settings[MediaFormat.KEY_BIT_RATE] = values.bitrate
            settings[MediaFormat.KEY_BITRATE_MODE] = MediaCodecInfo.EncoderCapabilities.BITRATE_MODE_VBR
            settings[MediaFormat.KEY_FRAME_RATE] = values.frameRate.roundToInt()
            // Profile and level are set together; an encoder given only one of
            // them picks the other itself.
            settings[MediaFormat.KEY_PROFILE] = values.profile
            settings[MediaFormat.KEY_LEVEL] = values.level
            settings[MediaFormat.KEY_COLOR_FORMAT] = MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface

            val interval = values.keyframeIntervalSeconds
            if (values.sdkInt >= Build.VERSION_CODES.N_MR1) {
                settings[MediaFormat.KEY_I_FRAME_INTERVAL] = interval
            } else {
                // Whole seconds only before API 25; a fraction must not become
                // zero, which would mean "every frame is a key frame".
                settings[MediaFormat.KEY_I_FRAME_INTERVAL] =
                    if (interval > 0f && interval <= 1f) 1 else floor(interval.toDouble()).toInt()
            }

            // Not a real-time session: let the encoder run as fast as it can.
            if (values.sdkInt >= Build.VERSION_CODES.N_MR1) {
                settings[MediaFormat.KEY_PRIORITY] = PRIORITY_BEST_EFFORT
                settings[MediaFormat.KEY_OPERATING_RATE] =
                    when {
                        // Android 8.0 rejects an unlimited rate on some devices.
                        values.sdkInt == Build.VERSION_CODES.O -> 30
                        values.sdkInt in Build.VERSION_CODES.S..Build.VERSION_CODES.UPSIDE_DOWN_CAKE &&
                            values.socModel in LOWER_OPERATING_RATE_SOCS -> LOWER_OPERATING_RATE
                        else -> Int.MAX_VALUE
                    }
            }
            if (values.sdkInt >= Build.VERSION_CODES.VANILLA_ICE_CREAM) {
                settings[KEY_IMPORTANCE] = 0
            }
            if (values.sdkInt >= Build.VERSION_CODES.Q && values.maxBFrames != null) {
                settings[MediaFormat.KEY_MAX_B_FRAMES] = values.maxBFrames
            }
            return settings
        }
    }
}

/** What [VerifiedVideoEncoderFactory] configures the encoder with. */
internal data class EncoderFormatValues(
    val bitrate: Int,
    val frameRate: Float,
    /** `CodecProfileLevel.AVCProfile*`. */
    val profile: Int,
    /** `CodecProfileLevel.AVCLevel*`. */
    val level: Int,
    val keyframeIntervalSeconds: Float,
    val maxBFrames: Int?,
    val sdkInt: Int,
    val socModel: String?,
)

/**
 * Creates the decoders, and hands a Dolby Vision stream to a plain HEVC or
 * H.264 decoder as what that decoder understands.
 *
 * Dolby Vision profiles 8 and 9 carry an ordinary HEVC or H.264 stream with
 * extra metadata, so a device without a Dolby Vision decoder can still decode
 * the picture. Media3 uses that, but it describes the stream to the fallback
 * decoder with the Dolby Vision profile and level numbers (for `dvhe.08.02`:
 * profile 256, level 2). To an HEVC decoder those numbers mean something
 * else or nothing at all, and decoders that act on them fail on the first
 * frames. Here the format is rewritten to the base layer's own MIME type
 * without a profile, which is how a plain HEVC file without a codec string
 * is presented: the decoder reads the profile from the stream itself.
 *
 * When the device has a Dolby Vision decoder for the stream, nothing changes.
 */
internal class SourceDecoderFactory(
    private val context: Context,
) : Codec.DecoderFactory {
    private val delegate = DefaultDecoderFactory.Builder(context).build()

    override fun createForAudioDecoding(
        format: Format,
        logSessionId: LogSessionId?,
    ): Codec = delegate.createForAudioDecoding(format, logSessionId)

    override fun createForVideoDecoding(
        format: Format,
        outputSurface: Surface,
        requestSdrToneMapping: Boolean,
        logSessionId: LogSessionId?,
    ): Codec = delegate.createForVideoDecoding(baseLayerFormat(format), outputSurface, requestSdrToneMapping, logSessionId)

    /** [format], or its base layer if only a base-layer decoder is available. */
    private fun baseLayerFormat(format: Format): Format {
        if (format.sampleMimeType != MimeTypes.VIDEO_DOLBY_VISION) return format
        return try {
            // The same question Media3 asks, in the same order: decoders for
            // the stream as it is first, then decoders for its base layer.
            val candidates =
                MediaCodecUtil.getDecoderInfosSortedByFullFormatSupport(
                    context,
                    MediaCodecUtil.getDecoderInfosSoftMatch(MediaCodecSelector.DEFAULT, format, false, false),
                    format,
                )
            val chosen = candidates.firstOrNull() ?: return format
            baseLayerFormat(format, chosen.codecMimeType)
        } catch (_: MediaCodecUtil.DecoderQueryException) {
            // The delegate asks again and reports the failure properly.
            format
        }
    }

    companion object {
        /**
         * How [format] is presented to a decoder for [decoderMimeType]:
         * unchanged if the decoder handles Dolby Vision, otherwise as the
         * base layer without the Dolby Vision codec string.
         */
        fun baseLayerFormat(
            format: Format,
            decoderMimeType: String,
        ): Format =
            if (format.sampleMimeType != MimeTypes.VIDEO_DOLBY_VISION || decoderMimeType == MimeTypes.VIDEO_DOLBY_VISION) {
                format
            } else {
                format
                    .buildUpon()
                    .setSampleMimeType(decoderMimeType)
                    .setCodecs(null)
                    .build()
            }
    }
}
