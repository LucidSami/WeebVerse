package com.weebverse.app.player

import android.content.Context
import androidx.annotation.OptIn
import androidx.media3.common.util.UnstableApi
import androidx.media3.database.StandaloneDatabaseProvider
import androidx.media3.datasource.cache.LeastRecentlyUsedCacheEvictor
import androidx.media3.datasource.cache.SimpleCache
import java.io.File
import java.util.concurrent.Executors

/**
 * Shared 2 GB LRU Media3 disk cache backing ExoPlayer remote streams.
 * Localhost streams (e.g. TorrServer) bypass this cache explicitly.
 */
@OptIn(UnstableApi::class)
object ExoVideoCache {
    private const val MAX_CACHE_SIZE_BYTES = 2_147_483_648L // 2 GB
    private const val CACHE_DIR_NAME = "videocache_exo"

    private val clearExecutor = Executors.newSingleThreadExecutor()

    @Volatile
    private var instance: SimpleCache? = null

    @Volatile
    private var activeViewCount: Int = 0

    @Synchronized
    fun onPlayerAttached() {
        activeViewCount++
    }

    @Synchronized
    fun onPlayerDetached() {
        if (activeViewCount > 0) {
            activeViewCount--
        }
    }

    fun hasActivePlayers(): Boolean = activeViewCount > 0

    fun cacheDir(context: Context): File = File(context.cacheDir, CACHE_DIR_NAME)

    @Synchronized
    fun getInstance(context: Context): SimpleCache {
        instance?.let { return it }
        val appContext = context.applicationContext
        val dir = cacheDir(appContext)
        if (!dir.exists()) {
            dir.mkdirs()
        }
        val evictor = LeastRecentlyUsedCacheEvictor(MAX_CACHE_SIZE_BYTES)
        val dbProvider = StandaloneDatabaseProvider(appContext)
        return SimpleCache(dir, evictor, dbProvider).also {
            instance = it
        }
    }

    fun getCacheSizeBytes(context: Context): Long {
        val dir = cacheDir(context.applicationContext)
        if (!dir.exists()) return 0L
        return computeDirSize(dir)
    }

    @Synchronized
    fun clearCache(context: Context, onlyIfNoActivePlayers: Boolean = false) {
        if (onlyIfNoActivePlayers && activeViewCount > 0) return
        val appContext = context.applicationContext
        val cache = instance
        if (cache != null) {
            try {
                for (key in cache.keys.toList()) {
                    try {
                        cache.removeResource(key)
                    } catch (_: Throwable) {}
                }
            } catch (_: Throwable) {}
        } else {
            val dir = cacheDir(appContext)
            if (dir.exists()) {
                dir.listFiles()?.forEach { child ->
                    try {
                        child.deleteRecursively()
                    } catch (_: Throwable) {}
                }
            }
        }
    }

    fun clearCacheAsync(context: Context) {
        val appContext = context.applicationContext
        clearExecutor.execute {
            clearCache(appContext)
        }
    }

    fun warmUpAsync(context: Context) {
        val appContext = context.applicationContext
        clearExecutor.execute {
            try {
                getInstance(appContext)
            } catch (_: Throwable) {}
        }
    }

    fun removeUrlAsync(context: Context, url: String) {
        val trimmed = url.trim()
        if (trimmed.isEmpty()) return
        val baseUrl = trimmed.substringBefore('?')
        val appContext = context.applicationContext
        clearExecutor.execute {
            val cache = instance ?: return@execute
            try {
                for (key in cache.keys.toList()) {
                    if (key == trimmed || key.startsWith(baseUrl)) {
                        try {
                            cache.removeResource(key)
                        } catch (_: Throwable) {}
                    }
                }
            } catch (_: Throwable) {}
        }
    }

    private fun computeDirSize(file: File): Long {
        if (!file.exists()) return 0L
        if (file.isFile) return file.length()
        var total = 0L
        file.listFiles()?.forEach { child ->
            total += computeDirSize(child)
        }
        return total
    }
}
