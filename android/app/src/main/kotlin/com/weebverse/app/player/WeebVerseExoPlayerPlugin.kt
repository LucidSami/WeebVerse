package com.weebverse.app.player

import android.app.Activity
import android.content.Context
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

class WeebVerseExoPlayerPlugin : FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler {

    private var appContext: Context? = null
    private var activity: Activity? = null
    private var cacheChannel: MethodChannel? = null
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        appContext = binding.applicationContext
        ExoVideoCache.purgeAllOnColdStartAsync(binding.applicationContext)

        binding.platformViewRegistry.registerViewFactory(
            "weebverse/exo_player_view",
            ExoPlayerViewFactory(
                messenger = binding.binaryMessenger,
                activityProvider = { activity },
            ),
        )

        cacheChannel = MethodChannel(binding.binaryMessenger, "weebverse/exo_cache").also {
            it.setMethodCallHandler(this)
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        cacheChannel?.setMethodCallHandler(null)
        cacheChannel = null
        scope.cancel()
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
    }

    override fun onDetachedFromActivityForConfigChanges() {
        activity = null
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activity = binding.activity
    }

    override fun onDetachedFromActivity() {
        activity = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        val ctx = appContext ?: run {
            result.error("NO_CTX", "Application context unavailable", null)
            return
        }

        when (call.method) {
            "getCacheSize" -> {
                scope.launch {
                    val size = ExoVideoCache.getCacheSizeBytes(ctx)
                    withContext(Dispatchers.Main) {
                        result.success(size)
                    }
                }
            }
            "getAvailableDiskBytes" -> {
                scope.launch {
                    val bytes = ExoVideoCache.availableBytesForPrefetch(ctx)
                    withContext(Dispatchers.Main) {
                        result.success(bytes)
                    }
                }
            }
            "clearCache" -> {
                scope.launch {
                    ExoVideoCache.clearCache(ctx, onlyIfNoActivePlayers = true)
                    withContext(Dispatchers.Main) {
                        result.success(null)
                    }
                }
            }
            else -> result.notImplemented()
        }
    }

    private class ExoPlayerViewFactory(
        private val messenger: BinaryMessenger,
        private val activityProvider: () -> Activity?,
    ) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {
        override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
            return WeebVerseExoPlayerView(
                context = context,
                activityProvider = activityProvider,
                messenger = messenger,
                viewId = viewId,
            )
        }
    }
}
