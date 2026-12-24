package com.lagradost.cloudstream3.network

import android.util.Log
import android.webkit.CookieManager
import androidx.annotation.AnyThread
import com.lagradost.cloudstream3.app
import com.lagradost.cloudstream3.safe
import com.lagradost.nicehttp.cookies
import kotlinx.coroutines.runBlocking
import okhttp3.Headers
import okhttp3.Interceptor
import okhttp3.Request
import okhttp3.Response
import java.io.IOException
import java.net.URI
import java.util.concurrent.ConcurrentHashMap

@AnyThread
class CloudflareKiller : Interceptor {
    companion object {
        const val TAG = "CloudflareKiller"
        private val ERROR_CODES = setOf(403, 503)
        private val CLOUDFLARE_SERVERS = setOf("cloudflare-nginx", "cloudflare")

        fun parseCookieMap(cookie: String): Map<String, String> {
            return cookie.split(";").associate {
                val idx = it.indexOf('=')
                if (idx <= 0) "" to ""
                else it.substring(0, idx).trim() to it.substring(idx + 1).trim()
            }.filter { it.key.isNotBlank() && it.value.isNotBlank() }
        }
    }

    val savedCookies: MutableMap<String, Map<String, String>> = ConcurrentHashMap()

    fun getCookieHeaders(url: String): Headers {
        val builder = Headers.Builder()
        val userAgent = runCatching { WebViewResolver.getWebViewUserAgent() }.getOrNull()
        if (!userAgent.isNullOrBlank()) {
            builder.add("user-agent", userAgent)
        }
        try {
            val host = runCatching { URI(url).host }.getOrNull()
            val saved = host?.let { savedCookies[it] }.orEmpty()
            val cookieMap = if (saved.isNotEmpty()) {
                saved
            } else {
                val cookieManager = CookieManager.getInstance()
                val hostUrl = runCatching {
                    val u = URI(url)
                    "${u.scheme}://${u.host}"
                }.getOrNull()
                val cookie = cookieManager.getCookie(url)
                    ?: hostUrl?.let { cookieManager.getCookie(it) }
                cookie?.let { parseCookieMap(it) }.orEmpty()
            }
            val cookieHeaderVal = cookieMap.entries.joinToString("; ") { "${it.key}=${it.value}" }
            if (cookieHeaderVal.isNotEmpty()) {
                builder.add("Cookie", cookieHeaderVal)
            }
        } catch (e: Throwable) {
            Log.w(TAG, "getCookieHeaders failed: ${e.message}")
        }
        return builder.build()
    }

    override fun intercept(chain: Interceptor.Chain): Response = runBlocking {
        val request = chain.request()
        val host = request.url.host
        val existingCookies = savedCookies[host]
        if (existingCookies == null) {
            val response = chain.proceed(request)
            val serverHeader = response.header("Server")?.lowercase()
            if (!(serverHeader in CLOUDFLARE_SERVERS && response.code in ERROR_CODES)) {
                return@runBlocking response
            }
            response.close()
            bypassCloudflare(request)?.let {
                Log.d(TAG, "Succeeded bypassing Cloudflare: ${request.url}")
                return@runBlocking it
            }
            throw IOException("CLOUDFLARE_CHALLENGE:${request.url}")
        } else {
            val response = proceed(request, existingCookies)
            val serverHeader = response.header("Server")?.lowercase()
            if (serverHeader in CLOUDFLARE_SERVERS && response.code in ERROR_CODES) {
                response.close()
                savedCookies.remove(host)
                bypassCloudflare(request)?.let { return@runBlocking it }
                throw IOException("CLOUDFLARE_CHALLENGE:${request.url}")
            }
            return@runBlocking response
        }
    }

    private fun getWebViewCookie(url: String): String? {
        return safe { CookieManager.getInstance()?.getCookie(url) }
    }

    private fun trySolveWithSavedCookies(request: Request): Boolean {
        return getWebViewCookie(request.url.toString())?.let { cookie ->
            val solved = cookie.contains("cf_clearance")
            if (solved) {
                savedCookies[request.url.host] = parseCookieMap(cookie)
            }
            solved
        } ?: false
    }

    private suspend fun proceed(request: Request, cookies: Map<String, String>): Response {
        val builder = request.newBuilder()
        val ua = runCatching { WebViewResolver.getWebViewUserAgent() }.getOrNull()
        if (!ua.isNullOrBlank()) {
            builder.header("user-agent", ua)
        }
        val mergedCookies = LinkedHashMap<String, String>()
        mergedCookies.putAll(cookies)
        mergedCookies.putAll(request.cookies)
        if (mergedCookies.isNotEmpty()) {
            builder.header(
                "Cookie",
                mergedCookies.entries.joinToString("; ") { "${it.key}=${it.value}" }
            )
        }
        return app.baseClient.newCall(builder.build()).execute()
    }

    private suspend fun bypassCloudflare(request: Request): Response? {
        val url = request.url.toString()
        if (!trySolveWithSavedCookies(request)) {
            Log.d(TAG, "Loading WebView to solve Cloudflare for $url")
            safe {
                WebViewResolver(
                    interceptUrl = Regex(".^"),
                    additionalUrls = listOf(Regex(".")),
                    userAgent = null,
                    useOkhttp = false,
                    timeout = 25_000L,
                ).resolveUsingWebView(url) {
                    trySolveWithSavedCookies(request)
                }
            }
        }
        val cookies = savedCookies[request.url.host] ?: return null
        return proceed(request, cookies)
    }
}
