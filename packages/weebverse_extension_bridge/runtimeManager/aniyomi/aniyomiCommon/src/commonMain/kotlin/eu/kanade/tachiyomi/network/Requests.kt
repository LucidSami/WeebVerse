@file:Suppress("ktlint:standard:function-naming")

package eu.kanade.tachiyomi.network

import okhttp3.CacheControl
import okhttp3.FormBody
import okhttp3.Headers
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.Request
import okhttp3.RequestBody
import java.util.concurrent.TimeUnit.MINUTES

private val DEFAULT_CACHE_CONTROL = CacheControl.Builder().maxAge(10, MINUTES).build()
private val DEFAULT_HEADERS = Headers.Builder().build()
private val DEFAULT_BODY: RequestBody = FormBody.Builder().build()

private val GLUED_DOMAIN_REGEX = Regex("^(https?://[a-zA-Z0-9.-]+\\.(?:com|net|org|top|me|to|ru|cc|io|tv|co|xyz|info|app|dev|site|online|club|fun|vip|pro|mobi|live|link|one|ws|is|li|la|sh|moe|lat|bio))([0-9].*)$")

fun String.normalizeUrl(): String {
    if (isBlank()) return this
    val trimmed = trim()
    val beforeQuery = trimmed.substringBefore('?')
    val lastHttp = maxOf(beforeQuery.lastIndexOf("https://"), beforeQuery.lastIndexOf("http://"))
    var target = if (lastHttp > 0) trimmed.substring(lastHttp) else trimmed
    if (target.startsWith("//")) {
        target = "https:$target"
    } else if (!target.startsWith("http://") && !target.startsWith("https://")) {
        target = "https://$target"
    }
    val gluedMatch = GLUED_DOMAIN_REGEX.matchEntire(target)
    if (gluedMatch != null) {
        val domain = gluedMatch.groupValues[1]
        val path = gluedMatch.groupValues[2].trimStart('/')
        target = "$domain/$path"
    }
    return target
}

fun normalizeMediaUrl(url: String, baseUrl: String? = null): String {
    if (url.isBlank()) return url
    val trimmed = url.trim()
    val beforeQuery = trimmed.substringBefore('?')
    val lastHttp = maxOf(beforeQuery.lastIndexOf("https://"), beforeQuery.lastIndexOf("http://"))
    var cleanUrl = if (lastHttp > 0) trimmed.substring(lastHttp) else trimmed

    if (cleanUrl.startsWith("//")) {
        cleanUrl = "https:$cleanUrl"
    }

    if (!baseUrl.isNullOrBlank()) {
        val cleanBase = baseUrl.trim().trimEnd('/')
        if (cleanBase.isNotEmpty() && cleanUrl.startsWith(cleanBase)) {
            val rest = cleanUrl.substring(cleanBase.length)
            if (rest.isEmpty() || rest.startsWith("/") || rest.startsWith("?") || rest.startsWith("#")) {
                return rest.ifEmpty { "/" }
            }
        }
    }

    return cleanUrl
}

fun resolveUrl(base: String, path: String): String {
    if (path.isBlank()) return base
    val trimmedPath = path.trim()
    val beforeQuery = trimmedPath.substringBefore('?')
    val lastHttp = maxOf(beforeQuery.lastIndexOf("https://"), beforeQuery.lastIndexOf("http://"))
    if (lastHttp > 0) {
        return trimmedPath.substring(lastHttp)
    }
    if (trimmedPath.startsWith("http://") || trimmedPath.startsWith("https://")) {
        return trimmedPath
    }
    if (trimmedPath.startsWith("//")) {
        return "https:$trimmedPath"
    }
    val cleanBase = base.trimEnd('/')
    val cleanPath = trimmedPath.trimStart('/')
    return "$cleanBase/$cleanPath"
}

fun GET(
    url: String,
    headers: Headers = DEFAULT_HEADERS,
    cache: CacheControl = DEFAULT_CACHE_CONTROL,
): Request = GET(url.normalizeUrl().toHttpUrl(), headers, cache)

/**
 * @since extensions-lib 1.4
 */
fun GET(
    url: HttpUrl,
    headers: Headers = DEFAULT_HEADERS,
    cache: CacheControl = DEFAULT_CACHE_CONTROL,
): Request =
    Request
        .Builder()
        .url(url)
        .headers(headers)
        .cacheControl(cache)
        .build()

fun POST(
    url: String,
    headers: Headers = DEFAULT_HEADERS,
    body: RequestBody = DEFAULT_BODY,
    cache: CacheControl = DEFAULT_CACHE_CONTROL,
): Request =
    Request
        .Builder()
        .url(url)
        .post(body)
        .headers(headers)
        .cacheControl(cache)
        .build()

fun PUT(
    url: String,
    headers: Headers = DEFAULT_HEADERS,
    body: RequestBody = DEFAULT_BODY,
    cache: CacheControl = DEFAULT_CACHE_CONTROL,
): Request =
    Request
        .Builder()
        .url(url)
        .put(body)
        .headers(headers)
        .cacheControl(cache)
        .build()

fun DELETE(
    url: String,
    headers: Headers = DEFAULT_HEADERS,
    body: RequestBody = DEFAULT_BODY,
    cache: CacheControl = DEFAULT_CACHE_CONTROL,
): Request =
    Request
        .Builder()
        .url(url)
        .delete(body)
        .headers(headers)
        .cacheControl(cache)
        .build()
