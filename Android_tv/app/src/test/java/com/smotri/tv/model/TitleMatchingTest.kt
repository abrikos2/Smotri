package com.smotri.tv.model

import com.smotri.tv.model.PlaybackProviderID
import org.junit.Test
import org.junit.Assert.*

class TitleMatchingTest {

    @Test
    fun confirmsIdentity_sameYearAndShikimoriId_returnsTrue() {
        val a = CatalogTitleMetadata(
            provider = PlaybackProviderID.ANILIBERTY, providerId = "1", title = "Test",
            year = 2022, shikimoriId = 123
        )
        val b = CatalogTitleMetadata(
            provider = PlaybackProviderID.YUMMY, providerId = "456", title = "Test",
            year = 2022, shikimoriId = 123
        )
        assertTrue(a.confirmsIdentity(b))
    }

    @Test
    fun confirmsIdentity_differentYear_returnsFalse() {
        val a = CatalogTitleMetadata(
            provider = PlaybackProviderID.ANILIBERTY, providerId = "1", title = "Test",
            year = 2022, shikimoriId = null
        )
        val b = CatalogTitleMetadata(
            provider = PlaybackProviderID.YUMMY, providerId = "456", title = "Test",
            year = 2023, shikimoriId = null
        )
        assertFalse(a.confirmsIdentity(b))
    }

    @Test
    fun confirmsIdentity_sameYearSharedName_returnsTrue() {
        val a = CatalogTitleMetadata(
            provider = PlaybackProviderID.ANILIBERTY, providerId = "1", title = "Aoashi",
            year = 2022, shikimoriId = null
        )
        val b = CatalogTitleMetadata(
            provider = PlaybackProviderID.YUMMY, providerId = "789", title = "Aoashi",
            year = 2022, shikimoriId = null
        )
        assertTrue(a.confirmsIdentity(b))
    }

    @Test
    fun confirmsIdentity_differentProvidersNoShikimoriNoYear_returnsFalse() {
        val a = CatalogTitleMetadata(
            provider = PlaybackProviderID.ANILIBERTY, providerId = "1", title = "Test",
            year = null, shikimoriId = null
        )
        val b = CatalogTitleMetadata(
            provider = PlaybackProviderID.YUMMY, providerId = "456", title = "Test",
            year = null, shikimoriId = null
        )
        assertFalse(a.confirmsIdentity(b))
    }

    @Test
    fun representsSameSearchTitle_differentYear_returnsFalse() {
        val a = CatalogTitleMetadata(
            provider = PlaybackProviderID.ANILIBERTY, providerId = "1", title = "Test",
            year = 2022, shikimoriId = null
        )
        val b = CatalogTitleMetadata(
            provider = PlaybackProviderID.YUMMY, providerId = "456", title = "Test",
            year = 2023, shikimoriId = null
        )
        assertFalse(a.representsSameSearchTitle(b))
    }

    @Test
    fun representsSameSearchTitle_shikimoriIdMatch_returnsTrue() {
        val a = CatalogTitleMetadata(
            provider = PlaybackProviderID.ANILIBERTY, providerId = "1", title = "Test",
            year = 2022, shikimoriId = 123
        )
        val b = CatalogTitleMetadata(
            provider = PlaybackProviderID.YUMMY, providerId = "456", title = "Other",
            year = 2023, shikimoriId = 123
        )
        assertTrue(a.representsSameSearchTitle(b))
    }

    @Test
    fun matchKey_normalizesCaseAndRemovesSymbols() {
        assertEquals("anilibria", matchKey("AniLibria!"))
        // Cyrillic letters are letter-or-digit, spaces removed
        assertEquals("аоиашито", matchKey("Аой Ашито"))
    }

    @Test
    fun catalogLookupNames_limitsToFour() {
        val names = listOf("One", "Two", "Three", "Four", "Five", "Six")
        val result = catalogLookupNames(names)
        assertTrue(result.size <= 4)
    }

    @Test
    fun titleSearchScore_exactMatch_returnsHighScore() {
        val score = titleSearchScore("Aoashi", listOf("Aoashi", "Аой Ашито"))
        assertTrue(score >= 10000)
    }

    @Test
    fun searchGroup_card_includesAllProviders() {
        val libertyMeta = CatalogTitleMetadata(
            provider = PlaybackProviderID.ANILIBERTY, providerId = "1", title = "Aoashi",
            year = 2022, shikimoriId = null
        )
        val yummyMeta = CatalogTitleMetadata(
            provider = PlaybackProviderID.YUMMY, providerId = "456", title = "Aoashi",
            year = 2022, shikimoriId = null
        )
        val libertyCard = TitleCardItem("1", "Aoashi", 2022, null, PlaybackProviderID.ANILIBERTY)
        val yummyCard = TitleCardItem("456", "Aoashi", 2022, null, PlaybackProviderID.YUMMY)
        val libertySuggestion = Suggestion(libertyMeta, libertyCard)
        val yummySuggestion = Suggestion(yummyMeta, yummyCard)

        val group = SearchGroup(libertySuggestion, listOf(yummySuggestion))
        val card = group.card()

        assertTrue(card.subtitle.contains("AniLiberty"))
        assertTrue(card.subtitle.contains("YummyAnime"))
    }
}
