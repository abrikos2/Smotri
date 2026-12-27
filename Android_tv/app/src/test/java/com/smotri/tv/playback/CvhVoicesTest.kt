package com.smotri.tv.playback

import com.smotri.tv.model.*
import com.smotri.tv.playback.CvhPlaybackApi.Playlist
import com.smotri.tv.playback.CvhPlaybackApi.PlaylistItem
import kotlinx.serialization.json.JsonPrimitive
import okhttp3.HttpUrl.Companion.toHttpUrl
import org.junit.Assert.*
import org.junit.Test

class CvhVoicesTest {
    private fun episode(number: Double = 4.0, anime: String = "88", urlEpisode: Int = number.toInt()) =
        CatalogEpisode("yummy:$number", number, listOf(PlaybackOption(
            "id", "YummyAnime", "AniDUB", PlaybackLocation.Cvh(
                "https://ru.yummyani.me/iframeCVH.html?anime_id=$anime&episode=$urlEpisode&dubbing_code=AniDUB&dubbing=old"
            ), "YummyAnime", "AniDUB", playerName = "CVH"
        )))

    private fun row(name: String, id: String? = "100", number: Int? = 4) =
        PlaylistItem(id?.let(::JsonPrimitive), name, "Озвучка", number)

    private fun playlist(vararg rows: PlaylistItem) = Playlist(rows.toList(), null, null, true)

    @Test fun onlyMatchingEpisodeAndNewStudios() {
        val ep = episode()
        val ref = requireNotNull(CvhVoices.reference(ep, emptyList()))
        val studios = CvhVoices.studios(playlist(
            row("AniDUB"), row("Other", "170", 3), row("Studio Band", "120"),
            row("Studio Band", "120"), row("AniStar", "110", null)
        ), ref, ep)
        val option = studios.single()
        assertEquals("Studio Band", option.studio)
        assertEquals(4, option.yummyEpisode)
        val url = (option.location as PlaybackLocation.Cvh).url.toHttpUrl()
        assertEquals("Studio Band", url.queryParameter("dubbing_code"))
        assertNull(url.queryParameter("dubbing"))
        assertEquals("88", url.queryParameter("anime_id"))
        assertEquals("4", url.queryParameter("episode"))
    }

    @Test fun ambiguousAndMalformedVideoIdsNeverWin() {
        for (invalid in listOf("105", "100.0", "vk100", "᠒", "-5", "", null)) {
            val result = playlist(row("AniDUB"), row("AniDUB", invalid))
            assertNull(CvhPlaybackApi.findVideoId(result, "AniDUB", 4))
        }
    }

    @Test fun matchingUsesStudioAliases() {
        assertEquals("100", CvhPlaybackApi.findVideoId(playlist(row("AniLibria")), "AniLiberty", 4))
        assertEquals("100", CvhPlaybackApi.findVideoId(playlist(row("AniDUB")), "", 4, "Озвучка AniDUB"))
        assertNull(CvhPlaybackApi.findVideoId(playlist(row("AniDUB")), "", 4))
    }

    @Test fun onlySingleFilmMayOmitEpisodeNumber() {
        val serial = playlist(row("AniDUB", number = null))
        assertNull(CvhPlaybackApi.findVideoId(serial, "AniDUB", 1))
        assertNull(CvhPlaybackApi.findVideoId(serial.copy(isSerial = null), "AniDUB", 1))
        val film = serial.copy(isSerial = false)
        assertEquals("100", CvhPlaybackApi.findVideoId(film, "AniDUB", 1))
        assertNull(CvhPlaybackApi.findVideoId(film, "AniDUB", 2))
    }

    @Test fun noGuessingForAmbiguousOrFractionalEpisodes() {
        val empty = CatalogEpisode("id", 5.0)
        val siblings = listOf(episode(), episode(3.0, "90"))
        assertNull(CvhVoices.reference(empty, siblings))
        assertNull(CvhVoices.reference(empty, listOf(episode(urlEpisode = 1))))
        assertNull(CvhVoices.reference(empty.copy(number = 5.5), listOf(episode())))
        assertNull(CvhVoices.reference(episode(anime = "abc"), emptyList()))
        val safe = requireNotNull(CvhVoices.reference(empty, listOf(episode())))
        assertEquals("5", safe.queryParameter("episode"))
        assertEquals("88", safe.queryParameter("anime_id"))
    }

    @Test fun regionalDenialHasNoStudios() {
        val ep = episode()
        val blocked = Playlist(emptyList(), null, listOf(5), true)
        assertTrue(blocked.isRegionDenied)
        assertTrue(CvhVoices.studios(blocked, requireNotNull(CvhVoices.reference(ep, emptyList())), ep).isEmpty())
    }
}
