package com.kidgenix.video_normalizer

import android.content.Context
import android.media.MediaCodecInfo
import android.media.metrics.LogSessionId
import android.os.Looper
import androidx.media3.common.Effect
import androidx.media3.common.Format
import androidx.media3.common.MediaItem
import androidx.media3.common.MimeTypes
import androidx.media3.common.audio.AudioProcessor
import androidx.media3.common.audio.ChannelMixingAudioProcessor
import androidx.media3.common.audio.ChannelMixingMatrix
import androidx.media3.common.audio.SonicAudioProcessor
import androidx.media3.effect.FrameDropEffect
import androidx.media3.effect.Presentation
import androidx.media3.transformer.AudioEncoderSettings
import androidx.media3.transformer.Codec
import androidx.media3.transformer.Composition
import androidx.media3.transformer.DefaultEncoderFactory
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.EditedMediaItemSequence
import androidx.media3.transformer.Effects
import androidx.media3.transformer.EncoderSelector
import androidx.media3.transformer.InAppMp4Muxer
import androidx.media3.transformer.Transformer
import androidx.media3.transformer.VideoEncoderSettings
import com.google.common.collect.ImmutableList

/** How HDR input is handled by a job. */
internal enum class HdrHandling(
    val media3Mode: Int,
) {
    /** The source is SDR; nothing to convert. */
    NONE(Composition.HDR_MODE_KEEP_HDR),

    /** Tone-map to SDR BT.709 with Media3's OpenGL pipeline. */
    TONE_MAP(Composition.HDR_MODE_TONE_MAP_HDR_TO_SDR_USING_OPEN_GL),

    /** Explicit opt-in: encode the HDR samples as if they were SDR. */
    INTERPRET_AS_SDR(Composition.HDR_MODE_EXPERIMENTAL_FORCE_INTERPRET_HDR_AS_SDR),
}

/**
 * Builds the Media3 [Transformer] and [Composition] for a fully resolved job.
 *
 * This class decides nothing. Every value comes from the job specification
 * (computed in Dart) or from [VerifiedVideoSettings] (confirmed against the
 * live encoder). Media3's own fallbacks are switched off so that it cannot
 * substitute a different output configuration.
 */
internal class TransformerEngine(
    private val context: Context,
) {
    /** Builds a transformer that re-encodes the video as described. */
    fun buildTranscoder(
        spec: PlatformJobSpec,
        sourceInfo: PlatformVideoInfo,
        video: VerifiedVideoSettings,
        looper: Looper,
        listener: Transformer.Listener,
    ): Transformer {
        val videoSettings =
            VideoEncoderSettings
                .Builder()
                .setBitrate(video.bitrate)
                .setBitrateMode(MediaCodecInfo.EncoderCapabilities.BITRATE_MODE_VBR)
                .setEncodingProfileLevel(video.profile, video.level)
                .setiFrameIntervalSeconds((spec.keyframeIntervalSeconds ?: DEFAULT_KEYFRAME_INTERVAL_SECONDS).toFloat())
        spec.maxBFrames?.let { videoSettings.setMaxBFrames(it.toInt()) }

        val encoderFactory =
            DefaultEncoderFactory
                .Builder(context)
                // The encoder that was verified is the encoder that is used.
                .setVideoEncoderSelector(
                    EncoderSelector { mimeType ->
                        if (mimeType == MimeTypes.VIDEO_H264) ImmutableList.of(video.encoder) else ImmutableList.of()
                    },
                ).setRequestedVideoEncoderSettings(videoSettings.build())
                .setEnableFallback(false)
                .setEnableFormatFallback(false)
                .setEnableCodecDbLite(false)
                .setEnableCodecDbLiteBitrate(false)
        if (spec.audioMode == PlatformAudioMode.ENCODE) {
            val audioSettings =
                AudioEncoderSettings
                    .Builder()
                    .setProfile(MediaCodecInfo.CodecProfileLevel.AACObjectLC)
            spec.audioBitrate?.let { audioSettings.setBitrate(it.toInt()) }
            encoderFactory.setRequestedAudioEncoderSettings(audioSettings.build())
        }

        return Transformer
            .Builder(context)
            .setLooper(looper)
            .setVideoMimeType(MimeTypes.VIDEO_H264)
            .setAudioMimeType(MimeTypes.AUDIO_AAC)
            .setEncoderFactory(OutputFrameRateEncoderFactory(encoderFactory.build(), outputFrameRate(spec, sourceInfo)))
            .setMuxerFactory(muxerFactory(spec))
            .setPortraitEncodingEnabled(video.portraitEncoding)
            .addListener(listener)
            .build()
    }

    /** Builds a transformer that only rewrites the container. */
    fun buildRemuxer(
        spec: PlatformJobSpec,
        looper: Looper,
        listener: Transformer.Listener,
    ): Transformer =
        Transformer
            .Builder(context)
            .setLooper(looper)
            .setMuxerFactory(muxerFactory(spec))
            .addListener(listener)
            .build()

    /** The composition for a transcode: scaling, frame-rate reduction, audio. */
    fun transcodeComposition(
        spec: PlatformJobSpec,
        source: InputSource,
        sourceInfo: PlatformVideoInfo,
        video: VerifiedVideoSettings,
        hdr: HdrHandling,
    ): Composition {
        val videoEffects = ArrayList<Effect>()

        // Frame-rate reduction comes first so that dropped frames are never scaled.
        val factor = spec.frameDecimationFactor?.toInt() ?: 1
        val sourceRate = spec.sourceFrameRate
        if (factor > 1 && sourceRate != null && sourceRate > 0) {
            // Keeps every n-th frame: an even cadence, original timestamps.
            videoEffects.add(
                FrameDropEffect.createSimpleFrameDropEffect(sourceRate.toFloat(), (sourceRate / factor).toFloat()),
            )
        }
        spec.frameRateCap?.let { cap ->
            // Drops by timestamp so that the rate never exceeds the cap.
            videoEffects.add(FrameDropEffect.createDefaultFrameDropEffect(cap.toFloat()))
        }

        // The resolved size has the source's aspect ratio to within the even
        // rounding, so stretching by that fraction of a pixel is correct;
        // "fit" would add a one-pixel black bar instead.
        videoEffects.add(
            Presentation.createForWidthAndHeight(video.width, video.height, Presentation.LAYOUT_STRETCH_TO_FIT),
        )

        val audioProcessors = ArrayList<AudioProcessor>()
        if (spec.audioMode == PlatformAudioMode.ENCODE) {
            val sourceChannels = sourceInfo.audioChannels?.toInt()
            val targetChannels = spec.audioChannels?.toInt()
            if (sourceChannels != null && targetChannels != null && sourceChannels != targetChannels) {
                audioProcessors.add(
                    ChannelMixingAudioProcessor().apply {
                        putChannelMixingMatrix(mixingMatrix(sourceChannels, targetChannels))
                    },
                )
            }
            val sourceRateHz = sourceInfo.audioSampleRate?.toInt()
            val targetRateHz = spec.audioSampleRate?.toInt()
            if (targetRateHz != null && sourceRateHz != targetRateHz) {
                audioProcessors.add(SonicAudioProcessor().apply { setOutputSampleRateHz(targetRateHz) })
            }
        }

        val item =
            EditedMediaItem
                .Builder(MediaItem.fromUri(source.uri))
                .setEffects(Effects(audioProcessors, videoEffects))
                .build()
        return Composition
            .Builder(sequenceOf(item, sourceInfo))
            .setHdrMode(hdr.media3Mode)
            // Compliant audio is copied bit for bit instead of being re-encoded.
            .setTransmuxAudio(spec.audioMode == PlatformAudioMode.PASSTHROUGH)
            .build()
    }

    /** The composition for a remux: every sample is copied unchanged. */
    fun remuxComposition(
        source: InputSource,
        sourceInfo: PlatformVideoInfo,
    ): Composition {
        val item = EditedMediaItem.Builder(MediaItem.fromUri(source.uri)).build()
        return Composition
            .Builder(sequenceOf(item, sourceInfo))
            .setTransmuxVideo(true)
            .setTransmuxAudio(true)
            .build()
    }

    /**
     * A sequence that carries exactly the kinds of track the source has.
     *
     * A sequence declared with audio makes Media3 synthesise silence for an
     * item that has none, which would add an audio track to a silent video.
     */
    private fun sequenceOf(
        item: EditedMediaItem,
        sourceInfo: PlatformVideoInfo,
    ): EditedMediaItemSequence =
        if (sourceInfo.hasAudio == true) {
            EditedMediaItemSequence.withAudioAndVideoFrom(listOf(item))
        } else {
            EditedMediaItemSequence.withVideoFrom(listOf(item))
        }

    /**
     * The frame rate of the frames the encoder will receive: the planned
     * output rate, the cap, or the source's own rate when nothing is dropped.
     */
    private fun outputFrameRate(
        spec: PlatformJobSpec,
        sourceInfo: PlatformVideoInfo,
    ): Float {
        val rate =
            spec.expectedFrameRate
                ?: spec.frameRateCap
                ?: spec.sourceFrameRate
                ?: sourceInfo.frameRate
                ?: sourceInfo.averageFrameRate
                ?: DEFAULT_FRAME_RATE
        return rate.toFloat()
    }

    /**
     * Media3's own MP4 muxer. Its metadata hook is where location and device
     * entries are dropped.
     *
     * Its "streamable output" mode is switched off on purpose. That mode
     * reserves a fixed 400 000 bytes for the `moov` box at the start of the
     * file: enough for about seven minutes of video, after which the box
     * silently ends up at the end, and wasted in every shorter file. The
     * muxer therefore writes `moov` last, and [FastStartRelocator] moves it to
     * the front for every output, whatever its length (DECISIONS.md, D-039).
     */
    private fun muxerFactory(spec: PlatformJobSpec): InAppMp4Muxer.Factory =
        InAppMp4Muxer
            .Factory(MetadataFilter(spec.stripLocationMetadata))
            .setAttemptStreamableOutputEnabled(false)

    companion object {
        private const val DEFAULT_KEYFRAME_INTERVAL_SECONDS = 2.0
        private const val DEFAULT_FRAME_RATE = 30.0

        // ITU-R BS.775 style down-mix weights: the centre and the surround
        // channels are mixed in 3 dB lower than the front channels.
        private const val FRONT = 1.0f
        private const val CENTRE = 0.7071f
        private const val SURROUND = 0.7071f

        /**
         * A mixing matrix from [inputChannels] to [outputChannels].
         *
         * Media3 provides matrices for mono and stereo; for surround layouts
         * a standard down-mix is built here, assuming the Android channel
         * order (front left, front right, centre, LFE, back/side pairs). The
         * LFE channel is left out, and each output is normalised so that the
         * sum of its weights is one, which rules out clipping.
         */
        fun mixingMatrix(
            inputChannels: Int,
            outputChannels: Int,
        ): ChannelMixingMatrix {
            if (inputChannels <= 2 && outputChannels <= 2) {
                return ChannelMixingMatrix.createForConstantGain(inputChannels, outputChannels)
            }
            require(outputChannels in 1..2) { "Only mono and stereo outputs are supported." }

            // weights[input] = (left, right)
            val weights = Array(inputChannels) { floatArrayOf(0f, 0f) }
            for (channel in 0 until inputChannels) {
                when {
                    channel == 0 -> {
                        weights[channel][0] = FRONT
                    }

                    channel == 1 -> {
                        weights[channel][1] = FRONT
                    }

                    channel == 2 -> {
                        weights[channel][0] = CENTRE
                        weights[channel][1] = CENTRE
                    }

                    channel == 3 && inputChannels >= 6 -> {
                        // The low-frequency channel is left out of the down-mix.
                    }

                    channel % 2 == 0 -> {
                        weights[channel][0] = SURROUND
                    }

                    else -> {
                        weights[channel][1] = SURROUND
                    }
                }
            }
            val leftSum = weights.sumOf { it[0].toDouble() }.toFloat().coerceAtLeast(1f)
            val rightSum = weights.sumOf { it[1].toDouble() }.toFloat().coerceAtLeast(1f)

            // Media3 indexes coefficients as [input * outputChannelCount + output].
            val coefficients = FloatArray(inputChannels * outputChannels)
            for (channel in 0 until inputChannels) {
                val left = weights[channel][0] / leftSum
                val right = weights[channel][1] / rightSum
                if (outputChannels == 2) {
                    coefficients[channel * 2] = left
                    coefficients[channel * 2 + 1] = right
                } else {
                    coefficients[channel] = (left + right) / 2f
                }
            }
            return ChannelMixingMatrix(inputChannels, outputChannels, coefficients)
        }
    }
}

/**
 * Tells the video encoder the frame rate it will really be fed.
 *
 * Media3 configures the encoder with the frame rate of the *source*. When
 * frames are dropped on the way (60 fps in, 30 fps out) the encoder is then
 * told 60 fps: it budgets bits for twice as many frames as arrive, and it
 * derives the H.264 level from a macroblock rate that is twice the real one,
 * so a 1280x720 stream gets stamped Level 3.2 instead of 3.1. Overriding the
 * frame rate of the requested format puts both right.
 */
private class OutputFrameRateEncoderFactory(
    private val delegate: Codec.EncoderFactory,
    private val frameRate: Float,
) : Codec.EncoderFactory {
    override fun createForAudioEncoding(
        format: Format,
        logSessionId: LogSessionId?,
    ): Codec = delegate.createForAudioEncoding(format, logSessionId)

    override fun createForVideoEncoding(
        format: Format,
        logSessionId: LogSessionId?,
    ): Codec = delegate.createForVideoEncoding(format.buildUpon().setFrameRate(frameRate).build(), logSessionId)

    override fun audioNeedsEncoding(): Boolean = delegate.audioNeedsEncoding()

    override fun videoNeedsEncoding(): Boolean = delegate.videoNeedsEncoding()

    override fun isVideoFormatSupported(format: Format): Boolean = delegate.isVideoFormatSupported(format)
}
