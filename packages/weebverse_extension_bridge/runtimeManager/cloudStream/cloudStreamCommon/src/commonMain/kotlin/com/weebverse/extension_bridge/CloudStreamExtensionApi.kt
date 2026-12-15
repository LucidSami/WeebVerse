package com.weebverse.extension_bridge

import com.weebverse.extension_bridge.cloudStream.CloudStreamSourceMethods
import com.weebverse.extension_bridge.cloudStream.ExtensionLoader
import com.weebverse.extension_bridge.common.ExtensionBridgeApi
import com.weebverse.extension_bridge.network.Network.enableNetworking
import com.google.gson.Gson
import com.lagradost.cloudstream3.APIHolder.allProviders
import com.lagradost.cloudstream3.APIHolder.mapper
import com.lagradost.cloudstream3.MainAPI
import com.lagradost.cloudstream3.app
import com.lagradost.cloudstream3.syncproviders.SyncIdName
import java.io.File
import java.util.concurrent.ConcurrentHashMap
import kotlin.collections.get


expect object PlatformInit {
    fun initializeAndroid(context: Any)
    fun initializeDesktop(basePath: String)
}

class CloudStreamExtensionApi : ExtensionApi, ExtensionBridgeApi{

    override fun initializeAndroid(context: Any) =
        PlatformInit.initializeAndroid(context)

    override fun initializeDesktop(basePath: String) {
        PlatformInit.initializeDesktop(basePath)
        initialize(CustomMethods())
    }

    override fun initClient(data: String) {
        app.baseClient = enableNetworking(data)
    }

    private val gson = Gson()

    @Suppress("UNCHECKED_CAST")
    private fun decode(json: String): Map<String, Any?> =
        gson.fromJson(json, Map::class.java) as Map<String, Any?>

    private fun provider(sourceId: String, sourcePlugin: String? = null): MainAPI {
        if (!sourcePlugin.isNullOrBlank()) {
            allProviders.firstOrNull {
                it.sourcePlugin == sourcePlugin && (
                    it.name.equals(sourceId, ignoreCase = true) ||
                        it.javaClass.simpleName.equals(sourceId, ignoreCase = true) ||
                        it.javaClass.name.equals(sourceId, ignoreCase = true)
                    )
            }?.let { return it }
        }
        return allProviders.firstOrNull {
            it.name.equals(sourceId, ignoreCase = true) ||
                it.javaClass.simpleName.equals(sourceId, ignoreCase = true) ||
                it.javaClass.name.equals(sourceId, ignoreCase = true)
        } ?: error("Provider not found: $sourceId")
    }

    private fun methods(sourceId: String, sourcePlugin: String? = null) =
        CloudStreamSourceMethods(provider(sourceId, sourcePlugin))

    private fun matchesDirectory(sourcePlugin: String?, dirPath: String): Boolean {
        if (sourcePlugin.isNullOrBlank()) return false
        val dir = File(dirPath)
        val rawPrefix = dir.absolutePath.trimEnd(File.separatorChar) + File.separatorChar
        if (sourcePlugin.startsWith(rawPrefix)) return true
        val canDir = runCatching { dir.canonicalPath }.getOrNull()?.trimEnd(File.separatorChar)?.plus(File.separatorChar)
        val canPlugin = runCatching { File(sourcePlugin).canonicalPath }.getOrNull()
        return canDir != null && canPlugin != null && canPlugin.startsWith(canDir)
    }

    private val directorySnapshots = ConcurrentHashMap<String, String>()

    private fun computeDirSnapshot(dirPath: String): String {
        val dir = File(dirPath)
        if (!dir.exists() || !dir.isDirectory) return ""
        return dir.listFiles()
            ?.filter { it.isFile && (it.extension == "cs3" || it.extension == "jar") }
            ?.sortedBy { it.name }
            ?.joinToString("|") { "${it.name}:${it.length()}:${it.lastModified()}" }
            ?: ""
    }

    private fun getInstalledExtensionsForDir(path: String?, itemType: Int): String {
        val dirPath = path ?: return "[]"
        val snapshot = computeDirSnapshot(dirPath)
        val hasExisting = synchronized(allProviders) {
            allProviders.any { matchesDirectory(it.sourcePlugin, dirPath) }
        }
        val prevSnapshot = directorySnapshots[dirPath]
        if (snapshot != prevSnapshot || (snapshot.isNotEmpty() && !hasExisting)) {
            ExtensionLoader.unloadExtensionsInDirectory(dirPath)
            ExtensionLoader.loadExtensions(dirPath)
            directorySnapshots[dirPath] = snapshot
        }
        val filteredProviders = synchronized(allProviders) {
            allProviders.filter { matchesDirectory(it.sourcePlugin, dirPath) }
        }
        return mapper.writeValueAsString(
            filteredProviders.map {
                val loadedManifest = ExtensionLoader.plugins[it.sourcePlugin]?.manifest
                val versionStr = loadedManifest?.version?.toString()
                    ?.takeIf { v -> v.isNotBlank() && v != "null" }
                    ?: "0"
                mapOf(
                    "id" to it.name,
                    "internalName" to (loadedManifest?.name ?: it.name),
                    "name" to it.name,
                    "lang" to it.lang,
                    "supportsLatest" to it.hasMainPage,
                    "supportsPopular" to it.hasMainPage,
                    "sourcePlugin" to it.sourcePlugin,
                    "baseUrl" to it.mainUrl,
                    "iconUrl" to "",
                    "itemType" to itemType,
                    "version" to versionStr,
                    "tvTypes" to it.supportedTypes.map { t -> t.name },
                )
            }
        )
    }

    override suspend fun getInstalledAnimeExtensions(path: String?): String =
        getInstalledExtensionsForDir(path, 1)

    override suspend fun getInstalledMovieExtensions(path: String?): String =
        getInstalledExtensionsForDir(path, 3)

    override suspend fun getLoadUrl(
        sourceId: String,
        syncName: String,
        id: String,
    ): String {
        val mappedSync = when (syncName.trim().lowercase()) {
            "imdb" -> SyncIdName.Imdb
            "simkl" -> SyncIdName.Simkl
            "trakt" -> SyncIdName.Trakt
            "mal", "myanimelist" -> SyncIdName.MyAnimeList
            "anilist" -> SyncIdName.Anilist
            "kitsu" -> SyncIdName.Kitsu
            else -> return gson.toJson(mapOf("url" to null))
        }
        val prov = provider(sourceId)
        val url = if (prov.supportedSyncNames.contains(mappedSync) || prov.supportedSyncNames.isEmpty()) {
            runCatching { prov.getLoadUrl(mappedSync, id) }.getOrNull()
        } else {
            null
        }
        return gson.toJson(mapOf("url" to url))
    }

    override suspend fun getPopular(
        sourceId: String,
        isAnime: Boolean,
        page: Int
    ): String {
        return mapper.writeValueAsString(
            methods(sourceId).getPopular(page)
        )
    }

    override suspend fun getLatestUpdates(
        sourceId: String,
        isAnime: Boolean,
        page: Int
    ): String {
        return mapper.writeValueAsString(
            methods(sourceId).getLatestUpdates(page)
        )
    }

    override suspend fun search(
        sourceId: String,
        isAnime: Boolean,
        query: String,
        page: Int
    ): String {
        return mapper.writeValueAsString(
            methods(sourceId).search(query, page)
        )
    }

    override suspend fun getDetail(
        sourceId: String,
        isAnime: Boolean,
        media: String
    ): String {
        val mediaMap: Map<String, Any?> = decode(media)
        return mapper.writeValueAsString(
            methods(sourceId, mediaMap["sourcePlugin"] as? String)
                .getDetails(mediaMap["url"] as String)
        )
    }

    override suspend fun getVideoList(
        sourceId: String,
        isAnime: Boolean,
        episode: String
    ): String {
        val epMap = decode(episode)
        return mapper.writeValueAsString(
            methods(sourceId, epMap["sourcePlugin"] as? String)
                .loadLinks(epMap["url"] as String)
        )
    }
}