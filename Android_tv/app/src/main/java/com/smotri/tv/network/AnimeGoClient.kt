package com.smotri.tv.network

import com.smotri.tv.model.*
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import kotlinx.serialization.Serializable
import okhttp3.HttpUrl.Companion.toHttpUrl
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import org.jsoup.Jsoup
import java.io.IOException
import kotlinx.coroutines.currentCoroutineContext
import java.util.concurrent.TimeUnit

const val ANIMEGO_BASE_URL = "https://animego.me"

@Serializable
private data class PlayerResponse(val status: String, val data: Content?) {
    @Serializable
    data class Content(val content: String)
}

internal fun animeGoId(path: String): Int {
    require(path.matches(Regex("/anime/[a-zA-Z0-9_-]+-[0-9]+")))
    return path.substringAfterLast('-').toInt().also { require(it > 0) }
}

class AnimeGoClient(private val okHttp: OkHttpClient) {
    @Volatile private var lastResults = emptyList<AnimeGoTitle>()
    @Volatile var session: String? = null

    private suspend fun read(request: Request): String {
        val current = session
        val html = okHttp.readCatalog(AnimeGoAccount.withSession(request, current))
        check(current == session)
        if (html.contains("/cdn-cgi/challenge-platform/") ||
            Regex("(?i)<title[^>]*> *(Just a moment|Access denied|Attention required)").containsMatchIn(html)) {
            throw ApiException(403)
        }
        return html
    }

    private suspend fun player(path: String, page: String, catalogPage: String?): String {
        require(path.startsWith("/player/") && (catalogPage == null || catalogPage == ANIMEGO_BASE_URL + page))
        val request = Request.Builder().url(ANIMEGO_BASE_URL + path)
            .header("X-Requested-With", "XMLHttpRequest")
            .header("Accept", "application/json, text/javascript, */*; q=0.01")
            .header("Referer", ANIMEGO_BASE_URL + page)
            .header("Cache-Control", "no-cache")
            .build()
        val body = try {
            read(request)
        } catch (e: ApiException) {
            // The desktop app refreshes the actual title page once, only on transient failures.
            if (catalogPage == null || e.code !in listOf(500, 502, 503, 504)) throw e
            currentCoroutineContext().ensureActive()
            read(Request.Builder().url(catalogPage).header("Cache-Control", "no-cache")
                .header("Accept", "text/html, application/xhtml+xml").build())
            currentCoroutineContext().ensureActive()
            read(request)
        }
        val payload = apiJson.decodeFromString<PlayerResponse>(body)
        if (payload.status != "success" || payload.data == null) throw IOException("Нет данных плеера AnimeGo")
        return payload.data.content
    }

    suspend fun updates(): List<Suggestion> = withContext(Dispatchers.IO) {
        AnimeGoHtmlParser.updates(read(Request.Builder().url("$ANIMEGO_BASE_URL/").build()))
            .also { check(it.isNotEmpty()) }
    }

    internal suspend fun popular(genre: String?, page: Int): List<AnimeGoTitle> = withContext(Dispatchers.IO) {
        require(page > 0)
        val url = "$ANIMEGO_BASE_URL/anime".toHttpUrl().newBuilder()
        if (genre != null) {
            require(genre.matches(Regex("[a-z0-9-]+")))
            url.addPathSegment("genre").addPathSegment(genre)
        }
        if (page > 1) url.addPathSegment(page.toString())
        url.addQueryParameter("view", "list").addQueryParameter("sort", "rating")
            .addQueryParameter("direction", "desc")
        val rows = AnimeGoHtmlParser.parseSearchResults(read(Request.Builder().url(url.build()).build()))
        check(rows.isNotEmpty() || page > 1)
        rows
    }

    suspend fun searchTitles(query: String): List<AnimeGoTitle> = withContext(Dispatchers.IO) {
        val direct = query.toHttpUrlOrNull()
        if (direct != null) {
            require(direct.host == "animego.me" && direct.isHttps && direct.port == 443 &&
                direct.username.isBlank() && direct.password.isBlank() && direct.query == null && direct.fragment == null)
            return@withContext listOf(detail(direct.encodedPath).first)
        }
        val url = "$ANIMEGO_BASE_URL/search/anime".toHttpUrl().newBuilder()
            .addQueryParameter("q", query).build()
        val html = read(Request.Builder().url(url).header("Accept", "text/html, application/xhtml+html").build())
        ensureActive()
        AnimeGoHtmlParser.parseSearchResults(html).also { lastResults = it }
    }

    suspend fun detail(path: String): Pair<AnimeGoTitle, String?> = withContext(Dispatchers.IO) {
        animeGoId(path)
        val prior = lastResults.find { it.path == path }
        val html = read(Request.Builder().url(ANIMEGO_BASE_URL + path).build())
        val doc = Jsoup.parse(html, ANIMEGO_BASE_URL)
        val title = prior ?: AnimeGoTitle(
            path, doc.selectFirst("h1")?.text()?.takeIf { it.isNotBlank() } ?: error("Название отсутствует"),
            null, null, doc.selectFirst("meta[property=og:image]")?.absUrl("content")
        )
        val description = doc.selectFirst(".entity .description, [itemprop=description], .anime-description, .anime__description, .description-text")
            ?.text() ?: doc.selectFirst("meta[property=og:description]")?.attr("content")
        val genres = doc.select("a[href^=/anime/genre/]").eachText().distinct()
        title.copy(genres = title.genres.ifEmpty { genres }) to description
    }

    suspend fun getEpisodeNumbers(path: String, catalogPage: String? = null): List<Int> = withContext(Dispatchers.IO) {
        val id = animeGoId(path)
        val numbers = sortedSetOf<Int>()
        for (page in 0 until 20) {
            ensureActive()
            val found = AnimeGoHtmlParser.parseEpisodeIds(player("/player/$id/episodes?page=$page", path, catalogPage))
            if (!numbers.addAll(found.keys) || found.size < 100) break
        }
        if (numbers.isEmpty() && getVoices(path, 1, catalogPage).isNotEmpty()) numbers.add(1)
        numbers.toList()
    }

    suspend fun getVoices(path: String, episode: Int, catalogPage: String? = null): List<AnimeGoVoice> = withContext(Dispatchers.IO) {
        val id = animeGoId(path)
        require(episode > 0)
        val remote = if (episode == 1) null else {
            val html = player("/player/$id/episodes?page=${(episode - 1) / 100}", path, catalogPage)
            AnimeGoHtmlParser.parseEpisodeIds(html)[episode] ?: return@withContext emptyList()
        }
        val html = player(if (remote == null) "/player/$id" else "/player/videos/$remote", path, catalogPage)
        val episodeId = remote ?: AnimeGoHtmlParser.parseEpisodeIds(html)[episode]
        AnimeGoHtmlParser.parseVoices(html).map { it.copy(remoteEpisode = episodeId?.toIntOrNull()) }
    }
}

fun createAnimeGoClient() = AnimeGoClient(
    OkHttpClient.Builder()
        .followRedirects(false)
        .callTimeout(15, TimeUnit.SECONDS)
        .build()
)

object AnimeGoHtmlParser {
    fun updates(html: String): List<Suggestion> {
        val items = Jsoup.parse(html, ANIMEGO_BASE_URL).select(".updates-body a[href^=/anime/]").mapNotNull { item ->
            val href = item.attr("href")
            val path = href.removeSuffix("#player")
            if (path == href || runCatching { animeGoId(path) }.isFailure) return@mapNotNull null
            val img = item.selectFirst("img[alt]") ?: return@mapNotNull null
            val title = img.attr("alt").trim().ifEmpty { return@mapNotNull null }
            val numbers = Regex("""Сери[яи]\s+([0-9 ,–—-]+)""").find(item.text())?.groupValues?.get(1)
                ?: return@mapNotNull null
            val number = Regex("[0-9]+").findAll(numbers).mapNotNull { it.value.toIntOrNull() }.maxOrNull()
                ?.takeIf { it > 0 } ?: return@mapNotNull null
            val poster = img.absUrl("src").takeIf { it.startsWith("https://img.animego.me/") }
                ?.replace("/v/120x168/", "/")
            AnimeGoTitle(path, title, null, null, poster).suggestion(number.toDouble())
        }
        return interleavedFeed(listOf(items))
    }

    fun parseSearchResults(html: String): List<AnimeGoTitle> =
        Jsoup.parse(html, ANIMEGO_BASE_URL).select(".ani-grid__item, .ani-list__item").mapNotNull { item ->
            val links = item.select("a[href^=/anime/]")
            val path = links.map { it.attr("href") }.firstOrNull { runCatching { animeGoId(it) }.isSuccess }
                ?: return@mapNotNull null
            val anchors = links.filter { it.attr("href") == path }
            val name = item.select(".ani-grid__item-title a, .ani-list__item-title a")
                .firstOrNull { it.attr("href") == path }?.text()?.takeIf { it.isNotBlank() }
                ?: anchors.firstNotNullOfOrNull { it.attr("title").takeIf(String::isNotBlank) }
                ?: return@mapNotNull null
            val year = item.select(".ani-grid__item-genres__link, .ani-list__item-genres__link")
                .firstNotNullOfOrNull { it.text().trim().takeIf { y -> y.length == 4 }?.toIntOrNull() }
            val poster = item.selectFirst("img[src]")?.absUrl("src")?.takeIf { it.startsWith("https://") }
            AnimeGoTitle(path, name, item.selectFirst(".fw-lighter")?.text(), year, poster,
                genres = item.select("a[href^=/anime/genre/]").eachText(), announced = item.text().contains("Анонс"))
        }.distinctBy { it.path }

    fun parseEpisodeIds(html: String): Map<Int, String> {
        val valid = Jsoup.parseBodyFragment(html).select("[data-episode-number][data-episode]").mapNotNull { tag ->
            val number = tag.attr("data-episode-number").toIntOrNull()?.takeIf { it > 0 } ?: return@mapNotNull null
            val id = tag.attr("data-episode")
            if (!id.all { it in '0'..'9' } || (id.toIntOrNull() ?: 0) <= 0) return@mapNotNull null
            number to id
        }
        return valid.distinct().groupBy({ it.first }, { it.second })
            .filterValues { it.size == 1 }.mapValues { it.value.single() }
    }

    fun parseVoices(html: String): List<AnimeGoVoice> =
        Jsoup.parseBodyFragment(html).select("button[data-player]").mapNotNull { tag ->
            val provider = tag.attr("data-provider-title").trim()
            val name = tag.attr("data-translation-title").trim()
            val raw = tag.attr("data-player")
            val url = (if (raw.startsWith("//")) "https:$raw" else raw).toHttpUrlOrNull() ?: return@mapNotNull null
            if (name.isEmpty() || provider.isEmpty() || !url.isHttps || url.port != 443 ||
                url.username.isNotEmpty() || url.password.isNotEmpty()) return@mapNotNull null
            AnimeGoVoice(name, url.toString(), playerName = provider,
                remoteTranslation = tag.attr("data-translation-id").toIntOrNull())
        }.distinct()
}
