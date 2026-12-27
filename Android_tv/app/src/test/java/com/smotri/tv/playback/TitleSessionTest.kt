package com.smotri.tv.playback

import com.smotri.tv.model.*
import com.smotri.tv.model.PlaybackProviderID
import org.junit.Test
import org.junit.Assert.*

class TitleSessionTest {

    @Test
    fun titleSession_available_filtersEpisodesWithoutOptions() {
        val epWithOpt = CatalogEpisode(
            id = "ep:1", number = 1.0,
            options = listOf(
                PlaybackOption(
                    id = "opt:1", source = "AniLiberty", label = "720p",
                    location = PlaybackLocation.Direct("https://example.com/1.m3u8"),
                    providerId = PlaybackProviderID.ANILIBERTY, studio = "AniLiberty",
                    quality = 720, playerName = "AniLiberty"
                )
            )
        )
        val epWithoutOpt = CatalogEpisode(
            id = "ep:2", number = 2.0, options = emptyList()
        )
        val epAnimeGoListed = CatalogEpisode(
            id = "ep:3", number = 3.0, options = emptyList(),
            listedProviders = listOf("AnimeGo")
        )

        val source = CatalogPlaybackSource.AniLiberty(
            AniLibertyRelease(
                id = 1, shikimori = null, name = AniLibertyRelease.AniLibertyName("Test", null),
                year = 2022, poster = null, description = null, episodes = null, genres = null,
                type = null, alias = null, season = null
            )
        )
        val session = TitleSession(
            selected = source,
            synopsis = "Test synopsis",
            sources = listOf(
                SourceEpisodes(source = source, episodes = listOf(epWithOpt, epWithoutOpt, epAnimeGoListed))
            )
        )

        assertEquals(2, session.available.size)
        assertTrue(session.available.any { it.number == 1.0 })
        assertTrue(session.available.any { it.number == 3.0 })
    }

    @Test
    fun titleSession_episodes_mergesFromAllSources() {
        val libertySource = CatalogPlaybackSource.AniLiberty(
            AniLibertyRelease(
                id = 1, shikimori = null, name = AniLibertyRelease.AniLibertyName("Test", null),
                year = 2022, poster = null, description = null, episodes = null, genres = null,
                type = null, alias = null, season = null
            )
        )
        val yummySource = CatalogPlaybackSource.YummyAnime(
            YummyTitle(
                id = 2, alias = "test", title = "Test", originalTitle = null,
                otherTitles = emptyList(), japanese = null, year = 2022, description = null,
                poster = null, remoteIds = null, animeStatus = null, airing = null, genres = null
            )
        )

        val epLiberty = CatalogEpisode(
            id = "lib:1", number = 1.0,
            options = listOf(
                PlaybackOption(
                    id = "opt:lib", source = "AniLiberty", label = "1080p",
                    location = PlaybackLocation.Direct("https://example.com/lib.m3u8"),
                    providerId = PlaybackProviderID.ANILIBERTY, studio = "AniLiberty",
                    quality = 1080, playerName = "AniLiberty"
                )
            )
        )
        val epYummy = CatalogEpisode(
            id = "yum:1", number = 1.0,
            options = listOf(
                PlaybackOption(
                    id = "opt:yum", source = "YummyAnime", label = "CVH · 720p",
                    location = PlaybackLocation.Direct("https://example.com/yum.m3u8"),
                    providerId = PlaybackProviderID.YUMMY, studio = "CVH",
                    quality = 720, playerName = "CVH"
                )
            )
        )

        val session = TitleSession(
            selected = libertySource,
            synopsis = "Test",
            sources = listOf(
                SourceEpisodes(source = libertySource, episodes = listOf(epLiberty)),
                SourceEpisodes(source = yummySource, episodes = listOf(epYummy))
            )
        )

        assertEquals(1, session.episodes.size)
        assertEquals(1.0, session.episodes[0].number, 0.001)
        assertEquals(2, session.episodes[0].options.size)
    }

    @Test
    fun titleSession_includes_checksProviderAndId() {
        val source = CatalogPlaybackSource.AniLiberty(
            AniLibertyRelease(
                id = 1, shikimori = null, name = AniLibertyRelease.AniLibertyName("Test", null),
                year = 2022, poster = null, description = null, episodes = null, genres = null,
                type = null, alias = null, season = null
            )
        )
        val session = TitleSession(selected = source, synopsis = "Test")

        assertTrue(session.includes("AniLiberty", "1"))
        assertFalse(session.includes("YummyAnime", "456"))
    }

    @Test
    fun titleSession_preferenceId_usesShikimoriWhenAvailable() {
        val source = CatalogPlaybackSource.AniLiberty(
            AniLibertyRelease(
                id = 1, shikimori = AniLibertyRelease.AniLibertyExternalId(id = 123),
                name = AniLibertyRelease.AniLibertyName("Test", null),
                year = 2022, poster = null, description = null, episodes = null, genres = null,
                type = null, alias = null, season = null
            )
        )
        val session = TitleSession(selected = source, synopsis = "Test")
        assertEquals("shiki:123", session.preferenceId)
    }

    @Test
    fun titleSession_preferenceId_fallsBackToStableKey() {
        val source = CatalogPlaybackSource.AniLiberty(
            AniLibertyRelease(
                id = 1, shikimori = null, name = AniLibertyRelease.AniLibertyName("Test", null),
                year = 2022, poster = null, description = null, episodes = null, genres = null,
                type = null, alias = null, season = null
            )
        )
        val session = TitleSession(selected = source, synopsis = "Test")
        assertEquals("AniLiberty:1", session.preferenceId)
    }

    @Test
    fun titleSession_card_usesLibertyPosterWhenAvailable() {
        val libertyRelease = AniLibertyRelease(
            id = 1, shikimori = null, name = AniLibertyRelease.AniLibertyName("Test", null),
            year = 2022, poster = AniLibertyRelease.AniLibertyPoster(src = "/poster.jpg"),
            description = null, episodes = null, genres = null, type = null,
            alias = null, season = null
        )
        val source = CatalogPlaybackSource.AniLiberty(libertyRelease)
        val session = TitleSession(selected = source, synopsis = "Test")

        assertEquals("https://api.anilibria.app/poster.jpg", session.card.posterUrl)
    }

    @Test
    fun titleSession_denial_detectsBlockedRelease() {
        val blockedRelease = AniLibertyRelease(
            id = 1, shikimori = null, name = AniLibertyRelease.AniLibertyName("Test", null),
            year = 2022, poster = null, description = null, episodes = null, genres = null,
            type = null, alias = null, season = null,
            isBlockedByCopyrights = true
        )
        val denial = blockedRelease.denial
        assertNotNull(denial)
        assertTrue(denial!!.contains("правообладателя"))

        val geoBlocked = AniLibertyRelease(
            id = 2, shikimori = null, name = AniLibertyRelease.AniLibertyName("Test", null),
            year = 2022, poster = null, description = null, episodes = null, genres = null,
            type = null, alias = null, season = null,
            isBlockedByGeo = true
        )
        val geoDenial = geoBlocked.denial
        assertNotNull(geoDenial)
        assertTrue(geoDenial!!.contains("регионе"))

        val available = AniLibertyRelease(
            id = 3, shikimori = null, name = AniLibertyRelease.AniLibertyName("Test", null),
            year = 2022, poster = null, description = null, episodes = null, genres = null,
            type = null, alias = null, season = null
        )
        assertNull(available.denial)
    }
}
