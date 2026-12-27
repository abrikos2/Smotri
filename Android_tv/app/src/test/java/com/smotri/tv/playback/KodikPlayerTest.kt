package com.smotri.tv.playback

import com.smotri.tv.model.PlaybackLocation
import okhttp3.HttpUrl.Companion.toHttpUrl
import org.junit.Assert.*
import org.junit.Test

class KodikPlayerTest {
    private val page = "https://old.yummyani.me/catalog/item/test"
    private val embed = "https://kodikplayer.com/season/33/key/720p?only_episode=true&only_season=true&episode=1"
    private val html = """
        <input value="https://kodikplayer.com/seria/1/sample/720p">
        <script>
        var urlParams = '{"d":"old.yummyani.me","pd":"kodikplayer.com","ref":"https%3A%2F%2Fold.yummyani.me%2F","ref_sign":"x","d_sign":"y","pd_sign":"z"}';
        vInfo.type = "seria"; vInfo.id = "1"; vInfo.hash = "sample";
        </script>
    """

    @Test fun exactSeasonEpisodeAndOrigin() {
        assertTrue(providerLocation(embed, "Плеер Kodik", 1, page) is PlaybackLocation.Kodik)
        assertNull(providerLocation(embed, "Kodik", 2, page))
        assertNull(providerLocation("$embed&episode=1", "Kodik", 1, page))
        assertNull(providerLocation(embed.replace(".com", ".com.example"), "Kodik", 1, page))
        assertNull(providerLocation(embed, "Kodik", 1, "https://unrelated.example"))
        assertNull(providerLocation(embed.replace("only_season=true", "only_season=false"), "Kodik", 1, page))
    }

    @Test fun signedContextAndEpisodeMustMatch() {
        fun parse(source: String) = KodikPlayer.playerForm(source, embed.toHttpUrl(), page.toHttpUrl())
        assertEquals(9, parse(html).size)
        for (invalid in listOf(html.replace("seria/1", "seria/2"), html.replace("d_sign", "missing"),
            html.replace("old.yummyani.me", "other.example"), "<h1>Доступ запрещён</h1>$html")) {
            assertTrue(runCatching { parse(invalid) }.isFailure)
        }
    }

    @Test fun onlyPublishedHlsQualitiesAreUsed() {
        val high = "https://cloud.solodcdn.com/test/720.m3u8"
        val low = "https://cloud.kodik-storage.com/test/360.m3u8"
        val media = KodikPlayer.media("""{"links":{"720":[{"src":"$high"}],"360":[{"src":"$low"}],
            "1080":[{"src":"https://solodcdn.com.invalid/test.m3u8"}]}}""", "")
        assertEquals(high, media.url)
        assertEquals(listOf(low), media.alternateVideoUrls)
        assertEquals(setOf(720,360), media.streamsByQuality.keys)
    }
}
