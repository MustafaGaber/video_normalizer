package com.kidgenix.video_normalizer

import android.media.MediaCodecInfo
import android.media.MediaCodecInfo.CodecProfileLevel
import android.os.Build
import androidx.media3.common.MimeTypes
import androidx.media3.common.util.GlUtil
import androidx.media3.transformer.EncoderUtil

/** Whether HDR input can be tone-mapped to SDR, and why not if it cannot. */
internal data class ToneMappingSupport(
    val supported: Boolean,
    val detail: String?,
)

/**
 * Reports what this device can encode, independent of any particular input.
 *
 * Everything is read from `MediaCodecList` through Media3's `EncoderUtil`,
 * i.e. from the same list of encoders the transcoding engine chooses from.
 */
internal object CapabilityProbe {
    /** The Media3 version this plugin is built against. */
    const val BACKEND = "media3-transformer 1.11.1"

    @Volatile
    private var toneMapping: ToneMappingSupport? = null

    /** The H.264 encoders, hardware first. */
    fun h264Encoders(): List<MediaCodecInfo> =
        EncoderUtil
            .getSupportedEncoders(MimeTypes.VIDEO_H264)
            .sortedByDescending { EncoderUtil.isHardwareAccelerated(it, MimeTypes.VIDEO_H264) }

    /** The AAC encoders. */
    fun aacEncoders(): List<MediaCodecInfo> = EncoderUtil.getSupportedEncoders(MimeTypes.AUDIO_AAC)

    /**
     * Whether Media3's OpenGL tone mapping can run here.
     *
     * It needs API 29 and the `GL_EXT_YUV_target` extension, which lets the
     * shader sample the decoder's BT.2020 YUV output directly. The answer
     * does not change while the process lives, so it is computed once.
     */
    fun toneMappingSupport(): ToneMappingSupport {
        toneMapping?.let { return it }
        val result =
            when {
                Build.VERSION.SDK_INT < Build.VERSION_CODES.Q -> {
                    ToneMappingSupport(
                        false,
                        "HDR to SDR tone mapping needs Android 10 (API 29); this device runs API ${Build.VERSION.SDK_INT}.",
                    )
                }

                else -> {
                    try {
                        if (GlUtil.isYuvTargetExtensionSupported()) {
                            ToneMappingSupport(true, null)
                        } else {
                            ToneMappingSupport(
                                false,
                                "The GPU driver does not offer GL_EXT_YUV_target, which OpenGL tone mapping requires.",
                            )
                        }
                    } catch (e: RuntimeException) {
                        ToneMappingSupport(false, "The OpenGL capabilities could not be queried: ${e.message}")
                    }
                }
            }
        toneMapping = result
        return result
    }

    /** Builds the capability report sent to Dart. */
    fun capabilities(): PlatformCapabilities {
        val encoders = mutableListOf<PlatformEncoderInfo>()
        var maxWidth = 0
        var maxHeight = 0
        var hardware = false

        val video = h264Encoders()
        for (info in video) {
            val isHardware = EncoderUtil.isHardwareAccelerated(info, MimeTypes.VIDEO_H264)
            hardware = hardware || isHardware
            val capabilities =
                try {
                    info.getCapabilitiesForType(MimeTypes.VIDEO_H264)
                } catch (_: IllegalArgumentException) {
                    continue
                }
            val videoCapabilities = capabilities.videoCapabilities
            val width = videoCapabilities?.supportedWidths?.upper
            val height = videoCapabilities?.supportedHeights?.upper
            if (width != null) maxWidth = maxOf(maxWidth, width)
            if (height != null) maxHeight = maxOf(maxHeight, height)

            val levels = maxLevelByProfile(capabilities)
            encoders.add(
                PlatformEncoderInfo(
                    name = info.name,
                    codec = "h264",
                    isHardwareAccelerated = isHardware,
                    maxWidth = width?.toLong(),
                    maxHeight = height?.toLong(),
                    maxBitrate = videoCapabilities?.bitrateRange?.upper?.toLong(),
                    profiles = levels.keys.toList(),
                    maxLevels = levels.values.map { it.toLong() },
                    maxInstances = capabilities.maxSupportedInstances.toLong(),
                ),
            )
        }

        val audio = aacEncoders()
        for (info in audio) {
            val capabilities =
                try {
                    info.getCapabilitiesForType(MimeTypes.AUDIO_AAC)
                } catch (_: IllegalArgumentException) {
                    continue
                }
            encoders.add(
                PlatformEncoderInfo(
                    name = info.name,
                    codec = "aac",
                    isHardwareAccelerated = EncoderUtil.isHardwareAccelerated(info, MimeTypes.AUDIO_AAC),
                    maxBitrate =
                        capabilities.audioCapabilities
                            ?.bitrateRange
                            ?.upper
                            ?.toLong(),
                    maxInstances = capabilities.maxSupportedInstances.toLong(),
                ),
            )
        }

        val tone = toneMappingSupport()
        return PlatformCapabilities(
            platform = "android",
            osVersion = Build.VERSION.SDK_INT.toString(),
            encoders = encoders,
            canEncodeH264 = video.isNotEmpty(),
            canEncodeAac = audio.isNotEmpty(),
            maxEncodeWidth = maxWidth.takeIf { it > 0 }?.toLong(),
            maxEncodeHeight = maxHeight.takeIf { it > 0 }?.toLong(),
            hasHardwareH264Encoder = hardware,
            supportsHdrToSdrToneMapping = tone.supported,
            hdrToneMappingDetail = tone.detail,
            backend = BACKEND,
        )
    }

    /**
     * The highest H.264 level, times ten, that [capabilities] declares for
     * each of the profiles this package can ask for.
     */
    fun maxLevelByProfile(capabilities: MediaCodecInfo.CodecCapabilities): Map<String, Int> {
        val result = LinkedHashMap<String, Int>()
        for (profileLevel in capabilities.profileLevels) {
            val token =
                when (profileLevel.profile) {
                    CodecProfileLevel.AVCProfileBaseline, CodecProfileLevel.AVCProfileConstrainedBaseline -> "baseline"
                    CodecProfileLevel.AVCProfileMain -> "main"
                    CodecProfileLevel.AVCProfileHigh, CodecProfileLevel.AVCProfileConstrainedHigh -> "high"
                    else -> continue
                }
            // Levels above the modelled range (6 and up) count as the highest modelled one.
            val level =
                MediaAnalyzer.avcLevelTimesTen(profileLevel.level)
                    ?: if (profileLevel.level > CodecProfileLevel.AVCLevel52) 52 else continue
            result[token] = maxOf(result[token] ?: 0, level)
        }
        return result
    }
}
