package com.kidgenix.video_normalizer

import android.content.ContentResolver
import android.content.Context
import android.media.MediaExtractor
import android.media.MediaMetadataRetriever
import android.net.Uri
import android.os.ParcelFileDescriptor
import java.io.File
import java.io.FileInputStream
import java.io.FileNotFoundException
import java.io.IOException
import java.io.RandomAccessFile
import java.nio.channels.FileChannel

/**
 * A video source: an absolute file path or a `content://` URI.
 *
 * The source is only ever opened for reading. A content URI is read through
 * the file descriptor that `ContentResolver` hands out; it is never copied to
 * a temporary file to obtain a path.
 */
internal class InputSource private constructor(
    /** A `file://` or `content://` URI that Media3 and the platform can open. */
    val uri: Uri,
    /** The absolute path for file sources, null for content URIs. */
    val filePath: String?,
) {
    val isContentUri: Boolean get() = filePath == null

    /** A short description for error messages. */
    val description: String get() = filePath ?: uri.toString()

    /**
     * Checks that the source exists, can be read and is not empty, and
     * returns its size in bytes (null when a content provider does not
     * report one).
     */
    fun requireReadable(context: Context): Long? {
        val path = filePath
        if (path != null) {
            val file = File(path)
            if (!file.exists()) {
                throw NormalizerException(
                    ErrorCodes.INVALID_INPUT,
                    "The file does not exist: $path",
                    mapOf("reason" to "not_found", "path" to path),
                )
            }
            if (!file.isFile) {
                throw NormalizerException(
                    ErrorCodes.INVALID_INPUT,
                    "Not a regular file: $path",
                    mapOf("reason" to "not_a_file", "path" to path),
                )
            }
            if (!file.canRead()) {
                throw NormalizerException(
                    ErrorCodes.PERMISSION_DENIED,
                    "The file cannot be read: $path",
                    mapOf("path" to path),
                )
            }
            val length = file.length()
            if (length <= 0L) {
                throw NormalizerException(
                    ErrorCodes.INVALID_INPUT,
                    "The file is empty: $path",
                    mapOf("reason" to "empty", "path" to path),
                )
            }
            return length
        }
        return openDescriptor(context).use { descriptor ->
            val size = descriptor.statSize
            if (size == 0L) {
                throw NormalizerException(
                    ErrorCodes.INVALID_INPUT,
                    "The content is empty: $uri",
                    mapOf("reason" to "empty", "uri" to uri.toString()),
                )
            }
            if (size > 0L) size else null
        }
    }

    /** Opens the source read-only. The caller closes the descriptor. */
    fun openDescriptor(context: Context): ParcelFileDescriptor {
        val path = filePath
        try {
            if (path != null) {
                return ParcelFileDescriptor.open(File(path), ParcelFileDescriptor.MODE_READ_ONLY)
            }
            return context.contentResolver.openFileDescriptor(uri, "r")
                ?: throw NormalizerException(
                    ErrorCodes.URI_ACCESS_FAILED,
                    "The content provider returned no data for $uri",
                    mapOf("uri" to uri.toString()),
                )
        } catch (e: SecurityException) {
            throw NormalizerException(
                ErrorCodes.PERMISSION_DENIED,
                "Access to $description was denied: ${e.message}",
                mapOf("source" to description),
                e,
            )
        } catch (e: FileNotFoundException) {
            if (path != null) {
                throw NormalizerException(
                    ErrorCodes.INVALID_INPUT,
                    "The file cannot be opened: $path (${e.message})",
                    mapOf("reason" to "not_found", "path" to path),
                    e,
                )
            }
            throw NormalizerException(
                ErrorCodes.URI_ACCESS_FAILED,
                "The content URI cannot be opened: $uri (${e.message})",
                mapOf("uri" to uri.toString()),
                e,
            )
        } catch (e: IllegalArgumentException) {
            throw NormalizerException(
                ErrorCodes.URI_ACCESS_FAILED,
                "The content URI is not valid: $uri (${e.message})",
                mapOf("uri" to uri.toString()),
                e,
            )
        }
    }

    /**
     * Runs [block] with a seekable read-only channel on the source, or
     * returns null when the source is not seekable (some content providers
     * hand out pipes).
     */
    fun <T> withChannel(
        context: Context,
        block: (FileChannel) -> T,
    ): T? {
        val path = filePath
        if (path != null) {
            return RandomAccessFile(path, "r").use { file -> block(file.channel) }
        }
        return openDescriptor(context).use { descriptor ->
            FileInputStream(descriptor.fileDescriptor).use { stream ->
                val channel = stream.channel
                try {
                    channel.position(0L)
                } catch (_: IOException) {
                    return@use null
                }
                block(channel)
            }
        }
    }

    /** Points [extractor] at the source. */
    fun applyTo(
        context: Context,
        extractor: MediaExtractor,
    ) {
        val path = filePath
        if (path != null) extractor.setDataSource(path) else extractor.setDataSource(context, uri, null)
    }

    /** Points [retriever] at the source. */
    fun applyTo(
        context: Context,
        retriever: MediaMetadataRetriever,
    ) {
        val path = filePath
        if (path != null) retriever.setDataSource(path) else retriever.setDataSource(context, uri)
    }

    companion object {
        /** Builds a source from the channel message, validating its shape. */
        fun from(input: PlatformInput): InputSource {
            val value = input.value
            if (value.isBlank()) {
                throw NormalizerException(
                    ErrorCodes.INVALID_INPUT,
                    "The input is empty.",
                    mapOf("reason" to "empty_input"),
                )
            }
            return when (input.kind) {
                PlatformInputKind.FILE_PATH -> {
                    fromPath(value)
                }

                PlatformInputKind.FILE_URL -> {
                    val uri = Uri.parse(value)
                    val path = uri.path
                    if (uri.scheme != ContentResolver.SCHEME_FILE || path.isNullOrEmpty()) {
                        throw NormalizerException(
                            ErrorCodes.INVALID_INPUT,
                            "Not a file:// URL: $value",
                            mapOf("reason" to "not_a_file_url"),
                        )
                    }
                    fromPath(path)
                }

                PlatformInputKind.CONTENT_URI -> {
                    val uri = Uri.parse(value)
                    if (uri.scheme != ContentResolver.SCHEME_CONTENT) {
                        throw NormalizerException(
                            ErrorCodes.INVALID_INPUT,
                            "Not a content:// URI: $value",
                            mapOf("reason" to "not_a_content_uri"),
                        )
                    }
                    InputSource(uri, null)
                }
            }
        }

        private fun fromPath(path: String): InputSource {
            val file = File(path)
            if (!file.isAbsolute) {
                throw NormalizerException(
                    ErrorCodes.INVALID_INPUT,
                    "The path is not absolute: $path",
                    mapOf("reason" to "relative_path", "path" to path),
                )
            }
            return InputSource(Uri.fromFile(file), file.path)
        }
    }
}
