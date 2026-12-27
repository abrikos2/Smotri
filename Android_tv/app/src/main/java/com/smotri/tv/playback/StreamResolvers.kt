package com.smotri.tv.playback

import com.smotri.tv.model.dubbingIdentity
import com.smotri.tv.network.readCatalog
import com.smotri.tv.model.PlaybackSkipMarkers
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.decodeFromString
import kotlinx.serialization.json.Json
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.OkHttpClient
import okhttp3.Request
import java.net.URL
import java.util.concurrent.TimeUnit

/**
 * Результат разрешения нативного медиапотока.
 */
data class ResolvedNativeMedia(
    val url: String,
    val markers: PlaybackSkipMarkers? = null,
    val streamsByQuality: Map<Int, String> = emptyMap(),
    val alternateVideoUrls: List<String> = emptyList(),
    val isHls: Boolean = url.substringBefore('?').substringBefore('#').endsWith(".m3u8", ignoreCase = true),
    val audioLabel: String? = null
)

internal class CvhRegionUnavailable : Exception("CVH.RegionUnavailable")

private val json = Json { ignoreUnknownKeys = true; explicitNulls = false; isLenient = true }

/**
 * CVHPlaybackAPI — разрешение потоков YummyAnime / CVH.
 * Порт логики из macOS CVHPlaybackAPI.
 */
object CvhPlaybackApi {
    private const val PLAYLIST_URL = "https://plapi.cdnvideohub.com/api/v1/player/sv/playlist"
    private const val VIDEO_URL_TEMPLATE = "https://plapi.cdnvideohub.com/api/v1/player/sv/video/%s"

    private fun httpClient(): OkHttpClient = OkHttpClient.Builder()
        .followRedirects(false)
        .followSslRedirects(false)
        .connectTimeout(10, TimeUnit.SECONDS)
        .readTimeout(18, TimeUnit.SECONDS)
        .build()

    @Serializable
    data class PlaylistItem(
        @SerialName("vkId") val rawId: kotlinx.serialization.json.JsonPrimitive?,
        val voiceStudio: String?,
        val voiceType: String?,
        val episode: Int?
    ) {
        val vkId get() = rawId?.content?.takeIf { id -> id.isNotEmpty() && id.all { it in '0'..'9' } }
    }

    @Serializable
    data class Playlist(
        val items: List<PlaylistItem>,
        val vt: String?,
        val tags: List<Int>?,
        val isSerial: Boolean?
    ) {
        val isRegionDenied: Boolean
            get() = items.isEmpty() && tags?.contains(5) == true
    }

    @Serializable
    data class VideoSource(
        val hlsUrl: String?,
        val mpegLowestUrl: String?,
        val mpegLowUrl: String?,
        val mpegMediumUrl: String?,
        val mpegHighUrl: String?,
        val mpegFullHdUrl: String?
    )

    @Serializable
    data class VideoResponse(
        val status: String?,
        val sources: VideoSource?
    )

    /**
     * Разрешить embed URL CVH в прямой медиапоток.
     * embedUrl должен быть https://ru.yummyani.me/iframeCVH.html?anime_id=...&episode=...&dubbing_code=...&dubbing=...
     */
    suspend fun resolve(embedUrl: String): ResolvedNativeMedia {
        val uri = embedUrl.toHttpUrl()
        require(uri.isHttps && uri.host == "ru.yummyani.me" && uri.port == 443 &&
            uri.encodedPath == "/iframeCVH.html" && uri.username.isEmpty() && uri.password.isEmpty())
        val animeId = requireNotNull(uri.queryParameter("anime_id"))
        require(animeId.isNotBlank() && animeId.all { it in '0'..'9' })
        val episode = requireNotNull(uri.queryParameter("episode")?.toIntOrNull())
        require(episode > 0)
        val studio = uri.queryParameter("dubbing_code").orEmpty()
        val label = uri.queryParameter("dubbing").orEmpty()

        if (studio.isEmpty() && label.isEmpty()) {
            error("CVH: missing dubbing context")
        }

        val playlist = loadPlaylist(animeId, episode, embedUrl)
        if (playlist.isRegionDenied) {
            throw CvhRegionUnavailable()
        }
        val vt = playlist.vt ?: error("CVH.Playlist.MissingToken")

        val videoId = findVideoId(playlist, studio, episode, label)
            ?: error("CVH.Playlist.NoUniqueEpisodeStudio")

        val videoUrl = VIDEO_URL_TEMPLATE.format(videoId).toHttpUrl().newBuilder()
            .addQueryParameter("vt", vt).build().toString()
        val video: VideoResponse = fetchJsonTyped(videoUrl, embedUrl)

        return extractBestMedia(video)
    }

    internal suspend fun loadPlaylist(animeId: String, episode: Int, referer: String): Playlist {
        val url = "$PLAYLIST_URL?pub=745&aggr=mali&id=$animeId&inct=true&ep=$episode"
        return fetchJsonTyped(url, referer)
    }

    // Вспомогательная загрузка с правильной сериализацией
    private inline suspend fun <reified T : Any> fetchJsonTyped(url: String, referer: String): T {
        val request = Request.Builder()
            .url(url)
            .header("Origin", "https://ru.yummyani.me")
            .header("Referer", referer)
            .header("Accept", "application/json")
            .header("Cache-Control", "no-cache")
            .header("User-Agent", "Mozilla/5.0 (Linux; Android 10) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36")
            .build()

        val body = httpClient().readCatalog(request)
        return json.decodeFromString<T>(body)
    }

    internal fun extractBestMedia(video: VideoResponse): ResolvedNativeMedia {
        check(video.status == "STATUS_OK")
        val sources = video.sources ?: error("CVH.Video.MissingMedia")
        val candidates = listOfNotNull(
            sources.hlsUrl,
            sources.mpegFullHdUrl,
            sources.mpegHighUrl,
            sources.mpegMediumUrl,
            sources.mpegLowUrl,
            sources.mpegLowestUrl
        ).map { it.trim() }.filter { it.isNotEmpty() }

        if (candidates.isEmpty()) {
            error("CVH.Video.MissingMedia")
        }

        val streams = candidates.mapNotNull { raw ->
            try {
                val url = URL(raw)
                if (url.protocol != "https" || url.userInfo != null || url.port !in listOf(-1, 443)) return@mapNotNull null
                val host = url.host.lowercase()
                val allowed = listOf("vkuser.net", "okcdn.ru", "yani.tv", "yummyani.me", "sibnet.ru", "aniboom.tv", "aniboom.one")
                if (!allowed.any { h -> host == h || host.endsWith(".$h") }) return@mapNotNull null
                raw to url
            } catch (e: Exception) {
                null
            }
        }

        if (streams.isEmpty()) {
            error("CVH.Video.UnsupportedStreamHost")
        }

        val best = streams.first()
        // The HLS master URL has no fixed resolution. Media3 reports its actual video tracks.
        val qualityMap = emptyMap<Int, String>()

        return ResolvedNativeMedia(
            url = best.second.toString(),
            markers = null,
            streamsByQuality = qualityMap,
            isHls = best.first == sources.hlsUrl?.trim(),
            alternateVideoUrls = streams.filter { it.second.toString() != best.second.toString() }.map { it.second.toString() }
        )
    }

    internal fun findVideoId(playlist: Playlist, studio: String, episode: Int, label: String = ""): String? {
        if (playlist.isRegionDenied) return null

        val items = playlist.items.filter { item ->
            item.episode == episode || (playlist.isSerial == false && episode == 1 && item.episode == null)
        }

        fun equal(a: String?, b: String): Boolean {
            val lhs = a?.trim() ?: ""
            val rhs = b.trim()
            return rhs.isNotEmpty() && lhs.equals(rhs, ignoreCase = true)
        }

        val cleanLabel = label.replace(Regex("""(?i)^\s*Озвучка\s+"""), "")

        val codeMatches = items.filter { equal(it.voiceStudio, studio) }
        val labelMatches = items.filter {
            equal(listOfNotNull(it.voiceType, it.voiceStudio).joinToString(" "), cleanLabel) ||
                equal(it.voiceStudio, cleanLabel)
        }

        val keys = listOf(studio, cleanLabel).mapNotNull(::dubbingIdentity).filter { it.isNotEmpty() }.toSet()
        val aliasMatches = items.filter { item ->
            item.voiceStudio?.let { dubbingIdentity(it) in keys } == true
        }

        val candidates = if (codeMatches.isNotEmpty()) codeMatches
        else if (labelMatches.isNotEmpty()) labelMatches
        else aliasMatches

        val ids = candidates.mapNotNull { it.vkId }.toSet()
        if (candidates.isNotEmpty() && candidates.all { it.vkId != null } && ids.size == 1) {
            return ids.first()
        }
        return null
    }
}
