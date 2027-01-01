package com.lagradost.cloudstream3.plugins

import android.app.Activity
import android.content.Context
import android.content.ContextWrapper
import android.util.Log
import androidx.appcompat.app.AppCompatActivity
import kotlinx.coroutines.withContext
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import com.fasterxml.jackson.annotation.JsonProperty
import com.google.gson.Gson
import com.lagradost.cloudstream3.APIHolder
import com.lagradost.cloudstream3.mvvm.logError
import com.lagradost.cloudstream3.plugins.RepositoryManager.getRepositories
import com.lagradost.cloudstream3.utils.AppUtils.parseJson
import com.lagradost.cloudstream3.utils.Coroutines.ioSafe
import com.lagradost.cloudstream3.utils.DataStore.getKey
import com.lagradost.cloudstream3.utils.DataStore.setKey
import dalvik.system.PathClassLoader
import okhttp3.OkHttpClient
import okhttp3.Request
import uy.kohesive.injekt.Injekt
import uy.kohesive.injekt.api.get
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import kotlin.reflect.KClass

data class PluginData(
    @JsonProperty("internalName") val internalName: String,
    @JsonProperty("name") val name: String,
    @JsonProperty("tvTypes") val tvTypes: List<String>? = null,
    @JsonProperty("version") val version: Int = 0,
    @JsonProperty("url") val url: String = "",
    @JsonProperty("iconUrl") val iconUrl: String? = null,
    @JsonProperty("filePath") val filePath: String = "",
    @JsonProperty("isDisabled") val isDisabled: Boolean = false,
    @JsonProperty("isDownloaded") val isDownloaded: Boolean = false
)

object PluginManager {
    const val ONLINE_PLUGINS_FOLDER = "Plugins"
    const val PLUGINS_KEY = "PLUGINS_KEY"
    const val PLUGIN_TAG = "PluginManager"

    @Volatile
    var lastLoadError: String? = null

    @Volatile
    var currentlyLoading: String? = null

    private val loadMutex = Mutex()
    private val prefsLock = Any()

    private val httpClient: OkHttpClient by lazy { OkHttpClient() }

    var plugins: MutableMap<String, BasePlugin> = ConcurrentHashMap()

    val urlPlugins = lazy {
        getPluginsOnline().map { it.internalName }
    }

    data class OnlinePluginData(
        val savedData: PluginData,
        val onlineData: Pair<String, SitePlugin>
    )

    fun getPluginsOnline(): Array<PluginData> {
        return try {
            com.lagradost.cloudstream3.utils.DataStore.getPrefs()?.let {
                it.getString(PLUGINS_KEY, null)?.let { json ->
                    parseJson<Array<PluginData>>(json)
                }
            } ?: emptyArray()
        } catch (t: Throwable) {
            Log.e(PLUGIN_TAG, "Failed to parse PLUGINS_KEY, returning empty list", t)
            emptyArray()
        }
    }

    private fun setPluginsOnline(plugins: Array<PluginData>) {
        synchronized(prefsLock) {
            try {
                com.lagradost.cloudstream3.utils.DataStore.setKey(PLUGINS_KEY, plugins)
            } catch (t: Throwable) {
                Log.e(PLUGIN_TAG, "Failed to persist PLUGINS_KEY", t)
            }
        }
    }

    private fun updatePluginData(data: PluginData) {
        synchronized(prefsLock) {
            val plugins = getPluginsOnline().toMutableList()
            val index = plugins.indexOfFirst {
                it.filePath == data.filePath ||
                    (data.internalName.isNotBlank() && it.internalName == data.internalName)
            }
            if (index != -1) {
                plugins[index] = data
            } else {
                plugins.add(data)
            }
            setPluginsOnline(plugins.toTypedArray())
        }
    }

    private fun deletePluginData(data: PluginData) {
        synchronized(prefsLock) {
            val plugins = getPluginsOnline().toMutableList()
            plugins.removeAll { it.internalName == data.internalName }
            setPluginsOnline(plugins.toTypedArray())
        }
    }

    fun deleteAllOatFiles(context: Context) {
        try {
            val appFlutter = File(context.applicationInfo.dataDir, "app_flutter")
            val dirs = listOf(
                File(context.filesDir, ONLINE_PLUGINS_FOLDER),
                File(appFlutter, "cloudstream_plugins"),
                File(appFlutter, "cloudstream_plugins/movie"),
            )
            for (dir in dirs) {
                if (!dir.exists()) continue
                dir.walkBottomUp().forEach { entry ->
                    if (entry.isDirectory && entry.name == "oat") {
                        runCatching { entry.deleteRecursively() }
                    }
                }
            }
        } catch (t: Throwable) {
            Log.w(PLUGIN_TAG, "Failed cleaning stale oat directories: ${t.message}")
        }
    }

    fun getPluginSanitizedFileName(url: String): String {
        return url.replace(Regex("""[^a-zA-Z0-9.\-]"""), "_")
    }

    fun getPluginPath(
        context: Context,
        internalName: String,
        repositoryUrl: String
    ): File {
        val folderName = getPluginSanitizedFileName(repositoryUrl)
        val fileName = getPluginSanitizedFileName(internalName)
        return File("${context.filesDir}/${ONLINE_PLUGINS_FOLDER}/${folderName}/$fileName.cs3")
    }

    suspend fun downloadPlugin(
        context: Context,
        pluginUrl: String,
        internalName: String,
        repositoryUrl: String
    ): Boolean {
        return downloadPlugin(
            context,
            pluginUrl,
            internalName,
            getPluginPath(context, internalName, repositoryUrl)
        )
    }

    suspend fun downloadPlugin(
        context: Context,
        pluginUrl: String,
        internalName: String,
        file: File,
    ): Boolean {
        try {
            val request = Request.Builder().url(RepositoryManager.convertRawGitUrl(pluginUrl)).build()
            val response = httpClient.newCall(request).execute()
            if (!response.isSuccessful) return false
            val body = response.body ?: return false

            file.parentFile?.mkdirs()
            file.setWritable(true) // Ensure it's writable before downloading
            file.outputStream().use { output ->
                body.byteStream().use { input ->
                    input.copyTo(output)
                }
            }

            Log.i(PLUGIN_TAG, "Downloaded plugin to ${file.absolutePath}")
            val pluginData = getPluginsOnline().firstOrNull { it.internalName == internalName }
            if (pluginData != null) {
                updatePluginData(pluginData.copy(isDownloaded = true, filePath = file.absolutePath))
            }

            loadPlugin(context, file)
            return true
        } catch (e: Exception) {
            Log.e(PLUGIN_TAG, "Failed to download plugin", e)
            return false
        }
    }

    suspend fun loadPlugin(context: Context, file: File): Boolean = loadMutex.withLock {
        lastLoadError = null
        if (!file.exists()) {
            lastLoadError = "Plugin file does not exist: ${file.absolutePath}"
            Log.w(PLUGIN_TAG, "Plugin file ${file.absolutePath} does not exist.")
            return@withLock false
        }
        val filePath = file.absolutePath
        currentlyLoading = filePath

        try {
            if (plugins.containsKey(filePath)) {
                runCatching { unloadPlugin(filePath) }
            }

            val pluginData = getPluginsOnline().firstOrNull { it.filePath == filePath }
            if (pluginData?.isDisabled == true) {
                lastLoadError = "Plugin ${file.name} is disabled."
                Log.w(PLUGIN_TAG, "Plugin ${file.absolutePath} is disabled.")
                return@withLock false
            }

            Log.i(PLUGIN_TAG, "Loading plugin from ${file.absolutePath}")
            file.setReadable(true, false)
            file.setWritable(false, false)
            if (!file.setReadOnly()) {
                Log.w(PLUGIN_TAG, "setReadOnly returned false for ${file.absolutePath}")
            }

            val manifestText = java.util.zip.ZipFile(file).use { zip ->
                if (zip.getEntry("classes.dex") == null) {
                    lastLoadError = "Plugin ${file.name} does not contain classes.dex"
                    Log.e(PLUGIN_TAG, lastLoadError!!)
                    return@withLock false
                }
                val entry = zip.getEntry("manifest.json") ?: zip.getEntry("plugins.manifest")
                if (entry == null) {
                    lastLoadError = "Plugin ${file.name} does not contain manifest.json or plugins.manifest"
                    Log.e(PLUGIN_TAG, "Plugin ${file.name} does not contain manifest.json or plugins.manifest")
                    return@withLock false
                }
                zip.getInputStream(entry).bufferedReader().use { it.readText() }
            }

            val manifest = try {
                Gson().fromJson(manifestText, BasePlugin.Manifest::class.java)
            } catch (e: Throwable) {
                Log.w(PLUGIN_TAG, "Gson parsing failed, falling back to JSONObject")
                val json = org.json.JSONObject(manifestText)
                val tvTypesList = mutableListOf<String>()
                val tvTypesArray = json.optJSONArray("tvTypes")
                if (tvTypesArray != null) {
                    for (i in 0 until tvTypesArray.length()) {
                        tvTypesList.add(tvTypesArray.getString(i))
                    }
                }
                BasePlugin.Manifest().apply {
                    name = json.optString("name", "")
                    pluginClassName = json.optString("pluginClassName", "")
                    version = json.optInt("version", 0)
                    requiresResources = json.optBoolean("requiresResources", false)
                    tvTypes = tvTypesList
                }
            }

            val resolvedName = (manifest.name as String?)?.takeIf { it.isNotBlank() }
                ?: file.nameWithoutExtension
            val resolvedClassName = (manifest.pluginClassName as String?)?.trim()
            if (resolvedClassName.isNullOrBlank()) {
                lastLoadError = "Plugin ${file.name} manifest has empty pluginClassName"
                Log.e(PLUGIN_TAG, "Plugin ${file.name} manifest has empty pluginClassName")
                return@withLock false
            }

            Log.i(PLUGIN_TAG, "Parsed manifest: $resolvedName v${manifest.version} ($resolvedClassName)")

            val loader = PathClassLoader(filePath, PluginManager::class.java.classLoader)

            @Suppress("UNCHECKED_CAST")
            val pluginClass = loader.loadClass(resolvedClassName) as Class<out BasePlugin?>
            val pluginInstance: BasePlugin = pluginClass.getDeclaredConstructor().newInstance() as BasePlugin

            plugins[filePath] = pluginInstance
            pluginInstance.filename = filePath

            if (pluginInstance is Plugin) {
                if (manifest.requiresResources) {
                    try {
                        val assetManager = android.content.res.AssetManager::class.java.getDeclaredConstructor().newInstance()
                        val addAssetPath = android.content.res.AssetManager::class.java.getMethod("addAssetPath", String::class.java)
                        addAssetPath.invoke(assetManager, filePath)
                        val res = android.content.res.Resources(
                            assetManager,
                            context.resources.displayMetrics,
                            context.resources.configuration
                        )
                        pluginInstance.resources = res
                    } catch (e: Throwable) {
                        Log.e(PLUGIN_TAG, "Failed to load resources for plugin $filePath", e)
                    }
                }

                val act = com.weebverse.runtimehost.RuntimeBridge.resolveActivity(context)
                if (act != null) {
                    com.lagradost.cloudstream3.MainActivity.activity = act
                    com.lagradost.cloudstream3.MainActivity.context = act
                }
                val baseLoadContext: Context = (context as? AppCompatActivity)
                    ?: com.weebverse.runtimehost.RuntimeBridge.resolveAppCompatActivity(context)
                    ?: act
                    ?: context
                // Execute plugin.load() on Dispatchers.IO like real CloudStream to avoid Main-thread deadlocks
                // (e.g. WebViewResolver.getWebViewUserAgent()) and keep plugin exceptions off the Main looper.
                withContext(Dispatchers.IO) {
                    try {
                        pluginInstance.load(baseLoadContext)
                    } catch (cce: ClassCastException) {
                        if (baseLoadContext !is AppCompatActivity &&
                            (cce.message?.contains("AppCompatActivity") == true ||
                                cce.message?.contains("FragmentActivity") == true)
                        ) {
                            val wrapped = AppCompatActivityWrapper(act ?: context)
                            pluginInstance.load(wrapped)
                        } else {
                            throw cce
                        }
                    }
                }
            } else {
                withContext(Dispatchers.IO) {
                    pluginInstance.load() // For BasePlugin
                }
            }

            updatePluginData(
                PluginData(
                    internalName = resolvedName,
                    name = resolvedName,
                    tvTypes = manifest.tvTypes ?: emptyList(),
                    version = manifest.version,
                    url = pluginData?.url ?: "",
                    iconUrl = pluginData?.iconUrl ?: "",
                    filePath = filePath,
                    isDisabled = false,
                    isDownloaded = true
                )
            )

            return@withLock true

        } catch (e: Throwable) {
            lastLoadError = "${e.javaClass.simpleName}: ${e.message ?: "Unknown error"}"
            Log.e(PLUGIN_TAG, "Error loading plugin ${file.absolutePath}: ${e.message}", e)
            runCatching { unloadPlugin(filePath) }
            return@withLock false
        } finally {
            currentlyLoading = null
        }
    }

    fun unloadPlugin(filePath: String) {
        val plugin = plugins.remove(filePath)
        if (plugin != null) {
            runCatching { plugin.beforeUnload() }
            synchronized(APIHolder.allProviders) {
                APIHolder.allProviders.removeIf { it.sourcePlugin == filePath }
            }
            synchronized(APIHolder.apis) {
                APIHolder.apis.removeIf { it.sourcePlugin == filePath }
            }
            synchronized(com.lagradost.cloudstream3.utils.extractorApis) {
                com.lagradost.cloudstream3.utils.extractorApis.removeIf { it.sourcePlugin == filePath }
            }
            Log.i(PLUGIN_TAG, "Unloaded plugin from $filePath")
        }
    }

    fun deletePlugin(filePath: String): Boolean {
        val file = File(filePath)
        return try {
            file.setWritable(true) // Ensure it's writable before deleting
            if (file.delete()) {
                unloadPlugin(filePath)
                getPluginsOnline().firstOrNull { it.filePath == filePath }?.let {
                    deletePluginData(it)
                }
                true
            } else false
        } catch (e: Exception) {
            false
        }
    }
}

class AppCompatActivityWrapper(base: Context) : AppCompatActivity() {
    init {
        attachBaseContext(base)
    }

    override fun getSupportFragmentManager(): androidx.fragment.app.FragmentManager {
        val base = baseContext
        val hostActivity = (base as? androidx.fragment.app.FragmentActivity)
            ?: (base as? ContextWrapper)?.baseContext as? androidx.fragment.app.FragmentActivity
        if (hostActivity != null) {
            return hostActivity.supportFragmentManager
        }
        return super.getSupportFragmentManager()
    }

    override fun isFinishing(): Boolean {
        val base = baseContext ?: return super.isFinishing()
        val hostActivity = (base as? Activity)
            ?: (base as? ContextWrapper)?.baseContext as? Activity
        return hostActivity?.isFinishing ?: super.isFinishing()
    }

    override fun isDestroyed(): Boolean {
        val base = baseContext ?: return super.isDestroyed()
        val hostActivity = (base as? Activity)
            ?: (base as? ContextWrapper)?.baseContext as? Activity
        return hostActivity?.isDestroyed ?: super.isDestroyed()
    }

    override fun getApplicationContext(): Context {
        val base = baseContext ?: return super.getApplicationContext()
        return base.applicationContext
    }

    override fun getResources(): android.content.res.Resources {
        val base = baseContext ?: return super.getResources()
        return base.resources
    }

    override fun getAssets(): android.content.res.AssetManager {
        val base = baseContext ?: return super.getAssets()
        return base.assets
    }

    override fun getTheme(): android.content.res.Resources.Theme {
        val base = baseContext ?: return super.getTheme()
        return base.theme
    }

    override fun getPackageName(): String {
        val base = baseContext ?: return super.getPackageName()
        return base.packageName
    }

    override fun getPackageManager(): android.content.pm.PackageManager {
        val base = baseContext ?: return super.getPackageManager()
        return base.packageManager
    }

    override fun getClassLoader(): ClassLoader {
        val base = baseContext ?: return super.getClassLoader()
        return base.classLoader
    }

    override fun getSystemService(name: String): Any? {
        val base = baseContext ?: return super.getSystemService(name)
        return base.getSystemService(name)
    }
}
