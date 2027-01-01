package com.weebverse.runtimehost.cloudstream

import android.util.Log
import com.lagradost.cloudstream3.*
import com.lagradost.cloudstream3.utils.*

private const val TAG = "CloudStreamMethods"

private fun Any?.toRawMap(): Map<String, Any?>? {
    if (this == null) return null
    return try {
        val mapper = com.lagradost.cloudstream3.APIHolder.mapper
        val json = mapper.writeValueAsString(this)
        mapper.readValue(
            json,
            object : com.fasterxml.jackson.core.type.TypeReference<Map<String, Any?>>() {}
        )
    } catch (_: Throwable) {
        null
    }
}

private fun sanitizeForCodec(value: Any?): Any? {
    return when (value) {
        null -> null
        is Boolean, is Int, is Long, is Double, is String, is ByteArray -> value
        is Float -> value.toDouble()
        is Number -> value.toDouble()
        is Map<*, *> -> {
            val out = HashMap<String, Any?>(value.size)
            for ((k, v) in value) {
                if (k != null) {
                    out[k.toString()] = sanitizeForCodec(v)
                }
            }
            out
        }
        is Iterable<*> -> {
            val out = ArrayList<Any?>()
            for (item in value) {
                out.add(sanitizeForCodec(item))
            }
            out
        }
        is Array<*> -> {
            val out = ArrayList<Any?>(value.size)
            for (item in value) {
                out.add(sanitizeForCodec(item))
            }
            out
        }
        else -> value.toString()
    }
}

private fun <T : Any> T?.withExtraData(
    topLevel: Map<String, Any?>,
    usedKeys: Set<String>,
    additionalExtra: Map<String, Any?> = emptyMap()
): Map<String, Any?> {
    if (this == null) {
        val rawTop = topLevel.toRawMap() ?: topLevel
        @Suppress("UNCHECKED_CAST")
        return sanitizeForCodec(rawTop) as Map<String, Any?>
    }
    val raw = this.toRawMap() ?: emptyMap()
    val extra = raw.filterKeys { it !in usedKeys } + additionalExtra
    val composite = topLevel + mapOf("extraData" to extra)
    val resolved = composite.toRawMap() ?: composite
    @Suppress("UNCHECKED_CAST")
    return sanitizeForCodec(resolved) as Map<String, Any?>
}

private fun isInvalidData(data: String): Boolean {
    return data.isEmpty() || data == "[]" || data == "about:blank"
}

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

private fun isSessionOrCsrfError(t: Throwable?): Boolean {
    var cur = t
    var depth = 0
    while (cur != null && depth < 8) {
        val msg = cur.message?.lowercase() ?: ""
        if (msg.contains("csrf") ||
            msg.contains("token mismatch") ||
            msg.contains("page expired") ||
            Regex("""\b419\b""").containsMatchIn(msg)
        ) {
            return true
        }
        cur = cur.cause
        depth++
    }
    return false
}

private fun resetProviderSessionState(provider: MainAPI) {
    runCatching {
        var cls: Class<*>? = provider.javaClass
        while (cls != null && cls != Any::class.java) {
            for (field in cls.declaredFields) {
                val nameLower = field.name.lowercase()
                field.isAccessible = true
                when {
                    (nameLower == "isinitialized" || nameLower == "initialized") &&
                        (field.type == Boolean::class.javaPrimitiveType ||
                            field.type == java.lang.Boolean::class.java) -> {
                        field.setBoolean(provider, false)
                    }
                    nameLower in setOf("cookies", "wiredata", "session") -> {
                        val v = field.get(provider)
                        if (v is MutableMap<*, *>) {
                            v.clear()
                        }
                    }
                }
            }
            if (cls == MainAPI::class.java) break
            cls = cls.superclass
        }
    }
}

class CloudStreamSourceMethods(val provider: MainAPI) {

    private suspend fun executeSearch(query: String, page: Int): Map<String, Any?> {
        val pagedRes = try {
            provider.search(query, page)
        } catch (_: NotImplementedError) {
            null
        }
        if (pagedRes != null) {
            if (pagedRes.items.isEmpty()) {
                Log.w(TAG, "'${provider.name}' search returned 0 items.")
            } else {
                Log.i(TAG, "'${provider.name}' search returned ${pagedRes.items.size} items (hasNext = ${pagedRes.hasNext}).")
            }
            return mapOf(
                "list" to pagedRes.items.map { it.toMap() },
                "hasNextPage" to pagedRes.hasNext
            )
        }
        if (page <= 1) {
            val legacyRes = try {
                provider.search(query)
            } catch (_: NotImplementedError) {
                null
            }
            if (legacyRes != null) {
                Log.i(TAG, "'${provider.name}' legacy search returned ${legacyRes.size} items.")
                return mapOf(
                    "list" to legacyRes.map { it.toMap() },
                    "hasNextPage" to false
                )
            }
            if (provider.hasQuickSearch) {
                val quickRes = try {
                    provider.quickSearch(query)
                } catch (_: NotImplementedError) {
                    null
                }
                if (!quickRes.isNullOrEmpty()) {
                    Log.i(TAG, "'${provider.name}' quickSearch returned ${quickRes.size} items.")
                    return mapOf(
                        "list" to quickRes.map { it.toMap() },
                        "hasNextPage" to false
                    )
                }
            }
        }
        Log.w(TAG, "'${provider.name}' returned null search results.")
        return mapOf("list" to emptyList<Any>(), "hasNextPage" to false)
    }

    suspend fun search(query: String, page: Int, throwOnError: Boolean = true): Map<String, Any?> {
        if (query.isBlank()) {
            return mapOf("list" to emptyList<Any>(), "hasNextPage" to false)
        }
        Log.i(TAG, "Searching on '${provider.name}' for '$query' (page $page)...")
        return try {
            try {
                executeSearch(query, page)
            } catch (e: Throwable) {
                if (e is kotlinx.coroutines.CancellationException) throw e
                if (isSessionOrCsrfError(e)) {
                    Log.w(TAG, "CSRF/session error during search on '${provider.name}', resetting session state and retrying once...")
                    resetProviderSessionState(provider)
                    executeSearch(query, page)
                } else {
                    throw e
                }
            }
        } catch (e: Throwable) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            Log.e(TAG, "ERROR: '${provider.name}' search failed for query '$query'", e)
            if (isCloudflareThrowable(e) || throwOnError) throw e
            mapOf("list" to emptyList<Any>(), "hasNextPage" to false)
        }
    }

    suspend fun getPopular(page: Int): Map<String, Any?> {
        if (provider.hasMainPage) {
            try {
                val firstPage = provider.mainPage.firstOrNull { it.data.isNotBlank() } ?: provider.mainPage.firstOrNull()
                if (firstPage != null) {
                    val req = MainPageRequest(firstPage.name, firstPage.data, firstPage.horizontalImages)
                    val res = provider.getMainPage(page, req)
                    val items = res?.items?.flatMap { it.list }.orEmpty()
                    if (items.isNotEmpty() || res != null) {
                        return mapOf(
                            "list" to items.map { it.toMap() },
                            "hasNextPage" to (res?.hasNext ?: false),
                        )
                    }
                }
            } catch (_: NotImplementedError) {
            } catch (e: Throwable) {
                if (e is kotlinx.coroutines.CancellationException || isCloudflareThrowable(e)) throw e
                Log.w(TAG, "'${provider.name}' getPopular failed: ${e.message}")
            }
        }
        return mapOf("list" to emptyList<Any>(), "hasNextPage" to false)
    }

    suspend fun getLatestUpdates(page: Int): Map<String, Any?> {
        if (provider.hasMainPage && provider.mainPage.size > 1) {
            try {
                val targetPage = provider.mainPage.lastOrNull { it.data.isNotBlank() } ?: provider.mainPage.last()
                val req = MainPageRequest(targetPage.name, targetPage.data, targetPage.horizontalImages)
                val res = provider.getMainPage(page, req)
                val items = res?.items?.flatMap { it.list }.orEmpty()
                if (items.isNotEmpty() || res != null) {
                    return mapOf(
                        "list" to items.map { it.toMap() },
                        "hasNextPage" to (res?.hasNext ?: false),
                    )
                }
            } catch (_: NotImplementedError) {
            } catch (e: Throwable) {
                if (e is kotlinx.coroutines.CancellationException || isCloudflareThrowable(e)) throw e
                Log.w(TAG, "'${provider.name}' getLatestUpdates failed: ${e.message}")
            }
        }
        return getPopular(page)
    }

    suspend fun getDetails(url: String): Map<String, Any?> {
        val res = try {
            provider.load(url)
        } catch (e: Throwable) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            if (isSessionOrCsrfError(e)) {
                Log.w(TAG, "CSRF/session error during load on '${provider.name}', resetting session state and retrying once...")
                resetProviderSessionState(provider)
                provider.load(url)
            } else {
                throw e
            }
        } ?: return mapOf(
            "title" to null, "url" to url, "cover" to null,
            "description" to null, "episodes" to emptyList<Any>()
        )

        val episodes: List<Map<String, Any?>> = when (res) {
            is TvSeriesLoadResponse -> res.episodes.mapIndexed { i, ep -> episodeToMap(ep, i + 1) }
            is AnimeLoadResponse -> {
                res.episodes.flatMap { (dubStatus, epList) ->
                    val label = dubStatus.name
                    epList.mapIndexed { i, ep ->
                        episodeToMap(
                            ep,
                            i + 1,
                            mapOf("episodeGroup" to label, "scanlator" to label)
                        )
                    }
                }.distinctBy { "${it["url"]}|${it["scanlator"]}" }
            }
            is MovieLoadResponse -> {
                val movieTopLevel = mapOf(
                    "name" to res.name,
                    "url" to res.dataUrl,
                    "episodeNumber" to 1.0,
                    "thumbnail" to res.posterUrl,
                    "description" to res.plot,
                    "dateUpload" to null,
                    "scanlator" to null,
                    "filler" to false,
                    "runTime" to res.duration,
                    "isMovie" to true,
                )
                listOf(
                    res.withExtraData(movieTopLevel, setOf("name", "dataUrl", "posterUrl", "plot"))
                )
            }
            is LiveStreamLoadResponse -> {
                val liveTopLevel = mapOf(
                    "name" to res.name,
                    "url" to res.dataUrl,
                    "episodeNumber" to 1.0,
                    "thumbnail" to res.posterUrl,
                    "description" to res.plot,
                    "dateUpload" to null,
                    "scanlator" to null,
                    "filler" to false,
                    "isMovie" to true,
                )
                listOf(
                    res.withExtraData(liveTopLevel, setOf("name", "dataUrl", "posterUrl", "plot"))
                )
            }
            is TorrentLoadResponse -> {
                val targetUrl = res.magnet?.takeIf { it.isNotBlank() } ?: res.torrent ?: ""
                if (targetUrl.isBlank()) {
                    emptyList()
                } else {
                    val torrentTopLevel = mapOf(
                        "name" to res.name,
                        "url" to targetUrl,
                        "episodeNumber" to 1.0,
                        "thumbnail" to res.posterUrl,
                        "description" to res.plot,
                        "dateUpload" to null,
                        "scanlator" to null,
                        "filler" to false,
                        "isMovie" to true,
                    )
                    listOf(
                        res.withExtraData(torrentTopLevel, setOf("name", "magnet", "torrent", "posterUrl", "plot"))
                    )
                }
            }
            else -> emptyList()
        }

        val seasonNames = when (res) {
            is TvSeriesLoadResponse -> res.seasonNames
            is AnimeLoadResponse -> res.seasonNames
            else -> null
        }?.map { s ->
            mapOf(
                "season" to s.season,
                "name" to s.name,
                "displaySeason" to s.displaySeason,
            )
        }

        val isMovieType = res is MovieLoadResponse ||
            res is LiveStreamLoadResponse ||
            res is TorrentLoadResponse ||
            res.type.isMovieType()

        val topLevel = mapOf(
            "title" to res.name,
            "url" to res.url,
            "cover" to res.posterUrl,
            "description" to res.plot,
            "author" to null,
            "artist" to null,
            "genre" to (res.tags ?: emptyList()),
            "episodes" to episodes,
            "tvType" to res.type.name,
            "isMovie" to isMovieType,
            "year" to res.year,
            "duration" to res.duration,
            "seasonNames" to seasonNames,
        )
        val usedKeys = setOf("name", "url", "posterUrl", "plot", "tags", "type", "year", "duration", "seasonNames")
        return res.withExtraData(topLevel, usedKeys)
    }

    private fun normalizeSubtitleUrl(raw: String?): String? {
        var s = raw?.trim().orEmpty()
        if (s.isEmpty() || s.equals("null", ignoreCase = true)) return null
        if (s.startsWith("//")) s = "https:$s"
        if (Regex("""\.(?:jpe?g|png|webp|gif|bmp|ico|avif|svg)(?:$|[?#])""", RegexOption.IGNORE_CASE).containsMatchIn(s)) {
            return null
        }
        return s
    }

    private fun canonicalSubtitleKey(raw: String?): String {
        val clean = normalizeSubtitleUrl(raw) ?: return ""
        return try {
            val uri = java.net.URI(clean)
            val scheme = uri.scheme?.lowercase() ?: ""
            if (scheme != "http" && scheme != "https") {
                return clean.substringBefore('#').lowercase()
            }
            val host = uri.host?.lowercase() ?: return clean.substringBefore('#').lowercase()
            val portPart = if (uri.port != -1 &&
                !((scheme == "http" && uri.port == 80) || (scheme == "https" && uri.port == 443))
            ) ":${uri.port}" else ""
            var path = (uri.rawPath ?: "").replace(Regex("/{2,}"), "/")
            if (path.length > 1 && path.endsWith("/")) path = path.dropLast(1)
            val query = uri.rawQuery
                ?.split('&')
                ?.filter { pair ->
                    val k = pair.substringBefore('=').lowercase()
                    k.isNotEmpty() && !k.startsWith("utm_") && k !in setOf("fbclid", "gclid", "yclid", "_", "cb", "cachebust")
                }
                ?.sorted()
                ?.joinToString("&")
                .orEmpty()
            if (query.isNotEmpty()) "$host$portPart$path?$query" else "$host$portPart$path"
        } catch (_: Throwable) {
            clean.substringBefore('#').trimEnd('/').lowercase()
        }
    }

    private fun normalizeSubtitleLang(raw: String?): String {
        val trimmed = raw?.trim().orEmpty()
        if (trimmed.isEmpty() || trimmed.equals("null", ignoreCase = true)) return "Subtitle"
        // Preserve real extension-provided subtitle names like CloudStream's SubtitleFile.lang
        // (only strip HTML entities).
        return trimmed
            .replace("&amp;", "&")
            .replace("&lt;", "<")
            .replace("&gt;", ">")
            .replace("&quot;", "\"")
            .replace("&#39;", "'")
            .replace("&apos;", "'")
            .replace("&nbsp;", " ")
            .trim()
            .ifEmpty { "Subtitle" }
    }

    private fun resolveSubtitleLangTag(raw: String?): String? {
        val trimmed = raw?.trim().orEmpty()
        if (trimmed.isEmpty() || trimmed.equals("null", ignoreCase = true)) return null
        return runCatching {
            SubtitleHelper.fromLanguageToTagIETF(trimmed)
                ?: SubtitleHelper.fromCodeToLangTagIETF(trimmed)
        }.getOrNull()
    }

    private fun escapeJsonString(value: String): String = buildString(value.length + 2) {
        for (c in value) {
            when (c) {
                '\\' -> append("\\\\")
                '"' -> append("\\\"")
                '\n' -> append("\\n")
                '\r' -> append("\\r")
                '\t' -> append("\\t")
                else -> append(c)
            }
        }
    }

    suspend fun loadLinks(data: String): List<Map<String, Any?>> {
        Log.d(TAG, "loadLinks called with data: $data")
        if (isInvalidData(data)) {
            Log.w(TAG, "isInvalidData returned true for: $data")
            return emptyList()
        }
        val rawLinks = java.util.concurrent.CopyOnWriteArrayList<ExtractorLink>()
        val subtitles = java.util.concurrent.CopyOnWriteArrayList<Map<String, Any?>>()
        val seenSubKeys = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()
        var cloudflareError: Throwable? = null

        val onSubtitle: (SubtitleFile) -> Unit = { subtitle ->
            val cleanUrl = normalizeSubtitleUrl(subtitle.url)
            val key = canonicalSubtitleKey(cleanUrl)
            if (cleanUrl != null && key.isNotEmpty() && seenSubKeys.add(key)) {
                Log.d(TAG, "Subtitle found: $cleanUrl")
                val realLabel = normalizeSubtitleLang(subtitle.lang)
                val langTag = resolveSubtitleLangTag(subtitle.lang)
                subtitles.add(
                    subtitle.withExtraData(
                        buildMap {
                            put("file", cleanUrl)
                            put("label", realLabel)
                            put("originalName", realLabel)
                            if (!langTag.isNullOrBlank()) put("langTag", langTag)
                        },
                        setOf("url", "lang")
                    )
                )
            }
        }
        val onLink: (ExtractorLink) -> Unit = { link ->
            Log.d(TAG, "Link found: ${link.url}")
            rawLinks.add(link)
        }

        try {
            provider.loadLinks(data, false, onSubtitle, onLink)
        } catch (e: Throwable) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            if (isSessionOrCsrfError(e) && rawLinks.isEmpty()) {
                Log.w(TAG, "CSRF/session error during loadLinks on '${provider.name}', resetting session state and retrying once...")
                resetProviderSessionState(provider)
                try {
                    provider.loadLinks(data, false, onSubtitle, onLink)
                } catch (eRetry: Throwable) {
                    if (eRetry is kotlinx.coroutines.CancellationException) throw eRetry
                    if (isCloudflareThrowable(eRetry)) cloudflareError = eRetry
                    Log.e(TAG, "Retry loadLinks failed for $data", eRetry)
                }
            } else {
                if (isCloudflareThrowable(e)) cloudflareError = e
                val isJsonError = e.javaClass.name.contains("JsonParseException") ||
                    e.message?.contains("Unrecognized token") == true ||
                    e.message?.contains("was expecting") == true

                if (isJsonError && data.startsWith("http")) {
                    val wrapped = "[{\"source\":\"${escapeJsonString(data)}\"}]"
                    Log.i(TAG, "Retrying loadLinks with wrapped JSON: $wrapped")
                    try {
                        provider.loadLinks(wrapped, false, onSubtitle, onLink)
                    } catch (e2: Throwable) {
                        if (e2 is kotlinx.coroutines.CancellationException) throw e2
                        if (isCloudflareThrowable(e2) && cloudflareError == null) cloudflareError = e2
                        Log.e(TAG, "Wrapped retry failed", e2)
                    }
                } else {
                    Log.e(TAG, "loadLinks failed for $data", e)
                }
            }
        }

        if (rawLinks.isEmpty() && data.startsWith("http") && !data.contains("[{") && !data.contains("{\"")) {
            val defaultReferer = provider.mainUrl.takeIf { it.isNotBlank() }?.let { "${it.trimEnd('/')}/" }
            Log.i(TAG, "Direct loadExtractor fallback for: $data (referer=$defaultReferer)")
            try {
                loadExtractor(data, defaultReferer, onSubtitle, onLink)
            } catch (e: Throwable) {
                if (e is kotlinx.coroutines.CancellationException) throw e
                if (isCloudflareThrowable(e) && cloudflareError == null) cloudflareError = e
                Log.e(TAG, "Direct loadExtractor fallback failed for $data", e)
            }
        }

        if (rawLinks.isEmpty() && cloudflareError != null) {
            throw cloudflareError!!
        }

        val finalSubtitles = subtitles.toList()
        val links = rawLinks.map { linkToMap(it, finalSubtitles) }
        Log.d(TAG, "loadLinks returning ${links.size} links with ${finalSubtitles.size} subtitles")
        return links
    }

    suspend fun loadLinksStream(data: String, onLinkFound: (Map<String, Any?>) -> Unit) {
        Log.d(TAG, "loadLinksStream called with data: $data")
        if (isInvalidData(data)) {
            Log.w(TAG, "isInvalidData returned true for: $data")
            return
        }
        val seenSubKeys = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()
        val linksFound = java.util.concurrent.atomic.AtomicBoolean(false)
        var cloudflareError: Throwable? = null

        val onSubtitleStream: (SubtitleFile) -> Unit = { subtitle ->
            val cleanUrl = normalizeSubtitleUrl(subtitle.url)
            val key = canonicalSubtitleKey(cleanUrl)
            if (cleanUrl != null && key.isNotEmpty() && seenSubKeys.add(key)) {
                Log.d(TAG, "Subtitle found (stream): $cleanUrl")
                val realLabel = normalizeSubtitleLang(subtitle.lang)
                val langTag = resolveSubtitleLangTag(subtitle.lang)
                val codecSub = subtitle.withExtraData(
                    buildMap {
                        put("_eventType", "subtitle")
                        put("file", cleanUrl)
                        put("label", realLabel)
                        put("originalName", realLabel)
                        if (!langTag.isNullOrBlank()) put("langTag", langTag)
                    },
                    setOf("url", "lang")
                )
                onLinkFound(codecSub)
            }
        }
        val onLinkStream: (ExtractorLink) -> Unit = { link ->
            Log.d(TAG, "Link found (stream): ${link.url}")
            linksFound.set(true)
            // Subtitles stream separately via onSubtitleStream and merge in Dart,
            // avoiding O(N*M) payload growth on each emitted video.
            onLinkFound(linkToMap(link, emptyList()))
        }

        try {
            provider.loadLinks(data, false, onSubtitleStream, onLinkStream)
        } catch (e: Throwable) {
            if (e is kotlinx.coroutines.CancellationException) throw e
            if (isSessionOrCsrfError(e) && !linksFound.get()) {
                Log.w(TAG, "CSRF/session error during loadLinksStream on '${provider.name}', resetting session state and retrying once...")
                resetProviderSessionState(provider)
                try {
                    provider.loadLinks(data, false, onSubtitleStream, onLinkStream)
                } catch (eRetry: Throwable) {
                    if (eRetry is kotlinx.coroutines.CancellationException) throw eRetry
                    if (isCloudflareThrowable(eRetry)) cloudflareError = eRetry
                    Log.e(TAG, "Retry loadLinksStream failed for $data", eRetry)
                }
            } else {
                if (isCloudflareThrowable(e)) cloudflareError = e
                val isJsonError = e.javaClass.name.contains("JsonParseException") ||
                    e.message?.contains("Unrecognized token") == true ||
                    e.message?.contains("was expecting") == true

                if (isJsonError && data.startsWith("http")) {
                    val wrapped = "[{\"source\":\"${escapeJsonString(data)}\"}]"
                    Log.i(TAG, "Retrying loadLinksStream with wrapped JSON: $wrapped")
                    try {
                        provider.loadLinks(wrapped, false, onSubtitleStream, onLinkStream)
                    } catch (e2: Throwable) {
                        if (e2 is kotlinx.coroutines.CancellationException) throw e2
                        if (isCloudflareThrowable(e2) && cloudflareError == null) cloudflareError = e2
                        Log.e(TAG, "Wrapped retry (stream) failed", e2)
                    }
                } else {
                    Log.e(TAG, "loadLinksStream failed for $data", e)
                }
            }
        }

        if (!linksFound.get() && data.startsWith("http") && !data.contains("[{") && !data.contains("{\"")) {
            val defaultReferer = provider.mainUrl.takeIf { it.isNotBlank() }?.let { "${it.trimEnd('/')}/" }
            Log.i(TAG, "Direct loadExtractor fallback (stream) for: $data (referer=$defaultReferer)")
            try {
                loadExtractor(data, defaultReferer, onSubtitleStream, onLinkStream)
            } catch (e: Throwable) {
                if (e is kotlinx.coroutines.CancellationException) throw e
                if (isCloudflareThrowable(e) && cloudflareError == null) cloudflareError = e
                Log.e(TAG, "Direct loadExtractor fallback (stream) failed for $data", e)
            }
        }

        if (!linksFound.get() && cloudflareError != null) {
            throw cloudflareError!!
        }

        Log.d(TAG, "loadLinksStream finished for $data")
    }

    private fun linkToMap(link: ExtractorLink, subtitles: List<Map<String, Any?>>): Map<String, Any?> {
        val finalHeaders = fixHeaders(link.headers, link.referer)
        val qLabel = qualityLabel(link.quality)
        val baseMap = mutableMapOf<String, Any?>(
            "url" to link.url,
            "title" to if (qLabel.isEmpty()) link.name else "${link.name} ($qLabel)",
            "quality" to qLabel,
            "headers" to finalHeaders,
            "isM3u8" to (link.type == ExtractorLinkType.M3U8),
            "subtitles" to subtitles,
            "name" to link.name,
            "referer" to link.referer,
            "qualityInt" to link.quality,
            "extractorData" to link.extractorData,
            "type" to link.type.ordinal,
            "source" to link.source,
            "isDash" to (link.type == ExtractorLinkType.DASH),
            "audioTracks" to link.audioTracks.map { mapOf("file" to it.url) }
        )

        val usedKeys = mutableSetOf(
            "url", "name", "quality", "headers", "type", "referer", 
            "extractorData", "source", "audioTracks"
        )

        if (link is DrmExtractorLink) {
            baseMap["kid"] = link.kid
            baseMap["key"] = link.key
            baseMap["uuid"] = link.uuid.toString()
            baseMap["kty"] = link.kty
            baseMap["keyRequestParameters"] = link.keyRequestParameters
            baseMap["licenseUrl"] = link.licenseUrl
            usedKeys.addAll(listOf("kid", "key", "uuid", "kty", "keyRequestParameters", "licenseUrl"))
        }

        return link.withExtraData(baseMap, usedKeys)
    }

    private fun fixHeaders(headers: Map<String, String>?, linkReferer: String?): Map<String, String> {
        val res = headers?.toMutableMap() ?: mutableMapOf()

        if (res.none { it.key.equals("Referer", ignoreCase = true) } && !linkReferer.isNullOrBlank()) {
            res["Referer"] = linkReferer
        }

        val refererKey = res.keys.find { it.equals("Referer", ignoreCase = true) }
        val referer = refererKey?.let { res[it] }

        if (!referer.isNullOrBlank() && res.none { it.key.equals("Origin", ignoreCase = true) }) {
            try {
                val u = java.net.URI(referer)
                res["Origin"] = "${u.scheme}://${u.host}${if (u.port != -1) ":${u.port}" else ""}"
            } catch (e: Exception) {
            }
        }

        return res
    }

    private fun qualityLabel(quality: Int): String = when {
        quality <= 0 || quality == 400 -> ""
        quality >= 2160 -> "4K"
        quality >= 1080 -> "1080p"
        quality >= 720 -> "720p"
        quality >= 480 -> "480p"
        quality >= 360 -> "360p"
        else -> "${quality}p"
    }
}


fun SearchResponse.toMap(): Map<String, Any?> {
    val itemYear = when (this) {
        is AnimeSearchResponse -> year
        is MovieSearchResponse -> year
        is TvSeriesSearchResponse -> year
        else -> null
    }
    val topLevel = mapOf(
        "title" to name,          
        "url" to url,
        "apiName" to apiName,
        "cover" to posterUrl,     
        "type" to type?.ordinal,
        "tvType" to type?.name,
        "isMovie" to type?.isMovieType(),
        "year" to itemYear,
        "id" to id,
        "quality" to quality?.ordinal,
        "score" to score?.toInt(100)
    )
    val usedKeys = setOf("name", "url", "apiName", "posterUrl", "type", "id", "quality", "score", "year")
    return this.withExtraData(topLevel, usedKeys)
}

fun episodeToMap(
    ep: Episode, 
    fallbackNumber: Int, 
    additionalExtra: Map<String, Any?> = emptyMap()
): Map<String, Any?> {
    val rawNum = ep.episode?.toDouble() ?: fallbackNumber.toDouble()
    val topLevel = mapOf(
        "name" to ep.name,
        "url" to ep.data,              
        "episodeNumber" to rawNum,
        "season" to ep.season,     
        "thumbnail" to ep.posterUrl,
        "description" to ep.description,
        "dateUpload" to ep.date?.toString(),
        "rating" to ep.score?.toFloat(10)
            ?.takeIf { it > 0f && it.isFinite() }
            ?.let { String.format(java.util.Locale.US, "%.1f", it) },
        "runTime" to ep.runTime,
        "scanlator" to (additionalExtra["scanlator"] as? String),
        "filler" to false,
    )
    val usedKeys = setOf(
        "name", "data", "episode", "season", "posterUrl",
        "description", "date", "score", "runTime"
    )
    return ep.withExtraData(topLevel, usedKeys, additionalExtra)
}
