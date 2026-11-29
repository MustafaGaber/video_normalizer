package com.kidgenix.video_normalizer

import io.flutter.embedding.engine.plugins.FlutterPlugin

/**
 * Entry point registered by Flutter's generated plugin registrant.
 *
 * One instance exists per Flutter engine. It only wires that engine's
 * channels to the process-wide classes that do the work: attaching installs
 * the host API and the progress stream, detaching removes them again.
 * Detaching cancels nothing — jobs belong to the process, not to an engine.
 */
class VideoNormalizerPlugin : FlutterPlugin {
    private var progressChannel: ProgressEventsEventChannel? = null
    private var progressHandler: ProgressHandler? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        VideoNormalizerHostApi.setUp(binding.binaryMessenger, HostApiImpl(binding.applicationContext))
        val handler = ProgressHandler()
        progressHandler = handler
        progressChannel = ProgressEventsStreamHandler.register(binding.binaryMessenger, handler)
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        VideoNormalizerHostApi.setUp(binding.binaryMessenger, null)
        progressChannel?.setStreamHandler(null)
        progressChannel = null
        progressHandler?.detach()
        progressHandler = null
    }

    /** Connects one engine's event sink to the shared [ProgressEmitter]. */
    private class ProgressHandler : ProgressEventsStreamHandler() {
        private var sink: PigeonEventSink<PlatformProgressEvent>? = null

        override fun onListen(
            p0: Any?,
            sink: PigeonEventSink<PlatformProgressEvent>,
        ) {
            detach()
            this.sink = sink
            ProgressEmitter.addSink(sink)
        }

        override fun onCancel(p0: Any?) {
            detach()
        }

        fun detach() {
            sink?.let(ProgressEmitter::removeSink)
            sink = null
        }
    }
}
