package com.weebverse.extension_bridge

import androidx.core.net.toUri
import com.weebverse.extension_bridge.aniyomi.AnimeSourceMethods
import com.weebverse.extension_bridge.aniyomi.AniyomiExtensionManager
import com.weebverse.extension_bridge.aniyomi.AniyomiSourceMethods
import com.weebverse.extension_bridge.aniyomi.MangaSourceMethods
import com.weebverse.extension_bridge.common.ExtensionBridgeApi
import com.weebverse.extension_bridge.network.Network.enableNetworking
import com.google.gson.Gson
import eu.kanade.tachiyomi.animesource.model.SAnime
import eu.kanade.tachiyomi.animesource.model.SEpisode
import eu.kanade.tachiyomi.animesource.online.AnimeHttpSource
import eu.kanade.tachiyomi.network.NetworkHelper
import eu.kanade.tachiyomi.source.model.Page
import eu.kanade.tachiyomi.source.model.SChapter
import eu.kanade.tachiyomi.source.online.HttpSource
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import uy.kohesive.injekt.Injekt
import uy.kohesive.injekt.api.get
import kotlin.collections.component1
import kotlin.collections.component2
import kotlin.collections.plus
import kotlin.collections.toMap


expect object PlatformInit {
    fun initializeAndroid(context: Any)
    fun initializeDesktop(basePath: String)

    suspend fun saveSourcePreference(sourceId: String, key: String, value: String?): Boolean

    suspend fun getPreference(sourceId: String, isAnime: Boolean): String
}

class AniyomiExtensionApi : ExtensionApi, ExtensionBridgeApi {


    override fun initializeAndroid(context: Any) = PlatformInit.initializeAndroid(context)

    override fun initializeDesktop(basePath: String) {
        PlatformInit.initializeDesktop(basePath)
        initialize(CustomMethods())
    }

    override fun initClient(data: String) {
        val helper = Injekt.get<NetworkHelper>()
        val base = helper.client.newBuilder()
        val custom = enableNetworking(data)

        custom.interceptors.forEach {
            base.addInterceptor(it)
        }
        base.dns(custom.dns)
        custom.proxy?.let { base.proxy(it) }
        helper.client = base.build()
    }

    private fun media(sourceId: String, isAnime: Boolean) = if (isAnime) AnimeSourceMethods(sourceId)
    else MangaSourceMethods(sourceId)

    private val gson = Gson()

    private fun encode(data: Any?): String = gson.toJson(data)

    @Suppress("UNCHECKED_CAST")
    private fun decode(json: String): Map<String, Any?> = gson.fromJson(json, Map::class.java) as Map<String, Any?>

    override suspend fun getInstalledAnimeExtensions(path: String?): String {
        path ?: return "[]"

        val result = withContext(Dispatchers.IO) {
            Injekt.get<AniyomiExtensionManager>().fetchInstalledAnimeExtensions(path).flatMap { (ext, apkPath) ->
                    ext.sources.map { source ->
                        mapOf(
                            "id" to source.id,
                            "name" to source.name,
                            "baseUrl" to (source as? AnimeHttpSource)?.baseUrl.orEmpty(),
                            "lang" to source.lang,
                            "isNsfw" to ext.isNsfw,
                            "iconUrl" to ext.iconUrl,
                            "version" to ext.versionName,
                            "pkgName" to ext.pkgName,
                            "apkPath" to apkPath,
                            "itemType" to 1,
                            "isShared" to ext.isShared
                        )
                    }
                }
        }

        val nameCounts = result.groupingBy { it["name"] }.eachCount()

        return encode(
            result.map { item ->
                val name = item["name"] as String
                val lang = item["lang"] as String

                if (nameCounts[name]!! > 1) {
                    item + ("name" to "$name ($lang)")
                } else {
                    item
                }
            },
        )
    }

    override suspend fun getInstalledMangaExtensions(path: String?): String {
        path ?: return "[]"

        val result = withContext(Dispatchers.IO) {
            Injekt.get<AniyomiExtensionManager>().fetchInstalledMangaExtensions(path).flatMap { (ext, apkPath) ->
                    ext.sources.map { source ->
                        mapOf(
                            "id" to source.id,
                            "name" to source.name,
                            "baseUrl" to (source as? HttpSource)?.baseUrl.orEmpty(),
                            "lang" to source.lang,
                            "isNsfw" to ext.isNsfw,
                            "iconUrl" to ext.iconUrl,
                            "version" to ext.versionName,
                            "pkgName" to ext.pkgName,
                            "apkPath" to apkPath,
                            "itemType" to 0,
                            "isShared" to ext.isShared
                        )
                    }
                }
        }

        val nameCounts = result.groupingBy { it["name"] }.eachCount()

        return encode(
            result.map { item ->
                val name = item["name"] as String
                val lang = item["lang"] as String

                if (nameCounts[name]!! > 1) {
                    item + ("name" to "$name ($lang)")
                } else {
                    item
                }
            },
        )
    }

    override suspend fun getPopular(sourceId: String, isAnime: Boolean, page: Int): String {
        val res = withContext(Dispatchers.IO) {
            media(sourceId, isAnime).getPopular(page)
        }

        return encode(
            mapOf(
                "list" to res.animes.map { it.toMap() }, "hasNextPage" to res.hasNextPage
            )
        )
    }

    override suspend fun getLatestUpdates(sourceId: String, isAnime: Boolean, page: Int): String {
        val res = withContext(Dispatchers.IO) {
            media(sourceId, isAnime).getLatestUpdates(page)
        }

        return encode(
            mapOf(
                "list" to res.animes.map { it.toMap() }, "hasNextPage" to res.hasNextPage
            )
        )
    }

    override suspend fun search(sourceId: String, isAnime: Boolean, query: String, page: Int): String {
        val res = withContext(Dispatchers.IO) {
            media(sourceId, isAnime).getSearchResults(query, page)
        }

        return encode(
            mapOf(
                "list" to res.animes.map { it.toMap() }, "hasNextPage" to res.hasNextPage
            )
        )
    }


    override suspend fun getDetail(
        sourceId: String, isAnime: Boolean, media: String
    ): String = withContext(Dispatchers.IO) {

        val mediaMap: Map<String, Any?> = decode(media)

        val anime = SAnime.create().apply {
            title = (mediaMap["title"] as? String).orEmpty()
            url = (mediaMap["url"] as? String).orEmpty()
            thumbnail_url = (mediaMap["thumbnail_url"] as? String)
                ?: (mediaMap["cover"] as? String)
            description = mediaMap["description"] as? String
            artist = mediaMap["artist"] as? String
            author = mediaMap["author"] as? String
            genre = mediaMap["genre"] as? String
        }

        val mediaSource = media(sourceId, isAnime)
        val data = mediaSource.getDetails(anime)
        val details = data.first
        val episodes = data.second
        val resolvedTitle = runCatching { details.title }.getOrNull()?.takeIf { it.isNotBlank() } ?: anime.title
        val resolvedUrl = runCatching { details.url }.getOrNull()?.takeIf { it.isNotBlank() } ?: anime.url
        val resolvedCover = runCatching { details.thumbnail_url }.getOrNull()?.takeIf { it.isNotBlank() } ?: anime.thumbnail_url
        val result = mapOf(
            "title" to resolvedTitle,
            "url" to resolvedUrl,
            "cover" to resolvedCover,
            "artist" to details.artist,
            "author" to details.author,
            "description" to details.description,
            "genre" to details.getGenres(),
            "status" to details.status,
            "episodes" to episodes.map {
                mapOf(
                    "name" to it.name, "url" to it.url, "date_upload" to it.date_upload, "episode_number" to it.episode_number, "scanlator" to it.scanlator
                )
            })

        return@withContext encode(result)
    }


    override suspend fun getVideoList(
        sourceId: String, isAnime: Boolean, episode: String
    ): String = withContext(Dispatchers.IO) {

        val epMap = decode(episode)

        val ep = SEpisode.create().apply {
            name = (epMap["name"] as? String).orEmpty()
            url = (epMap["url"] as? String).orEmpty()
            episode_number = ((epMap["episode_number"] as? Number) ?: (epMap["episodeNumber"] as? Number))?.toFloat() ?: 0f
            scanlator = epMap["scanlator"] as? String
        }

        val result = media(sourceId, isAnime).getVideoList(ep).map {
            mapOf("title" to it.videoTitle, "url" to it.videoUrl, "quality" to it.resolution, "headers" to it.headers?.toMap(), "subtitles" to it.subtitleTracks
                .filter { t -> t.url.isNotBlank() && !t.url.trim().equals("null", true) }
                .distinctBy { t -> t.url.trim().substringBefore('#').trimEnd('/').lowercase() }
                .map { t ->
                    mapOf("file" to t.url.trim(), "label" to t.lang.trim().ifBlank { "Subtitle" })
                }, "audios" to it.audioTracks
                .filter { t -> t.url.isNotBlank() && !t.url.trim().equals("null", true) }
                .distinctBy { t -> t.url.trim().substringBefore('#').trimEnd('/').lowercase() }
                .map { t ->
                    mapOf("file" to t.url.trim(), "label" to t.lang.trim().ifBlank { "Audio" })
                }, "timestamps" to it.timestamps.map { t ->
                mapOf(
                    "name" to t.name, "startTime" to t.start, "endTime" to t.end
                )
            })
        }

        return@withContext encode(result)
    }

    override suspend fun getPageList(sourceId: String, isAnime: Boolean, episode: String): String {
        val epMap: Map<String, Any?> = decode(episode)

        val chapter = SChapter.create().apply {
            name = (epMap["name"] as? String).orEmpty()
            url = (epMap["url"] as? String).orEmpty()
        }
        val source = media(sourceId, isAnime)

        val pages = withContext(Dispatchers.IO) {
            source.getPageList(chapter)
        }

        return encode(
            pages.map { it.toPayload(source) })
    }

    private fun Page.toPayload(source: AniyomiSourceMethods): Map<String, Any> {
        source.getPageRequestInfo(this)?.let { (reqUrl, reqHeaders) ->
            return mapOf(
                "url" to reqUrl,
                "headers" to reqHeaders
            )
        }

        val finalUrl = imageUrl?.takeIf { it.isNotBlank() } ?: url.orEmpty()
        val baseUrl = source.baseUrl.orEmpty()
        val headers = mutableMapOf<String, String>()
        if (baseUrl.isNotBlank()) {
            headers["Referer"] = if (baseUrl.endsWith("/")) baseUrl else "$baseUrl/"
            headers["Origin"] = baseUrl.trimEnd('/')
        }

        return mapOf(
            "url" to finalUrl,
            "headers" to headers
        )
    }

    override suspend fun saveSourcePreference(sourceId: String, key: String, value: String?): Boolean {
        return PlatformInit.saveSourcePreference(sourceId, key, value)
    }

    override suspend fun getPreference(sourceId: String, isAnime: Boolean): String {
        return PlatformInit.getPreference(sourceId, isAnime)
    }
}

private fun SAnime.toMap() = mapOf(
    "title" to title, "url" to url, "cover" to thumbnail_url, "artist" to artist, "author" to author, "description" to description, "genre" to getGenres(), "status" to status
)
