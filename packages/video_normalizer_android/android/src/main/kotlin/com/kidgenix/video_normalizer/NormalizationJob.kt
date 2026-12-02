package com.kidgenix.video_normalizer

import android.content.Context
import android.os.Handler
import android.os.SystemClock
import androidx.media3.transformer.Composition
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.ProgressHolder
import androidx.media3.transformer.TransformationRequest
import androidx.media3.transformer.Transformer
import java.io.File
import java.io.IOException

/**
 * One job: pre-checks, the Media3 export, validation, and clean-up.
 *
 * Life cycle:
 *
 * ```
 * QUEUED ──start──► RUNNING ──export done──► FINISHING ──validated──► DONE (success)
 *    │                 │                         │
 *    └──── cancel ─────┴────────── cancel ───────┴──────────────────► DONE (cancelled)
 *                      └────────── error ────────┴──────────────────► DONE (failed)
 * ```
 *
 * FINISHING moves the index of the file to its front ([FastStartRelocator]),
 * then validates the result. Moving is done in short steps, each posted to
 * the looper, so that a cancellation is served between two of them.
 *
 * Threading: every method runs on the registry's worker thread, which is
 * also the looper the [Transformer] is bound to. Because of that the state
 * needs no locks, and a cancellation can never interleave with the
 * pre-checks. The result is delivered exactly once, on the main thread.
 */
internal class NormalizationJob(
    context: Context,
    val spec: PlatformJobSpec,
    private val handler: Handler,
    private val onFinished: (NormalizationJob, wasStarted: Boolean) -> Unit,
    private val deliver: (Result<PlatformJobResult>) -> Unit,
) {
    private enum class State { QUEUED, RUNNING, FINISHING, DONE }

    private val appContext = context.applicationContext
    private val analyzer = MediaAnalyzer(appContext)
    private val files = TempFileManager(appContext)
    private val engine = TransformerEngine(appContext)
    private val validator = OutputValidator(appContext)

    private var state = State.QUEUED
    private var cancelRequested = false
    private val cancelCallbacks = ArrayList<() -> Unit>()

    private var transformer: Transformer? = null
    private var output: OutputFiles? = null
    private var sourceAnalysis: MediaAnalysis? = null
    private var video: VerifiedVideoSettings? = null
    private var hdr = HdrHandling.NONE
    private val warnings = ArrayList<PlatformWarning>()
    private var startedAtMs = 0L
    private var processingStage = ProgressEmitter.Stage.TRANSCODING
    private val progressHolder = ProgressHolder()
    private var fallbackNote: String? = null
    private var completedExport: ExportResult? = null
    private var relocator: FastStartRelocator? = null
    private var fastStartNote: String? = null
    private var lastFinalizingEventMs = 0L

    val requestId: String get() = spec.requestId

    /** The files this job writes, for protection against clean-up. */
    val protectedFiles: List<File> get() = output?.let { listOf(it.partial, it.final) } ?: emptyList()

    private val pollProgress =
        object : Runnable {
            override fun run() {
                val current = transformer ?: return
                if (state != State.RUNNING) return
                when (current.getProgress(progressHolder)) {
                    Transformer.PROGRESS_STATE_AVAILABLE -> {
                        ProgressEmitter.emit(requestId, processingStage, progressHolder.progress / 100.0)
                    }

                    // The engine cannot tell; report the stage without a fraction
                    // instead of inventing one.
                    Transformer.PROGRESS_STATE_UNAVAILABLE -> {
                        ProgressEmitter.emit(requestId, processingStage, null)
                    }

                    Transformer.PROGRESS_STATE_NOT_STARTED -> {
                        return
                    }

                    else -> {
                        // Waiting for availability.
                    }
                }
                handler.postDelayed(this, PROGRESS_INTERVAL_MS)
            }
        }

    private val relocateStep =
        object : Runnable {
            override fun run() {
                val current = relocator ?: return
                if (state != State.FINISHING) return
                try {
                    if (current.step()) {
                        closeRelocator()
                        validateAndDeliver()
                        return
                    }
                    val now = SystemClock.elapsedRealtime()
                    if (now - lastFinalizingEventMs >= PROGRESS_INTERVAL_MS) {
                        lastFinalizingEventMs = now
                        ProgressEmitter.emit(
                            requestId,
                            ProgressEmitter.Stage.FINALIZING,
                            current.movedBytes.toDouble() / current.totalBytes,
                        )
                    }
                    handler.post(this)
                } catch (e: IOException) {
                    fail(ErrorMapper.fromRelocation(e))
                } catch (throwable: Throwable) {
                    fail(throwable)
                }
            }
        }

    private val listener =
        object : Transformer.Listener {
            override fun onCompleted(
                composition: Composition,
                exportResult: ExportResult,
            ) {
                onExportCompleted(exportResult)
            }

            override fun onError(
                composition: Composition,
                exportResult: ExportResult,
                exportException: ExportException,
            ) {
                onExportFailed(exportException)
            }

            override fun onFallbackApplied(
                composition: Composition,
                originalTransformationRequest: TransformationRequest,
                fallbackTransformationRequest: TransformationRequest,
            ) {
                // Fallbacks are switched off, so this should never fire. If Media3
                // changes anything regardless, validation will catch it; keep the
                // details so that the failure explains itself.
                fallbackNote = "requested $originalTransformationRequest, applied $fallbackTransformationRequest"
            }
        }

    /** Runs the pre-checks and starts the export. */
    fun start() {
        if (state != State.QUEUED) return
        state = State.RUNNING
        startedAtMs = SystemClock.elapsedRealtime()
        try {
            ProgressEmitter.emit(requestId, ProgressEmitter.Stage.PREPARING)
            val source = InputSource.from(spec.input)
            val analysis = analyzer.analyzeDetailed(source)
            sourceAnalysis = analysis

            val target = files.outputFor(requestId, spec.destinationPath, source)
            output = target
            target.partial.delete() // A leftover from a run that was killed.
            requireStorage(target, analysis.info)

            val composition: Composition
            val exporter: Transformer
            if (spec.action == PlatformJobAction.TRANSCODE) {
                // Everything below is confirmed against the live encoders
                // before a single frame is decoded.
                val verified = EncoderSettingsVerifier.verifyVideo(spec)
                video = verified
                warnings.addAll(verified.warnings)
                if (spec.audioMode == PlatformAudioMode.ENCODE) {
                    EncoderSettingsVerifier.verifyAudio(spec)
                }
                hdr = resolveHdrHandling(analysis.info)
                processingStage = ProgressEmitter.Stage.TRANSCODING
                exporter = engine.buildTranscoder(spec, analysis.info, verified, handler.looper, listener)
                composition = engine.transcodeComposition(spec, source, analysis.info, verified, hdr)
            } else {
                processingStage = ProgressEmitter.Stage.REMUXING
                exporter = engine.buildRemuxer(spec, handler.looper, listener)
                composition = engine.remuxComposition(source, analysis.info)
            }
            transformer = exporter
            exporter.start(composition, target.partial.absolutePath)
            ProgressEmitter.emit(requestId, processingStage, null)
            handler.postDelayed(pollProgress, PROGRESS_INTERVAL_MS)
        } catch (throwable: Throwable) {
            fail(throwable)
        }
    }

    /**
     * Cancels the job. [done] runs on the worker thread once the export has
     * stopped, the partial output is deleted and the result was delivered.
     *
     * @param wasQueued whether the job was still waiting in the queue.
     */
    fun cancel(
        wasQueued: Boolean,
        done: () -> Unit,
    ) {
        if (state == State.DONE) {
            done()
            return
        }
        cancelRequested = true
        cancelCallbacks.add(done)
        if (wasQueued || state == State.QUEUED) {
            // A job that the scheduler had already taken off the queue holds a
            // running slot even if its start() has not run yet.
            finish(Result.failure(cancelled()), wasStarted = !wasQueued)
            return
        }
        stopExport()
        closeRelocator()
        deletePartial()
        finish(Result.failure(cancelled()), wasStarted = true)
    }

    private fun onExportCompleted(exportResult: ExportResult) {
        if (state != State.RUNNING) return
        handler.removeCallbacks(pollProgress)
        transformer = null // The export is over; there is nothing left to cancel.
        state = State.FINISHING
        completedExport = exportResult
        val target = output
        if (target == null) {
            fail(IllegalStateException("The export completed without an output target."))
            return
        }
        try {
            ProgressEmitter.emit(requestId, ProgressEmitter.Stage.FINALIZING)
            relocator =
                try {
                    FastStartRelocator.open(target.partial)
                } catch (e: FastStartUnsupportedException) {
                    // The file is untouched. Validation decides: it requires the
                    // index at the front and will name this reason if it is not.
                    fastStartNote = e.reason
                    null
                }
            if (relocator == null) {
                validateAndDeliver()
            } else {
                lastFinalizingEventMs = SystemClock.elapsedRealtime()
                handler.post(relocateStep)
            }
        } catch (throwable: Throwable) {
            fail(throwable)
        }
    }

    /** Validates the finished file and, only then, gives it its final name. */
    private fun validateAndDeliver() {
        val target = output
        val analysis = sourceAnalysis
        val exportResult = completedExport
        if (target == null || analysis == null || exportResult == null) {
            fail(IllegalStateException("The export completed without an output target."))
            return
        }
        try {
            ProgressEmitter.emit(requestId, ProgressEmitter.Stage.VALIDATING)
            val info =
                try {
                    validator.validate(target.partial, spec, analysis.info, video, hdr, analysis.videoFrameCount)
                } catch (e: NormalizerException) {
                    val notes =
                        listOfNotNull(
                            fallbackNote?.let { "engineFallback" to it },
                            fastStartNote?.let { "fastStart" to it },
                        )
                    throw if (notes.isEmpty()) {
                        e
                    } else {
                        NormalizerException(e.code, e.message, e.details + notes, e)
                    }
                }

            // Only a validated file gets its final name.
            if (target.final.exists() && !target.final.delete()) {
                throw NormalizerException(
                    ErrorCodes.MUXING_FAILED,
                    "The existing destination file cannot be replaced: ${target.final.path}",
                    mapOf("destination" to target.final.path),
                )
            }
            if (!target.partial.renameTo(target.final)) {
                throw NormalizerException(
                    ErrorCodes.MUXING_FAILED,
                    "The output cannot be moved to its final name: ${target.final.path}",
                    mapOf("destination" to target.final.path),
                )
            }
            val size = target.final.length()
            finish(
                Result.success(
                    PlatformJobResult(
                        outputPath = target.final.path,
                        outputSizeBytes = size,
                        outputInfo = info.copy(fileSizeBytes = size),
                        warnings = warnings.toList(),
                        processingTimeMs = SystemClock.elapsedRealtime() - startedAtMs,
                        videoEncoderName = exportResult.videoEncoderName ?: video?.encoder?.name,
                        audioEncoderName = exportResult.audioEncoderName,
                    ),
                ),
                wasStarted = true,
            )
        } catch (throwable: Throwable) {
            fail(throwable)
        }
    }

    private fun onExportFailed(exception: ExportException) {
        if (state != State.RUNNING) return
        transformer = null // Media3 has already released the failed export.
        val sourceInfo = sourceAnalysis?.info
        fail(ErrorMapper.fromExportException(exception, isHdr(sourceInfo), sourceInfo))
    }

    private fun fail(throwable: Throwable) {
        if (state == State.DONE) return
        handler.removeCallbacks(pollProgress)
        stopExport()
        closeRelocator()
        deletePartial()
        val error = if (cancelRequested) cancelled() else ErrorMapper.toNormalizerException(throwable)
        finish(Result.failure(error), wasStarted = true)
    }

    private fun finish(
        result: Result<PlatformJobResult>,
        wasStarted: Boolean,
    ) {
        if (state == State.DONE) return
        state = State.DONE
        handler.removeCallbacks(pollProgress)
        closeRelocator()
        transformer = null
        onFinished(this, wasStarted)
        deliver(result)
        val callbacks = cancelCallbacks.toList()
        cancelCallbacks.clear()
        callbacks.forEach { it() }
    }

    /** Stops the export and waits until Media3 has released its codecs. */
    private fun stopExport() {
        val current = transformer ?: return
        transformer = null
        handler.removeCallbacks(pollProgress)
        try {
            current.cancel()
        } catch (_: RuntimeException) {
            // Nothing more can be done; the partial file is removed regardless.
        }
    }

    /** Releases the file handle of an unfinished relocation, if there is one. */
    private fun closeRelocator() {
        handler.removeCallbacks(relocateStep)
        val current = relocator ?: return
        relocator = null
        try {
            current.close()
        } catch (_: IOException) {
            // The partial file is deleted or validated next; either way this
            // handle is no longer needed.
        }
    }

    private fun deletePartial() {
        output?.partial?.delete()
    }

    /**
     * Requires 1.5 times the estimated output size to be free on the
     * destination volume.
     */
    private fun requireStorage(
        target: OutputFiles,
        sourceInfo: PlatformVideoInfo,
    ) {
        val estimate = spec.estimatedOutputBytes ?: sourceInfo.fileSizeBytes ?: return
        val required = (estimate * STORAGE_SAFETY_FACTOR).toLong()
        val available = files.availableBytes(target.partial)
        if (available < required) {
            throw NormalizerException(
                ErrorCodes.INSUFFICIENT_STORAGE,
                "Not enough free storage: $required bytes are required " +
                    "(1.5 times the estimated output of $estimate bytes), $available are available.",
                mapOf(
                    "requiredBytes" to required,
                    "availableBytes" to available,
                    "estimatedOutputBytes" to estimate,
                ),
            )
        }
    }

    /**
     * Tone mapping is the default for HDR input. Without a tone-mapping path
     * the job fails, unless the caller explicitly opted into continuing.
     */
    private fun resolveHdrHandling(sourceInfo: PlatformVideoInfo): HdrHandling {
        if (!isHdr(sourceInfo)) return HdrHandling.NONE
        val support = CapabilityProbe.toneMappingSupport()
        if (support.supported) return HdrHandling.TONE_MAP
        if (spec.allowHdrPassThrough) {
            warnings.add(
                PlatformWarning(
                    "hdr_not_tone_mapped",
                    "The HDR source was encoded without tone mapping, as requested by HdrFallback.passThrough. " +
                        "Colours will look washed out. ${support.detail.orEmpty()}",
                ),
            )
            return HdrHandling.INTERPRET_AS_SDR
        }
        throw NormalizerException(
            ErrorCodes.HDR_CONVERSION_UNSUPPORTED,
            "The source is HDR (${sourceInfo.hdrFormat}) and this device cannot tone-map it to SDR. " +
                support.detail.orEmpty(),
            mapOf("hdrFormat" to sourceInfo.hdrFormat, "reason" to support.detail),
        )
    }

    private fun isHdr(info: PlatformVideoInfo?): Boolean = info?.hdrFormat != null && info.hdrFormat != "sdr"

    private fun cancelled() =
        NormalizerException(
            ErrorCodes.CANCELLED,
            "The request $requestId was cancelled.",
            mapOf("requestId" to requestId),
        )

    private companion object {
        /** Four progress updates per second at most. */
        const val PROGRESS_INTERVAL_MS = 250L
        const val STORAGE_SAFETY_FACTOR = 1.5
    }
}
