package com.lagradost.cloudstream3.network

import androidx.annotation.AnyThread
import com.lagradost.cloudstream3.app
import com.lagradost.nicehttp.Requests
import com.lagradost.nicehttp.cookies
import kotlinx.coroutines.runBlocking
import okhttp3.Interceptor
import okhttp3.Request
import okhttp3.Response
import java.util.concurrent.ConcurrentHashMap

@AnyThread
class DdosGuardKiller(private val alwaysBypass: Boolean) : Interceptor {
    val savedCookiesMap: MutableMap<String, Map<String, String>> = ConcurrentHashMap()

    @Volatile
    private var ddosBypassPath: String? = null

    override fun intercept(chain: Interceptor.Chain): Response = runBlocking {
        val request = chain.request()
        if (alwaysBypass) return@runBlocking bypassDdosGuard(request)

        val response = chain.proceed(request)
        if (response.code == 403) {
            response.close()
            bypassDdosGuard(request)
        } else {
            response
        }
    }

    private suspend fun bypassDdosGuard(request: Request): Response {
        val path = ddosBypassPath ?: runCatching {
            Regex("'(.*?)'").find(
                app.get("https://check.ddos-guard.net/check.js").text
            )?.groupValues?.get(1)
        }.getOrNull()?.also { ddosBypassPath = it }

        val cookies = savedCookiesMap[request.url.host] ?: run {
            val checkUrl = "${request.url.scheme}://${request.url.host}${path ?: ""}"
            runCatching { Requests().get(checkUrl).cookies }
                .getOrDefault(emptyMap())
                .also { if (it.isNotEmpty()) savedCookiesMap[request.url.host] = it }
        }

        val mergedCookies = LinkedHashMap<String, String>()
        mergedCookies.putAll(cookies)
        mergedCookies.putAll(request.cookies)
        val builder = request.newBuilder()
        if (mergedCookies.isNotEmpty()) {
            builder.header(
                "Cookie",
                mergedCookies.entries.joinToString("; ") { "${it.key}=${it.value}" }
            )
        }
        return app.baseClient.newCall(builder.build()).execute()
    }
}
