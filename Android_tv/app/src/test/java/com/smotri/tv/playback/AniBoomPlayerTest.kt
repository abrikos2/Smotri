package com.smotri.tv.playback

import kotlinx.coroutines.test.runTest
import okhttp3.HttpUrl.Companion.toHttpUrl
import org.junit.Assert.*
import org.junit.Test

class AniBoomPlayerTest {
    @Test fun activeTranslationUsesThePlayerLabel() = runTest {
        val tracks = """[{"translation":27,"label":"dub-27"},{"translation":30,"label":"dub-30"}]"""
        suspend fun resolve(id: Int) = AniBoomPlayer.resolvePage(page,
            html("""{"audioTracks":$tracks,"activeTranslation":$id,"hls":"https://media.example/master"}""")
        ) { error("Unexpected request") }
        assertEquals("dub-30", resolve(30).audioLabel)
        assertTrue(runCatching { resolve(81) }.exceptionOrNull() is AniBoomPlayer.MissingManifest)
    }
    private val page = "https://aniboom.one/embed/12".toHttpUrl()
    private fun html(json: String) = "<video data-parameters='$json'></video>"

    @Test fun oldInlineObjectAndSerializedJsonStayNative() = runTest {
        val link = "https://video.example.org/stream"
        val inline = """{"src":"$link"}"""
        val serialized = kotlinx.serialization.json.JsonPrimitive(inline).toString()
        for (src in listOf(inline, serialized)) {
            val result = AniBoomPlayer.resolvePage(page, html("""{"hls":$src}""")) { error("Unexpected request") }
            assertEquals(link, result.url)
            assertTrue(result.isHls)
        }
    }

    @Test fun sameOriginMetadataProvidesPrimaryBackupAndEpisodeMarkers() = runTest {
        val result = AniBoomPlayer.resolvePage(page, html("""{"error":"/report", "sourceEndpoint":"/source/12",
            "skipSegments":[{"type":"opening","start":1.5,"end":20},{"type":"ending","start":32,"end":40}]}""")) {
            assertEquals("https://aniboom.one/source/12", it.toString())
            """{"hls":{"src":"https://video.example.org/a","type":"application/x-mpegURL"},
                "fallbackHls":{"src":"https://video.example.org/b"}}"""
        }
        assertEquals("https://video.example.org/a", result.url)
        assertTrue(result.isHls)
        assertEquals(listOf("https://video.example.org/b"), result.alternateVideoUrls)
        assertEquals(20_000L, result.markers.activeSegment(1_500, 60_000)?.endMs)
        assertEquals(40_000L, result.markers.activeSegment(33_000, 60_000)?.endMs)
    }

    @Test fun separateCreditsDoNotSkipTheSceneBetweenThem() = runTest {
        val pageData = html("""{"hls":{"src":"https://video.example.org/stream"},"skipSegments":[
            {"type":"credits","start":1354.9,"end":1442},
            {"type":"credits","start":1460,"end":1470},
            {"type":"credits","start":0,"end":-1}]}""")
        val media = AniBoomPlayer.resolvePage(page, pageData) { error("Unexpected request") }
        val duration = 1_470_000L
        assertEquals(1_442_000L, media.markers.activeSegment(1_400_000, duration)?.endMs)
        assertNull(media.markers.activeSegment(1_450_000, duration))
        assertEquals(duration, media.markers.activeSegment(1_463_000, duration)?.endMs)
    }

    @Test fun noRequestsToUnexpectedOriginsOrForErrors() = runTest {
        var requests = 0
        for (path in listOf("//other.example.net/url", "http://aniboom.one/data",
            "https://user@aniboom.one/data", "https://aniboom.tv/data", "https://aniboom.one:9001/data", "")) {
            val data = html("""{"sourceEndpoint":"$path"}""")
            assertTrue(runCatching { AniBoomPlayer.resolvePage(page, data) { requests++; "{}" } }.isFailure)
        }
        val refusal = html("""{"error":"unavailable","sourceEndpoint":"/source"}""")
        assertTrue(runCatching { AniBoomPlayer.resolvePage(page, refusal) { requests++; "{}" } }.isFailure)
        assertEquals(0, requests)
    }

    @Test fun noManifestIfOnlyDashOrInvalidLinksArePublished() = runTest {
        for (value in listOf("""{"dash":{"src":"https://example.org/a"}}""", """{"hls":"http://example.org/a"}""",
            """{"hls":{"src":"https://user@example.org/playlist.m3u8"}}""", """{"hls":null}""")) {
            val result = runCatching { AniBoomPlayer.resolvePage(page, html(value)) { error("Unexpected request") } }
            assertTrue(result.exceptionOrNull() is AniBoomPlayer.MissingManifest)
        }
    }
}
