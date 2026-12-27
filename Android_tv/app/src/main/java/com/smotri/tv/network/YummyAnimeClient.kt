package com.smotri.tv.network

import com.smotri.tv.model.*
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.decodeFromString
import kotlinx.serialization.json.*
import com.smotri.tv.model.PlaybackSegment
import com.smotri.tv.model.PlaybackSkipMarkers
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.OkHttpClient
import okhttp3.Request

private const val YUMMY_BASE_URL = "https://api.yani.tv"

@Serializable
private data class YummyCatalogResponse(val response: List<YummyTitle>)

@Serializable
private data class GenreDirectory(val response: Genres) {
    @Serializable data class Genres(val genres: List<Genre>)
    @Serializable data class Genre(val title: String, val value: Int)
}

@Serializable
private data class YummyDetailResponse(val response: YummyTitle)

@Serializable
internal data class YummyVideosResponse(val response: List<JsonElement>)

class YummyAnimeClient(private val client: OkHttpClient, initialAppKey: String?) {

    private val _appKey = MutableStateFlow(initialAppKey?.takeIf { it.isNotEmpty() })
    val appKey: StateFlow<String?> = _appKey.asStateFlow()

    fun updateAppKey(key: String?) {
        _appKey.value = key?.takeIf { it.isNotEmpty() }
    }

    private fun requireKey(): String {
        return _appKey.value ?: throw IllegalStateException("YummyAnime app key not set")
    }

    private suspend inline fun <reified T> getJsonReified(
        path: String, items: List<Pair<String, String>> = emptyList()
    ): T = withContext(Dispatchers.IO) {
        val key = requireKey()
        val url = (YUMMY_BASE_URL + path).toHttpUrl().newBuilder()
        items.forEach { (name, value) -> url.addQueryParameter(name, value) }
        val request = Request.Builder().url(url.build())
            .header("X-Application", key)
            .header("Accept", "application/json")
            .header("Lang", "ru")
            .build()
        val body = client.readCatalog(request)
        check(key == appKey.value)
        apiJson.decodeFromString<T>(body)
    }

    suspend fun search(query: String): List<YummyTitle> {
        val items = mutableListOf<Pair<String, String>>("limit" to "30")
        if (query.isNotEmpty()) {
            items.add("q" to query)
        }
        val response: YummyCatalogResponse = getJsonReified("/anime", items)
        return response.response
    }

    suspend fun detail(animeId: Int): YummyTitle {
        val response: YummyDetailResponse = getJsonReified("/anime/$animeId")
        return response.response.also { require(it.id == animeId) }
    }

    internal suspend fun genreIds(): Map<String, Int> =
        getJsonReified<GenreDirectory>("/anime/genres").response.genres.associate { matchKey(it.title) to it.value }

    internal suspend fun popular(genreIds: List<Int>, page: Int): List<YummyTitle> {
        require(page > 0)
        val parameters = buildList {
            add("limit" to "30")
            add("offset" to ((page - 1) * 30).toString())
            add("sort" to "rating")
            add("status" to "released,ongoing")
            add("sort_forward" to "false")
            if (genreIds.isNotEmpty()) add("genres" to genreIds.joinToString(","))
        }
        return getJsonReified<YummyCatalogResponse>("/anime", parameters).response
    }

    suspend fun titlesByShikimori(shikimoriId: Int): List<YummyTitle> {
        val response: YummyCatalogResponse = getJsonReified("/anime", listOf(
            "shikimori_ids" to shikimoriId.toString(),
            "limit" to "30"
        ))
        return response.response.filter { it.remoteIds?.shikimoriId == shikimoriId }
    }

    suspend fun videos(animeId: Int): List<YummyVideo> {
        val response: YummyVideosResponse = getJsonReified("/anime/$animeId/videos")
        return withContext(Dispatchers.Default) { response.response.mapNotNull(::parseYummyVideo).distinctBy { it.videoId } }
    }

    suspend fun updates(): List<Suggestion> {
        if (appKey.value == null) return emptyList()
        val rows = getJsonReified<JsonObject>("/feed").getValue("response").jsonObject
            .getValue("new_videos").jsonArray
        return interleavedFeed(listOf(rows.mapNotNull { entry ->
            val episode = entry.jsonObject.field("ep_title")?.toIntOrNull()?.takeIf { it > 0 }
                ?: return@mapNotNull null
            runCatching { apiJson.decodeFromJsonElement<YummyTitle>(entry) }.getOrNull()?.suggestion(episode.toDouble())
        }))
    }
}

fun createYummyClient(appKey: String?): YummyAnimeClient {
    val client = OkHttpClient.Builder()
        .followRedirects(false)
        .followSslRedirects(false)
        .connectTimeout(12000, java.util.concurrent.TimeUnit.MILLISECONDS)
        .readTimeout(12000, java.util.concurrent.TimeUnit.MILLISECONDS)
        .build()
    return YummyAnimeClient(client, appKey)
}

private fun JsonObject.field(vararg keys: String): String? =
    keys.firstNotNullOfOrNull { key -> (this[key] as? JsonPrimitive)?.contentOrNull?.trim()?.takeIf(String::isNotEmpty) }

private fun JsonObject.segment(key: String): PlaybackSegment? {
    val part = this[key] as? JsonObject ?: return null
    val start = part.field("time", "start")?.toDoubleOrNull() ?: return null
    val stop = part.field("stop")?.toDoubleOrNull() ?: part.field("length")?.toDoubleOrNull()?.plus(start) ?: return null
    return if (start >= 0 && stop > start && stop.isFinite()) PlaybackSegment(start, stop) else null
}

// The API returns both numeric and string identifiers, and sometimes JSON inside data.
internal fun parseYummyVideo(element: JsonElement): YummyVideo? {
    val item = element as? JsonObject ?: return null
    val id = item.field("video_id", "id")?.toIntOrNull()?.takeIf { it > 0 } ?: return null
    val number = item.field("number", "episode", "index")?.toIntOrNull()?.takeIf { it > 0 } ?: return null
    val details = when (val value = item["data"]) {
        is JsonObject -> value
        is JsonPrimitive -> runCatching { apiJson.parseToJsonElement(value.content) as? JsonObject }.getOrNull()
        else -> null
    } ?: JsonObject(emptyMap())
    val candidates = listOf("hls_url", "video_url", "iframe_url", "url", "player_url")
        .flatMap { listOfNotNull(item.field(it), details.field(it)) }
        .map { if (it.startsWith("//")) "https:$it" else it }
        .mapNotNull { it.toHttpUrlOrNull() }
        .filter { it.isHttps && it.port == 443 && it.username.isEmpty() && it.password.isEmpty() }
    val url = candidates.firstOrNull { it.isProviderMedia() }
        ?: candidates.firstOrNull { it.host == "ru.yummyani.me" && it.encodedPath == "/iframeCVH.html" }
        ?: candidates.firstOrNull() ?: return null
    val skips = (item["skips"] as? JsonObject)?.let {
        PlaybackSkipMarkers(it.segment("opening"), it.segment("ending"))
    }
    return YummyVideo(
        id, number.toString(), url.toString(),
        YummyVideo.YummyVideoInformation(
            details.field("dubbing", "translation"), details.field("player", "source", "service"),
            details.field("iframe_url"), details.field("hls_url"), details.field("video_url"),
            details.field("url"), details.field("player_url")
        ), skips
    )
}

internal fun okhttp3.HttpUrl.isProviderMedia(): Boolean {
    val providers = listOf("yani.tv", "yummyani.me", "vkuser.net", "okcdn.ru", "sibnet.ru", "aniboom.tv", "aniboom.one")
    return isHttps && port == 443 && username.isEmpty() && password.isEmpty() &&
        encodedPath.substringAfterLast('.').lowercase() in listOf("m3u8", "mp4") &&
        providers.any { host == it || host.endsWith(".$it") }
}
