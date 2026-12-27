package com.smotri.tv.playback

import com.smotri.tv.model.*
import com.smotri.tv.model.PlaybackProviderID
import org.junit.Test
import org.junit.Assert.*

class CatalogEpisodeMergeTest {

    @Test
    fun mergeCatalogEpisodes_combinesOptionsByEpisodeNumber() {
        val ep1 = CatalogEpisode(
            id = "ep:1", number = 1.0,
            options = listOf(
                PlaybackOption(
                    id = "opt:a", source = "AniLiberty", label = "720p",
                    location = PlaybackLocation.Direct("https://example.com/a.m3u8"),
                    providerId = PlaybackProviderID.ANILIBERTY, studio = "AniLiberty",
                    quality = 720, playerName = "AniLiberty"
                )
            )
        )
        val ep2 = CatalogEpisode(
            id = "ep:1", number = 1.0,
            options = listOf(
                PlaybackOption(
                    id = "opt:b", source = "YummyAnime", label = "CVH · 720p",
                    location = PlaybackLocation.Direct("https://example.com/b.m3u8"),
                    providerId = PlaybackProviderID.YUMMY, studio = "CVH",
                    quality = 720, playerName = "CVH"
                )
            )
        )

        val result = mergeCatalogEpisodes(primary = listOf(ep1), additional = listOf(ep2))
        assertEquals(1, result.size)
        assertEquals(1.0, result[0].number, 0.001)
        assertEquals(2, result[0].options.size)
        assertTrue(result[0].options.any { it.id == "opt:a" })
        assertTrue(result[0].options.any { it.id == "opt:b" })
    }

    @Test
    fun mergeCatalogEpisodes_differentNumbers_keepsBoth() {
        val ep1 = CatalogEpisode(
            id = "ep:1", number = 1.0,
            options = emptyList()
        )
        val ep2 = CatalogEpisode(
            id = "ep:2", number = 2.0,
            options = emptyList()
        )

        val result = mergeCatalogEpisodes(primary = listOf(ep1), additional = listOf(ep2))
        assertEquals(2, result.size)
        assertEquals(1.0, result[0].number, 0.001)
        assertEquals(2.0, result[1].number, 0.001)
    }

    @Test
    fun mergeCatalogEpisodes_duplicateOptionsNotAdded() {
        val opt = PlaybackOption(
            id = "opt:same", source = "AniLiberty", label = "720p",
            location = PlaybackLocation.Direct("https://example.com/same.m3u8"),
            providerId = PlaybackProviderID.ANILIBERTY, studio = "AniLiberty",
            quality = 720, playerName = "AniLiberty"
        )
        val ep1 = CatalogEpisode(
            id = "ep:1", number = 1.0, options = listOf(opt)
        )
        val ep2 = CatalogEpisode(
            id = "ep:1", number = 1.0, options = listOf(opt)
        )

        val result = mergeCatalogEpisodes(primary = listOf(ep1), additional = listOf(ep2))
        assertEquals(1, result[0].options.size)
    }

    @Test
    fun mergeCatalogEpisodes_sortedByNumber() {
        val ep3 = CatalogEpisode(id = "ep:3", number = 3.0, options = emptyList())
        val ep1 = CatalogEpisode(id = "ep:1", number = 1.0, options = emptyList())
        val ep2 = CatalogEpisode(id = "ep:2", number = 2.0, options = emptyList())

        val result = mergeCatalogEpisodes(primary = listOf(ep3), additional = listOf(ep1, ep2))
        assertEquals(1.0, result[0].number, 0.001)
        assertEquals(2.0, result[1].number, 0.001)
        assertEquals(3.0, result[2].number, 0.001)
    }

    @Test
    fun mergeCatalogEpisodes_placeholderPropagates() {
        val ep1 = CatalogEpisode(id = "ep:1", number = 1.0, options = emptyList(), placeholder = true)
        val ep2 = CatalogEpisode(id = "ep:1", number = 1.0, options = emptyList(), placeholder = false)

        val result = mergeCatalogEpisodes(primary = listOf(ep1), additional = listOf(ep2))
        assertFalse(result[0].placeholder)
    }

    @Test
    fun mergeCatalogEpisodes_listedProvidersCombined() {
        val ep1 = CatalogEpisode(
            id = "ep:1", number = 1.0, options = emptyList(),
            listedProviders = listOf("AniLiberty")
        )
        val ep2 = CatalogEpisode(
            id = "ep:1", number = 1.0, options = emptyList(),
            listedProviders = listOf("YummyAnime")
        )

        val result = mergeCatalogEpisodes(primary = listOf(ep1), additional = listOf(ep2))
        assertTrue(result[0].listedProviders.contains("AniLiberty"))
        assertTrue(result[0].listedProviders.contains("YummyAnime"))
    }
}
