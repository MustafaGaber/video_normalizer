package com.kidgenix.video_normalizer

import android.os.Handler
import android.os.Looper
import java.util.concurrent.CopyOnWriteArraySet

/**
 * Delivers progress events to every attached Flutter engine.
 *
 * Jobs live in a process-wide registry, while event sinks belong to engines
 * that come and go. Each engine registers its sink when Dart starts
 * listening and removes it when Dart stops or the engine detaches; a job
 * neither knows nor cares how many engines are listening.
 *
 * Platform channels may only be used on the main thread, so every event is
 * posted there.
 */
internal object ProgressEmitter {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val sinks = CopyOnWriteArraySet<PigeonEventSink<PlatformProgressEvent>>()

    fun addSink(sink: PigeonEventSink<PlatformProgressEvent>) {
        sinks.add(sink)
    }

    fun removeSink(sink: PigeonEventSink<PlatformProgressEvent>) {
        sinks.remove(sink)
    }

    /**
     * Emits [stage] for [requestId].
     *
     * @param fraction 0.0 to 1.0, or null when the engine cannot report it.
     */
    fun emit(
        requestId: String,
        stage: String,
        fraction: Double? = null,
    ) {
        if (sinks.isEmpty()) return
        val event = PlatformProgressEvent(requestId, stage, fraction)
        mainHandler.post {
            for (sink in sinks) {
                try {
                    sink.success(event)
                } catch (_: RuntimeException) {
                    // The engine behind this sink is going away; drop the sink.
                    sinks.remove(sink)
                }
            }
        }
    }

    /** The stage tokens understood by the Dart side. */
    object Stage {
        const val PREPARING = "preparing"
        const val TRANSCODING = "transcoding"
        const val REMUXING = "remuxing"
        const val FINALIZING = "finalizing"
        const val VALIDATING = "validating"
    }
}
