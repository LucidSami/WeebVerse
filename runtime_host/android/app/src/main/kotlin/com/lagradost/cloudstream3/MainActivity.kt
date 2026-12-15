package com.lagradost.cloudstream3

import com.fasterxml.jackson.databind.DeserializationFeature
import com.fasterxml.jackson.databind.ObjectMapper
import com.fasterxml.jackson.module.kotlin.jacksonObjectMapper
import com.lagradost.cloudstream3.utils.Event
import com.lagradost.nicehttp.Requests
import com.lagradost.nicehttp.ResponseParser
import uy.kohesive.injekt.Injekt
import uy.kohesive.injekt.api.get
import okhttp3.OkHttpClient
import okhttp3.logging.HttpLoggingInterceptor
import java.util.concurrent.TimeUnit
import kotlin.reflect.KClass
import okhttp3.HttpUrl.Companion.toHttpUrl

/**
 * Compatibility file for CloudStream plugins.
 * Some plugins depend on package-level properties in MainActivityKt (generated from MainActivity.kt).
 */

val app: Requests by lazy {
    val logging = HttpLoggingInterceptor().apply {
        level = HttpLoggingInterceptor.Level.BASIC
    }
    
    val mergedCookieStore =
        java.util.concurrent.ConcurrentHashMap<String, java.util.concurrent.ConcurrentHashMap<String, okhttp3.Cookie>>()
    val cloudflareCookieNames = setOf(
        "cf_clearance",
        "__cf_bm",
        "cf_chl_2",
        "cf_chl_prog",
        "cf_chl_rc_ni",
    )

    val clientBuilder = OkHttpClient.Builder()
        .dispatcher(
            okhttp3.Dispatcher().apply {
                maxRequests = 128
                maxRequestsPerHost = 16
            }
        )
        .callTimeout(45, TimeUnit.SECONDS)
        .addInterceptor { chain ->
            val originalRequest = chain.request()
            val url = originalRequest.url
            val host = url.host
            val nowMs = System.currentTimeMillis()

            // Parse explicit Cookie header(s) from the caller (e.g. NiceHttp `cookies = this.cookies`)
            // and NEVER overwrite explicit cookie values with stale CookieManager or jar entries.
            val mergedCookies = LinkedHashMap<String, String>()
            for (headerValue in originalRequest.headers("Cookie")) {
                for (pair in headerValue.split(";")) {
                    val clean = pair.trim()
                    if (clean.isEmpty()) continue
                    val eqIdx = clean.indexOf('=')
                    if (eqIdx > 0) {
                        val name = clean.substring(0, eqIdx).trim()
                        val value = clean.substring(eqIdx + 1).trim()
                        if (name.isNotEmpty()) {
                            mergedCookies[name] = value
                        }
                    }
                }
            }

            var addedSupplemental = false

            // Supplemental cookies from in-memory per-host store (expired entries pruned).
            val hostJar = mergedCookieStore[host]
            if (hostJar != null) {
                val iterator = hostJar.entries.iterator()
                while (iterator.hasNext()) {
                    val entry = iterator.next()
                    val cookie = entry.value
                    if (cookie.expiresAt < nowMs) {
                        iterator.remove()
                        continue
                    }
                    if (!mergedCookies.containsKey(cookie.name) && cookie.matches(url)) {
                        mergedCookies[cookie.name] = cookie.value
                        addedSupplemental = true
                    }
                }
            }

            // Supplemental cookies from Android WebView CookieManager (host + parent domain).
            try {
                val cookieManager = android.webkit.CookieManager.getInstance()
                val hostUrl = "${url.scheme}://$host"
                val parentUrl = host.split(".").let { parts ->
                    if (parts.size > 2) "${url.scheme}://${parts.takeLast(2).joinToString(".")}" else null
                }
                val cookieStrings = listOfNotNull(
                    cookieManager.getCookie(url.toString()),
                    cookieManager.getCookie(hostUrl),
                    parentUrl?.let { cookieManager.getCookie(it) },
                )
                for (cookieString in cookieStrings) {
                    if (cookieString.isEmpty()) continue
                    for (pair in cookieString.split(";")) {
                        val cleanPair = pair.trim()
                        if (cleanPair.isEmpty()) continue
                        val cookie = okhttp3.Cookie.parse(url, cleanPair)
                        if (cookie != null) {
                            if (!mergedCookies.containsKey(cookie.name) && cookie.expiresAt >= nowMs) {
                                mergedCookies[cookie.name] = cookie.value
                                addedSupplemental = true
                            }
                        } else {
                            val eqIdx = cleanPair.indexOf('=')
                            if (eqIdx > 0) {
                                val name = cleanPair.substring(0, eqIdx).trim()
                                val value = cleanPair.substring(eqIdx + 1).trim()
                                if (name.isNotEmpty() && !mergedCookies.containsKey(name)) {
                                    mergedCookies[name] = value
                                    addedSupplemental = true
                                }
                            }
                        }
                    }
                }
            } catch (e: Exception) {
                System.err.println("[Cloudstream-Android] Failed to load cookies from CookieManager: ${e.message}")
            }

            val reqToSend = if (addedSupplemental && mergedCookies.isNotEmpty()) {
                val cookieHeader = mergedCookies.entries.joinToString("; ") { "${it.key}=${it.value}" }
                originalRequest.newBuilder().header("Cookie", cookieHeader).build()
            } else {
                originalRequest
            }

            val response = chain.proceed(reqToSend)

            // Merge response Set-Cookie headers by cookie name instead of replacing the host list.
            val responseCookies = okhttp3.Cookie.parseAll(url, response.headers)
            if (responseCookies.isNotEmpty()) {
                val storeForHost = mergedCookieStore.computeIfAbsent(host) {
                    java.util.concurrent.ConcurrentHashMap()
                }
                val respNowMs = System.currentTimeMillis()
                var cfCookieChanged = false
                for (cookie in responseCookies) {
                    if (cookie.expiresAt <= respNowMs) {
                        storeForHost.remove(cookie.name)
                    } else {
                        storeForHost[cookie.name] = cookie
                        if (cookie.name.lowercase() in cloudflareCookieNames) {
                            cfCookieChanged = true
                        }
                    }
                }
                if (cfCookieChanged) {
                    try {
                        val cookieManager = android.webkit.CookieManager.getInstance()
                        val urlStr = url.toString()
                        for (cookie in responseCookies) {
                            if (cookie.name.lowercase() in cloudflareCookieNames && cookie.expiresAt > respNowMs) {
                                cookieManager.setCookie(urlStr, cookie.toString())
                            }
                        }
                        cookieManager.flush()
                    } catch (_: Throwable) {}
                }
            }

            response
        }
        .addInterceptor(logging)
        .connectTimeout(30, TimeUnit.SECONDS)
        .readTimeout(30, TimeUnit.SECONDS)
        .addInterceptor { chain ->
            val request = chain.request()
            val host = request.url.host
            var customUa = System.getProperty("weebverse.ua.$host")
            if (customUa.isNullOrEmpty()) {
                val parts = host.split(".")
                if (parts.size >= 2) {
                    val parentDomain = parts.takeLast(2).joinToString(".")
                    customUa = System.getProperty("weebverse.ua.$parentDomain")
                }
            }
            if (customUa.isNullOrEmpty() && request.header("User-Agent").isNullOrBlank()) {
                customUa = eu.kanade.tachiyomi.network.NetworkHelper.defaultUserAgentProvider()
            }
            if (!customUa.isNullOrEmpty()) {
                val newRequest = request.newBuilder()
                    .header("User-Agent", customUa)
                    .build()
                chain.proceed(newRequest)
            } else {
                chain.proceed(request)
            }
        }

    // Real CloudStream does not attach a global WebView CloudflareInterceptor to `app`;
    // plugins that require CF bypass use CloudflareKiller / WebViewResolver explicitly,
    // avoiding concurrent WebView storms in multi-provider aggregators like StreamPlay.
    val client = clientBuilder.build()

    Requests(
        baseClient = client,
        responseParser = object : ResponseParser {
            val mapper: ObjectMapper = jacksonObjectMapper().configure(
                DeserializationFeature.FAIL_ON_UNKNOWN_PROPERTIES,
                false
            )

            override fun <T : Any> parse(text: String, kClass: KClass<T>): T {
                return mapper.readValue(text, kClass.java)
            }

            override fun <T : Any> parseSafe(text: String, kClass: KClass<T>): T? {
                return try {
                    mapper.readValue(text, kClass.java)
                } catch (e: Exception) {
                    null
                }
            }

            override fun writeValueAsString(obj: Any): String {
                return mapper.writeValueAsString(obj)
            }
        }
    ).apply {
        defaultHeaders = mapOf("user-agent" to USER_AGENT)
    }
}

val api: Requests get() = app

object CommonActivity {
    val activity: android.app.Activity?
        get() = MainActivity.activity

    val displayMetrics: android.util.DisplayMetrics
        get() = android.content.res.Resources.getSystem().displayMetrics

    val screenWidth: Int
        get() = displayMetrics.widthPixels
    val screenHeight: Int
        get() = displayMetrics.heightPixels

    fun showToast(message: String?, duration: Int? = null) {
        val act = activity
        if (act != null && !act.isFinishing && !act.isDestroyed) {
            act.runOnUiThread {
                runCatching {
                    android.widget.Toast.makeText(act, message, duration ?: android.widget.Toast.LENGTH_SHORT).show()
                }
            }
        } else {
            val ctx = com.lagradost.cloudstream3.CloudStreamApp.context ?: return
            android.os.Handler(android.os.Looper.getMainLooper()).post {
                runCatching {
                    android.widget.Toast.makeText(ctx, message, duration ?: android.widget.Toast.LENGTH_SHORT).show()
                }
            }
        }
    }

    fun showToast(message: Int, duration: Int? = null) {
        val act = activity
        if (act != null && !act.isFinishing && !act.isDestroyed) {
            act.runOnUiThread {
                runCatching {
                    android.widget.Toast.makeText(act, message, duration ?: android.widget.Toast.LENGTH_SHORT).show()
                }
            }
        } else {
            val ctx = com.lagradost.cloudstream3.CloudStreamApp.context ?: return
            android.os.Handler(android.os.Looper.getMainLooper()).post {
                runCatching {
                    android.widget.Toast.makeText(ctx, message, duration ?: android.widget.Toast.LENGTH_SHORT).show()
                }
            }
        }
    }

    fun showToast(message: UiText?, duration: Int? = null) {
        val act = activity
        if (message == null) return
        if (act != null && !act.isFinishing && !act.isDestroyed) {
            act.runOnUiThread {
                runCatching {
                    android.widget.Toast.makeText(act, message.asString(act), duration ?: android.widget.Toast.LENGTH_SHORT).show()
                }
            }
        } else {
            val ctx = com.lagradost.cloudstream3.CloudStreamApp.context ?: return
            android.os.Handler(android.os.Looper.getMainLooper()).post {
                runCatching {
                    android.widget.Toast.makeText(ctx, message.asString(ctx), duration ?: android.widget.Toast.LENGTH_SHORT).show()
                }
            }
        }
    }

    fun showToast(act: android.app.Activity?, message: String?, duration: Int? = null) {
        val a = act ?: activity
        if (a != null && !a.isFinishing && !a.isDestroyed) {
            a.runOnUiThread {
                runCatching {
                    android.widget.Toast.makeText(a, message, duration ?: android.widget.Toast.LENGTH_SHORT).show()
                }
            }
        } else {
            val ctx = com.lagradost.cloudstream3.CloudStreamApp.context ?: return
            android.os.Handler(android.os.Looper.getMainLooper()).post {
                runCatching {
                    android.widget.Toast.makeText(ctx, message, duration ?: android.widget.Toast.LENGTH_SHORT).show()
                }
            }
        }
    }

    fun showToast(act: android.app.Activity?, message: Int, duration: Int? = null) {
        val a = act ?: activity
        if (a != null && !a.isFinishing && !a.isDestroyed) {
            a.runOnUiThread {
                runCatching {
                    android.widget.Toast.makeText(a, message, duration ?: android.widget.Toast.LENGTH_SHORT).show()
                }
            }
        } else {
            val ctx = com.lagradost.cloudstream3.CloudStreamApp.context ?: return
            android.os.Handler(android.os.Looper.getMainLooper()).post {
                runCatching {
                    android.widget.Toast.makeText(ctx, message, duration ?: android.widget.Toast.LENGTH_SHORT).show()
                }
            }
        }
    }
}

class MainActivity : android.app.Activity() {
    companion object {
        var context: android.content.Context? = null
        var activity: android.app.Activity? = null
        val afterPluginsLoadedEvent = Event<Boolean>()
        val bookmarksUpdatedEvent = Event<Boolean>()
        val libraryUpdatedEvent   = Event<Boolean>()
        val onBackPressedEvent = Event<Boolean>()
        val reloadHomeEvent  = Event<Boolean>()
        val reloadPageEvent  = Event<Boolean>()
        val reinitFirebase = Event<Boolean>()
        val restartApp     = Event<Boolean>()
    }
}
