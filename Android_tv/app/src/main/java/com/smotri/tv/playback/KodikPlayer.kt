package com.smotri.tv.playback

import com.smotri.tv.model.PlaybackLocation
import com.smotri.tv.model.PlaybackSegment
import com.smotri.tv.model.PlaybackSkipMarkers
import com.smotri.tv.network.apiJson
import com.smotri.tv.network.readCatalog
import kotlinx.serialization.json.*
import okhttp3.*
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import org.jsoup.Jsoup
import java.net.URLDecoder
import java.util.Base64
import java.util.concurrent.TimeUnit

/** Native playback of the episode offered by the catalogue. Never execute page scripts. */
internal object KodikPlayer {
    private val hosts = setOf("kodikplayer.com", "kodik.info", "kodik.biz", "kodik.cc")
    private val path = Regex("/(season|seria|serial|episode|video)/[0-9]+/[a-zA-Z0-9_-]+/[0-9]+p/?")
    private val client = OkHttpClient.Builder().followRedirects(false).followSslRedirects(false)
        .callTimeout(12, TimeUnit.SECONDS).build()

    private fun HttpUrl.secure() = isHttps && port == 443 && username.isEmpty() && password.isEmpty()

    fun supports(embed: HttpUrl, episode: Int, page: String): Boolean {
        val catalog = page.toHttpUrlOrNull() ?: return false
        if (!catalog.secure() || !embed.secure() || embed.host !in hosts || episode < 1 ||
            !path.matches(embed.encodedPath)) return false
        if (!(catalog.host == "animego.me" && catalog.encodedPath.startsWith("/anime/") ||
              catalog.host == "old.yummyani.me" && catalog.encodedPath.startsWith("/catalog/item/"))) return false
        if (!embed.encodedPath.startsWith("/season/")) return true
        return embed.queryParameterValues("only_episode") == listOf("true") &&
            embed.queryParameterValues("only_season") == listOf("true") &&
            embed.queryParameterValues("episode").singleOrNull()?.toIntOrNull() == episode
    }

    private fun String.capture(pattern: String) = requireNotNull(Regex(pattern).find(this)?.groupValues?.get(1))

    suspend fun resolve(input: PlaybackLocation.Kodik): ResolvedNativeMedia {
        val embed = input.url.toHttpUrl()
        require(supports(embed, input.episode, input.catalogPage))
        val catalog = input.catalogPage.toHttpUrl()
        val page = client.readCatalog(Request.Builder().url(embed)
            .header("Referer", "https://${catalog.host}/").build())
        val form = playerForm(page, embed, catalog)
        val script = requireNotNull(embed.resolve(page.capture(
            """['"]((?:https://[^/'"]+)?/assets/js/app\.player[^'"]*\.js(?:\?[^'"]*)?)['"]""")))
        require(script.secure() && script.host == embed.host && script.encodedPath.startsWith("/assets/js/"))
        val js = client.readCatalog(Request.Builder().url(script).header("Referer", input.url).build())
        val endpoint = js.capture("""\burl\s*:\s*atob\(\s*['"]([a-zA-Z0-9+/=]+)['"]\s*\)""")
        val route = Base64.getDecoder().decode(endpoint).decodeToString()
        require(route.matches(Regex("/[a-zA-Z0-9_-]+")))
        val request = Request.Builder().url(requireNotNull(embed.resolve(route)))
            .header("Origin", "https://${embed.host}").header("Referer", input.url)
            .header("Accept", "application/json").header("X-Requested-With", "XMLHttpRequest")
            .post(form).build()
        val response = client.readCatalog(request)
        return media(response, js).copy(markers = markers(page))
    }

    internal fun playerForm(page: String, embed: HttpUrl, catalog: HttpUrl): FormBody {
        val doc = Jsoup.parse(page)
        val text = doc.text().lowercase()
        require(listOf("данной страницы не существует", "доступ запрещен", "доступ запрещён",
            "недоступно в вашем регионе", "access denied", "page not found").none { it in text })
        val identity = if (!embed.encodedPath.startsWith("/season/")) embed else {
            doc.select("input[value]").mapNotNull { it.attr("value").toHttpUrlOrNull() }
                .filter { it.secure() && it.host == embed.host && it.encodedPath.startsWith("/seria/") &&
                    path.matches(it.encodedPath) && it.query == null && it.fragment == null }.distinct().single()
        }
        val raw = page.capture("""(?s)\burlParams\s*=\s*['"](\{.*?\})['"]""")
        val params = apiJson.parseToJsonElement(raw).jsonObject
        fun value(key: String) = params.getValue(key).jsonPrimitive.let {
            require(it.isString && it.content.isNotBlank())
            it.content
        }
        val ref = URLDecoder.decode(value("ref"), "UTF-8").toHttpUrl()
        require(ref.secure() && ref.host == catalog.host && value("d") == ref.host && value("pd") == embed.host)
        val form = FormBody.Builder()
        for (key in listOf("d", "d_sign", "pd", "pd_sign", "ref_sign")) form.add(key, value(key))
        form.add("ref", ref.toString())
        for ((index, key) in listOf("type", "id", "hash").withIndex()) {
            val actual = page.capture("""\bvInfo\.$key\s*=\s*['"]([^'"]+)['"]""")
            require(actual == identity.pathSegments[index])
            form.add(key, actual)
        }
        return form.build()
    }

    internal fun media(response: String, script: String): ResolvedNativeMedia {
        val links = apiJson.parseToJsonElement(response).jsonObject.getValue("links").jsonObject
        // Read the transport format declared by this player version. No guessing missing URLs.
        val offset = Regex("""charCodeAt\(0\)\s*\+\s*(\d{1,2})\)\?""").find(script)
            ?.groupValues?.get(1)?.toIntOrNull()?.takeIf { it in 0..25 }
        fun stream(src: String): String? {
            val raw = if (src.startsWith("//") || src.startsWith("https://")) src else {
                if (offset == null) return null
                val encoded = buildString {
                    for (ch in src) append(when (ch) {
                        in 'A'..'Z' -> 'A' + ((ch - 'A' + offset) % 26)
                        in 'a'..'z' -> 'a' + ((ch - 'a' + offset) % 26)
                        else -> ch
                    })
                }
                runCatching { Base64.getDecoder().decode(encoded).decodeToString() }.getOrNull() ?: return null
            }
            val url = (if (raw.startsWith("//")) "https:$raw" else raw).toHttpUrlOrNull() ?: return null
            if (!url.secure() || !url.encodedPath.endsWith(".m3u8", true)) return null
            return url.toString().takeIf { listOf("solodcdn.com", "kodik-storage.com").any { domain ->
                url.host == domain || url.host.endsWith(".$domain")
            } }
        }
        val streams = sortedMapOf<Int, String>(reverseOrder())
        for ((key, entries) in links) {
            val height = key.toIntOrNull()?.takeIf { it > 0 } ?: continue
            val url = (entries as? JsonArray)?.firstNotNullOfOrNull {
                ((it as? JsonObject)?.get("src") as? JsonPrimitive)?.contentOrNull?.let(::stream)
            } ?: continue
            streams[height] = url
        }
        require(streams.isNotEmpty())
        return ResolvedNativeMedia(streams.values.first(), streamsByQuality = streams,
            alternateVideoUrls = streams.values.distinct().drop(1), isHls = true)
    }

    private fun markers(page: String): PlaybackSkipMarkers? {
        val times = Regex("""playerSettings\.skipButton\s*=\s*parseSkipButton\(\s*['"]([0-9:,\s-]+)['"]""")
            .find(page)?.groupValues?.get(1)?.split(",") ?: return null
        if (times.size != 2) return null
        val ranges = times.map { range ->
            val seconds = range.split("-").map { clock ->
                val parts = clock.trim().split(":").map { it.toIntOrNull() ?: return null }
                if (parts.size !in 2..3 || parts.first() > 180 || parts.drop(1).any { it > 59 }) return null
                parts.fold(0.0) { total, part -> total * 60 + part }
            }
            if (seconds.size != 2 || seconds.first() >= seconds.last()) return null
            seconds
        }
        if (ranges.first().last() > ranges.last().first()) return null
        return PlaybackSkipMarkers(opening = PlaybackSegment(ranges[0][0], ranges[0][1]),
            ending = PlaybackSegment(ranges[1][0], ranges[1][1]))
    }
}
