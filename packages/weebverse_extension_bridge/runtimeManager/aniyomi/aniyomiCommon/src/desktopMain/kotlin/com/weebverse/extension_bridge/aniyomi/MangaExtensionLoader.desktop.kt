package com.weebverse.extension_bridge.aniyomi

import com.weebverse.extension_bridge.logger.Logger
import com.weebverse.extension_bridge.util.ExtensionConvert
import com.weebverse.extension_bridge.util.PackageTools
import eu.kanade.tachiyomi.extension.manga.model.MangaExtension
import eu.kanade.tachiyomi.source.CatalogueSource
import eu.kanade.tachiyomi.source.Source
import eu.kanade.tachiyomi.source.SourceFactory
import java.io.File
import kotlin.collections.first
import kotlin.collections.orEmpty

actual object MangaExtensionLoader {

    const val EXTENSION_FEATURE = "tachiyomi.extension"
    const val METADATA_SOURCE_CLASS = "tachiyomi.extension.class"
    const val METADATA_SOURCE_FACTORY = "tachiyomi.extension.factory"
    const val METADATA_NSFW = "tachiyomi.extension.nsfw"

    const val METADATA_NAME = "tachiyomix.name"
    const val METADATA_EXTENSION_LIB = "tachiyomix.extensionLib"
    const val METADATA_CONTENT_WARNING = "tachiyomix.contentWarning"
    private const val METADATA_HAS_README = "tachiyomi.extension.hasReadme"
    private const val METADATA_HAS_CHANGELOG = "tachiyomi.extension.hasChangelog"

    const val LIB_VERSION_MIN = 1.3

    const val LIB_VERSION_MAX = 1.7

    private fun parseLibVersion(versionName: String): Double? {
        val trimmed = versionName.trim()
        return Regex("""^(\d+\.\d+)""").find(trimmed)?.groupValues?.get(1)?.toDoubleOrNull()
            ?: Regex("""^(\d+)""").find(trimmed)?.groupValues?.get(1)?.toDoubleOrNull()
    }
    @Synchronized  // two concurrent getInstalled* polls raced APK->jar conversion
    actual fun loadExtensions(path: String): Map<MangaExtension.Installed, String> {
        val dir = File(path)

        if (!dir.exists() || !dir.isDirectory) {
            return emptyMap()
        }

        val apks = dir.listFiles()
            ?.filter { it.isFile && it.extension == "apk" }
            ?: emptyList()

        val loaded = ExtensionConvert.parallel(apks, { it.name }) { apk ->
            loadExtensionInternal(apk) to apk.absolutePath
        }

        val byPackage = mutableMapOf<String, Pair<MangaExtension.Installed, String>>()
        for ((ext, apkPath) in loaded) {
            val existing = byPackage[ext.pkgName]
            if (existing == null || ext.versionCode > existing.first.versionCode) {
                byPackage[ext.pkgName] = ext to apkPath
            }
        }

        Logger.log("Loaded ${byPackage.size} extensions")

        return byPackage.values.associate { it.first to it.second }
    }

    private fun loadExtensionInternal(apkFile: File): MangaExtension.Installed {
        val apkPath = apkFile.absolutePath
        val apkInfo = PackageTools.getPackageInfo(apkPath)
        val packageInfo = apkInfo.packageInfo
        val apkParser = apkInfo.apkFile

        require(packageInfo.reqFeatures.orEmpty().any { it.name == EXTENSION_FEATURE }) {
            "Not an extension: ${apkFile.name}"
        }
        try {
            val iconDir = File(apkFile.parentFile, "icons")

            val iconFile = PackageTools.extractIcon(
                apkParser,
                apkFile,
                iconDir,
                packageInfo.packageName
            )

            val iconPath = iconFile?.absolutePath
            val versionName = packageInfo.versionName ?: error("Missing versionName for ${apkFile.name}")
            val versionCode = packageInfo.versionCode.toLong()
            val meta = packageInfo.applicationInfo.metaData

            val extLibOverride = meta.getString(METADATA_EXTENSION_LIB)
            val libVersion = extLibOverride?.let { parseLibVersion(it) }
                ?: parseLibVersion(versionName)
                ?: throw IllegalArgumentException("Invalid versionName: $versionName")

            require(libVersion in LIB_VERSION_MIN..LIB_VERSION_MAX) {
                "Unsupported lib version: $libVersion"
            }

            val isNsfw = meta.getString(METADATA_NSFW) == "1" ||
                !meta.getString(METADATA_CONTENT_WARNING).isNullOrBlank()
            val hasReadme = meta.getString(METADATA_HAS_README) == "1"
            val hasChangelog = meta.getString(METADATA_HAS_CHANGELOG) == "1"

            val baseClass = meta.getString(METADATA_SOURCE_CLASS)
                ?: error("Missing source class")

            val classNames = baseClass.split(";")
                .map { it.trim() }
                .filter { it.isNotEmpty() }
                .map {
                    if (it.startsWith(".")) packageInfo.packageName + it else it
                }

            val jarDir = File(apkFile.parentFile, "jar")
            if (!jarDir.exists()) {
                jarDir.mkdirs()
            }

            val jarFile = File(jarDir, "${packageInfo.packageName}.jar")

            val shouldBuildJar = when {
                !jarFile.exists() -> true
                apkFile.lastModified() != jarFile.lastModified() -> true
                else -> false
            }

            if (shouldBuildJar) {
                try {
                    PackageTools.invalidateClassLoader(jarFile.absolutePath)
                    PackageTools.dex2jar(apkPath, jarFile.absolutePath)
                    PackageTools.extractAssetsFromApk(apkPath, jarFile.absolutePath)
                    runCatching { jarFile.setLastModified(apkFile.lastModified()) }
                } catch (e: Exception) {
                    Logger.log("Failed to build jar for ${apkFile.name}: ${e.message}")
                    throw e
                }
            }

            val sources = mutableListOf<Source>()

            classNames.forEach { className ->
                val result = when (val instance = PackageTools.loadExtensionSources(jarFile.absolutePath, className)) {
                    is Source -> listOf(instance)
                    is SourceFactory -> instance.createSources()
                    else -> error("Unknown source type: ${instance.javaClass}")
                }

                sources += result
            }

            val catalogueSources = sources.filterIsInstance<CatalogueSource>()
            val langs = catalogueSources.map { it.lang }.toSet()

            val lang = when (langs.size) {
                0 -> ""
                1 -> langs.first()
                else -> "all"
            }
            val name =
                meta.getString(METADATA_NAME)?.takeIf { it.isNotBlank() }
                    ?: packageInfo.applicationInfo.nonLocalizedLabel
                        ?.toString()
                        ?.substringAfter("Tachiyomi: ")
                    ?: packageInfo.packageName
            return MangaExtension.Installed(
                name = name,
                pkgName = packageInfo.packageName,
                versionName = versionName,
                versionCode = versionCode,
                libVersion = libVersion,
                lang = lang,
                isNsfw = isNsfw,
                hasReadme = hasReadme,
                hasChangelog = hasChangelog,
                sources = sources,
                iconUrl = iconPath,
                pkgFactory = meta.getString(METADATA_SOURCE_FACTORY),
                isUnofficial = true,
                isShared = false,
            )
        } finally {
            runCatching { apkParser.close() }
        }
    }

}


