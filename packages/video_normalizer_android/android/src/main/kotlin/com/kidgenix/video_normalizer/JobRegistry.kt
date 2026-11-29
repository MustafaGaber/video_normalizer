package com.kidgenix.video_normalizer

import android.content.Context
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import java.io.File
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/**
 * The process-wide home of every job.
 *
 * Job state lives here, not in a plugin instance, so that several Flutter
 * engines in one process (add-to-app, background isolates) share one queue
 * and one concurrency limit. That is what the limit is for: codec instances
 * and memory are scarce per process, not per engine. An engine going away
 * detaches its event sink and nothing else; its jobs carry on.
 *
 * Scheduling is first-in first-out. One job runs at a time by default; the
 * maximum is two.
 *
 * Threading: the queue is guarded by a lock and may be used from any thread.
 * Jobs themselves run on [worker], a single dedicated looper thread that the
 * Media3 transformers are bound to.
 */
internal object JobRegistry {
    const val MIN_CONCURRENT_JOBS = 1
    const val MAX_CONCURRENT_JOBS = 2

    private val lock = Any()
    private val queue = ArrayDeque<NormalizationJob>()
    private val active = LinkedHashMap<String, NormalizationJob>()
    private val liveOutputs = HashSet<String>()
    private var runningCount = 0
    private var maxConcurrent = MIN_CONCURRENT_JOBS

    private val workerThread: HandlerThread by lazy {
        HandlerThread("VideoNormalizer").apply { start() }
    }

    /** The looper thread jobs and transformers run on. */
    val worker: Handler by lazy { Handler(workerThread.looper) }

    /** Channel replies and events must be sent from the main thread. */
    val main: Handler = Handler(Looper.getMainLooper())

    /** Blocking work that is not a job: analysis, capability queries, clean-up. */
    val io: ExecutorService by lazy {
        Executors.newSingleThreadExecutor { runnable -> Thread(runnable, "VideoNormalizerIo") }
    }

    /**
     * Queues a job for [spec]. [reply] is called exactly once, on the main
     * thread, when the job has finished, failed or been cancelled.
     */
    fun submit(
        context: Context,
        spec: PlatformJobSpec,
        reply: (Result<PlatformJobResult>) -> Unit,
    ) {
        val job =
            NormalizationJob(
                context = context,
                spec = spec,
                handler = worker,
                onFinished = ::onJobFinished,
                deliver = { result ->
                    result.getOrNull()?.let { registerOutput(it.outputPath) }
                    main.post { reply(result) }
                },
            )
        synchronized(lock) {
            if (active.containsKey(spec.requestId)) {
                throw NormalizerException(
                    ErrorCodes.INVALID_INPUT,
                    "A request with id \"${spec.requestId}\" is already active in this process.",
                    mapOf("reason" to "duplicate_request_id", "requestId" to spec.requestId),
                )
            }
            active[spec.requestId] = job
            queue.addLast(job)
        }
        pump()
    }

    /**
     * Cancels the job of [requestId]. [done] is called on the main thread:
     * with false straight away when no such job is active, otherwise with
     * true once the job has fully stopped and cleaned up.
     */
    fun cancel(
        requestId: String,
        done: (Boolean) -> Unit,
    ) {
        val job: NormalizationJob
        val wasQueued: Boolean
        synchronized(lock) {
            val found = active[requestId]
            if (found == null) {
                main.post { done(false) }
                return
            }
            job = found
            wasQueued = queue.remove(found)
        }
        // Posted after any pending start() of the same job, so the two can
        // never run out of order.
        worker.post { job.cancel(wasQueued) { main.post { done(true) } } }
    }

    /** Sets how many jobs may run at once and starts waiting jobs if possible. */
    fun setMaxConcurrentJobs(count: Int) {
        synchronized(lock) { maxConcurrent = count.coerceIn(MIN_CONCURRENT_JOBS, MAX_CONCURRENT_JOBS) }
        pump()
    }

    /** The ids of all queued and running jobs. */
    fun activeRequestIds(): Set<String> = synchronized(lock) { active.keys.toSet() }

    /**
     * Files that clean-up must not touch: what active jobs are writing, and
     * outputs handed to Dart in this process that were not released yet.
     */
    fun protectedFiles(): Set<File> =
        synchronized(lock) {
            val files = HashSet<File>()
            active.values.forEach { files.addAll(it.protectedFiles) }
            liveOutputs.forEach { files.add(File(it)) }
            files
        }

    /** Forgets an output that Dart released. */
    fun releaseOutput(path: String) {
        synchronized(lock) { liveOutputs.remove(path) }
    }

    private fun registerOutput(path: String) {
        synchronized(lock) { liveOutputs.add(path) }
    }

    private fun onJobFinished(
        job: NormalizationJob,
        wasStarted: Boolean,
    ) {
        synchronized(lock) {
            active.remove(job.requestId)
            queue.remove(job)
            if (wasStarted) runningCount = (runningCount - 1).coerceAtLeast(0)
        }
        pump()
    }

    /** Starts queued jobs, oldest first, while a slot is free. */
    private fun pump() {
        synchronized(lock) {
            while (runningCount < maxConcurrent && queue.isNotEmpty()) {
                val next = queue.removeFirst()
                runningCount++
                worker.post { next.start() }
            }
        }
    }
}
