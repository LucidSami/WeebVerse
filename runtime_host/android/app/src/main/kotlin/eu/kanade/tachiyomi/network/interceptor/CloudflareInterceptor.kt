package eu.kanade.tachiyomi.network.interceptor

import android.annotation.SuppressLint
import android.content.Context
import android.os.Build
import android.view.View
import android.view.ViewGroup
import android.webkit.JavascriptInterface
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.core.content.ContextCompat
import eu.kanade.tachiyomi.network.AndroidCookieJar
import okhttp3.Cookie
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.Interceptor
import okhttp3.Request
import okhttp3.Response
import java.io.IOException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

class CloudflareInterceptor(
    context: Context,
    private val cookieManager: AndroidCookieJar,
    defaultUserAgentProvider: () -> String,
) : WebViewInterceptor(context, defaultUserAgentProvider) {

    private val executor = ContextCompat.getMainExecutor(context)

    override fun shouldIntercept(response: Response): Boolean {
        val server = response.header("Server")
        val isCloudflareServer = server in SERVER_CHECK || (server != null && SERVER_CHECK.any { server.contains(it, ignoreCase = true) })
        val isChallenge = response.header("cf-mitigated").equals("challenge", ignoreCase = true) ||
            ((response.code == 403 || response.code == 503) && response.header("cf-ray") != null)
        return isChallenge && isCloudflareServer
    }

    override fun intercept(
        chain: Interceptor.Chain,
        request: Request,
        response: Response,
    ): Response {
        try {
            response.close()
            val hostUrl = "${request.url.scheme}://${request.url.host}"
            val existingCookie = cookieManager.get(request.url)
                .firstOrNull { it.name == "cf_clearance" }
            val webViewCookies = try {
                android.webkit.CookieManager.getInstance().getCookie(request.url.toString())
                    ?: android.webkit.CookieManager.getInstance().getCookie(hostUrl)
            } catch (_: Throwable) {
                null
            }
            val requestCookie = request.header("Cookie")
            val hasClearance = existingCookie != null ||
                (webViewCookies?.contains("cf_clearance=") == true) ||
                (requestCookie?.contains("cf_clearance=") == true)

            if (hasClearance) {
                cookieManager.remove(request.url, COOKIE_NAMES, 0)
                throw IOException("CLOUDFLARE_CHALLENGE:${request.url}")
            }

            cookieManager.remove(request.url, COOKIE_NAMES, 0)
            val oldCookie = cookieManager.get(request.url)
                .firstOrNull { it.name == "cf_clearance" }
            val solvedUa = resolveWithWebView(request, oldCookie)

            // Rebuild retry request with freshly solved WebView cookies & UA.
            val freshCookies = cookieManager.get(request.url)
                .takeIf { it.isNotEmpty() }
                ?.joinToString("; ") { "${it.name}=${it.value}" }
                ?: runCatching {
                    android.webkit.CookieManager.getInstance().getCookie(request.url.toString())
                        ?: android.webkit.CookieManager.getInstance().getCookie(hostUrl)
                }.getOrNull()
            val retryBuilder = request.newBuilder()
            if (!freshCookies.isNullOrBlank()) {
                retryBuilder.header("Cookie", freshCookies)
            }
            if (!solvedUa.isNullOrBlank()) {
                retryBuilder.header("User-Agent", solvedUa)
            }
            return chain.proceed(retryBuilder.build())
        } catch (e: CloudflareBypassException) {
            throw IOException("CLOUDFLARE_CHALLENGE:${request.url}", e)
        } catch (e: Exception) {
            throw IOException(e)
        }
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun resolveWithWebView(originalRequest: Request, oldCookie: Cookie?): String? {
        webViewSolveLock.lock()
        try {
            return resolveWithWebViewLocked(originalRequest, oldCookie)
        } finally {
            webViewSolveLock.unlock()
        }
    }

    @SuppressLint("SetJavaScriptEnabled")
    private fun resolveWithWebViewLocked(originalRequest: Request, oldCookie: Cookie?): String? {
        val latch = CountDownLatch(1)
        var webview: WebView? = null
        var challengeFound = false
        var cloudflareBypassed = false
        val origRequestUrl = originalRequest.url.toString()
        val host = originalRequest.url.host
        val hostOrigin = "${originalRequest.url.scheme}://$host"
        val headers = parseHeaders(originalRequest.headers)
        val activity = com.weebverse.runtimehost.RuntimeBridge.resolveActivity(context)
        val usedUa = System.getProperty("weebverse.ua.$host")?.takeIf { it.isNotBlank() }
            ?: originalRequest.header("User-Agent")?.takeIf { it.isNotBlank() }
            ?: defaultUserAgentProvider()

        executor.execute {
            try {
                val webViewContext = activity ?: context
                val wv = WebView(webViewContext).apply {
                    setLayerType(View.LAYER_TYPE_SOFTWARE, null)
                    with(settings) {
                        javaScriptEnabled = true
                        domStorageEnabled = true
                        databaseEnabled = true
                        useWideViewPort = true
                        loadWithOverviewMode = true
                        cacheMode = android.webkit.WebSettings.LOAD_DEFAULT
                        setSupportMultipleWindows(true)
                        setSupportZoom(true)
                        builtInZoomControls = true
                        displayZoomControls = false
                        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            safeBrowsingEnabled = false
                        }
                    }
                    try {
                        val cm = android.webkit.CookieManager.getInstance()
                        cm.setAcceptCookie(true)
                        cm.setAcceptThirdPartyCookies(this, true)
                    } catch (_: Throwable) {}
                    settings.userAgentString = usedUa
                }
                webview = wv

                if (activity != null) {
                    (activity.window.decorView as ViewGroup).addView(wv, ViewGroup.LayoutParams(1, 1))
                }

                wv.addJavascriptInterface(
                    object {
                        @Suppress("unused")
                        @JavascriptInterface
                        fun interactiveDetected() {
                            latch.countDown()
                        }
                    },
                    "weebverse",
                )

                wv.webViewClient = object : WebViewClient() {
                    override fun onPageFinished(view: WebView, url: String) {
                        try {
                            fun isCloudFlareBypassed(): Boolean {
                                val urlCookie = cookieManager.get(origRequestUrl.toHttpUrl())
                                    .firstOrNull { it.name == "cf_clearance" }
                                val hostCookie = cookieManager.get(hostOrigin.toHttpUrl())
                                    .firstOrNull { it.name == "cf_clearance" }
                                val found = urlCookie ?: hostCookie
                                return found != null && found != oldCookie
                            }

                            if (isCloudFlareBypassed()) {
                                cloudflareBypassed = true
                                latch.countDown()
                            }

                            if (url == origRequestUrl || url == hostOrigin || url == "$hostOrigin/") {
                                if (!challengeFound) {
                                    latch.countDown()
                                } else {
                                    view.evaluateJavascript(
                                        """
                                            addEventListener("message", ({data}) => {
                                                if (data?.source === "cloudflare-challenge" && data?.event === "interactiveBegin") {
                                                    weebverse.interactiveDetected();
                                                }
                                            })
                                        """.trimIndent(),
                                        null,
                                    )
                                }
                            }
                        } catch (_: Throwable) {
                            latch.countDown()
                        }
                    }

                    override fun onReceivedHttpError(
                        view: WebView?,
                        request: WebResourceRequest?,
                        errorResponse: WebResourceResponse?,
                    ) {
                        try {
                            if (request?.isForMainFrame == true) {
                                val respHeaders = errorResponse?.responseHeaders
                                val hasMitigated = respHeaders?.entries?.any {
                                    it.key.equals("cf-mitigated", ignoreCase = true) &&
                                        it.value.equals("challenge", ignoreCase = true)
                                } == true
                                val hasCfRay = respHeaders?.entries?.any {
                                    it.key.equals("cf-ray", ignoreCase = true)
                                } == true
                                val status = errorResponse?.statusCode ?: 0
                                if (hasMitigated || ((status == 403 || status == 503) && hasCfRay)) {
                                    challengeFound = true
                                } else {
                                    latch.countDown()
                                }
                            }
                        } catch (_: Throwable) {
                            latch.countDown()
                        }
                    }
                }

                wv.loadUrl(origRequestUrl, headers)
            } catch (_: Throwable) {
                latch.countDown()
            }
        }

        latch.await(15, TimeUnit.SECONDS)

        executor.execute {
            try {
                webview?.let { wv ->
                    wv.stopLoading()
                    if (activity != null) {
                        try {
                            (activity.window.decorView as ViewGroup).removeView(wv)
                        } catch (_: Throwable) {}
                    }
                    wv.destroy()
                }
            } catch (_: Throwable) {}
        }

        if (!cloudflareBypassed) {
            throw CloudflareBypassException()
        }
        try {
            android.webkit.CookieManager.getInstance().flush()
        } catch (_: Throwable) {}
        if (host.isNotBlank() && usedUa.isNotBlank()) {
            System.setProperty("weebverse.ua.$host", usedUa)
        }
        return usedUa
    }

    companion object {
        private val SERVER_CHECK = arrayOf("cloudflare-nginx", "cloudflare")
        private val COOKIE_NAMES = listOf("cf_clearance")
        private val webViewSolveLock = java.util.concurrent.locks.ReentrantLock()
    }

    private class CloudflareBypassException : Exception()
}
