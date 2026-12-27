package com.smotri.tv.db

import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.*
import com.smotri.tv.model.*
import com.smotri.tv.model.BookmarkCategory.*
import com.smotri.tv.network.*
import com.smotri.tv.playback.*
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.test.runTest
import okio.Buffer
import org.junit.Assert.*
import org.junit.Test
import java.io.IOException

class BookmarkSyncTest {
    @Test fun publicKeyIsTheDefaultAndCanBeOverridden() {
        assertEquals(AppDataStore.YUMMY_PUBLIC_KEY, AppDataStore.effectiveYummyKey(null))
        assertEquals(AppDataStore.YUMMY_PUBLIC_KEY, AppDataStore.effectiveYummyKey(" "))
        assertEquals("custom", AppDataStore.effectiveYummyKey("custom"))
    }

    @Test fun delayedStarReadbackNeverRepeatsTheWrite() = runTest {
        val store = Storage(preferencesOf(token to "session1"))
        var reads = 0
        val api = Service().apply {
            beforeRead = { if (++reads == 2) rows = listOf(CloudBookmark(title.card, FAVORITES)) }
        }
        val sync = BookmarkSync(store, accounts, { _, _ -> api }, this)
        sync.export("AniLiberty", listOf(Favorite(title.card)))
        assertEquals(2, reads)
        assertEquals(1, api.sent.size)
        assertEquals("11", sync.imported.first().single().card.id)
    }
    private val token = stringPreferencesKey("test")
    private val accounts = mapOf("AniLiberty" to token)
    private val source = CatalogPlaybackSource.AniLiberty(
        apiJson.decodeFromString<AniLibertyRelease>("""{"id":11,"name":{"main":"Тест"}}"""))
    private val title = TitleSession(source, null)

    private class Storage(initial: Preferences) : DataStore<Preferences> {
        override val data = MutableStateFlow(initial)
        override suspend fun updateData(transform: suspend (t: Preferences) -> Preferences): Preferences =
            transform(data.value).also { data.value = it }
    }

    private class Service : BookmarkService {
        val sent = mutableListOf<BookmarkChange>()
        var fail = false
        var rows = emptyList<CloudBookmark>()
        var beforeRead: suspend () -> Unit = {}
        override suspend fun fetch(): List<CloudBookmark> {
            beforeRead()
            return rows
        }
        override suspend fun send(change: BookmarkChange) {
            if (fail) throw IOException()
            sent.add(change)
        }
    }

    @Test fun allCollectionsAndYummyListsShareOneShelfWithStars() {
        val ids = collectionIds(apiJson.decodeFromString("""[[11,"PLANNED"],[12,"WATCHING"],[13,"WATCHED"],
            [14,"POSTPONED"],{"release_id":15,"type_of_collection":"ABANDONED"}]"""))
        assertEquals(listOf(PLANNED, WATCHING, WATCHED, PAUSED, DROPPED), ids.values.toList())
        val lists = listOf(1, 0, 2, 5, 3).mapIndexed { index, list ->
            apiJson.decodeFromString<YummyListItem>("""{"anime_id":${index+20},"title":"Тест $index",
                "remote_ids":{"shikimori_id":${index+100}},"user":{"list":{"is_fav":false,"list":{"id":$list}}}}""").bookmark()!!
        }
        assertEquals(ids.values.toList(), lists.map { it.category })
        val star = title.card.copy(shikimoriId = 100, title = "Тест 0")
        assertEquals(5, favoriteShelf(lists.map { it.card } + star + star).size)
    }

    @Test fun listAndStarAreIndependent() {
        assertEquals(listOf(BookmarkChange(5, true, FAVORITES)), bookmarkChanges("YummyAnime", 5, WATCHED, FAVORITES))
        assertEquals(listOf(BookmarkChange(5, true, null)), bookmarkChanges("YummyAnime", 5, FAVORITES, null))
        assertTrue(bookmarkChanges("YummyAnime", 5, WATCHING, null).isEmpty())
        assertTrue(bookmarkChanges("YummyAnime", 5, FAVORITES, PLANNED).isEmpty())
        assertTrue(bookmarkChanges("AnimeGo", 5, null, FAVORITES).isEmpty())
        assertTrue(bookmarkChanges("AniLiberty", 5, null, WATCHED).isEmpty())
    }

    @Test fun yummyIsFavWinsOverStatusAndUnknownRowsDoNotBecomeFavorites() {
        val input = """{"anime_id":14,"title":"Первый","poster":{"medium":"//example.org/p.jpg"},
            "remote_ids":{"shikimori_id":123},"user":{"list":{"is_fav":true,"list":{"id":2}}}}"""
        val item = apiJson.decodeFromString<YummyListItem>(input).bookmark()!!
        assertEquals(FAVORITES, item.category)
        assertEquals("https://example.org/p.jpg", item.card.posterUrl)
        assertEquals(123, item.card.shikimoriId)
        assertEquals(WATCHED, apiJson.decodeFromString<YummyListItem>(input.replace("true","false")).bookmark()?.category)
        assertNull(apiJson.decodeFromString<YummyListItem>("""{"anime_id":14,"title":"Другой"}""").bookmark())
    }

    @Test fun libertyMutationsUseArrayBodyAndAccountHeader() {
        for (add in listOf(true, false)) {
            val request = AniLibertyAccount.favoriteRequest("fixture", 7, add)
            assertEquals("Bearer fixture", request.header("Authorization"))
            assertEquals(if (add) "POST" else "DELETE", request.method)
            assertEquals("/api/v1/accounts/users/me/favorites", request.url.encodedPath)
            val buffer = Buffer()
            request.body!!.writeTo(buffer)
            assertEquals("""[{"release_id":7}]""", buffer.readUtf8())
        }
    }

    @Test fun failuresSurviveRelaunchAndNewerRemovalSupersedesAdd() = runTest {
        val store = Storage(preferencesOf(token to "session1"))
        val api = Service().apply { fail = true }
        val sync = BookmarkSync(store, accounts, { _, _ -> api }, this)
        sync.edit(title, null, FAVORITES)
        testScheduler.advanceUntilIdle()
        assertTrue(sync.status.value.getValue("AniLiberty").contains("Ошибка"))
        sync.edit(title, FAVORITES, null)
        testScheduler.advanceUntilIdle()
        api.fail = false
        val restored = BookmarkSync(store, accounts, { _, _ -> api }, this)
        restored.refresh("AniLiberty").join()
        restored.refresh("AniLiberty").join()
        assertEquals(listOf(BookmarkChange(11, true, null)), api.sent)
        assertTrue(restored.imported.first().isEmpty())
    }

    @Test fun lateReadsCannotRepopulateAnAccountAfterSwitch() = runTest {
        val store = Storage(preferencesOf(token to "session1"))
        val api = Service().apply {
            rows = listOf(CloudBookmark(title.card, FAVORITES))
            beforeRead = { store.edit { it[token] = "session2" } }
        }
        val sync = BookmarkSync(store, accounts, { _, _ -> api }, this)
        sync.refresh("AniLiberty").join()
        assertTrue(sync.imported.first().isEmpty())
        api.beforeRead = {}
        sync.refresh("AniLiberty").join()
        assertEquals("11", sync.imported.first().single().card.id)
        api.rows = emptyList()
        sync.refresh("AniLiberty").join()
        assertTrue(sync.imported.first().isEmpty())
    }

    @Test fun localTitlesFollowConfirmedRemovalsWithoutLosingUnsentOrOfflineStars() {
        val saved = Favorite(title.card, libertyId = 11)
        val remote = CloudBookmark(title.card, FAVORITES)
        val first = BookmarkSnapshot(provider = "AniLiberty")
        val seen = first.refreshed(listOf(remote))
        val deleted = seen.refreshed(emptyList())
        assertEquals(1, visibleBookmarks(listOf(saved), listOf(first)).size)
        assertTrue(visibleBookmarks(listOf(saved), listOf(deleted)).isEmpty())
        val offline = deleted.enqueue(listOf(BookmarkChange(11, true, FAVORITES)))
        assertEquals(1, visibleBookmarks(listOf(saved), listOf(offline)).size)
        assertEquals(1, visibleBookmarks(listOf(saved), emptyList()).size)
    }

    @Test fun explicitExportSkipsStatusesDuplicatesAndUnknownSources() = runTest {
        val store = Storage(preferencesOf(token to "session1"))
        val api = Service()
        val sync = BookmarkSync(store, accounts, { _, _ -> api }, this)
        val unknown = Favorite(title.card.copy(source = "AnimeGo", id = "/anime/one-4"))
        sync.export("AniLiberty", listOf(unknown, Favorite(title.card), Favorite(title.card),
            Favorite(title.card.copy(id = "20"), category = WATCHED)))
        assertEquals(listOf(BookmarkChange(11, true, FAVORITES)), api.sent)
    }

    @Test fun correctStreamIdentifiersAreSentInsteadOfLocalEpisodeKeys() {
        fun option(provider: String, id: String) = PlaybackOption(id, provider, "Test",
            PlaybackLocation.Direct("https://example.test"), provider, "Test", playerName = "Test")
        val uuid = java.util.UUID.randomUUID().toString()
        assertEquals(HistoryTarget.Liberty(uuid), option("AniLiberty", "aniliberty:123:$uuid:1080").historyTarget(emptyList()))
        assertNull(option("AniLiberty", "aniliberty:123:3:1080").historyTarget(emptyList()))
        assertEquals(HistoryTarget.Go(222), option("AnimeGo", "animego:222:episode:4:1").historyTarget(emptyList()))
        assertEquals(HistoryTarget.Yummy(125), option("YummyAnime", "yummy:125").historyTarget(emptyList()))
        assertNull(option("YummyAnime", "cvh:1:125").historyTarget(emptyList()))
    }
}
