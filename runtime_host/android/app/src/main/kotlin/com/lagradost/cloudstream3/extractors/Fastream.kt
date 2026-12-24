package com.lagradost.cloudstream3.extractors

import com.lagradost.cloudstream3.amap
import com.lagradost.cloudstream3.app
import com.lagradost.cloudstream3.utils.ExtractorApi
import com.lagradost.cloudstream3.utils.ExtractorLink
import com.lagradost.cloudstream3.utils.M3u8Helper.Companion.generateM3u8
import com.lagradost.cloudstream3.utils.getAndUnpack
import org.jsoup.nodes.Document

open class Fastream: ExtractorApi() {
    override var mainUrl = "https://fastream.to"
    override var name = "Fastream"
    override val requiresReferer = false
    suspend fun getstream(
        response: Document,
        sources: ArrayList<ExtractorLink>): Boolean{
        val found = java.util.Collections.synchronizedList(mutableListOf<ExtractorLink>())
        response.select("script").amap { script ->
            if (script.data().contains(Regex("eval\\(function\\(p,a,c,k,e,[rd]"))) {
                val unpacked = getAndUnpack(script.data())
                val m3u8regex = Regex("""((?:https?:)?//[^\s"'\\]+\.m3u8[^\s"'\\]*)""")
                val newm3u8link = if (unpacked.contains("file:\"")) {
                    unpacked.substringAfter("file:\"").substringBefore("\"").trim()
                } else {
                    m3u8regex.find(unpacked)?.value?.trim().orEmpty()
                }
                if (newm3u8link.isEmpty()) return@amap
                generateM3u8(
                    name,
                    newm3u8link,
                    mainUrl
                ).forEach { link ->
                    found.add(link)
                }
            }
        }
        sources.addAll(found)
        return found.isNotEmpty()
    }

    override suspend fun getUrl(url: String, referer: String?): List<ExtractorLink> {
        val sources = ArrayList<ExtractorLink>()
        val idregex = Regex("emb.html\\?(.*)=")
        if (url.contains(Regex("(emb.html.*fastream)"))) {
            val id = idregex.find(url)?.destructured?.component1() ?: ""
            val response = app.post("https://fastream.to/dl", allowRedirects = false,
                data = mapOf(
                    "op" to "embed",
                    "file_code" to id,
                    "auto" to "1"
                )
            ).document
            getstream(response, sources)
        }
        val response = app.get(url, referer = url).document
        getstream(response, sources)
        return sources
    }
}