package com.smotri.tv.model

import org.junit.Assert.*
import org.junit.Test

class LibraryTitlesTest {
    private val go = WatchProgress(301, "Аой Ашито", "go", "301:1", 1.0, 27.106, 65.0, "AniDUB",
        updatedAt = 50L, source = "AnimeGo", sourceId = "/anime/aoashi-301", titleYear = 2022, shikimoriId = 777)
    private val liberty = go.copy(source = "AniLiberty", releaseId = 10, sourceId = "10", poster = "lib",
        updatedAt = 30L, episodeNumber = 2.0, episodeId = "10:2")
    private val yummy = go.copy(source = "YummyAnime", releaseId = 8, sourceId = "8", updatedAt = 25L)
    private val later = go.copy(releaseId = 302, sourceId = "/anime/aoashi-2-302",
        titleYear = 2026, shikimoriId = 778, title = "Аой Ашито 2", updatedAt = 70L)

    @Test fun openingASeasonDoesNotCreatePlaybackOrChangeContinueOrder() {
        val records = listOf(go, liberty, yummy)
        val visits = listOf(TitleVisit(later.card(), openedAt = 99L))
        assertEquals(listOf(later.libraryKey, go.libraryKey), visits.recentCards(records).map { it.libraryKey })
        val card = records.continueWatchingCards().single()
        assertEquals("Вы остановились на 1 серии", card.subtitle)
        assertEquals("lib", card.posterUrl)
        assertEquals(go.libraryKey, card.libraryKey)
        assertEquals(27_106L, go.resumeMs)
        assertTrue(emptyList<WatchProgress>().continueWatchingCards().isEmpty())
    }

    @Test fun duplicateEpisodesDoNotReplaceTheLatestAndHiddenItemsStayOut() {
        val records = listOf(later.copy(hidden = true), go, go.copy(episodeNumber = 0.5), liberty, yummy)
        assertEquals(1, records.continueWatchingCards().size)
        assertEquals(1, emptyList<TitleVisit>().recentCards(records).size)
        val hidden = TitleVisit(go.card(), openedAt = 100L, hidden = true)
        assertTrue(listOf(hidden).recentCards(listOf(go)).isEmpty())
    }

    @Test fun completedEpisodesAreInHistoryAndStartFromZero() {
        val completed = go.copy(position = 58.5)
        assertTrue(completed.completed)
        assertEquals(0L, completed.resumeMs)
        assertTrue(listOf(completed, liberty).continueWatchingCards().isEmpty())
        assertEquals(1, emptyList<TitleVisit>().recentCards(listOf(completed, liberty)).size)
        assertFalse(go.copy(position = 58.49).completed)
        assertEquals(0L, go.copy(position = Double.NaN).resumeMs)
    }

    @Test fun fractionalEpisodeLabelsAndConflictingSeasonsStayDistinct() {
        val rows = listOf(later.copy(title = go.title, shikimoriId = null), go.copy(episodeNumber = 3.5))
        assertEquals(2, rows.continueWatchingCards().size)
        assertEquals("Вы остановились на 3.5 серии", rows.continueWatchingCards().last().subtitle)
        assertEquals("Серия 3.5", CatalogEpisode("extra", 3.5).displayTitle)
        assertEquals("Серия 3", CatalogEpisode("third", 3.0).displayTitle)
    }

    @Test fun ambiguousSourcesDoNotMergeDifferentTitles() {
        val ambiguous = yummy.copy(sourceId = "9", releaseId = 9)
        assertEquals(3, groupedLibrary(listOf(go, yummy, ambiguous).map { it.card() }).size)
    }
}
