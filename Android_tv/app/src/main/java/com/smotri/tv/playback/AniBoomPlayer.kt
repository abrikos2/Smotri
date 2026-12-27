package com.smotri.tv.playback

import com.smotri.tv.model.PlaybackLocation
import com.smotri.tv.model.PlaybackSegment
import com.smotri.tv.model.PlaybackSkipMarkers
import com.smotri.tv.network.apiJson
import com.smotri.tv.network.readCatalog
import kotlinx.serialization.json.*
import okhttp3.HttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.jsoup.Jsoup
import java.io.IOException
import java.util.concurrent.TimeUnit

/** Only use sources explicitly advertised by the selected player. No page scripts run on the TV. */
internal object AniBoomPlayer {
    private val client = OkHttpClient.Builder().followRedirects(false).followSslRedirects(false)
        .callTimeout(12, TimeUnit.SECONDS).build()

    suspend fun resolve(reference: PlaybackLocation.AniBoom): ResolvedNativeMedia {
        val url = reference.url.toHttpUrl()
        require(url.isPlayerOrigin())
        val request = Request.Builder().url(url)
        reference.catalogPage?.toHttpUrl()?.let { page ->
            require(page.isHttps && page.port == 443 && page.host in setOf("animego.me", "old.yummyani.me"))
            request.header("Referer", "https://${page.host}/")
        }
        val html = client.readCatalog(request.build())
        return resolvePage(url, html) { endpoint ->
            val metadata = Request.Builder().url(endpoint).header("Accept", "application/json")
                .post("{}".toRequestBody("application/json".toMediaType())).build()
            client.readCatalog(metadata)
        }
    }

    private fun HttpUrl.isPlayerOrigin() = isHttps && port == 443 && username.isEmpty() && password.isEmpty() &&
        host in setOf("aniboom.one", "aniboom.tv")

    /** Older embeds include hls in the page. Newer ones publish a same-origin JSON endpoint. */
    internal suspend fun resolvePage(
        base: HttpUrl, html: String, load: suspend (HttpUrl) -> String
    ): ResolvedNativeMedia {
        require(base.isPlayerOrigin())
        val video = Jsoup.parse(html).select("video[data-parameters]").singleOrNull() ?: throw MissingParameters()
        val data = apiJson.parseToJsonElement(video.attr("data-parameters")).jsonObject
        val error = (data["error"] as? JsonPrimitive)?.contentOrNull
        // The player can publish an error-reporting URL alongside valid source metadata.
        // Never follow that URL. An actual error value still ends resolution.
        if (!error.isNullOrBlank() && error !in listOf("0", "false") &&
            !error.startsWith('/') && error.toHttpUrlOrNull() == null) throw MissingManifest()

        val inline = sources(data)
        val streams = if (inline.isNotEmpty()) inline else {
            val path = (data["sourceEndpoint"] as? JsonPrimitive)?.contentOrNull?.trim()
                ?.takeIf { it.isNotEmpty() } ?: throw MissingManifest()
            val endpoint = base.resolve(path) ?: throw MissingManifest()
            require(endpoint.isPlayerOrigin() && endpoint.host == base.host && endpoint != base)
            sources(apiJson.parseToJsonElement(load(endpoint)).jsonObject)
        }
        val primary = streams.firstOrNull() ?: throw MissingManifest()
        return ResolvedNativeMedia(primary, markers = markers(data["skipSegments"]),
            alternateVideoUrls = streams.drop(1), isHls = true, audioLabel = audioLabel(data))
    }

    // AnimeGo translation IDs and AniBoom's internal translation IDs differ.
    private fun audioLabel(data: JsonObject): String? {
        val tracks = data["audioTracks"] as? JsonArray ?: return null
        if (tracks.isEmpty()) return null
        val active = (data["activeTranslation"] as? JsonPrimitive)?.contentOrNull
            ?: if (tracks.size == 1) return null else throw MissingManifest()
        return tracks.filterIsInstance<JsonObject>()
            .filter { (it["translation"] as? JsonPrimitive)?.contentOrNull == active }
            .mapNotNull { (it["label"] as? JsonPrimitive)?.contentOrNull?.takeIf(String::isNotBlank) }
            .distinct().singleOrNull() ?: throw MissingManifest()
    }

    private fun sources(data: JsonObject): List<String> = listOf("hls", "fallbackHls").mapNotNull { name ->
        val raw = data[name]
        val src = when (raw) {
            is JsonObject -> (raw["src"] as? JsonPrimitive)?.contentOrNull
            is JsonPrimitive -> raw.contentOrNull?.trim()?.let { text ->
                if (!text.startsWith("{")) text else {
                    val obj = runCatching { apiJson.parseToJsonElement(text) as? JsonObject }.getOrNull()
                    (obj?.get("src") as? JsonPrimitive)?.contentOrNull
                }
            }
            else -> null
        }
        val url = src?.toHttpUrlOrNull() ?: return@mapNotNull null
        url.takeIf { it.isHttps && it.port == 443 && it.username.isEmpty() && it.password.isEmpty() }?.toString()
    }.distinct()

    private fun markers(value: JsonElement?): PlaybackSkipMarkers? {
        val segments = (value as? JsonArray)?.filterIsInstance<JsonObject>() ?: return null
        fun segment(item: JsonObject): PlaybackSegment? {
            val start = (item["start"] as? JsonPrimitive)?.doubleOrNull ?: return null
            val end = (item["end"] as? JsonPrimitive)?.doubleOrNull ?: return null
            return if (start >= 0 && end.isFinite() && end > start) PlaybackSegment(start, end) else null
        }
        fun matching(vararg names: String) = segments.filter {
            (it["type"] as? JsonPrimitive)?.contentOrNull?.lowercase() in names
        }.mapNotNull(::segment)
        // Do not join separate credits ranges. There can be a scene in between.
        return PlaybackSkipMarkers(
            opening = matching("opening", "intro").singleOrNull(),
            ending = matching("ending", "outro").singleOrNull(),
            credits = matching("credits").distinct()
        ).takeIf { it.hasMarkers }
    }

    class MissingParameters : IOException()
    class MissingManifest : IOException()
}
