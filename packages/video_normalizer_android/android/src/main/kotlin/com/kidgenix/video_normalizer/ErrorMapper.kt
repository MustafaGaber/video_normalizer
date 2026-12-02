package com.kidgenix.video_normalizer

import android.system.ErrnoException
import android.system.OsConstants
import android.util.Log
import androidx.media3.transformer.ExportException
import java.io.FileNotFoundException
import java.io.IOException

/**
 * Turns every failure into one of the stable error codes.
 *
 * No exception may cross into Dart unmapped: the host API wraps each call and
 * routes whatever it catches through [toFlutterError]. An error that matches
 * nothing specific becomes `internal` and is logged with its stack trace.
 */
internal object ErrorMapper {
    private const val TAG = "VideoNormalizer"

    /** Converts any throwable into the error object Pigeon sends to Dart. */
    fun toFlutterError(throwable: Throwable): VideoNormalizerFlutterError {
        val mapped = toNormalizerException(throwable)
        if (mapped.code == ErrorCodes.INTERNAL) {
            Log.e(TAG, "Unmapped error: ${mapped.message}", throwable)
        }
        return VideoNormalizerFlutterError(mapped.code, mapped.message, mapped.details)
    }

    /** Converts any throwable into a [NormalizerException]. */
    fun toNormalizerException(throwable: Throwable): NormalizerException =
        when (throwable) {
            is NormalizerException -> {
                throwable
            }

            is ExportException -> {
                fromExportException(throwable, sourceIsHdr = false)
            }

            is OutOfMemoryError -> {
                NormalizerException(
                    ErrorCodes.INSUFFICIENT_MEMORY,
                    "The device ran out of memory.",
                    emptyMap(),
                    throwable,
                )
            }

            is SecurityException -> {
                NormalizerException(
                    ErrorCodes.PERMISSION_DENIED,
                    "Access was denied: ${throwable.message}",
                    emptyMap(),
                    throwable,
                )
            }

            is FileNotFoundException -> {
                NormalizerException(
                    ErrorCodes.INVALID_INPUT,
                    "The file cannot be opened: ${throwable.message}",
                    mapOf("reason" to "not_found"),
                    throwable,
                )
            }

            else -> {
                if (isOutOfSpace(throwable)) {
                    outOfSpace(throwable)
                } else {
                    NormalizerException(
                        ErrorCodes.INTERNAL,
                        "${throwable.javaClass.name}: ${throwable.message}",
                        mapOf("stackTrace" to Log.getStackTraceString(throwable)),
                        throwable,
                    )
                }
            }
        }

    /**
     * Maps a Media3 [ExportException].
     *
     * @param sourceIsHdr whether the source is HDR, which decides how a
     *   decoder or frame-processing failure is classified.
     * @param sourceInfo the analysis of the source, when there is one. A
     *   video decoder that fails on a source it never declared support for
     *   is then reported as `unsupported_video_codec`.
     */
    fun fromExportException(
        exception: ExportException,
        sourceIsHdr: Boolean,
        sourceInfo: PlatformVideoInfo? = null,
    ): NormalizerException {
        val codecInfo = exception.codecInfo
        val isAudio = codecInfo != null && !codecInfo.isVideo
        val text =
            buildString {
                append(exception.message.orEmpty())
                var cause = exception.cause
                var depth = 0
                while (cause != null && depth < 6) {
                    append(" | ").append(cause.javaClass.simpleName).append(": ").append(cause.message.orEmpty())
                    cause = cause.cause
                    depth++
                }
            }
        val details =
            mutableMapOf<String, Any?>(
                "nativeErrorCode" to exception.errorCode,
                "nativeErrorName" to exception.errorCodeName,
                "nativeMessage" to text,
            )
        if (codecInfo != null) {
            details["codec"] = codecInfo.name
            details["codecIsVideo"] = codecInfo.isVideo
            details["codecIsDecoder"] = codecInfo.isDecoder
            details["codecFormat"] = codecInfo.configurationFormat
        }

        if (hasCause<OutOfMemoryError>(exception)) {
            return NormalizerException(
                ErrorCodes.INSUFFICIENT_MEMORY,
                "The device ran out of memory while processing. $text",
                details,
                exception,
            )
        }
        if (isOutOfSpace(exception)) {
            return NormalizerException(
                ErrorCodes.INSUFFICIENT_STORAGE,
                "The device ran out of storage while writing the output. $text",
                details,
                exception,
            )
        }

        if (exception.errorCode == ExportException.ERROR_CODE_DECODING_FAILED &&
            codecInfo != null && codecInfo.isVideo && codecInfo.isDecoder && sourceInfo != null
        ) {
            val reason = codecInfo.name?.let { DecoderSupport.unsupportedReason(it, sourceInfo) }
            if (reason != null) {
                details["reason"] = reason
                return NormalizerException(
                    ErrorCodes.UNSUPPORTED_VIDEO_CODEC,
                    "This device cannot decode the source video: $reason. ${exception.errorCodeName}: $text",
                    details,
                    exception,
                )
            }
        }

        val mentionsHdr =
            text.contains("HDR", ignoreCase = true) ||
                text.contains("tone", ignoreCase = true) ||
                text.contains("YUV_target", ignoreCase = true)

        val code =
            when (exception.errorCode) {
                ExportException.ERROR_CODE_IO_FILE_NOT_FOUND -> {
                    ErrorCodes.INVALID_INPUT
                }

                ExportException.ERROR_CODE_IO_NO_PERMISSION -> {
                    ErrorCodes.PERMISSION_DENIED
                }

                ExportException.ERROR_CODE_IO_UNSPECIFIED,
                ExportException.ERROR_CODE_IO_READ_POSITION_OUT_OF_RANGE,
                -> {
                    ErrorCodes.INVALID_INPUT
                }

                ExportException.ERROR_CODE_IO_NETWORK_CONNECTION_FAILED,
                ExportException.ERROR_CODE_IO_NETWORK_CONNECTION_TIMEOUT,
                ExportException.ERROR_CODE_IO_INVALID_HTTP_CONTENT_TYPE,
                ExportException.ERROR_CODE_IO_BAD_HTTP_STATUS,
                ExportException.ERROR_CODE_IO_CLEARTEXT_NOT_PERMITTED,
                -> {
                    ErrorCodes.URI_ACCESS_FAILED
                }

                ExportException.ERROR_CODE_DECODER_INIT_FAILED -> {
                    ErrorCodes.DECODER_INIT_FAILED
                }

                ExportException.ERROR_CODE_DECODING_FAILED -> {
                    if (isAudio) ErrorCodes.AUDIO_PROCESSING_FAILED else ErrorCodes.TRANSCODING_FAILED
                }

                ExportException.ERROR_CODE_DECODING_FORMAT_UNSUPPORTED -> {
                    when {
                        isAudio -> ErrorCodes.UNSUPPORTED_AUDIO_CODEC
                        sourceIsHdr && mentionsHdr -> ErrorCodes.HDR_CONVERSION_UNSUPPORTED
                        else -> ErrorCodes.UNSUPPORTED_VIDEO_CODEC
                    }
                }

                ExportException.ERROR_CODE_ENCODER_INIT_FAILED -> {
                    ErrorCodes.ENCODER_INIT_FAILED
                }

                ExportException.ERROR_CODE_ENCODING_FAILED -> {
                    if (isAudio) ErrorCodes.AUDIO_PROCESSING_FAILED else ErrorCodes.TRANSCODING_FAILED
                }

                ExportException.ERROR_CODE_ENCODING_FORMAT_UNSUPPORTED -> {
                    ErrorCodes.ENCODER_CONFIGURATION_UNSUPPORTED
                }

                ExportException.ERROR_CODE_VIDEO_FRAME_PROCESSING_FAILED -> {
                    if (sourceIsHdr && mentionsHdr) ErrorCodes.HDR_CONVERSION_UNSUPPORTED else ErrorCodes.TRANSCODING_FAILED
                }

                ExportException.ERROR_CODE_AUDIO_PROCESSING_FAILED -> {
                    ErrorCodes.AUDIO_PROCESSING_FAILED
                }

                ExportException.ERROR_CODE_MUXING_FAILED,
                ExportException.ERROR_CODE_MUXING_TIMEOUT,
                ExportException.ERROR_CODE_MUXING_APPEND,
                -> {
                    ErrorCodes.MUXING_FAILED
                }

                else -> {
                    ErrorCodes.INTERNAL
                }
            }
        if (code == ErrorCodes.INTERNAL) {
            details["stackTrace"] = Log.getStackTraceString(exception)
        }
        return NormalizerException(code, "${exception.errorCodeName}: $text", details, exception)
    }

    /**
     * An I/O failure while the index of the finished file was being moved to
     * the front: the container could not be completed.
     */
    fun fromRelocation(exception: IOException): NormalizerException =
        if (isOutOfSpace(exception)) {
            outOfSpace(exception)
        } else {
            NormalizerException(
                ErrorCodes.MUXING_FAILED,
                "The index could not be moved to the front of the file: " +
                    (exception.message ?: exception.javaClass.simpleName),
                mapOf("stage" to "finalizing"),
                exception,
            )
        }

    private fun outOfSpace(cause: Throwable) =
        NormalizerException(
            ErrorCodes.INSUFFICIENT_STORAGE,
            "The device ran out of storage: ${cause.message}",
            emptyMap(),
            cause,
        )

    /** Whether [throwable] or one of its causes is an out-of-space I/O error. */
    private fun isOutOfSpace(throwable: Throwable): Boolean {
        var current: Throwable? = throwable
        var depth = 0
        while (current != null && depth < 10) {
            if (current is ErrnoException && current.errno == OsConstants.ENOSPC) return true
            if (current is IOException && current.message?.contains("ENOSPC") == true) return true
            if (current is IOException && current.message?.contains("No space left") == true) return true
            current = current.cause
            depth++
        }
        return false
    }

    private inline fun <reified T : Throwable> hasCause(throwable: Throwable): Boolean {
        var current: Throwable? = throwable
        var depth = 0
        while (current != null && depth < 10) {
            if (current is T) return true
            current = current.cause
            depth++
        }
        return false
    }
}
