package com.smotri.tv.network

import com.smotri.tv.model.*
import kotlinx.coroutines.flow.toList
import kotlinx.coroutines.runBlocking
import kotlinx.serialization.json.*
import org.junit.Assert.*
import org.junit.Test

class RemoteHistoryTest {
    @Test fun overlappingAndRepeatedPagesKeepEpisodes() = runBlocking {
        fun row(ep: Int) = apiJson.parseToJsonElement("""{"release_episode":{"ordinal":$ep,"duration":600,
            "release":{"id":12,"name":{"main":"Тестовый"},"poster":{"src":"/cover.png"}}},
            "updated_at":"2026-01-01T10:00:00.000Z","time":51}""")
        val offsets = mutableListOf<Int>()
        val rows = historyPages({ page, offset ->
            offsets.add(offset)
            JsonArray(if (page == 1) listOf(row(1), row(2)) else listOf(row(2), row(3))) to true
        }, ::libertyProgress).toList().flatten()
        assertEquals(listOf(0, 2, 4), offsets)
        assertEquals(listOf(1.0,2.0,3.0), rows.map { it.episodeNumber })
        assertEquals("https://api.anilibria.app/cover.png", rows.first().poster)
    }

    @Test fun preferredCoverPreservesPlaybackRoute() {
        val liberty = TitleCardItem("12", "Тестовый", 2024, "cover", "AniLiberty", shikimoriId = 42)
        val card = liberty.copy(id="99", source="YummyAnime", posterUrl="other")
        val covers = LibertyCovers(listOf(liberty))
        assertEquals(card.copy(posterUrl="cover"), covers.apply(card))
        assertEquals("other", covers.apply(card.copy(shikimoriId=43)).posterUrl)
    }
}
