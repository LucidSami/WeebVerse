package com.weebverse.runtimehost

import android.app.Activity
import android.app.Application
import android.content.Context
import android.content.ContextWrapper
import android.os.Bundle
import android.util.Log
import com.weebverse.runtimehost.aniyomi.AnimeSourceMethods
import com.weebverse.runtimehost.aniyomi.AniyomiExtensionManager
import com.weebverse.runtimehost.aniyomi.AniyomiSourceMethods
import com.weebverse.runtimehost.aniyomi.MangaSourceMethods
import com.weebverse.runtimehost.network.MangaImageProxy
import java.lang.ref.WeakReference
import java.net.URLEncoder

import com.lagradost.cloudstream3.AcraApplication
import com.lagradost.cloudstream3.APIHolder
import com.lagradost.cloudstream3.CloudStreamApp
import com.lagradost.cloudstream3.plugins.PluginManager
import com.lagradost.cloudstream3.plugins.RepositoryManager
import com.lagradost.cloudstream3.plugins.AppCompatActivityWrapper
import com.lagradost.cloudstream3.utils.DataStore
import eu.kanade.tachiyomi.animesource.model.FetchType
import eu.kanade.tachiyomi.animesource.model.Video
import eu.kanade.tachiyomi.animesource.model.Track
import eu.kanade.tachiyomi.animesource.model.TimeStamp
import eu.kanade.tachiyomi.animesource.model.SAnime
import eu.kanade.tachiyomi.animesource.model.SEpisode
import eu.kanade.tachiyomi.animesource.online.AnimeHttpSource
import eu.kanade.tachiyomi.network.NetworkHelper
import eu.kanade.tachiyomi.source.model.Page
import eu.kanade.tachiyomi.source.model.SChapter
import eu.kanade.tachiyomi.source.online.HttpSource
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import mihon.core.common.extensions.EMPTY
import eu.kanade.tachiyomi.animesource.model.copyFrom
import java.util.concurrent.ConcurrentHashMap
import uy.kohesive.injekt.Injekt
import uy.kohesive.injekt.api.addSingletonFactory
import uy.kohesive.injekt.api.get
import java.io.File
import java.security.MessageDigest
import eu.kanade.tachiyomi.network.normalizeUrl
import eu.kanade.tachiyomi.network.normalizeMediaUrl
import okhttp3.HttpUrl.Companion.toHttpUrl


@Suppress("unused")
object RuntimeBridge {

    private const val TAG = "RuntimeBridge"
    private var extensionManager: AniyomiExtensionManager? = null
    private var initialized = false

    private val scopeExceptionHandler = kotlinx.coroutines.CoroutineExceptionHandler { _, throwable ->
        Log.e(TAG, "Uncaught RuntimeBridge coroutine error: ${throwable.message}", throwable)
    }
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO + scopeExceptionHandler)
    private val csPathRegistry = ConcurrentHashMap<String, String>()
    private val csMetadataRegistry = ConcurrentHashMap<String, ProviderMetadata>()
    private val aniyomiPathRegistry = ConcurrentHashMap<String, String>()
    private val aniyomiIsAnimeRegistry = ConcurrentHashMap<String, Boolean>()
    private val activeRequests = ConcurrentHashMap<String, Job>()

    private fun isCloudflareThrowable(t: Throwable?): Boolean {
        var cur = t
        var depth = 0
        while (cur != null && depth < 8) {
            val msg = cur.message ?: ""
            if (msg.contains("CLOUDFLARE_CHALLENGE:", ignoreCase = true) ||
                cur.javaClass.simpleName.contains("Cloudflare", ignoreCase = true)
            ) {
                return true
            }
            cur = cur.cause
            depth++
        }
        return false
    }

    private fun parseMemoObject(raw: Any?): JsonObject? {
        return when (raw) {
            is String -> if (raw.isNotBlank()) runCatching {
                Json.parseToJsonElement(raw) as? JsonObject
            }.getOrNull() else null
            is Map<*, *> -> runCatching {
                buildJsonObject {
                    raw.forEach { (k, v) ->
                        if (k != null) {
                            when (v) {
                                is Boolean -> put(k.toString(), JsonPrimitive(v))
                                is Number -> put(k.toString(), JsonPrimitive(v))
                                is String -> put(k.toString(), JsonPrimitive(v))
                            }
                        }
                    }
                }
            }.getOrNull()
            else -> null
        }
    } 

    private var lastKnownActivity: WeakReference<Any>? = null 

    data class ProviderMetadata(
        val id: String,
        val name: String,
        val mainUrl: String,
        val lang: String,
        val sourcePlugin: String?,
        val iconUrl: String?,
        val internalName: String?,
        val hasSettings: Boolean = false,
        val version: String? = null,
        val supportedTypes: List<String> = emptyList(),
    )

    @JvmStatic
    fun setActivity(activity: Activity?) {
        if (activity != null) {
            lastKnownActivity = WeakReference(activity)
            com.lagradost.api.setContext(WeakReference(activity))
            com.lagradost.cloudstream3.MainActivity.activity = activity
            com.lagradost.cloudstream3.MainActivity.context = activity
        } else {
            lastKnownActivity = null
            val prevAppCtx = com.lagradost.cloudstream3.MainActivity.activity?.applicationContext
            com.lagradost.cloudstream3.MainActivity.activity = null
            com.lagradost.cloudstream3.MainActivity.context = null
            if (prevAppCtx != null) {
                com.lagradost.api.setContext(WeakReference(prevAppCtx))
            }
        }
    }

    @JvmOverloads
    fun initialize(context: Context, settingsMap: Map<String, Any?>? = null) {
        if (initialized) return

        Log.i(TAG, "Initializing Runtime Host - Version: 1.0.6")

        if (android.os.Looper.myLooper() == android.os.Looper.getMainLooper()) {
            val initialActivity = resolveAppCompatActivity(context) ?: resolveActivity(context)
            if (initialActivity != null) {
                lastKnownActivity = WeakReference(initialActivity)
                com.lagradost.api.setContext(WeakReference(initialActivity))
                com.lagradost.cloudstream3.MainActivity.activity = initialActivity
                com.lagradost.cloudstream3.MainActivity.context = initialActivity
            } else {
                com.lagradost.api.setContext(WeakReference(context.applicationContext))
            }
        } else {
            com.lagradost.api.setContext(WeakReference(context.applicationContext))
        }

        try {
            Injekt.addSingletonFactory<android.app.Application> {
                context.applicationContext as android.app.Application
            }
            eu.kanade.tachiyomi.network.NetworkHelper.initUserAgent(context.applicationContext)
            Injekt.addSingletonFactory { NetworkHelper(context.applicationContext) }
            Injekt.addSingletonFactory { Injekt.get<NetworkHelper>().client }
            Injekt.addSingletonFactory {
                Json {
                    ignoreUnknownKeys = true
                    explicitNulls = false
                }
            }

            DataStore.init(context.applicationContext)
            AcraApplication.context = context.applicationContext
            CloudStreamApp.context = context.applicationContext

            try {
                okhttp3.OkHttp.initialize(context.applicationContext)
            } catch (e: Throwable) {
                Log.w(TAG, "Failed to initialize OkHttp platform context manually", e)
            }

            (context.applicationContext as? Application)?.registerActivityLifecycleCallbacks(
                object : Application.ActivityLifecycleCallbacks {
                    override fun onActivityResumed(activity: Activity) {
                        lastKnownActivity = WeakReference(activity)
                        com.lagradost.api.setContext(WeakReference(activity))
                        com.lagradost.cloudstream3.MainActivity.activity = activity
                        com.lagradost.cloudstream3.MainActivity.context = activity
                    }
                    override fun onActivityCreated(a: Activity, b: Bundle?) {
                        lastKnownActivity = WeakReference(a)
                        com.lagradost.api.setContext(WeakReference(a))
                        com.lagradost.cloudstream3.MainActivity.activity = a
                        com.lagradost.cloudstream3.MainActivity.context = a
                    }
                    override fun onActivityStarted(a: Activity) {}
                    override fun onActivityPaused(a: Activity) {}
                    override fun onActivityStopped(a: Activity) {}
                    override fun onActivitySaveInstanceState(a: Activity, b: Bundle) {}
                    override fun onActivityDestroyed(a: Activity) {
                        if (lastKnownActivity?.get() === a) {
                            lastKnownActivity = null
                            com.lagradost.api.setContext(WeakReference(a.applicationContext))
                        }
                        if (com.lagradost.cloudstream3.MainActivity.activity === a) {
                            com.lagradost.cloudstream3.MainActivity.activity = null
                            com.lagradost.cloudstream3.MainActivity.context = null
                        }
                    }
                }
            )

            extensionManager = AniyomiExtensionManager(context.applicationContext)
            Injekt.addSingletonFactory<AniyomiExtensionManager> { extensionManager!! }

            val aniyomiExtensionsPath = settingsMap?.get("aniyomiExtensionsPath") as? String
            if (aniyomiExtensionsPath != null) {
                Log.i(TAG, "Proactive Loading: Starting Aniyomi extension scan at $aniyomiExtensionsPath")
                scope.launch {
                    getInstalledAnimeExtensions(context.applicationContext, aniyomiExtensionsPath)
                    getInstalledMangaExtensions(context.applicationContext)
                    Log.i(TAG, "Proactive Loading: Aniyomi background scan completed")
                }
            }
        } catch (e: Throwable) {
            Log.e(TAG, "Init Step 2 Failed (Skipping Critical Setup): ${e.message}")
        }

        Log.i(TAG, "Runtime Host Initialized successfully")
        try {
            val cacheDir = File(context.cacheDir, "manga_pages_cache")
            if (cacheDir.exists()) {
                cacheDir.deleteRecursively()
            }
        } catch (_: Exception) {}
        initialized = true
    }

    fun cancelRequest(token: String): Boolean {
        val job = activeRequests[token] ?: return false
        Log.i(TAG, "Cancelling network request for token: $token")
        job.cancel()
        activeRequests.remove(token)
        return true
    }

    fun shutdown() {
        Log.i(TAG, "Shutting down Runtime Host...")
        try {
            initialized = false
            activeRequests.values.forEach { it.cancel() }
            activeRequests.clear()

            try {
                MangaImageProxy.stop()
            } catch (e: Exception) {
                Log.e(TAG, "Error stopping MangaImageProxy: ${e.message}")
            }

            csPathRegistry.clear()
            csMetadataRegistry.clear()
            aniyomiPathRegistry.clear()
            aniyomiIsAnimeRegistry.clear()
            Log.i(TAG, "Runtime Host shutdown complete")
        } catch (e: Exception) {
            Log.e(TAG, "Error during shutdown: ${e.message}")
        }
    }

    fun getInstalledAnimeExtensions(context: Context, path: String? = null): List<Map<String, Any?>> {
        sourceMethodsCache.entries.removeIf { it.key.endsWith("-true") }
        val extensions = extensionManager(context).fetchInstalledAnimeExtensions(path)
        
        extensions.forEach { ext ->
            ext.sources.forEach { source ->
                aniyomiPathRegistry[source.id.toString()] = path ?: ""
                aniyomiIsAnimeRegistry[source.id.toString()] = true
            }
        }

        return extensions.flatMap { ext ->
            ext.sources.map { source ->
                val baseUrl = (source as? AnimeHttpSource)?.baseUrl.orEmpty()
                val supportsLatest = (source as? eu.kanade.tachiyomi.animesource.AnimeCatalogueSource)?.supportsLatest ?: false
                val supportsPopular = source is eu.kanade.tachiyomi.animesource.AnimeCatalogueSource
                val displayName = if (ext.sources.size > 1) {
                    source.name.takeIf { it.isNotBlank() } ?: ext.name
                } else {
                    ext.name.ifBlank { source.name }
                }
                mapOf(
                    "id" to source.id.toString(),
                    "name" to displayName,
                    "baseUrl" to baseUrl,
                    "lang" to source.lang,
                    "isNsfw" to ext.isNsfw,
                    "iconUrl" to ext.iconUrl,
                    "version" to ext.versionName,
                    "pkgName" to ext.pkgName,
                    "itemType" to 1,
                    "hasUpdate" to ext.hasUpdate,
                    "isObsolete" to ext.isObsolete,
                    "isShared" to ext.isShared,
                    "isPrivate" to (!ext.isShared),
                    "supportsLatest" to supportsLatest,
                    "supportsPopular" to supportsPopular,
                )
            }
        }
    }

    fun getInstalledMangaExtensions(context: Context, path: String? = null): List<Map<String, Any?>> {
        sourceMethodsCache.entries.removeIf { it.key.endsWith("-false") }
        val extensions = extensionManager(context).fetchInstalledMangaExtensions(path)
        
        extensions.forEach { ext ->
            ext.sources.forEach { source ->
                aniyomiPathRegistry[source.id.toString()] = path ?: "" 
                aniyomiIsAnimeRegistry[source.id.toString()] = false
            }
        }

        return extensions.flatMap { ext ->
            ext.sources.map { source ->
                val baseUrl = (source as? HttpSource)?.baseUrl.orEmpty()
                val supportsLatest = (source as? eu.kanade.tachiyomi.source.CatalogueSource)?.supportsLatest ?: false
                val supportsPopular = source is eu.kanade.tachiyomi.source.CatalogueSource
                val displayName = if (ext.sources.size > 1) {
                    source.name.takeIf { it.isNotBlank() } ?: ext.name
                } else {
                    ext.name.ifBlank { source.name }
                }
                mapOf(
                    "id" to source.id.toString(),
                    "name" to displayName,
                    "baseUrl" to baseUrl,
                    "lang" to source.lang,
                    "isNsfw" to ext.isNsfw,
                    "iconUrl" to ext.iconUrl,
                    "version" to ext.versionName,
                    "pkgName" to ext.pkgName,
                    "itemType" to 0,
                    "hasUpdate" to ext.hasUpdate,
                    "isObsolete" to ext.isObsolete,
                    "isShared" to ext.isShared,
                    "isPrivate" to (!ext.isShared),
                    "supportsLatest" to supportsLatest,
                    "supportsPopular" to supportsPopular,
                )
            }
        }
    }

    @JvmStatic
    @JvmOverloads
    fun aniyomiGetPopular(
        context: Context,
        sourceId: String,
        isAnime: Boolean,
        page: Int,
        parameters: Map<String, Any?>? = null,
    ): Map<String, Any?> {
        val token = parameters?.get("token") as? String
        val job = scope.async {
            val m = media(context, sourceId, isAnime)
            m.parameters = parameters
            val res = m.getPopular(page)
            mapOf("list" to res.animes.map { it.toMap() }, "hasNextPage" to res.hasNextPage)
        }
        if (token != null) activeRequests[token] = job
        return try {
            runBlocking { job.await() }
        } finally {
            if (token != null) activeRequests.remove(token)
        }
    }

    @JvmStatic
    @JvmOverloads
    fun aniyomiGetLatestUpdates(
        context: Context,
        sourceId: String,
        isAnime: Boolean,
        page: Int,
        parameters: Map<String, Any?>? = null,
    ): Map<String, Any?> {
        val token = parameters?.get("token") as? String
        val job = scope.async {
            val m = media(context, sourceId, isAnime)
            m.parameters = parameters
            val res = m.getLatestUpdates(page)
            mapOf("list" to res.animes.map { it.toMap() }, "hasNextPage" to res.hasNextPage)
        }
        if (token != null) activeRequests[token] = job
        return try {
            runBlocking { job.await() }
        } finally {
            if (token != null) activeRequests.remove(token)
        }
    }

    @JvmStatic
    @JvmOverloads
    fun aniyomiSearch(
        context: Context,
        sourceId: String,
        isAnime: Boolean,
        query: String,
        page: Int,
        filters: List<Any?>? = null,
        parameters: Map<String, Any?>? = null,
    ): Map<String, Any?> {
        val token = parameters?.get("token") as? String
        val job = scope.async {
            val m = media(context, sourceId, isAnime)
            val combinedParams = parameters?.toMutableMap() ?: mutableMapOf()
            if (filters != null) {
                combinedParams["filters"] = filters
            }
            m.parameters = combinedParams
            val res = m.getSearchResults(query, page)
            mapOf("list" to res.animes.map { it.toMap() }, "hasNextPage" to res.hasNextPage)
        }
        if (token != null) activeRequests[token] = job
        return try {
            runBlocking { job.await() }
        } finally {
            if (token != null) activeRequests.remove(token)
        }
    }

    @JvmStatic
    fun aniyomiGetFilterList(
        context: Context,
        sourceId: String,
        isAnime: Boolean
    ): List<Map<String, Any?>> {
        val m = media(context, sourceId, isAnime)
        return if (isAnime) {
            val source = (m as? com.weebverse.runtimehost.aniyomi.AnimeSourceMethods)?.source ?: return emptyList()
            val filterList = try {
                source.getFilterList()
            } catch (e: Throwable) {
                Log.e("RuntimeBridge", "Error in getFilterList (Anime) for source $sourceId: ${e.message}", e)
                return emptyList()
            }
            filterList.list.map { serializeAnimeFilter(it) }
        } else {
            val source = (m as? com.weebverse.runtimehost.aniyomi.MangaSourceMethods)?.source ?: return emptyList()
            val filterList = try {
                source.getFilterList()
            } catch (e: Throwable) {
                Log.e("RuntimeBridge", "Error in getFilterList (Manga) for source $sourceId: ${e.message}", e)
                return emptyList()
            }
            filterList.list.map { serializeMangaFilter(it) }
        }
    }

    private fun serializeAnimeFilter(filter: eu.kanade.tachiyomi.animesource.model.AnimeFilter<*>): Map<String, Any?> {
        val type = when (filter) {
            is eu.kanade.tachiyomi.animesource.model.AnimeFilter.Header -> "Header"
            is eu.kanade.tachiyomi.animesource.model.AnimeFilter.Separator -> "Separator"
            is eu.kanade.tachiyomi.animesource.model.AnimeFilter.CheckBox -> "CheckBox"
            is eu.kanade.tachiyomi.animesource.model.AnimeFilter.TriState -> "TriState"
            is eu.kanade.tachiyomi.animesource.model.AnimeFilter.Select<*> -> "Select"
            is eu.kanade.tachiyomi.animesource.model.AnimeFilter.Group<*> -> "Group"
            is eu.kanade.tachiyomi.animesource.model.AnimeFilter.Sort -> "Sort"
            is eu.kanade.tachiyomi.animesource.model.AnimeFilter.Text -> "Text"
            else -> "Unknown"
        }

        val state: Any? = when (filter) {
            is eu.kanade.tachiyomi.animesource.model.AnimeFilter.Group<*> -> {
                filter.state.map { serializeAnimeFilter(it as eu.kanade.tachiyomi.animesource.model.AnimeFilter<*>) }
            }
            is eu.kanade.tachiyomi.animesource.model.AnimeFilter.Sort -> {
                mapOf("index" to filter.state?.index, "ascending" to filter.state?.ascending)
            }
            else -> filter.state
        }

        val values: List<String>? = when (filter) {
            is eu.kanade.tachiyomi.animesource.model.AnimeFilter.Select<*> -> {
                filter.values.map { it.toString() }
            }
            is eu.kanade.tachiyomi.animesource.model.AnimeFilter.Sort -> {
                filter.values.toList()
            }
            else -> null
        }

        return mapOf(
            "name" to filter.name,
            "type" to type,
            "state" to state,
            "values" to values
        )
    }

    private fun serializeMangaFilter(filter: eu.kanade.tachiyomi.source.model.Filter<*>): Map<String, Any?> {
        val type = when (filter) {
            is eu.kanade.tachiyomi.source.model.Filter.Header -> "Header"
            is eu.kanade.tachiyomi.source.model.Filter.Separator -> "Separator"
            is eu.kanade.tachiyomi.source.model.Filter.CheckBox -> "CheckBox"
            is eu.kanade.tachiyomi.source.model.Filter.TriState -> "TriState"
            is eu.kanade.tachiyomi.source.model.Filter.Select<*> -> "Select"
            is eu.kanade.tachiyomi.source.model.Filter.Group<*> -> "Group"
            is eu.kanade.tachiyomi.source.model.Filter.Sort -> "Sort"
            is eu.kanade.tachiyomi.source.model.Filter.Text -> "Text"
            else -> "Unknown"
        }

        val state: Any? = when (filter) {
            is eu.kanade.tachiyomi.source.model.Filter.Group<*> -> {
                filter.state.map { serializeMangaFilter(it as eu.kanade.tachiyomi.source.model.Filter<*>) }
            }
            is eu.kanade.tachiyomi.source.model.Filter.Sort -> {
                mapOf("index" to filter.state?.index, "ascending" to filter.state?.ascending)
            }
            else -> filter.state
        }

        val values: List<String>? = when (filter) {
            is eu.kanade.tachiyomi.source.model.Filter.Select<*> -> {
                filter.values.map { it.toString() }
            }
            is eu.kanade.tachiyomi.source.model.Filter.Sort -> {
                filter.values.toList()
            }
            else -> null
        }

        return mapOf(
            "name" to filter.name,
            "type" to type,
            "state" to state,
            "values" to values
        )
    }

    @JvmStatic
    @JvmOverloads
    fun aniyomiGetDetail(
        context: Context,
        sourceId: String,
        isAnime: Boolean,
        mediaMap: Map<String, Any?>,
        parameters: Map<String, Any?>? = null,
    ): Map<String, Any?> {
        val token = parameters?.get("token") as? String
        val job = scope.async {
            val m = media(context, sourceId, isAnime)
            m.parameters = parameters
            val rawUrl = mediaMap["url"] as? String ?: ""
            val rawGenre = mediaMap["genre"]
            val genreString = when (rawGenre) {
                is List<*> -> rawGenre.mapNotNull { it?.toString()?.trim() }.filter { it.isNotEmpty() }.joinToString(", ")
                is String -> rawGenre
                else -> null
            }
            val anime = SAnime.create().apply {
                title = mediaMap["title"] as? String ?: ""
                url = normalizeMediaUrl(rawUrl, m.baseUrl)
                thumbnail_url = (mediaMap["thumbnail_url"] as? String)?.takeIf { it.isNotBlank() }?.normalizeUrl()
                description = mediaMap["description"] as? String
                artist = mediaMap["artist"] as? String
                author = mediaMap["author"] as? String
                genre = genreString
                (mediaMap["fetch_type"] as? String)?.let { rawFetchType ->
                    FetchType.values().firstOrNull { it.name.equals(rawFetchType, ignoreCase = true) }?.let {
                        fetch_type = it
                    }
                }
                parseMemoObject(mediaMap["memo"])?.let { memo = it }
            }

            var detailsError: Throwable? = null
            val details = try {
                m.getDetails(anime)
            } catch (e: Throwable) {
                detailsError = e
                null
            }
            if (details != null) {
                runCatching { anime.copyFrom(details) }
            } else if (isCloudflareThrowable(detailsError)) {
                throw detailsError!!
            }
            val eps = try {
                if (isAnime) m.getEpisodeList(anime) else m.getChapterList(anime)
            } catch (e: Throwable) {
                if (isCloudflareThrowable(detailsError)) {
                    throw detailsError!!
                }
                throw e
            }
            if (eps.isEmpty() && detailsError != null && !com.weebverse.runtimehost.aniyomi.isUnimplementedError(detailsError)) {
                throw detailsError
            }

            val resolvedTitle = details?.title?.takeIf { it.isNotBlank() } ?: anime.title
            val resolvedUrl = details?.url?.takeIf { it.isNotBlank() } ?: anime.url
            val resolvedCover = details?.thumbnail_url?.takeIf { it.isNotBlank() } ?: anime.thumbnail_url

            mapOf(
                "title" to resolvedTitle,
                "url" to resolvedUrl,
                "cover" to resolvedCover,
                "artist" to (details?.artist ?: anime.artist),
                "author" to (details?.author ?: anime.author),
                "description" to (details?.description ?: anime.description),
                "genre" to (details?.getGenres() ?: anime.getGenres()),
                "status" to (details?.status ?: anime.status),
                "memo" to anime.memo.takeIf { it.isNotEmpty() }?.toString(),
                "episodes" to eps.map {
                    val parsed = parseEpisodeInfoFromName(it.name)
                    val seasonNum = parsed.second
                    val epNum = if (it.episode_number != -1f) {
                        it.episode_number
                    } else if (parsed.first >= 0f) {
                        parsed.first
                    } else if (it.name.contains("oneshot", ignoreCase = true)) {
                        1f
                    } else {
                        -1f
                    }

                    mapOf(
                        "name" to it.name,
                        "original_name" to it.name,
                        "url" to it.url,
                        "date_upload" to it.date_upload,
                        "episode_number" to epNum,
                        "season" to seasonNum,
                        "scanlator" to it.scanlator,
                        "thumbnail" to it.preview_url,
                        "filler" to it.fillermark,
                        "description" to it.summary,
                        "memo" to it.memo.takeIf { obj -> obj.isNotEmpty() }?.toString()
                    )
                }
            )
        }
        if (token != null) activeRequests[token] = job
        return try {
            runBlocking { job.await() }
        } finally {
            if (token != null) activeRequests.remove(token)
        }
    }

    private fun buildSEpisode(episodeMap: Map<String, Any?>, m: AniyomiSourceMethods): SEpisode {
        val rawEpisodeUrl = episodeMap["url"] as? String ?: ""
        val parsedEpNum = (episodeMap["episode_number"] as? Number)?.toFloat()
            ?: (episodeMap["episode_number"] as? String)?.toFloatOrNull()
            ?: 0f
        val parsedDateUpload = (episodeMap["date_upload"] as? Number)?.toLong()
            ?: (episodeMap["date_upload"] as? String)?.toLongOrNull()
            ?: 0L
        return SEpisode.create().apply {
            name = (episodeMap["original_name"] as? String)?.takeIf { it.isNotBlank() }
                ?: (episodeMap["name"] as? String)
                ?: ""
            url = normalizeMediaUrl(rawEpisodeUrl, m.baseUrl)
            episode_number = parsedEpNum
            date_upload = parsedDateUpload
            scanlator = episodeMap["scanlator"] as? String
            summary = episodeMap["description"] as? String
            preview_url = episodeMap["thumbnail"] as? String
            fillermark = episodeMap["filler"] as? Boolean ?: false
            parseMemoObject(episodeMap["memo"])?.let { memo = it }
        }
    }

    @JvmStatic
    @JvmOverloads
    fun aniyomiGetVideoList(
        context: Context,
        sourceId: String,
        isAnime: Boolean,
        episodeMap: Map<String, Any?>,
        parameters: Map<String, Any?>? = null,
    ): List<Map<String, Any?>> {
        val token = parameters?.get("token") as? String
        val job = scope.async {
            val m = media(context, sourceId, isAnime)
            m.parameters = parameters
            val ep = buildSEpisode(episodeMap, m)
            val httpSource = m.getHttpSource() as? AnimeHttpSource
            m.getVideoList(ep).map { videoToMap(it, httpSource) }
        }
        if (token != null) activeRequests[token] = job
        return try {
            runBlocking { job.await() }
        } finally {
            if (token != null) activeRequests.remove(token)
        }
    }

    @JvmStatic
    @JvmOverloads
    fun aniyomiGetVideoListStream(
        context: Context,
        sourceId: String,
        episodeMap: Map<String, Any?>,
        onVideoFound: (Map<String, Any?>) -> Unit,
        parameters: Map<String, Any?>? = null,
    ) {
        val token = parameters?.get("token") as? String
        val extractionJob = kotlinx.coroutines.SupervisorJob()
        if (token != null) activeRequests[token] = extractionJob
        val handler = kotlinx.coroutines.CoroutineExceptionHandler { _, t ->
            Log.w(TAG, "Isolated aniyomi stream coroutine error: ${t.message}", t)
        }

        try {
            runBlocking(extractionJob + Dispatchers.IO + handler) {
                val m = media(context, sourceId, true)
                m.parameters = parameters
                val ep = buildSEpisode(episodeMap, m)
                val httpSource = m.getHttpSource() as? AnimeHttpSource
                m.getVideoListStream(ep) { video ->
                    onVideoFound(videoToMap(video, httpSource))
                }
            }
        } catch (e: Throwable) {
            if (e !is CancellationException) {
                Log.e(TAG, "aniyomiGetVideoListStream error: ${e.message}", e)
            }
            throw e
        } finally {
            if (token != null) activeRequests.remove(token)
            extractionJob.cancel()
        }
    }

    @JvmStatic
    @JvmOverloads
    fun aniyomiStopHttpServer(
        context: Context,
        sourceId: String,
        isAnime: Boolean,
    ): Boolean {
        if (!isAnime) return false
        return try {
            val m = media(context, sourceId, isAnime)
            var stopped = (m as? AnimeSourceMethods)?.stopHttpServer() ?: false
            val httpSource = m.getHttpSource() as? AnimeHttpSource
            val server = httpSource?.server
            if (server != null && (server.isAlive || server.isRunning())) {
                server.stop()
                stopped = true
            }
            if (stopped) {
                Log.d("RuntimeBridge", "Successfully stopped HTTP server for source: $sourceId")
            }
            stopped
        } catch (e: Exception) {
            Log.e("RuntimeBridge", "Failed to stop HTTP server for source: $sourceId", e)
            false
        }
    }

    @JvmStatic
    @JvmOverloads
    fun aniyomiGetImageBytes(
        context: Context,
        sourceId: String,
        isAnime: Boolean,
        url: String,
    ): ByteArray? {
        return try {
            val m = media(context, sourceId, isAnime)
            val httpSource = m.getHttpSource()
            if (httpSource is HttpSource) {
                val page = Page(0, "", url)
                val bytes = runCatching {
                    runBlocking {
                        httpSource.getImage(page).use { response ->
                            if (response.isSuccessful) response.body.bytes() else null
                        }
                    }
                }.getOrNull()
                if (bytes != null) return bytes

                return httpSource.client.newCall(httpSource.imageRequest(page)).execute().use { response ->
                    if (response.isSuccessful) response.body.bytes() else null
                }
            }
            val client = when (httpSource) {
                is AnimeHttpSource -> httpSource.client
                else -> Injekt.get<NetworkHelper>().client
            }
            val headers = when (httpSource) {
                is AnimeHttpSource -> httpSource.headers
                else -> okhttp3.Headers.Builder().build()
            }
            val request = okhttp3.Request.Builder()
                .url(url)
                .headers(headers)
                .build()
            client.newCall(request).execute().use { response ->
                if (response.isSuccessful) {
                    response.body.bytes()
                } else {
                    Log.e("RuntimeBridge", "Failed to download image: HTTP ${response.code}")
                    null
                }
            }
        } catch (e: Exception) {
            Log.e("RuntimeBridge", "Failed to get image bytes for url $url", e)
            null
        }
    }

    @JvmStatic
    @JvmOverloads
    fun aniyomiGetPageList(
        context: Context,
        sourceId: String,
        isAnime: Boolean,
        chapterMap: Map<String, Any?>,
        parameters: Map<String, Any?>? = null,
    ): List<Map<String, Any?>> {
        val token = parameters?.get("token") as? String
        val job = scope.async {
            val m = media(context, sourceId, isAnime)
            m.parameters = parameters
            val rawChapterUrl = chapterMap["url"] as? String ?: ""
            val parsedChapterNum = (chapterMap["chapter_number"] as? Number)?.toFloat()
                ?: (chapterMap["episode_number"] as? Number)?.toFloat()
                ?: (chapterMap["chapter_number"] as? String)?.toFloatOrNull()
                ?: (chapterMap["episode_number"] as? String)?.toFloatOrNull()
                ?: -1f
            val parsedDateUpload = (chapterMap["date_upload"] as? Number)?.toLong()
                ?: (chapterMap["date_upload"] as? String)?.toLongOrNull()
                ?: 0L
            val chapter = SChapter.create().apply {
                name = (chapterMap["original_name"] as? String)?.takeIf { it.isNotBlank() }
                    ?: (chapterMap["name"] as? String)
                    ?: ""
                url = normalizeMediaUrl(rawChapterUrl, m.baseUrl)
                chapter_number = parsedChapterNum
                date_upload = parsedDateUpload
                scanlator = chapterMap["scanlator"] as? String
                val rawMemo = chapterMap["memo"] ?: chapterMap["extra"]
                parseMemoObject(rawMemo)?.let { memo = it }
            }

            val rawPages = m.getPageList(chapter)
            val reIndexedPages = rawPages.mapIndexed { index, page ->
                Page(index, page.url, page.imageUrl, page.uri)
            }
            val httpSource = m.getHttpSource() as? HttpSource

            val sourceName = httpSource?.name?.lowercase() ?: ""
            val sourceClassName = httpSource?.javaClass?.name?.lowercase() ?: ""
            val isBypassed = sourceName.contains("mangadex") ||
                    sourceClassName.contains("mangadex") ||
                    sourceId.equals("mangadex", ignoreCase = true)
            val isWhitelisted = sourceName.contains("mangafire") ||
                    sourceClassName.contains("mangafire") ||
                    sourceId.equals("mangafire", ignoreCase = true)

            val overridesClient = try {
                val networkHelper = uy.kohesive.injekt.Injekt.get<eu.kanade.tachiyomi.network.NetworkHelper>()
                httpSource?.client !== networkHelper.client
            } catch (_: Exception) {
                false
            }

            val hasCustomGetImage = if (httpSource != null) {
                try {
                    val method = httpSource.javaClass.getMethod("getImage", Page::class.java, kotlin.coroutines.Continuation::class.java)
                    method.declaringClass != HttpSource::class.java
                } catch (_: Exception) {
                    false
                }
            } else {
                false
            }

            val useProxy = !isBypassed && (isWhitelisted || hasCustomGetImage || overridesClient)
            Log.i("RuntimeBridge", "Source '${sourceId}': isBypassed=$isBypassed, isWhitelisted=$isWhitelisted, hasCustomGetImage=$hasCustomGetImage, overridesClient=$overridesClient -> useProxy=$useProxy")
            val proxyPort = if (useProxy) MangaImageProxy.start() else 0

            val semaphore = Semaphore(5)
            val resolvedPages = reIndexedPages.map { page ->
                async(Dispatchers.IO) {
                    semaphore.withPermit {
                        if (httpSource != null && page.imageUrl.isNullOrBlank()) {
                            val fetchedUrl = runCatching { httpSource.getImageUrl(page) }.getOrNull()
                            if (!fetchedUrl.isNullOrBlank()) {
                                Page(page.index, page.url, fetchedUrl, page.uri)
                            } else {
                                page
                            }
                        } else {
                            page
                        }
                    }
                }
            }.awaitAll()

            resolvedPages.map { resolvedPage ->
                val imageReq = if (httpSource != null) {
                    runCatching { httpSource.imageRequest(resolvedPage) }.getOrNull()
                } else null
                val imageUrl = imageReq?.url?.toString()
                    ?.takeIf { it.isNotBlank() }
                    ?: resolvedPage.imageUrl
                    ?: ""

                if (useProxy && proxyPort > 0) {
                    val proxyUrl = if (imageUrl.isNotEmpty() || resolvedPage.url.isNotEmpty()) {
                        "http://127.0.0.1:$proxyPort/image?sourceId=${URLEncoder.encode(sourceId, "UTF-8")}&imageUrl=${URLEncoder.encode(imageUrl, "UTF-8")}&pageUrl=${URLEncoder.encode(resolvedPage.url, "UTF-8")}&pageNumber=${resolvedPage.index}"
                    } else {
                        imageUrl
                    }
                    mapOf("url" to proxyUrl, "headers" to emptyMap<String, String>())
                } else {
                    val headersMap = mutableMapOf<String, String>()
                    imageReq?.headers?.let { reqHeaders ->
                        for (i in 0 until reqHeaders.size) {
                            headersMap[reqHeaders.name(i)] = reqHeaders.value(i)
                        }
                    }
                    if (headersMap.keys.none { it.equals("Cookie", ignoreCase = true) } && imageUrl.startsWith("http")) {
                        val cookieStr = runCatching {
                            val parsed = java.net.URI(imageUrl)
                            val hostOrigin = "${parsed.scheme}://${parsed.host}"
                            android.webkit.CookieManager.getInstance().getCookie(imageUrl)
                                ?: android.webkit.CookieManager.getInstance().getCookie(hostOrigin)
                        }.getOrNull()
                        if (!cookieStr.isNullOrBlank()) {
                            headersMap["Cookie"] = cookieStr
                        }
                    }
                    if (imageUrl.startsWith("http")) {
                        runCatching {
                            val host = java.net.URI(imageUrl).host
                            var customUa = System.getProperty("weebverse.ua.$host")
                            if (customUa.isNullOrBlank() && host != null) {
                                val parts = host.split(".")
                                if (parts.size >= 2) {
                                    customUa = System.getProperty("weebverse.ua.${parts.takeLast(2).joinToString(".")}")
                                }
                            }
                            if (!customUa.isNullOrBlank()) {
                                headersMap.keys.filter { it.equals("User-Agent", ignoreCase = true) }.toList().forEach {
                                    headersMap.remove(it)
                                }
                                headersMap["User-Agent"] = customUa
                            }
                        }
                    }
                    mapOf("url" to imageUrl, "headers" to headersMap)
                }
            }
        }
        if (token != null) activeRequests[token] = job
        return try {
            runBlocking { job.await() }
        } finally {
            if (token != null) activeRequests.remove(token)
        }
    }

    private data class PrefHandlers(
        val pref: androidx.preference.Preference,
        val click: androidx.preference.Preference.OnPreferenceClickListener?,
        val change: androidx.preference.Preference.OnPreferenceChangeListener?
    )

    private val sourcePreferences = mutableMapOf<String, MutableMap<String, PrefHandlers>>()

    @android.annotation.SuppressLint("RestrictedApi")
    fun aniyomiGetPreference(
        context: Context,
        sourceId: String,
        isAnime: Boolean,
    ): List<Map<String, Any?>> = runBlocking {
        sourcePreferences.remove(sourceId)
        
        val prefManager = androidx.preference.PreferenceManager(context)
        prefManager.sharedPreferencesName = "source_$sourceId"
        
        val screen: androidx.preference.PreferenceScreen = try {
            prefManager.createPreferenceScreen(context)
        } catch (t: Throwable) {
            android.util.Log.w("RuntimeBridge", "createPreferenceScreen failed ($t), using reflection fallback")
            try {
                val constructor = androidx.preference.PreferenceScreen::class.java.getDeclaredConstructor(
                    Context::class.java,
                    android.util.AttributeSet::class.java
                )
                constructor.isAccessible = true
                val ps = constructor.newInstance(context, null)
                try {
                    val onAttached = androidx.preference.Preference::class.java.getDeclaredMethod(
                        "onAttachedToHierarchy",
                        androidx.preference.PreferenceManager::class.java
                    )
                    onAttached.isAccessible = true
                    onAttached.invoke(ps, prefManager)
                } catch (_: Throwable) {}
                ps
            } catch (t2: Throwable) {
                android.util.Log.e("RuntimeBridge", "Failed to construct PreferenceScreen: $t2", t2)
                return@runBlocking emptyList<Map<String, Any?>>()
            }
        }
        
        try {
            media(context, sourceId, isAnime).setupPreferenceScreen(screen)
        } catch (e: com.weebverse.runtimehost.aniyomi.NoPreferenceScreenException) {
            return@runBlocking emptyList<Map<String, Any?>>()
        } catch (t: Throwable) {
            android.util.Log.w("RuntimeBridge", "setupPreferenceScreen failed for source $sourceId: $t")
            if (screen.preferenceCount == 0) {
                return@runBlocking emptyList<Map<String, Any?>>()
            }
        }

        val list = mutableListOf<Map<String, Any?>>()
        val store = sourcePreferences.getOrPut(sourceId) { mutableMapOf() }

        fun walk(group: androidx.preference.PreferenceGroup) {
            for (i in 0 until group.preferenceCount) {
                val p = group.getPreference(i) ?: continue
                val prefKey = p.key
                if (!prefKey.isNullOrBlank()) {
                    store[prefKey] = PrefHandlers(p, p.onPreferenceClickListener, p.onPreferenceChangeListener)

                    val map = mutableMapOf(
                        "key" to prefKey,
                        "title" to p.title?.toString(),
                        "summary" to p.summary?.toString(),
                        "enabled" to p.isEnabled,
                        "type" to when (p) {
                            is androidx.preference.ListPreference -> "list"
                            is androidx.preference.MultiSelectListPreference -> "multi_select"
                            is androidx.preference.SwitchPreferenceCompat -> "switch"
                            is androidx.preference.EditTextPreference -> "text"
                            is androidx.preference.CheckBoxPreference -> "checkbox"
                            else -> "other"
                        },
                        "value" to when (p) {
                            is androidx.preference.ListPreference -> p.value
                            is androidx.preference.MultiSelectListPreference -> p.values?.toList() ?: emptyList<String>()
                            is androidx.preference.SwitchPreferenceCompat -> p.isChecked
                            is androidx.preference.EditTextPreference -> p.text
                            is androidx.preference.CheckBoxPreference -> p.isChecked
                            else -> null
                        }
                    )

                    if (p is androidx.preference.ListPreference) {
                        map["entries"] = p.entries?.map { it.toString() }
                        map["entryValues"] = p.entryValues?.map { it.toString() }
                    } else if (p is androidx.preference.MultiSelectListPreference) {
                        map["entries"] = p.entries?.map { it.toString() }
                        map["entryValues"] = p.entryValues?.map { it.toString() }
                    }

                    list += map
                }
                if (p is androidx.preference.PreferenceGroup) walk(p)
            }
        }

        try {
            walk(screen)
        } catch (t: Throwable) {
            android.util.Log.w("RuntimeBridge", "Walking preferences failed for source $sourceId: $t")
        }
        list
    }

    fun aniyomiSavePreference(
        context: Context,
        sourceId: String,
        key: String,
        action: String?,
        value: Any?,
    ): Boolean = runBlocking(Dispatchers.Main) {
        val isAnime = aniyomiIsAnimeRegistry[sourceId] ?: true
        val handler = sourcePreferences[sourceId]?.get(key) ?: return@runBlocking false
        val pref = handler.pref
        
        val actualAction = action ?: "change"

        val actualValue = if (pref is androidx.preference.MultiSelectListPreference && value is List<*>) {
            value.filterIsInstance<String>().toSet()
        } else {
            value
        }

        try {
            if (actualAction == "click") {
                handler.click?.onPreferenceClick(pref)
            } else {
                handler.change?.onPreferenceChange(pref, actualValue)
            }
        } catch (t: Throwable) {
            android.util.Log.w("RuntimeBridge", "Preference listener error for $sourceId/$key: $t")
        }

        val prefs = context.getSharedPreferences("source_$sourceId", Context.MODE_PRIVATE)
        val editor = prefs.edit()

        when (pref) {
            is androidx.preference.SwitchPreferenceCompat -> {
                val b = value as? Boolean ?: return@runBlocking false
                pref.isChecked = b
                editor.putBoolean(key, b)
            }
            is androidx.preference.ListPreference -> {
                val s = value as? String ?: value?.toString() ?: return@runBlocking false
                pref.value = s
                editor.putString(key, s)
            }
            is androidx.preference.EditTextPreference -> {
                val s = value as? String ?: value?.toString() ?: return@runBlocking false
                pref.text = s
                editor.putString(key, s)
            }
            is androidx.preference.MultiSelectListPreference -> {
                val newSet = when (value) {
                    is List<*> -> value.filterIsInstance<String>().toSet()
                    is Set<*> -> value.filterIsInstance<String>().toSet()
                    else -> emptySet()
                }
                pref.values = newSet.toMutableSet()
                editor.putStringSet(key, newSet)
            }
            is androidx.preference.CheckBoxPreference -> {
                val b = value as? Boolean ?: return@runBlocking false
                pref.isChecked = b
                editor.putBoolean(key, b)
            }
        }
        editor.apply()

        true
    }

    @JvmStatic
    fun csGetLastLoadError(): String? = PluginManager.lastLoadError

    fun csLoadPlugin(context: Context, path: String): Boolean {
        val file = File(path)
        if (!file.exists()) {
            PluginManager.lastLoadError = "Plugin file not found: $path"
            Log.e(TAG, "Plugin file not found: $path")
            return false
        }
        
        return runBlocking {
            val success = PluginManager.loadPlugin(context, file)
            if (success) {
                val staleKeys = csMetadataRegistry.entries
                    .filter { it.value.sourcePlugin == path }
                    .map { it.key }
                staleKeys.forEach {
                    csMetadataRegistry.remove(it)
                    csPathRegistry.remove(it)
                }
                val pluginData = PluginManager.getPluginsOnline()
                var registeredCount = 0
                APIHolder.apis.forEach { provider ->
                    if (provider.sourcePlugin == path) {
                        val data = pluginData.firstOrNull { it.filePath == provider.sourcePlugin }
                            ?: pluginData.firstOrNull { it.filePath == path }
                        val pluginInstance = PluginManager.plugins[provider.sourcePlugin]
                            ?: PluginManager.plugins[path]
                        val hasSettings = (pluginInstance as? com.lagradost.cloudstream3.plugins.Plugin)?.openSettings != null
                        val resolvedInternal = data?.internalName?.takeIf { it.isNotBlank() } ?: file.nameWithoutExtension
                        val resolvedSourcePlugin = provider.sourcePlugin ?: path
                        val registryKey = "$resolvedSourcePlugin|${provider.name}"
                        csPathRegistry[registryKey] = path
                        csMetadataRegistry[registryKey] = ProviderMetadata(
                            id = provider.name,
                            name = provider.name,
                            mainUrl = provider.mainUrl,
                            lang = provider.lang,
                            sourcePlugin = resolvedSourcePlugin,
                            iconUrl = data?.iconUrl,
                            internalName = resolvedInternal,
                            hasSettings = hasSettings,
                            version = data?.version?.takeIf { it > 0 }?.toString(),
                            supportedTypes = provider.supportedTypes.map { it.name },
                        )
                        registeredCount++
                        Log.d(TAG, "Registered CloudStream Provider: ${provider.name} (internal=$resolvedInternal, bucket=$resolvedSourcePlugin)")
                    }
                }
                if (registeredCount == 0) {
                    val data = pluginData.firstOrNull { it.filePath == path }
                    val pluginInstance = PluginManager.plugins[path]
                    val hasSettings = (pluginInstance as? com.lagradost.cloudstream3.plugins.Plugin)?.openSettings != null
                    val fallbackName = data?.name?.takeIf { it.isNotBlank() } ?: file.nameWithoutExtension
                    val resolvedInternal = data?.internalName?.takeIf { it.isNotBlank() } ?: file.nameWithoutExtension
                    val registryKey = "$path|$fallbackName"
                    csPathRegistry[registryKey] = path
                    csMetadataRegistry[registryKey] = ProviderMetadata(
                        id = fallbackName,
                        name = fallbackName,
                        mainUrl = data?.url ?: "",
                        lang = "all",
                        sourcePlugin = path,
                        iconUrl = data?.iconUrl,
                        internalName = resolvedInternal,
                        hasSettings = hasSettings,
                        version = data?.version?.takeIf { it > 0 }?.toString(),
                    )
                    Log.d(TAG, "Registered extractor-only CloudStream plugin: $fallbackName")
                }
            }
            success
        }
    }

    @JvmOverloads
    fun csUnloadPlugin(apiName: String, path: String? = null): Boolean {
        if (apiName.isBlank() && path.isNullOrBlank()) return false

        val hasExplicitPath = !path.isNullOrBlank()
        val matchedEntries = csMetadataRegistry.entries.filter { (_, meta) ->
            if (hasExplicitPath) {
                meta.sourcePlugin == path
            } else {
                apiName.isNotBlank() && (
                    meta.name.equals(apiName, ignoreCase = true) ||
                    meta.internalName?.equals(apiName, ignoreCase = true) == true ||
                    File(meta.sourcePlugin ?: "").nameWithoutExtension.equals(apiName, ignoreCase = true)
                )
            }
        }

        val sourcePluginsToUnload = mutableSetOf<String>()
        if (hasExplicitPath) {
            sourcePluginsToUnload.add(path!!)
        } else {
            matchedEntries.mapNotNull { it.value.sourcePlugin }.forEach { sourcePluginsToUnload.add(it) }
            APIHolder.apis.filter {
                apiName.isNotBlank() && it.name.equals(apiName, ignoreCase = true)
            }.mapNotNull { it.sourcePlugin }.forEach { sourcePluginsToUnload.add(it) }
        }

        val keysToRemove = matchedEntries.map { it.key }.toMutableSet()
        csMetadataRegistry.entries.filter { it.value.sourcePlugin in sourcePluginsToUnload }
            .forEach { keysToRemove.add(it.key) }
        keysToRemove.forEach {
            csMetadataRegistry.remove(it)
            csPathRegistry.remove(it)
        }

        fun matchesUnloadTarget(provider: com.lagradost.cloudstream3.MainAPI): Boolean {
            if (hasExplicitPath) {
                return provider.sourcePlugin == path
            }
            return (apiName.isNotBlank() && provider.name.equals(apiName, ignoreCase = true)) ||
                (provider.sourcePlugin != null && provider.sourcePlugin in sourcePluginsToUnload)
        }

        val removedCount: Int
        synchronized(APIHolder.apis) {
            removedCount = APIHolder.apis.count(::matchesUnloadTarget)
            APIHolder.apis.removeIf(::matchesUnloadTarget)
        }
        synchronized(APIHolder.allProviders) {
            APIHolder.allProviders.removeIf(::matchesUnloadTarget)
        }

        sourcePluginsToUnload.forEach { sp ->
            PluginManager.unloadPlugin(sp)
        }
        if (sourcePluginsToUnload.isEmpty() && apiName.isNotBlank()) {
            PluginManager.unloadPlugin(apiName)
        }
        Log.i(TAG, "Unloaded $removedCount providers for plugin: $apiName (paths=$sourcePluginsToUnload)")
        return true
    }

    fun csGetRegisteredProviders(): List<Map<String, Any?>> {
        return csMetadataRegistry.values.map { provider ->
            mapOf(
                "id" to provider.name,
                "name" to provider.name,
                "url" to provider.mainUrl,
                "language" to provider.lang,
                "plugin" to (provider.sourcePlugin ?: ""),
                "iconUrl" to (provider.iconUrl ?: ""),
                "internalName" to (provider.internalName?.takeIf { it.isNotBlank() } ?: provider.name),
                "version" to (provider.version ?: "1"),
                "itemType" to 1,
                "hasSettings" to provider.hasSettings,
                "supportedTypes" to provider.supportedTypes,
            )
        }
    }

    private fun resolveCsProvider(
        apiName: String,
        sourcePlugin: String? = null,
    ): com.lagradost.cloudstream3.MainAPI? {
        if (!sourcePlugin.isNullOrBlank()) {
            APIHolder.apis.find {
                it.sourcePlugin == sourcePlugin && (
                    it.name.equals(apiName, ignoreCase = true) ||
                        it.javaClass.simpleName.equals(apiName, ignoreCase = true)
                )
            }?.let { return it }
        }
        return APIHolder.apis.find { it.name.equals(apiName, ignoreCase = true) }
            ?: APIHolder.apis.find { it.javaClass.simpleName.equals(apiName, ignoreCase = true) }
    }

    fun resolveActivity(context: Context): Activity? {
        var ctx: Context? = context
        while (ctx != null) {
            if (ctx is Activity) return ctx
            ctx = if (ctx is ContextWrapper) ctx.baseContext else null
        }
        val cached = lastKnownActivity?.get()
        if (cached is Activity) return cached
        return null
    }

    private fun isSubclassOfAppCompatActivity(cls: Class<*>): Boolean {
        var c: Class<*>? = cls
        while (c != null) {
            if (c.name == "androidx.appcompat.app.AppCompatActivity") return true
            c = c.superclass
        }
        return false
    }

    fun resolveAppCompatActivity(context: Context): androidx.appcompat.app.AppCompatActivity? {
        val act = resolveActivity(context)
        if (act != null && isSubclassOfAppCompatActivity(act.javaClass)) {
            return act as? androidx.appcompat.app.AppCompatActivity
        }
        return null
    }

    @JvmStatic
    @JvmOverloads
    fun csOpenSettings(
        context: Context,
        pluginName: String,
        sourcePlugin: String? = null,
    ): Boolean {
        val meta = (if (!sourcePlugin.isNullOrBlank()) {
            csMetadataRegistry["$sourcePlugin|$pluginName"]
                ?: csMetadataRegistry.values.firstOrNull {
                    it.sourcePlugin == sourcePlugin && (
                        it.name.equals(pluginName, ignoreCase = true) ||
                            it.id.equals(pluginName, ignoreCase = true) ||
                            it.internalName?.equals(pluginName, ignoreCase = true) == true
                        )
                }
                ?: csMetadataRegistry.values.firstOrNull { it.sourcePlugin == sourcePlugin }
        } else {
            null
        })
            ?: csMetadataRegistry[pluginName]
            ?: csMetadataRegistry.values.firstOrNull {
                it.name.equals(pluginName, ignoreCase = true) ||
                    it.id.equals(pluginName, ignoreCase = true) ||
                    it.internalName?.equals(pluginName, ignoreCase = true) == true
            }
        val pluginKey = meta?.sourcePlugin ?: sourcePlugin
        val pluginInstance = pluginKey?.let { PluginManager.plugins[it] }
        val plugin = pluginInstance as? com.lagradost.cloudstream3.plugins.Plugin ?: return false
        val openSettingsFn = plugin.openSettings ?: return false

        val realAppCompat = resolveAppCompatActivity(context)
        val liveActivity = realAppCompat ?: resolveActivity(context)
        if (liveActivity == null || liveActivity.isFinishing || liveActivity.isDestroyed) {
            Log.w(TAG, "Cannot open settings for $pluginName: no active live Activity")
            return false
        }
        if (realAppCompat != null && realAppCompat.supportFragmentManager.isStateSaved) {
            Log.w(TAG, "Cannot open settings for $pluginName: FragmentManager state already saved")
            return false
        }

        val act: Activity = realAppCompat ?: com.lagradost.cloudstream3.plugins.AppCompatActivityWrapper(liveActivity)

        val appCtx = liveActivity.applicationContext ?: liveActivity
        com.lagradost.cloudstream3.AcraApplication.context = appCtx
        com.lagradost.cloudstream3.CloudStreamApp.context = appCtx
        com.lagradost.cloudstream3.MainActivity.activity = act
        com.lagradost.cloudstream3.MainActivity.context = act

        if (realAppCompat == null) {
            try {
                val styleClass = Class.forName("com.google.android.material.R\$style")
                val field = styleClass.getField("Theme_Material3_Dark_NoActionBar")
                val themeId = field.getInt(null)
                act.setTheme(themeId)
            } catch (e: Throwable) {
                Log.e(TAG, "Failed to setTheme programmatically via reflection", e)
            }
        }

        val fm = realAppCompat?.supportFragmentManager
        val fragmentsBefore = fm?.fragments?.toSet().orEmpty()

        return try {
            openSettingsFn(act)
            if (fm != null && !fm.isDestroyed && !fm.isStateSaved) {
                fm.executePendingTransactions()
            }
            true
        } catch (t: Throwable) {
            Log.e(TAG, "Failed to open settings for $pluginName: ${t.message}", t)
            if (fm != null && !fm.isDestroyed) {
                try {
                    val added = fm.fragments.filter { it !in fragmentsBefore }
                    for (frag in added) {
                        try {
                            if (frag is androidx.fragment.app.DialogFragment) {
                                frag.dismissAllowingStateLoss()
                            } else {
                                fm.beginTransaction().remove(frag).commitNowAllowingStateLoss()
                            }
                        } catch (_: Throwable) {}
                    }
                } catch (_: Throwable) {}
            }
            false
        }
    }


    @JvmStatic
    @JvmOverloads
    fun csGetPopular(
        context: Context,
        apiName: String,
        page: Int,
        parameters: Map<String, Any?>? = null,
    ): Map<String, Any?> {
        val sourcePlugin = parameters?.get("sourcePlugin") as? String
        val provider = resolveCsProvider(apiName, sourcePlugin)
            ?: throw IllegalArgumentException("Provider '$apiName' not found")
        return runBlocking {
            com.weebverse.runtimehost.cloudstream.CloudStreamSourceMethods(provider).getPopular(page)
        }
    }

    @JvmStatic
    @JvmOverloads
    fun csGetLatestUpdates(
        context: Context,
        apiName: String,
        page: Int,
        parameters: Map<String, Any?>? = null,
    ): Map<String, Any?> {
        val sourcePlugin = parameters?.get("sourcePlugin") as? String
        val provider = resolveCsProvider(apiName, sourcePlugin)
            ?: throw IllegalArgumentException("Provider '$apiName' not found")
        return runBlocking {
            com.weebverse.runtimehost.cloudstream.CloudStreamSourceMethods(provider).getLatestUpdates(page)
        }
    }

    @JvmStatic
    @JvmOverloads
    fun csGetLoadUrl(
        context: Context,
        apiName: String,
        syncName: String,
        id: String,
        sourcePlugin: String? = null,
    ): Map<String, Any?> {
        val provider = resolveCsProvider(apiName, sourcePlugin) ?: return mapOf("url" to null)
        val cleanId = id.trim()
        if (cleanId.isEmpty()) return mapOf("url" to null)
        val mappedSync = when (syncName.trim().lowercase()) {
            "imdb" -> com.lagradost.cloudstream3.syncproviders.SyncIdName.Imdb
            "simkl" -> com.lagradost.cloudstream3.syncproviders.SyncIdName.Simkl
            "trakt" -> com.lagradost.cloudstream3.syncproviders.SyncIdName.Trakt
            "mal", "myanimelist" -> com.lagradost.cloudstream3.syncproviders.SyncIdName.MyAnimeList
            "anilist" -> com.lagradost.cloudstream3.syncproviders.SyncIdName.Anilist
            "kitsu" -> com.lagradost.cloudstream3.syncproviders.SyncIdName.Kitsu
            else -> return mapOf("url" to null)
        }
        val candidates = when (mappedSync) {
            com.lagradost.cloudstream3.syncproviders.SyncIdName.Anilist ->
                if (cleanId.all { it.isDigit() }) {
                    listOf(cleanId, "https://anilist.co/anime/$cleanId", "anilist.co/anime/$cleanId")
                } else {
                    listOf(cleanId)
                }
            com.lagradost.cloudstream3.syncproviders.SyncIdName.MyAnimeList ->
                if (cleanId.all { it.isDigit() }) {
                    listOf(cleanId, "https://myanimelist.net/anime/$cleanId", "myanimelist.net/anime/$cleanId")
                } else {
                    listOf(cleanId)
                }
            com.lagradost.cloudstream3.syncproviders.SyncIdName.Imdb ->
                if (cleanId.startsWith("http", ignoreCase = true)) {
                    listOf(cleanId)
                } else {
                    listOf(cleanId, "https://www.imdb.com/title/$cleanId/")
                }
            else -> listOf(cleanId)
        }
        val url = runBlocking {
            if (!provider.supportedSyncNames.contains(mappedSync)) return@runBlocking null
            for (candidate in candidates) {
                val resolved = runCatching { provider.getLoadUrl(mappedSync, candidate) }.getOrNull()
                    ?.trim()
                    ?.takeIf { it.isNotEmpty() && !it.equals("null", ignoreCase = true) && it != "about:blank" }
                if (resolved != null) return@runBlocking resolved
            }
            null
        }
        return mapOf("url" to url)
    }

    fun csSearch(
        context: Context,
        query: String,
        apiName: String?,
        page: Int,
        parameters: Map<String, Any?>? = null,
    ): Map<String, Any?> {
        val token = parameters?.get("token") as? String
        val sourcePlugin = parameters?.get("sourcePlugin") as? String
        val job = scope.async {
            if (apiName != null) {
                val provider = resolveCsProvider(apiName, sourcePlugin)
                    ?: throw IllegalArgumentException("Provider '$apiName' not found")
                com.weebverse.runtimehost.cloudstream.CloudStreamSourceMethods(provider).search(query, page, throwOnError = true)
            } else {
                val allItems = APIHolder.apis.flatMap { provider ->
                    @Suppress("UNCHECKED_CAST")
                    com.weebverse.runtimehost.cloudstream.CloudStreamSourceMethods(provider)
                        .search(query, page, throwOnError = false)["list"] as? List<Map<String, Any?>> ?: emptyList()
                }
                mapOf("list" to allItems, "hasNextPage" to false)
            }
        }
        if (token != null) activeRequests[token] = job
        return try {
            runBlocking { job.await() }
        } finally {
            if (token != null) activeRequests.remove(token)
        }
    }

    @JvmStatic
    @JvmOverloads
    fun csGetDetail(
        context: Context,
        apiName: String,
        url: String,
        parameters: Map<String, Any?>? = null,
    ): Map<String, Any?> {
        val token = parameters?.get("token") as? String
        val sourcePlugin = parameters?.get("sourcePlugin") as? String
        val job = scope.async {
            val provider = resolveCsProvider(apiName, sourcePlugin)
                ?: throw IllegalArgumentException("Provider '$apiName' not found")
            com.weebverse.runtimehost.cloudstream.CloudStreamSourceMethods(provider).getDetails(url)
        }
        if (token != null) activeRequests[token] = job
        return try {
            runBlocking { job.await() }
        } finally {
            if (token != null) activeRequests.remove(token)
        }
    }

    @JvmStatic
    @JvmOverloads
    fun csGetVideoList(
        context: Context,
        apiName: String,
        url: String,
        parameters: Map<String, Any?>? = null,
    ): List<Map<String, Any?>> {
        val token = parameters?.get("token") as? String
        val sourcePlugin = parameters?.get("sourcePlugin") as? String
        val job = scope.async {
            val provider = resolveCsProvider(apiName, sourcePlugin)
                ?: throw IllegalArgumentException("Provider '$apiName' not found")
            com.weebverse.runtimehost.cloudstream.CloudStreamSourceMethods(provider).loadLinks(url)
        }
        if (token != null) activeRequests[token] = job
        return try {
            runBlocking { job.await() }
        } finally {
            if (token != null) activeRequests.remove(token)
        }
    }

    @JvmStatic
    @JvmOverloads
    fun csGetVideoListStream(
        context: Context,
        apiName: String,
        url: String,
        onLinkFound: (Map<String, Any?>) -> Unit,
        parameters: Map<String, Any?>? = null,
    ) {
        val token = parameters?.get("token") as? String
        val sourcePlugin = parameters?.get("sourcePlugin") as? String
        val extractionJob = kotlinx.coroutines.SupervisorJob()
        if (token != null) activeRequests[token] = extractionJob

        val safeOnLinkFound: (Map<String, Any?>) -> Unit = { item ->
            try {
                onLinkFound(item)
            } catch (t: Throwable) {
                Log.w(TAG, "Callback error delivering stream item: ${t.message}")
            }
        }
        val handler = kotlinx.coroutines.CoroutineExceptionHandler { _, t ->
            Log.w(TAG, "Isolated stream coroutine error: ${t.message}", t)
        }

        try {
            runBlocking(extractionJob + kotlinx.coroutines.Dispatchers.IO + handler) {
                val provider = resolveCsProvider(apiName, sourcePlugin)
                    ?: throw IllegalArgumentException("Provider '$apiName' not found")

                com.weebverse.runtimehost.cloudstream.CloudStreamSourceMethods(provider)
                    .loadLinksStream(url, safeOnLinkFound)
            }
        } catch (e: Throwable) {
            if (e !is kotlinx.coroutines.CancellationException) {
                Log.e("RuntimeBridge", "Extraction error: ${e.message}", e)
            }
            throw e
        } finally {
            if (token != null) activeRequests.remove(token)
            extractionJob.cancel()
        }
    }

    @JvmStatic
    @JvmOverloads
    fun kotatsuLoadExtensions(context: Context, folderPath: String?): List<Map<String, Any?>> {
        return runBlocking {
            com.weebverse.runtimehost.kotatsu.KotatsuExtensionLoader.loadExtensions(context, folderPath)
        }
    }

    @JvmStatic
    @JvmOverloads
    fun kotatsuGetPopular(context: Context, sourceId: String, page: Int): Map<String, Any?> {
        return runBlocking {
            com.weebverse.runtimehost.kotatsu.KotatsuExtensionLoader.getPopular(sourceId, page)
        }
    }

    @JvmStatic
    @JvmOverloads
    fun kotatsuGetLatestUpdates(context: Context, sourceId: String, page: Int): Map<String, Any?> {
        return runBlocking {
            com.weebverse.runtimehost.kotatsu.KotatsuExtensionLoader.getLatestUpdates(sourceId, page)
        }
    }

    @JvmStatic
    @JvmOverloads
    fun kotatsuSearch(context: Context, sourceId: String, query: String, page: Int): Map<String, Any?> {
        return runBlocking {
            com.weebverse.runtimehost.kotatsu.KotatsuExtensionLoader.search(sourceId, query, page)
        }
    }

    @JvmStatic
    @JvmOverloads
    fun kotatsuGetDetail(context: Context, sourceId: String, url: String, title: String, cover: String): Map<String, Any?> {
        return runBlocking {
            com.weebverse.runtimehost.kotatsu.KotatsuExtensionLoader.getDetails(sourceId, url, title, cover)
        }
    }

    @JvmStatic
    @JvmOverloads
    fun kotatsuGetPageList(context: Context, sourceId: String, url: String, name: String): List<Map<String, Any?>> {
        return runBlocking {
            com.weebverse.runtimehost.kotatsu.KotatsuExtensionLoader.getPageList(sourceId, url, name)
        }
    }

    private fun extensionManager(context: Context): AniyomiExtensionManager {
        if (extensionManager == null) initialize(context)
        return extensionManager!!
    }

    private val sourceMethodsCache = java.util.concurrent.ConcurrentHashMap<String, AniyomiSourceMethods>()

    private fun media(context: Context, sourceId: String, isAnime: Boolean): AniyomiSourceMethods {
        val key = "$sourceId-$isAnime"
        var methods = sourceMethodsCache[key]
        if (methods == null) {
            methods = if (isAnime) AnimeSourceMethods(sourceId) else MangaSourceMethods(sourceId)
            sourceMethodsCache[key] = methods
        }
        return methods
    }

    private fun okhttp3.Headers?.toMap(): Map<String, String> = this?.names()?.associateWith { name -> get(name).orEmpty() }.orEmpty()

    private fun SAnime.toMap(): Map<String, Any?> = mapOf(
        "url" to url,
        "title" to title,
        "artist" to artist,
        "author" to author,
        "description" to description,
        "genre" to getGenres(),
        "status" to status,
        "thumbnail_url" to thumbnail_url,
        "background_url" to background_url,
        "update_strategy" to update_strategy.name,
        "fetch_type" to fetch_type.name,
        "season_number" to season_number,
        "initialized" to initialized,
        "memo" to memo.takeIf { it.isNotEmpty() }?.toString()
    )

    private fun videoToMap(it: Video, httpSource: AnimeHttpSource? = null): Map<String, Any?> {
        val resolvedUrl = it.videoUrl.takeIf { u -> u.isNotBlank() && u != "null" }
            ?: it.url.takeIf { u -> u.isNotBlank() && u != "null" }
            ?: ""
        val resolvedHeaders = (it.headers ?: httpSource?.headers)?.toMap()
        return mapOf(
            "title" to it.videoTitle,
            "url" to resolvedUrl,
            "quality" to (it.videoTitle.takeIf { t -> t.isNotBlank() } ?: it.resolution?.let { res -> "${res}p" } ?: "Default"),
            "resolution" to it.resolution,
            "bitrate" to it.bitrate,
            "headers" to resolvedHeaders,
            "preferred" to it.preferred,
            "subtitles" to it.subtitleTracks
                .filter { t -> t.url.isNotBlank() && !t.url.trim().equals("null", true) }
                .distinctBy { t -> t.url.trim().substringBefore('#').trimEnd('/').lowercase() }
                .map { t -> mapOf("file" to t.url.trim(), "label" to t.lang.trim().ifBlank { "Subtitle" }) },
            "audios" to it.audioTracks
                .filter { t -> t.url.isNotBlank() && !t.url.trim().equals("null", true) }
                .distinctBy { t -> t.url.trim().substringBefore('#').trimEnd('/').lowercase() }
                .map { t -> mapOf("file" to t.url.trim(), "label" to t.lang.trim().ifBlank { "Audio" }) },
            "timestamps" to it.timestamps.map { ts ->
                mapOf(
                    "start" to ts.start,
                    "end" to ts.end,
                    "name" to ts.name,
                    "type" to ts.type.name
                )
            },
            "mpvArgs" to it.mpvArgs.toMap(),
            "ffmpegStreamArgs" to it.ffmpegStreamArgs.toMap(),
            "ffmpegVideoArgs" to it.ffmpegVideoArgs.toMap(),
            "internalData" to it.internalData,
            "initialized" to it.initialized
        )
    }

    private fun parseEpisodeInfoFromName(name: String): Pair<Float, Int?> {
        val seasonRegex = Regex("""(?i)\b(?:s|season)\s*(\d+)""")
        val seasonMatch = seasonRegex.find(name)
        val season = seasonMatch?.groupValues?.get(1)?.toIntOrNull()

        val cleanName = if (seasonMatch != null) name.replace(seasonMatch.value, "") else name

        val prefixRegex = Regex("""(?i)(?:chapter|ch\.|ch|ep\.|ep|episode|e)\s*(\d+(\.\d+)?)""")
        val prefixMatch = prefixRegex.find(cleanName)
        if (prefixMatch != null) {
            val epVal = prefixMatch.groupValues[1].toFloatOrNull() ?: -1f
            return Pair(epVal, season)
        }

        val fallbackRegex = Regex("""(\d+(\.\d+)?)""")
        val epVal = fallbackRegex.find(cleanName)?.groupValues?.get(1)?.toFloatOrNull() ?: -1f
        return Pair(epVal, season)
    }
}
