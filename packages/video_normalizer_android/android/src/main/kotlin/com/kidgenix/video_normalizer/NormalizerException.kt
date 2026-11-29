package com.kidgenix.video_normalizer

/**
 * The stable error codes shared by every platform implementation.
 *
 * They mirror `VideoNormalizationException` on the Dart side and
 * `docs/ERRORS.md`. Native code must only ever report one of these; a code
 * outside this list is treated as a bug by the Dart side.
 */
internal object ErrorCodes {
    const val INVALID_INPUT = "invalid_input"
    const val UNSUPPORTED_CONTAINER = "unsupported_container"
    const val UNSUPPORTED_VIDEO_CODEC = "unsupported_video_codec"
    const val UNSUPPORTED_AUDIO_CODEC = "unsupported_audio_codec"
    const val ENCODER_CONFIGURATION_UNSUPPORTED = "encoder_configuration_unsupported"
    const val HDR_CONVERSION_UNSUPPORTED = "hdr_conversion_unsupported"
    const val DECODER_INIT_FAILED = "decoder_init_failed"
    const val ENCODER_INIT_FAILED = "encoder_init_failed"
    const val TRANSCODING_FAILED = "transcoding_failed"
    const val AUDIO_PROCESSING_FAILED = "audio_processing_failed"
    const val MUXING_FAILED = "muxing_failed"
    const val INSUFFICIENT_STORAGE = "insufficient_storage"
    const val INSUFFICIENT_MEMORY = "insufficient_memory"
    const val PERMISSION_DENIED = "permission_denied"
    const val URI_ACCESS_FAILED = "uri_access_failed"
    const val OUTPUT_VALIDATION_FAILED = "output_validation_failed"
    const val CANCELLED = "cancelled"
    const val INTERNAL = "internal"
}

/**
 * A failure that already knows its stable error code.
 *
 * Everything that can go wrong is converted into one of these as close to the
 * cause as possible; [ErrorMapper] turns whatever is left into `internal`.
 */
internal class NormalizerException(
    val code: String,
    override val message: String,
    val details: Map<String, Any?> = emptyMap(),
    cause: Throwable? = null,
) : Exception(message, cause)
