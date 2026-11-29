package com.kidgenix.video_normalizer

import android.content.Context
import android.os.StatFs
import java.io.File
import java.io.IOException

/** Where a job writes: a partial file while working, renamed when validated. */
internal data class OutputFiles(
    /** Written while the job runs. Never exposed to the caller. */
    val partial: File,
    /** The name the output gets once it has passed validation. */
    val final: File,
    /** Whether the output lives in the plugin's own directory. */
    val managed: Boolean,
)

/**
 * Owns the plugin's directory inside the app's cache directory and decides
 * where each job writes.
 *
 * A job always writes to `<name>.part` and renames it to `<name>` only after
 * validation, so a partially written file is never visible under a name the
 * caller receives.
 */
internal class TempFileManager(
    context: Context,
) {
    /** `cacheDir/video_normalizer`. */
    val directory: File = File(context.cacheDir, DIRECTORY_NAME)

    /**
     * Resolves the files for [requestId], creating the directory if needed.
     *
     * @param destination a caller-supplied absolute path, or null for the
     *   managed directory.
     * @param source the input, which must never be overwritten.
     */
    fun outputFor(
        requestId: String,
        destination: String?,
        source: InputSource,
    ): OutputFiles {
        if (destination == null) {
            ensureDirectory(directory)
            val final = File(directory, "$requestId.$EXTENSION")
            return OutputFiles(File(directory, "$requestId.$EXTENSION$PARTIAL_SUFFIX"), final, managed = true)
        }

        val final = File(destination)
        if (!final.isAbsolute) {
            throw NormalizerException(
                ErrorCodes.INVALID_INPUT,
                "The destination is not an absolute path: $destination",
                mapOf("reason" to "relative_destination", "destination" to destination),
            )
        }
        val sourcePath = source.filePath
        if (sourcePath != null && sameFile(File(sourcePath), final)) {
            throw NormalizerException(
                ErrorCodes.INVALID_INPUT,
                "The destination is the source file; the source is never overwritten: $destination",
                mapOf("reason" to "destination_is_source", "destination" to destination),
            )
        }
        if (final.isDirectory) {
            throw NormalizerException(
                ErrorCodes.INVALID_INPUT,
                "The destination is a directory: $destination",
                mapOf("reason" to "destination_is_directory", "destination" to destination),
            )
        }
        val parent =
            final.parentFile
                ?: throw NormalizerException(
                    ErrorCodes.INVALID_INPUT,
                    "The destination has no parent directory: $destination",
                    mapOf("reason" to "no_parent", "destination" to destination),
                )
        ensureDirectory(parent)
        return OutputFiles(File(parent, final.name + PARTIAL_SUFFIX), final, managed = false)
    }

    /** Free bytes on the volume that holds the directory of [file]. */
    fun availableBytes(file: File): Long {
        val directory = file.parentFile ?: file
        return try {
            StatFs(directory.path).availableBytes
        } catch (_: IllegalArgumentException) {
            directory.usableSpace
        }
    }

    /** Whether [file] lives inside the managed directory. */
    fun isManaged(file: File): Boolean =
        try {
            file.canonicalFile.parentFile == directory.canonicalFile
        } catch (_: IOException) {
            false
        }

    /**
     * Deletes every file in the managed directory except those in [keep].
     * Returns the number of files removed.
     */
    fun cleanup(keep: Set<File>): Int {
        val files = directory.listFiles() ?: return 0
        val protectedPaths = keep.mapNotNull { runCatching { it.canonicalPath }.getOrNull() }.toSet()
        var removed = 0
        for (file in files) {
            if (!file.isFile) continue
            val path = runCatching { file.canonicalPath }.getOrNull() ?: continue
            if (path in protectedPaths) continue
            if (file.delete()) removed++
        }
        return removed
    }

    private fun ensureDirectory(directory: File) {
        if (directory.isDirectory) return
        if (!directory.mkdirs() && !directory.isDirectory) {
            throw NormalizerException(
                ErrorCodes.PERMISSION_DENIED,
                "The output directory cannot be created: ${directory.path}",
                mapOf("directory" to directory.path),
            )
        }
    }

    private fun sameFile(
        a: File,
        b: File,
    ): Boolean =
        try {
            a.canonicalFile == b.canonicalFile
        } catch (_: IOException) {
            a.absoluteFile == b.absoluteFile
        }

    companion object {
        const val DIRECTORY_NAME = "video_normalizer"
        const val EXTENSION = "mp4"
        const val PARTIAL_SUFFIX = ".part"
    }
}
