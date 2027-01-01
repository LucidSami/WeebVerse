package com.weebverse.extension_bridge

import android.app.Activity
import android.content.Context
import android.util.Log
import dalvik.system.DexClassLoader
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.EventChannel.EventSink as MethodEventSink
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.MethodChannel.Result as MethodResult
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.isActive
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import android.net.Uri
import java.io.File
import java.io.FileOutputStream
import java.io.InputStream
import java.lang.reflect.Method
import java.lang.reflect.Proxy
import java.lang.reflect.InvocationHandler

class WeebVerseExtensionBridgePlugin : FlutterPlugin, ActivityAware {

    private val TAG = "WeebVerseRuntimeBridge"
    private val exceptionHandler = kotlinx.coroutines.CoroutineExceptionHandler { _, throwable ->
        Log.e(TAG, "Uncaught bridge coroutine error: ${throwable.message}", throwable)
    }
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO + exceptionHandler)

    private lateinit var runtimeBridgeChannel: MethodChannel
    private lateinit var aniyomiChannel: MethodChannel
    private lateinit var cloudStreamChannel: MethodChannel
    private lateinit var videoStreamEventChannel: EventChannel
    private lateinit var aniyomiVideoStreamEventChannel: EventChannel
    private lateinit var loggingChannel: MethodChannel
    private lateinit var legacyLoggerChannel: MethodChannel
    private lateinit var legacyNetworkChannel: MethodChannel

    private var context: Context? = null
    private var activity: Activity? = null

    private var runtimeBridge: Any? = null
    private var bridgeClass: Class<*>? = null
    private var videoStreamJob: kotlinx.coroutines.Job? = null
    private var aniyomiVideoStreamJob: kotlinx.coroutines.Job? = null
    
    private var currentVideoStreamToken: String? = null
    private var currentVideoStreamUrl: String? = null
    private var currentVideoStreamActive: java.util.concurrent.atomic.AtomicBoolean? = null
    private var currentAniyomiVideoStreamToken: String? = null
    private var currentAniyomiVideoStreamUrl: String? = null
    private var currentAniyomiVideoStreamActive: java.util.concurrent.atomic.AtomicBoolean? = null
    private var isDevLoad: Boolean = false
    private var pluginBinding: FlutterPlugin.FlutterPluginBinding? = null
    private var loadedApkLength: Long = 0L

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        pluginBinding = binding
        context = binding.applicationContext

        runtimeBridgeChannel = MethodChannel(binding.binaryMessenger, "weebverseRuntimeBridge")
        runtimeBridgeChannel.setMethodCallHandler { call, result -> handleWeebVerse(call, result) }

        aniyomiChannel = MethodChannel(binding.binaryMessenger, "aniyomiExtensionBridge")
        aniyomiChannel.setMethodCallHandler { call, result -> handleAniyomi(call, result) }

        cloudStreamChannel = MethodChannel(binding.binaryMessenger, "cloudstreamExtensionBridge")
        cloudStreamChannel.setMethodCallHandler { call, result -> handleCloudStream(call, result) }

        legacyLoggerChannel = MethodChannel(binding.binaryMessenger, "flutterKotlinBridge.logger")
        legacyLoggerChannel.setMethodCallHandler { call, result -> result.success(null) }

        legacyNetworkChannel = MethodChannel(binding.binaryMessenger, "flutterKotlinBridge.network")
        legacyNetworkChannel.setMethodCallHandler { call, result -> result.success(null) }

        videoStreamEventChannel = EventChannel(binding.binaryMessenger, "cloudstreamExtensionBridge/videoStream")
        videoStreamEventChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: MethodEventSink?) {
                val args = arguments as? Map<*, *>
                val epMap = args?.let { toMapArg(it["episode"]) } ?: emptyMap()
                val apiName = (args?.get("apiName") as? String)
                    ?: (args?.get("sourceId") as? String)
                val url = (args?.get("url") as? String)
                    ?: (epMap["url"] as? String)
                if (args == null || apiName == null || url == null) {
                    events?.endOfStream()
                    return
                }
                val sessionToken = ((args["parameters"] as? Map<*, *>)?.get("token") as? String)
                    ?: (args["token"] as? String)
                    ?: "cs_${System.nanoTime()}"
                val params = (args["parameters"] as? Map<String, Any?>)?.toMutableMap() ?: mutableMapOf()
                if (args.containsKey("token")) {
                    params["token"] = args["token"]
                }
                handleVideoStream(apiName, url, params, events, sessionToken)
            }
            override fun onCancel(arguments: Any?) {
                val cancelArgs = arguments as? Map<*, *>
                val cancelToken = ((cancelArgs?.get("parameters") as? Map<*, *>)?.get("token") as? String)
                    ?: (cancelArgs?.get("token") as? String)
                if (cancelToken != null && currentVideoStreamToken != null && cancelToken != currentVideoStreamToken) {
                    scope.launch {
                        try { call("cancelRequest", cancelToken) } catch (_: Throwable) {}
                    }
                    return
                }
                val oldToken = currentVideoStreamToken
                currentVideoStreamToken = null
                currentVideoStreamUrl = null
                currentVideoStreamActive?.set(false)
                currentVideoStreamActive = null
                videoStreamJob?.cancel()
                videoStreamJob = null
                if (oldToken != null) {
                    scope.launch {
                        try { call("cancelRequest", oldToken) } catch (_: Throwable) {}
                    }
                }
            }
        })

        aniyomiVideoStreamEventChannel = EventChannel(binding.binaryMessenger, "aniyomiExtensionBridge/videoStream")
        aniyomiVideoStreamEventChannel.setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: MethodEventSink?) {
                val args = arguments as? Map<*, *>
                val sourceId = args?.get("sourceId") as? String
                if (args == null || sourceId == null) {
                    events?.endOfStream()
                    return
                }
                val epMap = toMapArg(args["episode"]).toMutableMap()
                if (epMap.isEmpty()) {
                    epMap["url"] = args["url"] ?: ""
                    epMap["name"] = args["name"] ?: ""
                }
                val sessionToken = ((args["parameters"] as? Map<*, *>)?.get("token") as? String)
                    ?: (args["token"] as? String)
                    ?: "ani_${System.nanoTime()}"
                val params = (args["parameters"] as? Map<String, Any?>)?.toMutableMap() ?: mutableMapOf()
                if (args.containsKey("token")) {
                    params["token"] = args["token"]
                }
                handleAniyomiVideoStream(sourceId, epMap, params, events, sessionToken)
            }
            override fun onCancel(arguments: Any?) {
                val cancelArgs = arguments as? Map<*, *>
                val cancelToken = ((cancelArgs?.get("parameters") as? Map<*, *>)?.get("token") as? String)
                    ?: (cancelArgs?.get("token") as? String)
                if (cancelToken != null && currentAniyomiVideoStreamToken != null && cancelToken != currentAniyomiVideoStreamToken) {
                    scope.launch {
                        try { call("cancelRequest", cancelToken) } catch (_: Throwable) {}
                    }
                    return
                }
                val oldToken = currentAniyomiVideoStreamToken
                currentAniyomiVideoStreamToken = null
                currentAniyomiVideoStreamUrl = null
                currentAniyomiVideoStreamActive?.set(false)
                currentAniyomiVideoStreamActive = null
                aniyomiVideoStreamJob?.cancel()
                aniyomiVideoStreamJob = null
                if (oldToken != null) {
                    scope.launch {
                        try { call("cancelRequest", oldToken) } catch (_: Throwable) {}
                    }
                }
            }
        })

        loggingChannel = MethodChannel(binding.binaryMessenger, "weebverseBridgeLogger")
        loggingChannel.setMethodCallHandler { call, result ->
            if (call.method == "ready") {
                flutterReady = true
                logQueue.forEach { logMap ->
                    try {
                        loggingChannel.invokeMethod("log", logMap)
                    } catch (e: Exception) {}
                }
                logQueue.clear()
                result.success(null)
            } else {
                result.notImplemented()
            }
        }

        scope.launch {
            ensureBridgeLoaded()
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        pluginBinding = null
        runtimeBridgeChannel.setMethodCallHandler(null)
        aniyomiChannel.setMethodCallHandler(null)
        cloudStreamChannel.setMethodCallHandler(null)
        legacyLoggerChannel.setMethodCallHandler(null)
        legacyNetworkChannel.setMethodCallHandler(null)
        videoStreamEventChannel.setStreamHandler(null)
        aniyomiVideoStreamEventChannel.setStreamHandler(null)
        videoStreamJob?.cancel()
        aniyomiVideoStreamJob?.cancel()
        scope.cancel()
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding.activity
        pushActivityToHost(binding.activity)
    }

    override fun onDetachedFromActivityForConfigChanges() {
        activity = null
        pushActivityToHost(null)
    }

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) {
        activity = binding.activity
        pushActivityToHost(binding.activity)
    }

    override fun onDetachedFromActivity() {
        activity = null
        pushActivityToHost(null)
    }

    private fun pushActivityToHost(act: Activity?) {
        if (runtimeBridge == null) return
        scope.launch {
            try {
                call("setActivity", act)
            } catch (_: Throwable) {}
        }
    }

    private val safetyPrefsName = "weebverse_cs_safety"
    private val quarantinedKey = "quarantined_plugins"
    private val lastAppUpdateKey = "last_app_update_time"
    @Volatile
    private var crashLoopChecked = false

    private fun loadingMarkerFile(ctx: Context): File = File(ctx.filesDir, "cs_loading_plugin.txt")

    private fun quarantinePluginPath(ctx: Context, pluginPath: String) {
        if (pluginPath.isBlank()) return
        try {
            val prefs = ctx.getSharedPreferences(safetyPrefsName, Context.MODE_PRIVATE)
            val updated = (prefs.getStringSet(quarantinedKey, emptySet()) ?: emptySet()).toMutableSet()
            updated.add(pluginPath)
            prefs.edit().putStringSet(quarantinedKey, updated).commit()
        } catch (t: Throwable) {
            Log.w(TAG, "Failed persisting quarantined plugin $pluginPath: ${t.message}")
        }
        try {
            val f = File(pluginPath)
            if (f.exists()) {
                f.setWritable(true)
                val disabled = File("$pluginPath.disabled")
                if (disabled.exists()) {
                    disabled.setWritable(true)
                    disabled.delete()
                }
                if (!f.renameTo(disabled)) {
                    f.delete()
                }
            }
        } catch (t: Throwable) {
            Log.w(TAG, "Failed disabling quarantined plugin $pluginPath: ${t.message}")
        }
    }

    private fun isPluginQuarantined(ctx: Context, pluginPath: String): Boolean {
        return try {
            val prefs = ctx.getSharedPreferences(safetyPrefsName, Context.MODE_PRIVATE)
            (prefs.getStringSet(quarantinedKey, emptySet()) ?: emptySet()).contains(pluginPath)
        } catch (_: Throwable) {
            false
        }
    }

    private fun clearPluginQuarantine(ctx: Context, pluginPath: String) {
        try {
            val prefs = ctx.getSharedPreferences(safetyPrefsName, Context.MODE_PRIVATE)
            val existing = prefs.getStringSet(quarantinedKey, emptySet()) ?: emptySet()
            if (existing.contains(pluginPath)) {
                val updated = existing.toMutableSet().apply { remove(pluginPath) }
                prefs.edit().putStringSet(quarantinedKey, updated).commit()
            }
        } catch (_: Throwable) {}
    }

    private fun purgeStaleOatDirs(ctx: Context) {
        try {
            val appFlutter = File(ctx.applicationInfo.dataDir, "app_flutter")
            val roots = listOf(
                File(ctx.filesDir, "Plugins"),
                File(appFlutter, "cloudstream_plugins"),
                File(appFlutter, "cloudstream_plugins/movie"),
            )
            for (root in roots) {
                if (!root.exists()) continue
                root.walkBottomUp().forEach { entry ->
                    if (entry.isDirectory && entry.name == "oat") {
                        runCatching { entry.deleteRecursively() }
                    }
                }
            }
        } catch (t: Throwable) {
            Log.w(TAG, "Failed purging stale oat caches: ${t.message}")
        }
    }

    @Synchronized
    private fun reconcilePluginSafetyOnStartup(ctx: Context) {
        if (crashLoopChecked) return
        crashLoopChecked = true

        // If the previous process died while loading a plugin (SIGSEGV / OOM / ANR / main crash),
        // quarantine it immediately so the app always opens cleanly.
        val marker = loadingMarkerFile(ctx)
        if (marker.exists()) {
            val crashedPath = try { marker.readText().trim() } catch (_: Throwable) { "" }
            runCatching { marker.delete() }
            if (crashedPath.isNotEmpty()) {
                Log.e(TAG, "Detected crash during previous plugin load; quarantining: $crashedPath")
                quarantinePluginPath(ctx, crashedPath)
            }
        }

        // Purge stale ART oat/vdex caches after app updates (prevents SIGSEGV).
        try {
            val updateTime = ctx.packageManager.getPackageInfo(ctx.packageName, 0).lastUpdateTime
            val prefs = ctx.getSharedPreferences(safetyPrefsName, Context.MODE_PRIVATE)
            val prevUpdateTime = prefs.getLong(lastAppUpdateKey, -1L)
            if (prevUpdateTime != updateTime) {
                purgeStaleOatDirs(ctx)
                prefs.edit().putLong(lastAppUpdateKey, updateTime).commit()
            }
        } catch (_: Throwable) {}
    }

    private fun writeLoadingMarkerSync(ctx: Context, pluginPath: String) {
        try {
            val marker = loadingMarkerFile(ctx)
            marker.parentFile?.mkdirs()
            FileOutputStream(marker).use { fos ->
                fos.write(pluginPath.toByteArray(Charsets.UTF_8))
                fos.flush()
                runCatching { fos.fd.sync() }
            }
        } catch (t: Throwable) {
            Log.w(TAG, "Failed writing plugin loading marker: ${t.message}")
        }
    }

    @Synchronized
    private fun ensureBridgeLoaded(): Boolean {
        if (runtimeBridge != null && loadedApkLength != 15538693L) return true
        val ctx = effectiveContext() ?: return false
        reconcilePluginSafetyOnStartup(ctx)

        // Purge any obsolete cached APKs (specifically the 15538693-byte broken one)
        try {
            val filesDir = ctx.filesDir
            filesDir.listFiles()?.forEach { file ->
                if (file.name.startsWith("weebverse_runtime_") && (file.name.contains("15538693") || file.length() == 15538693L)) {
                    Log.i(TAG, "Purging obsolete runtime APK: ${file.name}")
                    file.delete()
                }
            }
        } catch (_: Exception) {}

        val assetCandidates = mutableListOf<String>()
        try {
            pluginBinding?.flutterAssets?.getAssetFilePathByName("assets/runtime/weebverse_runtime_host.apk")?.let {
                assetCandidates.add(it)
            }
        } catch (_: Exception) {}
        assetCandidates.add("flutter_assets/assets/runtime/weebverse_runtime_host.apk")
        assetCandidates.add("assets/runtime/weebverse_runtime_host.apk")

        for (assetPath in assetCandidates) {
            try {
                val targetApk = File(ctx.filesDir, "weebverse_runtime_host.apk")
                val appUpdateTime = try {
                    ctx.packageManager.getPackageInfo(ctx.packageName, 0).lastUpdateTime
                } catch (_: Exception) { 0L }
                val assetLength = try {
                    ctx.assets.openFd(assetPath).use { it.length }
                } catch (_: Throwable) { -1L }

                val alreadyUpToDate = targetApk.exists() &&
                    targetApk.length() > 5 * 1024 * 1024 &&
                    targetApk.length() != 15538693L &&
                    targetApk.canRead() &&
                    targetApk.lastModified() >= appUpdateTime &&
                    (assetLength <= 0L || targetApk.length() == assetLength)

                if (!alreadyUpToDate) {
                    val tmp = File(ctx.filesDir, "weebverse_runtime_host.apk.tmp")
                    if (tmp.exists()) {
                        tmp.setWritable(true)
                        tmp.delete()
                    }
                    ctx.assets.open(assetPath).use { input ->
                        FileOutputStream(tmp).use { output ->
                            input.copyTo(output)
                        }
                    }
                    if (tmp.exists() && tmp.length() > 5 * 1024 * 1024) {
                        val shouldUpdate = !targetApk.exists() ||
                                           targetApk.length() != tmp.length() ||
                                           targetApk.lastModified() < appUpdateTime ||
                                           !targetApk.canRead()

                        if (shouldUpdate) {
                            if (targetApk.exists()) {
                                targetApk.setWritable(true)
                                targetApk.delete()
                            }
                            val renamed = tmp.renameTo(targetApk)
                            if (!renamed) {
                                tmp.inputStream().use { input ->
                                    FileOutputStream(targetApk).use { output ->
                                        input.copyTo(output)
                                    }
                                }
                                tmp.setWritable(true)
                                tmp.delete()
                            }
                            targetApk.setReadOnly()

                            // Delete any old cached APKs and dex caches so fresh classes are loaded
                            ctx.filesDir.listFiles()?.forEach { file ->
                                if (file.name != "weebverse_runtime_host.apk" &&
                                    file.name.startsWith("weebverse_runtime_") &&
                                    file.name.endsWith(".apk")) {
                                    file.setWritable(true)
                                    file.delete()
                                }
                            }
                            ctx.cacheDir.listFiles()?.forEach { file ->
                                if (file.isDirectory && (file.name.startsWith("weebverse_dex_") || file.name.startsWith("weebverse_libs_"))) {
                                    file.deleteRecursively()
                                }
                            }
                            try {
                                val codeCache = File(ctx.codeCacheDir, "runtime_opt")
                                if (codeCache.exists()) codeCache.deleteRecursively()
                            } catch (_: Exception) {}

                            Log.i(TAG, "Updated runtime host from asset $assetPath to ${targetApk.absolutePath}")
                        } else {
                            tmp.setWritable(true)
                            tmp.delete()
                        }
                    }
                }
                if (targetApk.exists() && targetApk.length() > 5 * 1024 * 1024 && targetApk.length() != 15538693L) {
                    if (loadWeebVerseRuntimeHost(targetApk.absolutePath)) {
                        return true
                    }
                }
            } catch (e: Exception) {
                Log.d(TAG, "Asset $assetPath could not be loaded: ${e.message}")
            }
        }

        try {
            val filesDir = ctx.filesDir
            val cachedApks = filesDir.listFiles()?.filter {
                ((it.name.startsWith("weebverse_runtime_") && it.name.endsWith(".apk")) || it.name == "weebverse_runtime_host.apk") &&
                it.length() != 15538693L && !it.name.contains("15538693")
            }?.sortedByDescending { it.lastModified() }

            if (!cachedApks.isNullOrEmpty()) {
                for (cachedApk in cachedApks) {
                    if (cachedApk.exists() && cachedApk.length() > 5 * 1024 * 1024) {
                        Log.i(TAG, "Attempting load from cached runtime host APK: ${cachedApk.absolutePath}")
                        if (loadWeebVerseRuntimeHost(cachedApk.absolutePath)) {
                            return true
                        }
                    }
                }
            }
        } catch (e: Exception) {
            Log.e(TAG, "Error checking cached runtime host: ${e.message}")
        }

        return runtimeBridge != null
    }

    @Synchronized
    private fun loadWeebVerseRuntimeHost(apkPath: String, settingsMap: Map<String, Any?>? = null): Boolean {
        Log.i(TAG, "loadWeebVerseRuntimeHost called with: $apkPath")
        val ctx = context ?: run {
            Log.e(TAG, "loadWeebVerseRuntimeHost: context is null")
            return false
        }

        var currentCacheApk: File? = null
        val originalApk = File(apkPath)

        return try {
            if (originalApk.length() == 15538693L) {
                Log.w(TAG, "Rejecting obsolete runtime APK with length 15538693")
                originalApk.delete()
                return false
            }

            runtimeBridge = null
            bridgeClass = null

            if (!originalApk.exists()) {
                Log.e(TAG, "APK does not exist at path: $apkPath")
                return false
            }

            try {
                java.util.zip.ZipFile(originalApk).use { zip ->
                    if (zip.getEntry("classes.dex") == null) {
                        Log.e(TAG, "originalApk is missing classes.dex")
                        if (originalApk.name == "weebverse_runtime_host.apk") {
                            originalApk.delete()
                        }
                        return false
                    }
                }
            } catch (ze: Throwable) {
                Log.e(TAG, "originalApk is not a valid zip archive: ${ze.message}")
                if (originalApk.name == "weebverse_runtime_host.apk") {
                    originalApk.delete()
                }
                return false
            }

            val appUpdateTime = try {
                ctx.packageManager.getPackageInfo(ctx.packageName, 0).lastUpdateTime
            } catch (_: Exception) { 0L }

            val cacheApkName = "weebverse_runtime_${originalApk.length()}_${originalApk.lastModified()}.apk"
            val cacheApk = File(ctx.filesDir, cacheApkName)
            currentCacheApk = cacheApk

            val isCacheValid = cacheApk.exists() && 
                               cacheApk.length() == originalApk.length() && 
                               cacheApk.lastModified() >= appUpdateTime

            if (!isCacheValid) {
                Log.i(TAG, "Creating new cached APK: $cacheApkName")
                ctx.filesDir.listFiles()?.forEach { file ->
                    if (file.absolutePath != originalApk.absolutePath &&
                        file.name != "weebverse_runtime_host.apk" &&
                        file.name.startsWith("weebverse_runtime_") &&
                        file.name.endsWith(".apk")) {
                        Log.d(TAG, "Deleting old cached APK: ${file.name}")
                        file.setWritable(true)
                        file.delete()
                    }
                }

                originalApk.inputStream().use { input ->
                    FileOutputStream(cacheApk).use { output ->
                        input.copyTo(output)
                    }
                }
                cacheApk.setReadOnly()
            } else {
                Log.i(TAG, "Using existing cached APK: $cacheApkName")
                cacheApk.setReadOnly()
            }

            ctx.cacheDir.listFiles()?.forEach { child ->
                if (child.name.startsWith("weebverse_dex_") || child.name.startsWith("weebverse_libs_")) {
                    try { child.deleteRecursively() } catch (_: Throwable) {}
                }
            }

            val optimizedDir = File(ctx.cacheDir, "weebverse_dex_${System.currentTimeMillis()}")
            optimizedDir.mkdirs()

            val libsDir = File(ctx.cacheDir, "weebverse_libs_${System.currentTimeMillis()}")
            libsDir.mkdirs()

            try {
                java.util.zip.ZipFile(cacheApk).use { zip ->
                    val abisList = if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.M && android.os.Process.is64Bit()) {
                        android.os.Build.SUPPORTED_64_BIT_ABIS.ifEmpty { android.os.Build.SUPPORTED_ABIS }
                    } else if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.M) {
                        android.os.Build.SUPPORTED_32_BIT_ABIS.ifEmpty { android.os.Build.SUPPORTED_ABIS }
                    } else {
                        android.os.Build.SUPPORTED_ABIS
                    }
                    var selectedAbi: String? = null
                    
                    for (abi in abisList) {
                        val prefix = "lib/$abi/"
                        var found = false
                        val entriesEnum = zip.entries()
                        while (entriesEnum.hasMoreElements()) {
                            val entry = entriesEnum.nextElement()
                            if (entry.name.startsWith(prefix) && entry.name.endsWith(".so")) {
                                found = true
                                break
                            }
                        }
                        if (found) {
                            selectedAbi = abi
                            break
                        }
                    }

                    if (selectedAbi != null) {
                        Log.i(TAG, "Extracting native libraries for ABI: $selectedAbi")
                        val prefix = "lib/$selectedAbi/"
                        val entriesEnum = zip.entries()
                        while (entriesEnum.hasMoreElements()) {
                            val entry = entriesEnum.nextElement()
                            if (entry.name.startsWith(prefix) && entry.name.endsWith(".so")) {
                                val libName = entry.name.substringAfterLast('/')
                                val outFile = File(libsDir, libName)
                                zip.getInputStream(entry).use { input ->
                                    FileOutputStream(outFile).use { output ->
                                        input.copyTo(output)
                                    }
                                }
                                outFile.setReadable(true, false)
                                outFile.setExecutable(true, false)
                                outFile.setWritable(false)
                            }
                        }
                    }
                }
            } catch (e: Exception) {
                Log.e(TAG, "Failed to extract native libraries: ${e.message}", e)
            }

            val loader = ChildFirstClassLoader(
                cacheApk.absolutePath,
                optimizedDir.absolutePath,
                libsDir.absolutePath,
                ctx.classLoader!!
            )

            bridgeClass = loader.loadClass("com.weebverse.runtimehost.RuntimeBridge")
            runtimeBridge = bridgeClass!!.getField("INSTANCE").get(null)
            
            try {
                val loggerClass = loader.loadClass("com.weebverse.runtimehost.Logger")
                val setLogCallbackMethod = loggerClass.getMethod("setLogCallback", Any::class.java, Method::class.java)
                val ourLogMethod = WeebVerseExtensionBridgePlugin::class.java.getMethod(
                    "logFromHost",
                    String::class.java,
                    String::class.java,
                    String::class.java
                )
                setLogCallbackMethod.invoke(null, this, ourLogMethod)
            } catch (e: Throwable) {
                Log.e(TAG, "Failed to register Logger callback: ${e.message}")
            }

            Log.i(TAG, "WeebVerse Runtime Bridge initialized successfully")
            
            try {
                call("initialize", ctx, settingsMap)
                activity?.let { act ->
                    try { call("setActivity", act) } catch (_: Throwable) {}
                }
            } catch (e: Throwable) {
                Log.e(TAG, "Failed to initialize RuntimeBridge: ${e.message}")
            }

            loadedApkLength = originalApk.length()
            true
        } catch (e: Throwable) {
            Log.e(TAG, "Failed to load Runtime Host APK: ${e.message}")
            false
        }
    }

    private fun handleWeebVerse(call: MethodCall, result: MethodResult) {
        when (call.method) {
            "getAbi" -> {
                val primaryAbi = android.os.Build.SUPPORTED_ABIS.firstOrNull() ?: "arm64-v8a"
                result.success(primaryAbi)
            }
            "loadWeebVerseRuntimeHost" -> {
                val path = call.argument<String>("path")
                val settingsMap = call.argument<Map<String, Any?>>("settings")
                if (path == null) {
                    result.error("INVALID_ARG", "Path cannot be null", null)
                    return
                }
                scope.launch {
                    val originalApk = File(path)
                    val needsReload = runtimeBridge == null || loadedApkLength != originalApk.length() || loadedApkLength == 15538693L
                    val success = if (!needsReload) true else loadWeebVerseRuntimeHost(path, settingsMap)
                    withContext(Dispatchers.Main) {
                        result.success(success)
                    }
                }
            }
            "getTorrServerBinaryPath" -> {
                val ctx = effectiveContext()
                val nativeDir = ctx?.applicationInfo?.nativeLibraryDir
                if (nativeDir != null) {
                    val libFile = File(nativeDir, "libtorrserver.so")
                    if (libFile.exists()) {
                        result.success(libFile.absolutePath)
                        return
                    }
                }
                result.success(null)
            }
            "isLoaded" -> {
                result.success(runtimeBridge != null)
            }
            "cancelRequest" -> {
                val token = call.argument<String>("token")
                if (token == null) {
                    result.error("INVALID_ARG", "Token cannot be null", null)
                    return
                }
                scope.launch {
                    try {
                        val res = call("cancelRequest", token) as? Boolean ?: false
                        withContext(Dispatchers.Main) {
                            result.success(res)
                        }
                    } catch (e: Throwable) {
                        sendError(result, "cancelRequest", e)
                    }
                }
            }
            "setCookies" -> {
                val url = call.argument<String>("url")
                val cookieString = call.argument<String>("cookies") ?: call.argument<String>("cookieString")
                if (url.isNullOrBlank() || cookieString.isNullOrBlank()) {
                    result.error("INVALID_ARG", "url and cookies are required", null)
                    return
                }
                try {
                    val mgr = android.webkit.CookieManager.getInstance()
                    mgr.setAcceptCookie(true)
                    val parsedUri = android.net.Uri.parse(url)
                    val host = parsedUri.host
                    val scheme = parsedUri.scheme?.takeIf { it.isNotBlank() } ?: "https"
                    val targetOrigin = if (!host.isNullOrBlank()) "$scheme://$host" else url
                    val rawCookies = cookieString.split(";").map { it.trim() }.filter { it.isNotEmpty() }
                    for (cookie in rawCookies) {
                        val normalizedCookie = if (cookie.contains("path=", ignoreCase = true)) {
                            cookie
                        } else {
                            "$cookie; Path=/"
                        }
                        mgr.setCookie(targetOrigin, normalizedCookie)
                    }
                    mgr.flush()
                    result.success(null)
                } catch (e: Exception) {
                    result.error("COOKIE_ERROR", e.message, null)
                }
            }
            "setUserAgent" -> {
                val url = call.argument<String>("url")
                val userAgent = call.argument<String>("userAgent")
                if (userAgent.isNullOrBlank()) {
                    result.error("INVALID_ARG", "userAgent is required", null)
                    return
                }
                try {
                    if (url.isNullOrBlank()) {
                        System.setProperty("weebverse.ua.default", userAgent)
                    } else {
                        val host = android.net.Uri.parse(url).host?.takeIf { it.isNotBlank() } ?: url
                        System.setProperty("weebverse.ua.$host", userAgent)
                        if (host.startsWith("www.")) {
                            System.setProperty("weebverse.ua.${host.removePrefix("www.")}", userAgent)
                        }
                        val parts = host.split(".")
                        if (parts.size > 2) {
                            val parentDomain = parts.drop(1).joinToString(".")
                            if (parentDomain.contains(".")) {
                                System.setProperty("weebverse.ua.$parentDomain", userAgent)
                            }
                        }
                    }
                    result.success(null)
                } catch (e: Exception) {
                    result.error("UA_ERROR", e.message, null)
                }
            }
            "setDns" -> {
                val mode = call.argument<String>("mode")
                val url = call.argument<String>("url")
                val ip = call.argument<String>("ip")
                try {
                    call("setDns", mode, url, ip)
                    result.success(true)
                } catch (e: Exception) {
                    result.error("DNS_ERROR", e.message, null)
                }
            }
            "clearCookies" -> {
                val url = call.argument<String>("url")
                try {
                    val mgr = android.webkit.CookieManager.getInstance()
                    if (url.isNullOrBlank()) {
                        mgr.removeAllCookies(null)
                        mgr.flush()
                    } else {
                        val host = android.net.Uri.parse(url).host ?: url
                        val hostUrl = if (url.startsWith("http")) url else "https://$host"
                        listOf(hostUrl, "https://$host", "https://www.$host").forEach { targetUrl ->
                            val cookies = mgr.getCookie(targetUrl)
                            if (!cookies.isNullOrEmpty()) {
                                cookies.split(";").map { it.trim() }.filter { it.isNotEmpty() }.forEach { cookie ->
                                    val name = cookie.substringBefore("=").trim()
                                    if (name.isNotEmpty()) {
                                        mgr.setCookie(targetUrl, "$name=; Max-Age=0; path=/")
                                        mgr.setCookie(targetUrl, "$name=; Max-Age=0; path=/; domain=.$host")
                                        mgr.setCookie(targetUrl, "$name=; Max-Age=0; path=/; domain=$host")
                                    }
                                }
                            }
                        }
                        mgr.flush()
                        System.clearProperty("weebverse.ua.$host")
                        if (host.startsWith("www.")) {
                            System.clearProperty("weebverse.ua.${host.removePrefix("www.")}")
                        }
                        val parts = host.split(".")
                        if (parts.size > 2) {
                            val parentDomain = parts.drop(1).joinToString(".")
                            if (parentDomain.contains(".")) {
                                System.clearProperty("weebverse.ua.$parentDomain")
                            }
                        }
                    }
                    result.success(null)
                } catch (e: Exception) {
                    result.error("COOKIE_ERROR", e.message, null)
                }
            }
            "clearCache" -> {
                try {
                    val ctx = effectiveContext() ?: context
                    if (ctx != null) {
                        File(ctx.externalCacheDir ?: ctx.cacheDir, "network_cache").deleteRecursively()
                        File(ctx.cacheDir, "manga_pages_cache").deleteRecursively()
                    }
                    result.success(null)
                } catch (e: Exception) {
                    result.error("CACHE_ERROR", e.message, null)
                }
            }
            else -> result.notImplemented()
        }
    }

    @Suppress("UNCHECKED_CAST")
    private fun handleAniyomi(call: MethodCall, result: MethodResult) {
        if (!ensureLoaded(result)) return
        val ctx = effectiveContext() ?: return result.error("NO_CTX", "No context", null)

        scope.launch {
            try {
                val res: Any? = when (call.method) {
                    "loadPlugin" -> {
                        // Return true safely for backwards compatibility with callers
                        true
                    }
                    "getInstalledAnimeExtensions" -> {
                        val path = call.arguments as? String?
                        val effectivePath = if (path.isNullOrBlank()) null else path
                        call("getInstalledAnimeExtensions", ctx, effectivePath)
                    }
                    "getInstalledMangaExtensions" -> {
                        val path = call.arguments as? String?
                        val effectivePath = if (path.isNullOrBlank()) null else path
                        call("getInstalledMangaExtensions", ctx, effectivePath)
                    }
                    "installSourceInternal" -> {
                        val apkPath = call.argument<String>("apkPath")
                            ?: (call.arguments as? Map<*, *>)?.get("apkPath") as? String
                        val isAnime = (call.argument<Boolean>("isAnime")
                            ?: (call.arguments as? Map<*, *>)?.get("isAnime") as? Boolean) ?: true
                        if (apkPath.isNullOrBlank()) {
                            withContext(Dispatchers.Main) {
                                result.error("INVALID_ARG", "apkPath is required", null)
                            }
                            return@launch
                        }
                        val success = installSourceInternal(ctx, apkPath, isAnime)
                        withContext(Dispatchers.Main) { result.success(success) }
                        return@launch
                    }
                    "uninstallSourceInternal" -> {
                        val packageName = call.argument<String>("packageName")
                            ?: (call.arguments as? Map<*, *>)?.get("packageName") as? String
                        val isAnime = (call.argument<Boolean>("isAnime")
                            ?: (call.arguments as? Map<*, *>)?.get("isAnime") as? Boolean) ?: true
                        if (packageName.isNullOrBlank()) {
                            withContext(Dispatchers.Main) {
                                result.error("INVALID_ARG", "packageName is required", null)
                            }
                            return@launch
                        }
                        val success = uninstallSourceInternal(ctx, packageName, isAnime)
                        withContext(Dispatchers.Main) { result.success(success) }
                        return@launch
                    }
                    "getPopular" -> {
                        val args = call.arguments as Map<*, *>
                        call("aniyomiGetPopular", ctx,
                            args["sourceId"] as String,
                            args["isAnime"] as Boolean,
                            args["page"] as Int,
                            args["parameters"] as? Map<String, Any?>)
                    }
                    "getLatestUpdates" -> {
                        val args = call.arguments as Map<*, *>
                        call("aniyomiGetLatestUpdates", ctx,
                            args["sourceId"] as String,
                            args["isAnime"] as Boolean,
                            args["page"] as Int,
                            args["parameters"] as? Map<String, Any?>)
                    }
                    "search" -> {
                        val args = call.arguments as Map<*, *>
                        call("aniyomiSearch", ctx,
                            args["sourceId"] as String,
                            args["isAnime"] as Boolean,
                            args["query"] as String,
                            args["page"] as Int,
                            args["filters"] as? List<*>,
                            args["parameters"] as? Map<String, Any?>)
                    }
                    "getFilterList" -> {
                        val args = call.arguments as Map<*, *>
                        call("aniyomiGetFilterList", ctx,
                            args["sourceId"] as String,
                            args["isAnime"] as Boolean)
                    }
                    "getDetail", "getDetails" -> {
                        val args = call.arguments as Map<*, *>
                        val mediaMap = mutableMapOf<String, Any?>()
                        val rawMap = toMapArg(args["media"])
                        if (rawMap.isNotEmpty()) {
                            mediaMap.putAll(rawMap)
                        } else {
                            mediaMap["title"] = args["title"] ?: ""
                            mediaMap["url"] = args["url"] ?: ""
                        }

                        call("aniyomiGetDetail", ctx,
                            args["sourceId"] as String,
                            args["isAnime"] as Boolean,
                            mediaMap,
                            args["parameters"] as? Map<String, Any?>)
                    }
                    "getVideoList" -> {
                        val args = call.arguments as Map<*, *>
                        val epMap = toMapArg(args["episode"])
                        val ep = if (epMap.isNotEmpty()) epMap else mapOf(
                            "url" to (args["url"] ?: ""),
                            "name" to (args["name"] ?: "")
                        )
                        call("aniyomiGetVideoList", ctx,
                            args["sourceId"] as String,
                            args["isAnime"] as? Boolean ?: true,
                            ep,
                            args["parameters"] as? Map<String, Any?>)
                    }
                    "stopHttpServer" -> {
                        val args = call.arguments as Map<*, *>
                        call("aniyomiStopHttpServer", ctx,
                            args["sourceId"] as String,
                            args["isAnime"] as Boolean)
                    }
                    "getImageBytes" -> {
                        val args = call.arguments as Map<*, *>
                        call("aniyomiGetImageBytes", ctx,
                            args["sourceId"] as String,
                            args["isAnime"] as Boolean,
                            args["url"] as String)
                    }
                    "getPageList" -> {
                        val args = call.arguments as Map<*, *>
                        val epMap = toMapArg(args["episode"])
                        val ep = if (epMap.isNotEmpty()) epMap else mapOf(
                            "url" to (args["url"] ?: ""),
                            "name" to (args["name"] ?: "")
                        )
                        call("aniyomiGetPageList", ctx,
                            args["sourceId"] as String,
                            args["isAnime"] as? Boolean ?: false,
                            ep,
                            args["parameters"] as? Map<String, Any?>)
                    }
                    "getPreference" -> {
                        val args = call.arguments as? Map<*, *>
                        val sourceId = args?.get("sourceId") as? String ?: ""
                        val isAnime = args?.get("isAnime") as? Boolean ?: true
                        if (sourceId.isBlank()) {
                            emptyList<Map<String, Any?>>()
                        } else {
                            call("aniyomiGetPreference", ctx, sourceId, isAnime)
                        }
                    }
                    "saveSourcePreference" -> {
                        val args = call.arguments as? Map<*, *>
                        val sourceId = args?.get("sourceId") as? String ?: ""
                        val key = args?.get("key") as? String ?: ""
                        if (sourceId.isBlank() || key.isBlank()) {
                            false
                        } else {
                            val unwrapped = unwrapPreferenceValue(args?.get("value"))
                            call("aniyomiSavePreference", ctx,
                                sourceId,
                                key,
                                args?.get("action") as? String,
                                unwrapped)
                        }
                    }
                    else -> { withContext(Dispatchers.Main) { result.notImplemented() }; return@launch }
                }
                withContext(Dispatchers.Main) { result.success(res) }
            } catch (e: Throwable) {
                sendError(result, "Aniyomi.${call.method}", e)
            }
        }
    }

    @Suppress("UNCHECKED_CAST")
    private fun handleCloudStream(call: MethodCall, result: MethodResult) {
        if (call.method == "initClient") {
            result.success(true)
            return
        }

        scope.launch {
            try {
                if (!ensureBridgeLoaded()) {
                    withContext(Dispatchers.Main) {
                        result.error("BRIDGE_NOT_LOADED", "WeebVerse runtime host failed to load", null)
                    }
                    return@launch
                }
                val ctx = effectiveContext() ?: run {
                    withContext(Dispatchers.Main) {
                        result.error("NO_CTX", "No context", null)
                    }
                    return@launch
                }
                reconcilePluginSafetyOnStartup(ctx)

                val res: Any? = when (call.method) {
                    "initialize" -> {
                        call("initialize", ctx)
                        null
                    }
                    "getRegisteredProviders", "getInstalledExtensions" -> {
                        call("csGetRegisteredProviders")
                    }
                    "getPopular" -> {
                        val args = call.arguments as? Map<*, *>
                        val apiName = (call.argument<String>("apiName")
                            ?: (args?.get("apiName") as? String)
                            ?: (args?.get("sourceId") as? String) ?: "").toString()
                        val page = call.argument<Int>("page")
                            ?: (args?.get("page") as? Int) ?: 1
                        val parameters = call.argument<Map<String, Any?>>("parameters")
                            ?: (args?.get("parameters") as? Map<String, Any?>)
                        call("csGetPopular", ctx, apiName, page, parameters)
                    }
                    "getLatestUpdates" -> {
                        val args = call.arguments as? Map<*, *>
                        val apiName = (call.argument<String>("apiName")
                            ?: (args?.get("apiName") as? String)
                            ?: (args?.get("sourceId") as? String) ?: "").toString()
                        val page = call.argument<Int>("page")
                            ?: (args?.get("page") as? Int) ?: 1
                        val parameters = call.argument<Map<String, Any?>>("parameters")
                            ?: (args?.get("parameters") as? Map<String, Any?>)
                        call("csGetLatestUpdates", ctx, apiName, page, parameters)
                    }
                    "getLoadUrl" -> {
                        val args = call.arguments as? Map<*, *>
                        val apiName = (call.argument<String>("apiName")
                            ?: (args?.get("apiName") as? String)
                            ?: (args?.get("sourceId") as? String) ?: "").toString()
                        val syncName = (call.argument<String>("syncName")
                            ?: (args?.get("syncName") as? String) ?: "").toString()
                        val id = (call.argument<String>("id")
                            ?: (args?.get("id") as? String) ?: "").toString()
                        val sourcePlugin = call.argument<String>("sourcePlugin")
                            ?: (args?.get("sourcePlugin") as? String)
                        call("csGetLoadUrl", ctx, apiName, syncName, id, sourcePlugin)
                    }
                    "loadPlugin" -> {
                        val path = call.argument<String>("path")
                            ?: (call.arguments as? Map<*, *>)?.get("path") as? String
                            ?: return@launch withContext(Dispatchers.Main) {
                                result.error("INVALID_ARG", "path required", null)
                            }
                        val fromInstall = call.argument<Boolean>("fromInstall")
                            ?: ((call.arguments as? Map<*, *>)?.get("fromInstall") as? Boolean)
                            ?: false
                        if (fromInstall) {
                            clearPluginQuarantine(ctx, path)
                        } else if (isPluginQuarantined(ctx, path)) {
                            return@launch withContext(Dispatchers.Main) {
                                result.error(
                                    "PLUGIN_QUARANTINED",
                                    "Plugin was disabled automatically after crashing the app previously.",
                                    null,
                                )
                            }
                        }
                        writeLoadingMarkerSync(ctx, path)
                        val loaded = try {
                            (call("csLoadPlugin", ctx, path) as? Boolean) ?: false
                        } finally {
                            runCatching { loadingMarkerFile(ctx).delete() }
                        }
                        if (!loaded) {
                            val err = try {
                                call("csGetLastLoadError") as? String
                            } catch (_: Throwable) {
                                null
                            }
                            return@launch withContext(Dispatchers.Main) {
                                result.error(
                                    "PLUGIN_LOAD_FAILED",
                                    err ?: "Bridge failed to load plugin",
                                    null,
                                )
                            }
                        }
                        true
                    }
                    "search" -> {
                        val args = call.arguments as? Map<*, *>
                        val query = (call.argument<String>("query")
                            ?: (args?.get("query") as? String) ?: "").toString()
                        val apiName = (call.argument<String>("apiName")
                            ?: (args?.get("apiName") as? String)
                            ?: (args?.get("sourceId") as? String))?.toString()
                        val page = call.argument<Int>("page")
                            ?: (args?.get("page") as? Int) ?: 1
                        val sp = call.argument<String>("sourcePlugin") ?: (args?.get("sourcePlugin") as? String)
                        val baseParams = call.argument<Map<String, Any?>>("parameters")
                            ?: (args?.get("parameters") as? Map<String, Any?>)
                        val parameters = if (sp != null) (baseParams ?: emptyMap()) + ("sourcePlugin" to sp) else baseParams
                        call("csSearch", ctx, query, apiName, page, parameters)
                    }
                    "getDetail", "load" -> {
                        val args = call.arguments as? Map<*, *>
                        val mediaMap = toMapArg(args?.get("media"))
                        val apiName = (call.argument<String>("apiName")
                            ?: (args?.get("apiName") as? String)
                            ?: (args?.get("sourceId") as? String) ?: "").toString()
                        val url = (call.argument<String>("url")
                            ?: (args?.get("url") as? String)
                            ?: (mediaMap["url"] as? String) ?: "").toString()
                        val sp = call.argument<String>("sourcePlugin")
                            ?: (args?.get("sourcePlugin") as? String)
                            ?: (mediaMap["sourcePlugin"] as? String)
                        val baseParams = call.argument<Map<String, Any?>>("parameters")
                            ?: (args?.get("parameters") as? Map<String, Any?>)
                        val parameters = if (sp != null) (baseParams ?: emptyMap()) + ("sourcePlugin" to sp) else baseParams
                        call("csGetDetail", ctx, apiName, url, parameters)
                    }
                    "getVideoList", "loadLinks" -> {
                        val args = call.arguments as? Map<*, *>
                        val epMap = toMapArg(args?.get("episode"))
                        val apiName = (call.argument<String>("apiName")
                            ?: (args?.get("apiName") as? String)
                            ?: (args?.get("sourceId") as? String) ?: "").toString()
                        val url = listOf(
                            call.argument<String>("url"),
                            args?.get("url") as? String,
                            epMap["url"] as? String,
                        ).firstOrNull { !it.isNullOrBlank() } ?: ""
                        val sp = call.argument<String>("sourcePlugin")
                            ?: (args?.get("sourcePlugin") as? String)
                            ?: (epMap["sourcePlugin"] as? String)
                        val baseParams = call.argument<Map<String, Any?>>("parameters")
                            ?: (args?.get("parameters") as? Map<String, Any?>)
                        val parameters = if (sp != null) (baseParams ?: emptyMap()) + ("sourcePlugin" to sp) else baseParams
                        call("csGetVideoList", ctx, apiName, url, parameters)
                    }
                    "deletePlugin" -> {
                        val args = call.arguments as? Map<*, *>
                        val internalName = call.argument<String>("internalName")
                            ?: (args?.get("internalName") as? String)
                        val path = call.argument<String>("path")
                            ?: (args?.get("path") as? String)
                        if (internalName.isNullOrBlank() && path.isNullOrBlank()) {
                            return@launch withContext(Dispatchers.Main) {
                                result.error("INVALID_ARG", "internalName or path required", null)
                            }
                        }
                        call("csUnloadPlugin", internalName ?: "", path)
                        if (!path.isNullOrBlank()) {
                            clearPluginQuarantine(ctx, path)
                            try {
                                val f = File(path)
                                if (f.exists()) {
                                    f.setWritable(true)
                                    f.delete()
                                }
                                val disabled = File("$path.disabled")
                                if (disabled.exists()) {
                                    disabled.setWritable(true)
                                    disabled.delete()
                                }
                            } catch (_: Throwable) {}
                        }
                        true
                    }
                    "getExtensionSettings" -> {
                        val pluginName = call.argument<String>("pluginName")
                            ?: (call.arguments as? Map<*, *>)?.get("pluginName") as? String ?: ""
                        call("csGetExtensionSettings", ctx, pluginName)
                    }
                    "setExtensionSettings" -> {
                        val pluginName = call.argument<String>("pluginName")
                            ?: (call.arguments as? Map<*, *>)?.get("pluginName") as? String ?: ""
                        val key = call.argument<String>("key")
                            ?: (call.arguments as? Map<*, *>)?.get("key") as? String ?: ""
                        val value = call.argument<Any>("value")
                            ?: (call.arguments as? Map<*, *>)?.get("value")
                        call("csSetExtensionSettings", ctx, pluginName, key, value)
                    }
                    "openSettings" -> {
                        val pluginName = call.argument<String>("pluginName")
                            ?: (call.arguments as? Map<*, *>)?.get("pluginName") as? String ?: ""
                        val sourcePlugin = call.argument<String>("sourcePlugin")
                            ?: (call.arguments as? Map<*, *>)?.get("sourcePlugin") as? String
                        withContext(Dispatchers.Main) {
                            val currentAct = activity
                            if (currentAct != null && (currentAct.isFinishing || currentAct.isDestroyed)) {
                                false
                            } else {
                                call("csOpenSettings", currentAct ?: ctx, pluginName, sourcePlugin)
                            }
                        }
                    }
                    else -> { withContext(Dispatchers.Main) { result.notImplemented() }; return@launch }
                }
                withContext(Dispatchers.Main) { result.success(res) }
            } catch (e: Throwable) {
                sendError(result, "CloudStream.${call.method}", e)
            }
        }
    }

    @Suppress("UNCHECKED_CAST")
    private fun handleVideoStream(apiName: String, url: String, parameters: Map<String, Any?>?, events: MethodEventSink?, sessionToken: String?) {
        val ctx = effectiveContext() ?: run {
            events?.error("NO_CTX", "No context available", null)
            events?.endOfStream()
            return
        }
        
        if (sessionToken != null &&
            videoStreamJob?.isActive == true &&
            currentVideoStreamToken == sessionToken &&
            currentVideoStreamUrl == url
        ) {
            Log.d(TAG, "Redundant stream request for token $sessionToken, ignoring.")
            return
        }

        val previousToken = currentVideoStreamToken
        if (previousToken != null && previousToken != sessionToken) {
            scope.launch {
                try { call("cancelRequest", previousToken) } catch (_: Throwable) {}
            }
        }
        currentVideoStreamActive?.set(false)
        videoStreamJob?.cancel()
        val active = java.util.concurrent.atomic.AtomicBoolean(true)
        currentVideoStreamActive = active
        currentVideoStreamToken = sessionToken
        currentVideoStreamUrl = url
        val seenSubtitleKeys = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()
        videoStreamJob = scope.launch {
            val mainHandler = android.os.Handler(android.os.Looper.getMainLooper())
            try {
                if (!ensureBridgeLoaded()) {
                    throw IllegalStateException("Runtime Host not loaded")
                }
                val cls = bridgeClass ?: throw IllegalStateException("Runtime Host not loaded")
                val loader = cls.classLoader ?: throw IllegalStateException("No Host ClassLoader")
                val function1Class = loader.loadClass("kotlin.jvm.functions.Function1")
                val unitClass = loader.loadClass("kotlin.Unit")
                val unitInstance = unitClass.getField("INSTANCE").get(null)

                val pendingVideos = java.util.concurrent.ConcurrentLinkedQueue<Any?>()
                val flushScheduled = java.util.concurrent.atomic.AtomicBoolean(false)
                val maxEventsPerFrame = 10

                val flushRunnable = object : Runnable {
                    override fun run() {
                        flushScheduled.set(false)
                        if (!active.get()) return
                        var sent = 0
                        while (sent < maxEventsPerFrame) {
                            val item = pendingVideos.poll() ?: break
                            sent++
                            try {
                                events?.success(item)
                            } catch (t: Throwable) {
                                Log.w(TAG, "Dropped non-serializable stream event: ${t.message}")
                            }
                        }
                        if (pendingVideos.isNotEmpty() && active.get() && flushScheduled.compareAndSet(false, true)) {
                            mainHandler.post(this)
                        }
                    }
                }

                val proxyCallback = Proxy.newProxyInstance(
                    loader,
                    arrayOf(function1Class),
                    object : InvocationHandler {
                        override fun invoke(proxy: Any?, method: Method?, args: Array<out Any?>?): Any? {
                            if (method?.name == "invoke" && active.get()) {
                                val video = args?.get(0)
                                if (video is Map<*, *> && video["_eventType"] == "subtitle") {
                                    val rawUrl = video["file"]?.toString()?.trim().orEmpty()
                                    val normKey = rawUrl
                                        .removePrefix("https://")
                                        .removePrefix("http://")
                                        .removePrefix("//")
                                        .substringBefore('#')
                                        .trimEnd('/')
                                        .lowercase()
                                    if (normKey.isEmpty() || normKey == "null" || !seenSubtitleKeys.add(normKey)) {
                                        return unitInstance
                                    }
                                }
                                pendingVideos.add(video)
                                if (flushScheduled.compareAndSet(false, true)) {
                                    mainHandler.post(flushRunnable)
                                }
                                return unitInstance
                            }
                            return null
                        }
                    }
                )

                call("csGetVideoListStream", ctx, apiName, url, proxyCallback, parameters)

                active.set(false)
                val drainAndClose = object : Runnable {
                    override fun run() {
                        var sent = 0
                        while (sent < maxEventsPerFrame) {
                            val item = pendingVideos.poll() ?: break
                            sent++
                            try {
                                events?.success(item)
                            } catch (t: Throwable) {
                                Log.w(TAG, "Dropped non-serializable stream event: ${t.message}")
                            }
                        }
                        if (pendingVideos.isNotEmpty()) {
                            mainHandler.post(this)
                        } else {
                            runCatching { events?.endOfStream() }
                        }
                    }
                }
                mainHandler.post(drainAndClose)
            } catch (e: kotlinx.coroutines.CancellationException) {
                active.set(false)
                throw e
            } catch (e: Throwable) {
                active.set(false)
                emitStreamErrorAndClose(events, "videoStream", e)
            }
        }
    }

    @Suppress("UNCHECKED_CAST")
    private fun handleAniyomiVideoStream(
        sourceId: String,
        episode: Map<String, Any?>,
        parameters: Map<String, Any?>?,
        events: MethodEventSink?,
        sessionToken: String?
    ) {
        val ctx = effectiveContext() ?: run {
            events?.error("NO_CTX", "No context available", null)
            events?.endOfStream()
            return
        }

        val url = episode["url"] as? String ?: ""
        if (sessionToken != null &&
            aniyomiVideoStreamJob?.isActive == true &&
            currentAniyomiVideoStreamToken == sessionToken &&
            currentAniyomiVideoStreamUrl == url
        ) {
            Log.d(TAG, "Redundant aniyomi stream request for token $sessionToken, ignoring.")
            return
        }

        val previousToken = currentAniyomiVideoStreamToken
        if (previousToken != null && previousToken != sessionToken) {
            scope.launch {
                try { call("cancelRequest", previousToken) } catch (_: Throwable) {}
            }
        }
        currentAniyomiVideoStreamActive?.set(false)
        aniyomiVideoStreamJob?.cancel()
        val active = java.util.concurrent.atomic.AtomicBoolean(true)
        currentAniyomiVideoStreamActive = active
        currentAniyomiVideoStreamToken = sessionToken
        currentAniyomiVideoStreamUrl = url
        val seenSubtitleKeys = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()
        aniyomiVideoStreamJob = scope.launch {
            val mainHandler = android.os.Handler(android.os.Looper.getMainLooper())
            try {
                if (!ensureBridgeLoaded()) {
                    throw IllegalStateException("Runtime Host not loaded")
                }
                val cls = bridgeClass ?: throw IllegalStateException("Runtime Host not loaded")
                val loader = cls.classLoader ?: throw IllegalStateException("No Host ClassLoader")
                val function1Class = loader.loadClass("kotlin.jvm.functions.Function1")
                val unitClass = loader.loadClass("kotlin.Unit")
                val unitInstance = unitClass.getField("INSTANCE").get(null)

                val pendingVideos = java.util.concurrent.ConcurrentLinkedQueue<Any?>()
                val flushScheduled = java.util.concurrent.atomic.AtomicBoolean(false)
                val maxEventsPerFrame = 10

                val flushRunnable = object : Runnable {
                    override fun run() {
                        flushScheduled.set(false)
                        if (!active.get()) return
                        var sent = 0
                        while (sent < maxEventsPerFrame) {
                            val item = pendingVideos.poll() ?: break
                            sent++
                            try {
                                events?.success(item)
                            } catch (t: Throwable) {
                                Log.w(TAG, "Dropped non-serializable stream event: ${t.message}")
                            }
                        }
                        if (pendingVideos.isNotEmpty() && active.get() && flushScheduled.compareAndSet(false, true)) {
                            mainHandler.post(this)
                        }
                    }
                }

                val proxyCallback = Proxy.newProxyInstance(
                    loader,
                    arrayOf(function1Class),
                    object : InvocationHandler {
                        override fun invoke(proxy: Any?, method: Method?, args: Array<out Any?>?): Any? {
                            if (method?.name == "invoke" && active.get()) {
                                val video = args?.get(0)
                                if (video is Map<*, *> && video["_eventType"] == "subtitle") {
                                    val rawUrl = video["file"]?.toString()?.trim().orEmpty()
                                    val normKey = rawUrl
                                        .removePrefix("https://")
                                        .removePrefix("http://")
                                        .removePrefix("//")
                                        .substringBefore('#')
                                        .trimEnd('/')
                                        .lowercase()
                                    if (normKey.isEmpty() || normKey == "null" || !seenSubtitleKeys.add(normKey)) {
                                        return unitInstance
                                    }
                                }
                                pendingVideos.add(video)
                                if (flushScheduled.compareAndSet(false, true)) {
                                    mainHandler.post(flushRunnable)
                                }
                                return unitInstance
                            }
                            return null
                        }
                    }
                )

                call("aniyomiGetVideoListStream", ctx, sourceId, episode, proxyCallback, parameters)

                active.set(false)
                val drainAndClose = object : Runnable {
                    override fun run() {
                        var sent = 0
                        while (sent < maxEventsPerFrame) {
                            val item = pendingVideos.poll() ?: break
                            sent++
                            try {
                                events?.success(item)
                            } catch (t: Throwable) {
                                Log.w(TAG, "Dropped non-serializable stream event: ${t.message}")
                            }
                        }
                        if (pendingVideos.isNotEmpty()) {
                            mainHandler.post(this)
                        } else {
                            runCatching { events?.endOfStream() }
                        }
                    }
                }
                mainHandler.post(drainAndClose)
            } catch (e: kotlinx.coroutines.CancellationException) {
                active.set(false)
                throw e
            } catch (e: Throwable) {
                active.set(false)
                emitStreamErrorAndClose(events, "aniyomiVideoStream", e)
            }
        }
    }

    private suspend fun emitStreamErrorAndClose(
        events: MethodEventSink?,
        methodName: String,
        e: Throwable,
    ) {
        val realError = (e as? java.lang.reflect.InvocationTargetException)?.targetException ?: e
        val stackTrace = Log.getStackTraceString(e)
        val errorMessage = realError.message ?: realError.toString()
        val detailedError = "Method: $methodName\nError: $errorMessage\n$stackTrace"

        Log.e(TAG, detailedError)
        logToFlutter("ERROR", "BRIDGE", detailedError)

        withContext(Dispatchers.Main) {
            runCatching { events?.error("BRIDGE_ERROR", errorMessage, detailedError) }
            runCatching { events?.endOfStream() }
        }
    }

    private fun sendError(result: MethodResult, methodName: String, e: Throwable) {
        val realError = (e as? java.lang.reflect.InvocationTargetException)?.targetException ?: e
        val stackTrace = Log.getStackTraceString(e) 
        val errorMessage = realError.message ?: realError.toString()
        val detailedError = "Method: $methodName\nError: $errorMessage\n$stackTrace"
        
        Log.e(TAG, detailedError)
        logToFlutter("ERROR", "BRIDGE", detailedError)
        
        scope.launch(Dispatchers.Main) {
            result.error("BRIDGE_ERROR", errorMessage, detailedError)
        }
    }

    private fun call(methodName: String, vararg args: Any?): Any? {
        val bridge = runtimeBridge ?: throw IllegalStateException("Runtime Host not loaded")
        val cls = bridgeClass ?: throw IllegalStateException("Runtime Host class not loaded")

        val method = cls.methods.filter { it.name == methodName }
            .firstOrNull { it.parameterTypes.size == args.size }
            ?: cls.methods.firstOrNull { it.name == methodName }
            ?: throw NoSuchMethodException("No method '$methodName' in RuntimeBridge")

        val effectiveArgs = if (method.parameterTypes.size != args.size) {
            logToFlutter("WARNING", "BRIDGE", "Argument count mismatch for $methodName. Expected ${method.parameterTypes.size}, got ${args.size}. Adjusting.")
            if (args.size > method.parameterTypes.size) {
                args.take(method.parameterTypes.size).toTypedArray()
            } else {
                val padded = args.toMutableList()
                while (padded.size < method.parameterTypes.size) padded.add(null)
                padded.toTypedArray()
            }
        } else {
            args
        }

        logToFlutter("INFO", "BRIDGE", "Calling Method: RuntimeBridge.$methodName")
        val result = method.invoke(bridge, *effectiveArgs)
        logToFlutter("INFO", "BRIDGE", "Method '$methodName' completed successfully")

        return result
    }

    private fun jsonToKotlin(value: Any?): Any? {
        return when (value) {
            null, org.json.JSONObject.NULL -> null
            is org.json.JSONObject -> {
                val map = mutableMapOf<String, Any?>()
                val keys = value.keys()
                while (keys.hasNext()) {
                    val key = keys.next()
                    map[key] = jsonToKotlin(value.opt(key))
                }
                map
            }
            is org.json.JSONArray -> {
                val list = mutableListOf<Any?>()
                for (i in 0 until value.length()) {
                    list.add(jsonToKotlin(value.opt(i)))
                }
                list
            }
            else -> value
        }
    }

    @Suppress("UNCHECKED_CAST")
    private fun toMapArg(arg: Any?): Map<String, Any?> {
        if (arg == null) return emptyMap()
        if (arg is Map<*, *>) {
            val result = mutableMapOf<String, Any?>()
            arg.forEach { (k, v) -> if (k != null) result[k.toString()] = v }
            return result
        }
        if (arg is String && arg.isNotBlank()) {
            try {
                val json = org.json.JSONObject(arg)
                return (jsonToKotlin(json) as? Map<String, Any?>) ?: emptyMap()
            } catch (_: Exception) {}
        }
        return emptyMap()
    }

    private fun ensureLoaded(result: MethodResult): Boolean {
        if (runtimeBridge != null) return true
        if (ensureBridgeLoaded()) return true
        result.error("NOT_LOADED", "Runtime Host APK not loaded. Call loadWeebVerseRuntimeHost first.", null)
        return false
    }

    private fun effectiveContext(): Context? = activity ?: context

    private val logQueue = mutableListOf<Map<String, String>>()
    private var flutterReady = false

    fun logFromHost(level: String, tag: String, message: String) {
        logToFlutter(level, tag, message)
    }

    private fun logToFlutter(level: String, tag: String, message: String) {
        if (!flutterReady) return
        val logMap = mapOf("level" to level, "tag" to tag, "message" to message)
        scope.launch(Dispatchers.Main) {
            try {
                loggingChannel.invokeMethod("log", logMap)
            } catch (e: Exception) {}
        }
    }


    private fun installSourceInternal(context: Context, apkPath: String, isAnime: Boolean): Boolean {
        return try {
            val pm = context.packageManager
            val packageInfo = pm.getPackageArchiveInfo(apkPath, 0)
                ?: throw IllegalArgumentException("Invalid APK file at $apkPath")
            val packageName = packageInfo.packageName

            val dirName = if (isAnime) "exts" else "exts_manga"
            val privateDir = File(context.filesDir, dirName)
            if (!privateDir.exists()) {
                privateDir.mkdirs()
            }

            val srcFile = File(apkPath)
            val dstFile = File(privateDir, "$packageName.apk")
            val tmpFile = File(privateDir, "$packageName.apk.tmp")

            srcFile.inputStream().use { input ->
                FileOutputStream(tmpFile).use { output ->
                    input.copyTo(output)
                }
            }

            if (dstFile.exists()) {
                dstFile.setWritable(true, false)
                dstFile.delete()
            }

            if (tmpFile.renameTo(dstFile)) {
                try {
                    dstFile.setReadOnly()
                } catch (_: Exception) {}
                Log.i(TAG, "Successfully installed internal extension: $packageName to ${dstFile.absolutePath}")
                true
            } else {
                tmpFile.delete()
                false
            }
        } catch (e: Exception) {
            Log.e(TAG, "Failed to install source internally: ${e.message}", e)
            false
        }
    }

    private fun uninstallSourceInternal(context: Context, packageName: String, isAnime: Boolean): Boolean {
        return try {
            val dirName = if (isAnime) "exts" else "exts_manga"
            val privateDir = File(context.filesDir, dirName)
            val apkFile = File(privateDir, "$packageName.apk")
            if (apkFile.exists()) {
                apkFile.setWritable(true, false)
                apkFile.delete()
            }
            val iconFile = File(context.cacheDir, "${packageName}_icon.png")
            if (iconFile.exists()) {
                iconFile.delete()
            }
            Log.i(TAG, "Successfully uninstalled internal extension: $packageName")
            true
        } catch (e: Exception) {
            Log.e(TAG, "Failed to uninstall source internally: ${e.message}", e)
            false
        }
    }

    private fun unwrapPreferenceValue(raw: Any?): Any? {
        if (raw is String) {
            val trimmed = raw.trim()
            if (trimmed.startsWith("{") && trimmed.endsWith("}")) {
                try {
                    val obj = org.json.JSONObject(trimmed)
                    if (obj.has("value")) {
                        val v = obj.opt("value")
                        return when (v) {
                            null, org.json.JSONObject.NULL -> null
                            is org.json.JSONArray -> (0 until v.length()).map { i -> v.optString(i) }
                            else -> v
                        }
                    }
                } catch (_: Throwable) {}
            }
        }
        return raw
    }

    private class ChildFirstClassLoader(
        dexPath: String,
        optimizedDirectory: String?,
        librarySearchPath: String?,
        parent: ClassLoader
    ) : DexClassLoader(dexPath, optimizedDirectory, librarySearchPath, parent) {

        private val systemClassLoader: ClassLoader? = getSystemClassLoader()

        private fun shouldDelegateToParent(name: String?): Boolean {
            if (name == null) return false
            val isKotlinStdlib = name.startsWith("kotlin.") &&
                !name.startsWith("kotlin.reflect.jvm.") &&
                !name.startsWith("kotlin.reflect.full.")
            return isKotlinStdlib ||
                name.startsWith("kotlinx.coroutines.") ||
                name.startsWith("androidx.") ||
                name.startsWith("com.google.android.material.") ||
                name.startsWith("android.") ||
                name.startsWith("java.") ||
                name.startsWith("javax.") ||
                name.startsWith("dalvik.") ||
                name.startsWith("io.flutter.") ||
                name.startsWith("org.json.") ||
                name.startsWith("org.xml.") ||
                name.startsWith("org.w3c.") ||
                name.startsWith("com.weebverse.extension_bridge.")
        }

        override fun loadClass(name: String?, resolve: Boolean): Class<*> {
            var c = findLoadedClass(name)

            if (c == null && systemClassLoader != null) {
                try {
                    c = systemClassLoader.loadClass(name)
                } catch (_: ClassNotFoundException) {}
            }

            if (c == null && shouldDelegateToParent(name)) {
                try {
                    c = parent.loadClass(name)
                } catch (_: ClassNotFoundException) {}
            }

            if (c == null) {
                try {
                    c = findClass(name)
                } catch (_: ClassNotFoundException) {
                    c = super.loadClass(name, resolve)
                }
            }

            if (resolve) {
                resolveClass(c)
            }

            return c
        }
    }
}
