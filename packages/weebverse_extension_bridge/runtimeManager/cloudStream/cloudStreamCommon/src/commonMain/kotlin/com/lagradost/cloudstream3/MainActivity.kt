package com.lagradost.cloudstream3

import com.fasterxml.jackson.databind.DeserializationFeature
import com.fasterxml.jackson.databind.ObjectMapper
import com.fasterxml.jackson.module.kotlin.jacksonObjectMapper
import com.lagradost.cloudstream3.utils.Event
import com.lagradost.nicehttp.Requests
import com.lagradost.nicehttp.ResponseParser
import okhttp3.OkHttpClient
import okhttp3.logging.HttpLoggingInterceptor
import java.util.concurrent.TimeUnit
import kotlin.reflect.KClass

/**
 * Compatibility file for CloudStream plugins.
 * Some plugins depend on package-level properties in MainActivityKt (generated from MainActivity.kt).
 */

val app: Requests by lazy {
    val logging = HttpLoggingInterceptor().apply {
        level = HttpLoggingInterceptor.Level.BASIC
    }
    
    val client = OkHttpClient.Builder()
        .addInterceptor(logging)
        .connectTimeout(30, TimeUnit.SECONDS)
        .readTimeout(30, TimeUnit.SECONDS)
        .build()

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

    val screenWidth: Int
        get() = 1920

    val screenHeight: Int
        get() = 1080

    fun showToast(message: String?, duration: Int? = null) {
        if (!message.isNullOrBlank()) {
            com.weebverse.extension_bridge.logger.Logger.log("Toast: $message")
        }
    }

    fun showToast(message: Int, duration: Int? = null) {
        com.weebverse.extension_bridge.logger.Logger.log("Toast(resId=$message)")
    }

    fun showToast(message: UiText?, duration: Int? = null) {
        val text = when (message) {
            is com.lagradost.cloudstream3.utils.UiText.StringValue -> message.value
            is com.lagradost.cloudstream3.utils.UiText.DynamicString -> message.value
            else -> null
        }
        if (!text.isNullOrBlank()) {
            com.weebverse.extension_bridge.logger.Logger.log("Toast: $text")
        }
    }
}

class MainActivity : android.app.Activity() {
    companion object {
        var context: android.content.Context? = null
        var activity: android.app.Activity? = null
        val afterPluginsLoadedEvent = Event<Boolean>()
    }
}
