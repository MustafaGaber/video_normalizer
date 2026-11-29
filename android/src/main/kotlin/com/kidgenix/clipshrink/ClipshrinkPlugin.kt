package com.kidgenix.clipshrink

import io.flutter.embedding.engine.plugins.FlutterPlugin

/** ClipshrinkPlugin */
class ClipshrinkPlugin :
    FlutterPlugin,
    ClipshrinkPluginApi {
    override fun onAttachedToEngine(flutterPluginBinding: FlutterPlugin.FlutterPluginBinding) {
        ClipshrinkPluginApi.setUp(flutterPluginBinding.binaryMessenger, this)
    }

    override fun getPlatformVersion(): String = "Android ${android.os.Build.VERSION.RELEASE}"

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        ClipshrinkPluginApi.setUp(binding.binaryMessenger, null)
    }
}
