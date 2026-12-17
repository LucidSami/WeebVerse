package com.weebverse.extension_bridge.cloudStream

import android.app.Application
import com.weebverse.extension_bridge.logger.Logger
import com.weebverse.extension_bridge.util.ExtensionConvert
import com.weebverse.extension_bridge.util.PackageTools
import java.util.concurrent.ConcurrentHashMap
import com.lagradost.cloudstream3.APIHolder
import com.lagradost.cloudstream3.plugins.BasePlugin
import com.lagradost.cloudstream3.plugins.Plugin
import com.lagradost.cloudstream3.utils.AppUtils.parseJson
import com.lagradost.cloudstream3.utils.extractorApis
import org.koin.mp.KoinPlatformTools
import java.io.File
import kotlin.collections.set
import kotlin.getValue

actual object ExtensionLoader {


    // ConcurrentHashMap: loadExtension writes plugins[...] and the conversion
    // now runs a few files at a time.
    actual var plugins: MutableMap<String, LoadedPlugin> = ConcurrentHashMap()
    private val loadedJarPaths = ConcurrentHashMap.newKeySet<String>()

    @Synchronized  // two concurrent getInstalled* polls raced APK->jar conversion
    actual fun loadExtensions(path: String) {

        val dir = File(path)

        if (!dir.exists() || !dir.isDirectory) return

        val pluginFiles = dir.listFiles()
            ?.filter { it.isFile && (it.extension == "cs3" || it.extension == "jar") }
            ?: emptyList()

        // Clean up orphaned cached .jar conversions whose source .cs3/.jar was deleted.
        val expectedJarNames = pluginFiles.map { "${it.nameWithoutExtension}.jar" }.toSet()
        val jarDir = File(dir, "jar")
        if (jarDir.exists() && jarDir.isDirectory) {
            jarDir.listFiles()?.forEach { cached ->
                if (cached.isFile && cached.name !in expectedJarNames) {
                    PackageTools.invalidateClassLoader(cached.absolutePath)
                    cached.delete()
                }
            }
        }

        ExtensionConvert.parallel(pluginFiles, { it.name }) { file -> loadExtension(file) }

        Logger.log("Loaded ${plugins.size} plugins")

    }


    fun loadExtension(file: File): Boolean {
        if (!file.exists()) {
            Logger.log("Plugin file does not exist: ${file.absolutePath}")
            return false
        }

        try {
            val jarDir = File(file.parentFile, "jar")
            if (!jarDir.exists()) jarDir.mkdirs()

            val jarFile = File(
                jarDir,
                "${file.nameWithoutExtension}.jar"
            )

            when (file.extension.lowercase()) {
                "cs3" -> {
                    val shouldBuildJar = when {
                        !jarFile.exists() -> true
                        file.lastModified() != jarFile.lastModified() -> true
                        else -> false
                    }

                    if (shouldBuildJar) {
                        Logger.log("Building jar for ${file.name}")

                        PackageTools.invalidateClassLoader(jarFile.absolutePath)
                        PackageTools.dex2jar(
                            file.absolutePath,
                            jarFile.absolutePath
                        )

                        PackageTools.extractAssetsFromApk(
                            file.absolutePath,
                            jarFile.absolutePath
                        )
                        runCatching { jarFile.setLastModified(file.lastModified()) }
                    }
                }

                "jar" -> {
                    if (
                        !jarFile.exists() ||
                        file.lastModified() != jarFile.lastModified()
                    ) {
                        Logger.log("Copying jar ${file.name}")

                        PackageTools.invalidateClassLoader(jarFile.absolutePath)
                        file.copyTo(
                            target = jarFile,
                            overwrite = true
                        )
                        runCatching { jarFile.setLastModified(file.lastModified()) }
                    }
                }

                else -> {
                    error("Unsupported plugin format: ${file.extension}")
                }
            }

            loadedJarPaths.add(jarFile.absolutePath)
            val loader = PackageTools.getClassLoader(
                jarFile.absolutePath
            )

            val manifestStream =
                loader.getResourceAsStream("manifest.json")
                    ?: loader.getResourceAsStream("plugins.manifest")
            val manifestText =
                manifestStream
                    ?.bufferedReader()
                    ?.use { it.readText() }
                    ?: error("manifest.json not found")
            val manifest = parseJson<BasePlugin.Manifest>(manifestText)

            @Suppress("UNCHECKED_CAST")
            val pluginClass =
                loader.loadClass(
                    manifest.pluginClassName
                ) as Class<out BasePlugin>

            val plugin =
                pluginClass
                    .getDeclaredConstructor()
                    .newInstance()

            plugin.filename = file.absolutePath

            plugins[file.absolutePath] = LoadedPlugin(
                plugin = plugin,
                manifest = manifest
            )
            val app: Application by KoinPlatformTools.defaultContext().get().inject()
            if (plugin is Plugin) {
                plugin.load(app.applicationContext)
            } else {
                plugin.load()
            }
            Logger.log(
                "Loaded plugin ${manifest.name} v${manifest.version}"
            )

            return true

        } catch (e: Throwable) {
            unloadSinglePlugin(file.absolutePath)
            Logger.log(
                "Failed loading ${file.name}: ${e.message}\n${e.stackTraceToString()}"
            )
            return false
        }
    }

    private fun unloadSinglePlugin(pluginPath: String) {
        val loaded = plugins.remove(pluginPath)
        if (loaded != null) {
            runCatching { loaded.plugin.beforeUnload() }
        }
        APIHolder.allProviders.removeIf { it.sourcePlugin == pluginPath }
        synchronized(APIHolder.apis) {
            APIHolder.apis.removeIf { it.sourcePlugin == pluginPath }
        }
        extractorApis.removeIf { it.sourcePlugin == pluginPath }
    }


    @Synchronized
    actual fun unloadExtensionsInDirectory(path: String) {
        val dir = File(path)
        val rawPrefix = dir.absolutePath.trimEnd(File.separatorChar) + File.separatorChar
        val canonicalPrefix = runCatching { dir.canonicalPath }.getOrNull()
            ?.trimEnd(File.separatorChar)?.plus(File.separatorChar)

        fun matchesDir(candidate: String?): Boolean {
            if (candidate.isNullOrBlank()) return false
            if (candidate.startsWith(rawPrefix)) return true
            if (canonicalPrefix != null && candidate.startsWith(canonicalPrefix)) return true
            val canCand = runCatching { File(candidate).canonicalPath }.getOrNull() ?: return false
            return canonicalPrefix != null && canCand.startsWith(canonicalPrefix)
        }

        val matchingKeys = plugins.keys.filter(::matchesDir).toList()
        for (key in matchingKeys) {
            val loaded = plugins.remove(key)
            if (loaded != null) {
                try {
                    loaded.plugin.beforeUnload()
                } catch (_: Exception) {
                }
            }
            val jarCandidate = File(File(File(key).parentFile, "jar"), "${File(key).nameWithoutExtension}.jar").absolutePath
            if (loadedJarPaths.remove(jarCandidate)) {
                PackageTools.invalidateClassLoader(jarCandidate)
            }
        }

        APIHolder.allProviders.removeIf { matchesDir(it.sourcePlugin) }
        synchronized(APIHolder.apis) {
            APIHolder.apis.removeIf { matchesDir(it.sourcePlugin) }
        }
        // Preserve built-in extractors (`sourcePlugin == null`) and extractors from other dirs!
        extractorApis.removeIf { matchesDir(it.sourcePlugin) }

        Logger.log("Unloaded ${matchingKeys.size} plugins in $path")
    }

    actual fun unloadExtensions() {
        APIHolder.allProviders.clear()
        synchronized(APIHolder.apis) {
            APIHolder.apis.clear()
        }

        plugins.values.forEach {
            try {
                it.plugin.beforeUnload()
            } catch (_: Exception) {
            }
        }
        // NEVER wipe built-in extractors (`sourcePlugin == null`)!
        extractorApis.removeIf { it.sourcePlugin != null }
        plugins.clear()
        loadedJarPaths.forEach { PackageTools.invalidateClassLoader(it) }
        loadedJarPaths.clear()

        Logger.log("Unloaded all plugins (preserved built-in extractors)")
    }

}