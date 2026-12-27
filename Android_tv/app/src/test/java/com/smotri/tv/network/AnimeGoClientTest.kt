package com.smotri.tv.network

import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.*
import okhttp3.*
import okhttp3.ResponseBody.Companion.toResponseBody
import org.junit.Assert.*
import org.junit.Test

class AnimeGoClientTest {
    private val page = "/anime/season-title-123"
    private val origin = ANIMEGO_BASE_URL + page
    private val calls = mutableListOf<Request>()
    private fun payload(html: String) = buildJsonObject {
        put("status", "success")
        putJsonObject("data") { put("content", html) }
    }.toString()

    private fun client(vararg replies: Pair<Int, String>): AnimeGoClient {
        val http = OkHttpClient.Builder().retryOnConnectionFailure(false).addInterceptor { chain ->
            val request = chain.request()
            val (code, body) = replies[calls.size]
            calls += request
            Response.Builder().request(request).protocol(Protocol.HTTP_1_1).code(code).message("fixture")
                .body(body.toResponseBody()).build()
        }.build()
        return AnimeGoClient(http)
    }

    private val episodes = payload("""<button data-episode="502" data-episode-number="2">2</button>""")

    @Test fun decodesNestedHtmlAndRetainsEpisodeAndTranslationIds() = runBlocking {
        val video = payload("""<button data-translation-title="Studio's Voice" data-player="//aniboom.one/example"
            data-provider-title="AniBoom" data-translation-id="14"></button>""")
        val service = client(200 to episodes, 200 to video)
        val voice = service.getVoices(page, 2, origin).single()
        assertEquals(502, voice.remoteEpisode)
        assertEquals(14, voice.remoteTranslation)
        assertEquals("Studio's Voice", voice.name)
        assertEquals("/player/videos/502", calls.last().url.encodedPath)
        assertEquals(origin, calls.first().header("Referer"))
    }

    @Test fun transientFailureRefreshesTitleOnce() = runBlocking {
        val service = client(500 to "", 200 to "<html>title</html>", 200 to episodes)
        assertEquals(listOf(2), service.getEpisodeNumbers(page, origin))
        assertEquals(listOf("/player/123/episodes", page, "/player/123/episodes"), calls.map { it.url.encodedPath })
    }

    @Test fun denialDoesNotRetryOrGuessEpisodeOne() = runBlocking {
        val service = client(403 to "")
        val failure = runCatching { service.getEpisodeNumbers(page, origin) }.exceptionOrNull()
        assertEquals(403, (failure as ApiException).code)
        assertEquals(1, calls.size)
    }

    @Test fun refreshDenialStopsSecondAttempt() = runBlocking {
        val service = client(502 to "", 403 to "")
        val failure = runCatching { service.getEpisodeNumbers(page, origin) }.exceptionOrNull()
        assertEquals(403, (failure as ApiException).code)
        assertEquals(2, calls.size)
    }

    @Test fun eachElementMustHaveUnambiguousNumberAndId() {
        val ids = AnimeGoHtmlParser.parseEpisodeIds("""<i data-episode-number="1" data-episode="1"></i>
            <i data-episode-number="2"></i><i data-episode="2"></i>
            <i data-episode-number="3" data-episode="3"></i>
            <i data-episode-number="3" data-episode="4"></i>""")
        assertEquals(mapOf(1 to "1"), ids)
    }
}
