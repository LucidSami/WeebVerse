package com.weebverse.app

import android.annotation.SuppressLint
import android.content.Context
import android.os.Looper
import android.util.Log
import dalvik.system.BaseDexClassLoader
import java.io.File
import java.io.FileWriter
import java.io.PrintWriter
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

class CrashHandler private constructor(
    private val context: Context
) : Thread.UncaughtExceptionHandler {

    private val defaultHandler =
        Thread.getDefaultUncaughtExceptionHandler()

    override fun uncaughtException(
        thread: Thread,
        throwable: Throwable
    ) {
        try {
            quarantineActivePluginIfAny()
            writeCrashToFile(thread, throwable)
        } catch (_: Throwable) {
        }

        if (shouldContainPluginCrash(thread, throwable)) {
            Log.e(
                TAG,
                "Contained uncaught background plugin/coroutine crash on thread ${thread.name}: ${throwable.message}",
                throwable
            )
            return
        }

        defaultHandler?.uncaughtException(thread, throwable)
    }

    private fun shouldContainPluginCrash(thread: Thread, throwable: Throwable): Boolean {
        try {
            if (thread === Looper.getMainLooper().thread) {
                return false
            }

            var current: Throwable? = throwable
            var depth = 0
            while (current != null && depth < 12) {
                if (current is OutOfMemoryError) {
                    return false
                }
                for (frame in current.stackTrace) {
                    val cls = frame.className
                    if (cls.startsWith("io.flutter.") || cls.startsWith("com.weebverse.app.player.")) {
                        return false
                    }
                }
                current = current.cause
                depth++
            }

            current = throwable
            depth = 0
            while (current != null && depth < 12) {
                val clsName = current.javaClass.name
                if (PLUGIN_PACKAGE_PREFIXES.any { clsName.startsWith(it) }) {
                    return true
                }
                for (frame in current.stackTrace) {
                    val cls = frame.className
                    if (PLUGIN_PACKAGE_PREFIXES.any { cls.startsWith(it) }) {
                        return true
                    }
                }
                current = current.cause
                depth++
            }

            val ctxLoader = thread.contextClassLoader
            val hostLoader = CrashHandler::class.java.classLoader
            if (ctxLoader is BaseDexClassLoader && ctxLoader !== hostLoader) {
                return true
            }

            val tName = thread.name
            if (PLUGIN_THREAD_PREFIXES.any { tName.startsWith(it) }) {
                return true
            }
        } catch (_: Throwable) {
        }
        return false
    }

    private fun quarantineActivePluginIfAny() {
        val marker = File(context.filesDir, "cs_loading_plugin.txt")
        if (!marker.exists()) return
        val pluginPath = try {
            marker.readText().trim()
        } catch (_: Throwable) {
            ""
        }
        try {
            marker.delete()
        } catch (_: Throwable) {}
        if (pluginPath.isEmpty()) return

        try {
            val prefs = context.getSharedPreferences("weebverse_cs_safety", Context.MODE_PRIVATE)
            val updated = (prefs.getStringSet("quarantined_plugins", emptySet()) ?: emptySet()).toMutableSet()
            updated.add(pluginPath)
            prefs.edit().putStringSet("quarantined_plugins", updated).commit()
        } catch (_: Throwable) {}

        try {
            val pluginFile = File(pluginPath)
            if (pluginFile.exists()) {
                pluginFile.setWritable(true)
                val disabled = File("$pluginPath.disabled")
                if (disabled.exists()) {
                    disabled.setWritable(true)
                    disabled.delete()
                }
                pluginFile.renameTo(disabled)
            }
        } catch (_: Throwable) {}
    }

    private fun writeCrashToFile(
        thread: Thread,
        throwable: Throwable
    ) {
        val file = File(context.filesDir, "logs").apply { mkdirs() }
            .resolve("JavaCrash.txt")

        PrintWriter(FileWriter(file, true)).use { pw ->
            pw.println()
            pw.println("[JAVA CRASH]")
            pw.println("Time: ${timestamp()}")
            pw.println("Thread: ${thread.name}")
            pw.println()
            throwable.printStackTrace(pw)
        }
    }

    private fun timestamp(): String =
        SimpleDateFormat(
            "dd/MM/yyyy HH:mm:ss",
            Locale.US
        ).format(Date())

    companion object {
        private const val TAG = "WeebVerseCrashHandler"

        private val PLUGIN_PACKAGE_PREFIXES = listOf(
            "com.lagradost.",
            "com.weebverse.runtimehost.",
            "com.weebverse.extension_bridge.",
            "eu.kanade.tachiyomi.",
            "tachiyomi.",
            "com.phisher98.",
            "com.hexated.",
            "com.rowdy.",
            "com.horis.",
            "com.stormunblessed.",
            "com.keyiflerolsun.",
            "kotlinx.coroutines.",
            "okhttp3.",
            "org.jsoup.",
            "com.fasterxml.jackson.",
            "dalvik.system.PathClassLoader",
            "dalvik.system.DexClassLoader"
        )

        private val PLUGIN_THREAD_PREFIXES = listOf(
            "DefaultDispatcher-worker-",
            "OkHttp",
            "pool-",
            "FlixProxy",
            "ByeDpi",
            "NiceHttp",
            "Thread-"
        )

        @SuppressLint("StaticFieldLeak")
        @Volatile
        private var INSTANCE: CrashHandler? = null

        fun init(context: Context) {
            if (INSTANCE == null) {
                synchronized(this) {
                    if (INSTANCE == null) {
                        INSTANCE = CrashHandler(context.applicationContext)
                        Thread.setDefaultUncaughtExceptionHandler(INSTANCE)
                    }
                }
            }
        }
    }
}
