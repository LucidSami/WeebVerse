package com.weebverse.extension_bridge.aniyomi


import com.weebverse.extension_bridge.logger.LogLevel
import com.weebverse.extension_bridge.logger.Logger
import eu.kanade.tachiyomi.extension.anime.model.AnimeExtension
import eu.kanade.tachiyomi.extension.manga.model.MangaExtension

class AniyomiExtensionManager {

    @Volatile
    var installedAnimeExtensions: Map<AnimeExtension.Installed, String> = emptyMap()
    @Volatile
    var installedMangaExtensions: Map<MangaExtension.Installed, String> = emptyMap()

    fun fetchInstalledAnimeExtensions(
        path: String
    ): Map<AnimeExtension.Installed, String> = runCatching {

        AnimeExtensionLoader.loadExtensions(path).also {
            installedAnimeExtensions = it
        }

    }.getOrElse { e ->
        Logger.log(
            "Failed to load anime extensions:",
            e,
            LogLevel.ERROR,

        )
        installedAnimeExtensions
    }

    fun fetchInstalledMangaExtensions(
        path: String
    ): Map<MangaExtension.Installed, String> = runCatching {

        MangaExtensionLoader.loadExtensions(path).also {
            installedMangaExtensions = it
        }

    }.getOrElse { e ->
        Logger.log(
            "Failed to load manga extensions:",
            e,
            LogLevel.ERROR
        )
        installedMangaExtensions
    }
}