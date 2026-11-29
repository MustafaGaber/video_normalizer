package com.kidgenix.video_normalizer

import android.content.Context
import java.io.File

/**
 * The Android side of the Pigeon contract.
 *
 * This class is deliberately thin: it moves each call onto the right thread,
 * delegates to the class that owns the responsibility, and makes sure that
 * whatever comes back — value or failure — crosses the channel on the main
 * thread as either a result or an error with a stable code. No exception
 * reaches Dart unmapped.
 */
internal class HostApiImpl(
    context: Context,
) : VideoNormalizerHostApi {
    private val appContext = context.applicationContext

    override fun inspect(
        input: PlatformInput,
        callback: (Result<PlatformVideoInfo>) -> Unit,
    ) {
        runInBackground(callback) { MediaAnalyzer(appContext).analyze(InputSource.from(input)) }
    }

    override fun getCapabilities(callback: (Result<PlatformCapabilities>) -> Unit) {
        runInBackground(callback) { CapabilityProbe.capabilities() }
    }

    override fun runJob(
        spec: PlatformJobSpec,
        callback: (Result<PlatformJobResult>) -> Unit,
    ) {
        try {
            JobRegistry.submit(appContext, spec) { result -> callback(result.mapFailure()) }
        } catch (throwable: Throwable) {
            reply(callback, Result.failure(throwable))
        }
    }

    override fun cancelJob(
        requestId: String,
        callback: (Result<Boolean>) -> Unit,
    ) {
        JobRegistry.cancel(requestId) { cancelled -> callback(Result.success(cancelled)) }
    }

    override fun setMaxConcurrentJobs(maxConcurrentJobs: Long) {
        JobRegistry.setMaxConcurrentJobs(maxConcurrentJobs.toInt())
    }

    override fun cleanupTemporaryFiles(callback: (Result<Long>) -> Unit) {
        runInBackground(callback) {
            TempFileManager(appContext).cleanup(JobRegistry.protectedFiles()).toLong()
        }
    }

    override fun releaseOutput(
        path: String,
        callback: (Result<Unit>) -> Unit,
    ) {
        runInBackground(callback) {
            JobRegistry.releaseOutput(path)
            val file = File(path)
            // Only files inside the plugin's own directory are ever deleted;
            // a path from anywhere else is left alone, whatever it is.
            if (TempFileManager(appContext).isManaged(file)) {
                file.delete()
            }
        }
    }

    /** Runs [body] off the main thread and replies on it. */
    private fun <T> runInBackground(
        callback: (Result<T>) -> Unit,
        body: () -> T,
    ) {
        JobRegistry.io.execute {
            val result =
                try {
                    Result.success(body())
                } catch (throwable: Throwable) {
                    Result.failure(throwable)
                }
            reply(callback, result)
        }
    }

    private fun <T> reply(
        callback: (Result<T>) -> Unit,
        result: Result<T>,
    ) {
        JobRegistry.main.post { callback(result.mapFailure()) }
    }

    /** Replaces any failure with the typed error Pigeon sends to Dart. */
    private fun <T> Result<T>.mapFailure(): Result<T> {
        val failure = exceptionOrNull() ?: return this
        return if (failure is VideoNormalizerFlutterError) this else Result.failure(ErrorMapper.toFlutterError(failure))
    }
}
