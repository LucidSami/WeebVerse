package com.weebverse.extension_bridge

interface ExtensionApi {

    fun initializeAndroid(context: Any){}
    fun initializeDesktop(basePath: String){}
    suspend fun getInstalledAnimeExtensions(path: String?): String = ""

    suspend fun getInstalledMangaExtensions(path: String?): String = ""

    suspend fun getInstalledNovelExtensions(path: String?): String = ""

    suspend fun getInstalledMovieExtensions(path: String?): String = ""

    suspend fun getLoadUrl(
        sourceId: String, syncName: String, id: String
    ): String = ""

    suspend fun getLoadUrl(
        sourceId: String, syncName: String, id: String, sourcePlugin: String?
    ): String = getLoadUrl(sourceId, syncName, id)

    suspend fun getPopular(
        sourceId: String, isAnime: Boolean, page: Int
    ): String = ""

    suspend fun getPopular(
        sourceId: String, isAnime: Boolean, page: Int, sourcePlugin: String?
    ): String = getPopular(sourceId, isAnime, page)

    suspend fun getLatestUpdates(
        sourceId: String, isAnime: Boolean, page: Int
    ): String = ""

    suspend fun getLatestUpdates(
        sourceId: String, isAnime: Boolean, page: Int, sourcePlugin: String?
    ): String = getLatestUpdates(sourceId, isAnime, page)

    suspend fun search(
        sourceId: String, isAnime: Boolean, query: String, page: Int
    ): String = ""

    suspend fun search(
        sourceId: String, isAnime: Boolean, query: String, page: Int, sourcePlugin: String?
    ): String = search(sourceId, isAnime, query, page)

    suspend fun getDetail(
        sourceId: String, isAnime: Boolean, media: String
    ): String = ""

    suspend fun getDetail(
        sourceId: String, isAnime: Boolean, media: String, sourcePlugin: String?
    ): String = getDetail(sourceId, isAnime, media)

    suspend fun getVideoList(
        sourceId: String, isAnime: Boolean, episode: String
    ): String = ""

    suspend fun getVideoList(
        sourceId: String, isAnime: Boolean, episode: String, sourcePlugin: String?
    ): String = getVideoList(sourceId, isAnime, episode)

    suspend fun getPageList(
        sourceId: String, isAnime: Boolean, episode: String
    ): String = ""

    suspend fun getNovelContent(
        sourceId: String, episode: String
    ): String = ""

    suspend fun getPreference(
        sourceId: String, isAnime: Boolean
    ): String = ""

    suspend fun saveSourcePreference(
        sourceId: String, key: String, value: String?
    ): Boolean = false
}