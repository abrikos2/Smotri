package com.smotri.tv

import android.util.Log
import androidx.room.Room
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import coil.imageLoader
import coil.request.CachePolicy
import coil.request.ImageRequest
import coil.request.SuccessResult
import com.smotri.tv.db.*
import com.smotri.tv.model.*
import com.smotri.tv.network.CatalogRepository
import com.smotri.tv.playback.UnifiedCatalog
import com.smotri.tv.playback.suggestion
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.coroutines.withContext
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.CancellationException
import okhttp3.OkHttpClient
import okhttp3.Request
import java.util.concurrent.TimeUnit
import org.junit.Assert.*
import org.junit.Assume.assumeTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class CatalogDeviceTest {
    private val context get() = InstrumentationRegistry.getInstrumentation().targetContext

    @Test fun libraryVisibilityAndBookmarksArePerTitle() = runBlocking {
        val db = Room.inMemoryDatabaseBuilder(context, LibraryDatabase::class.java).build()
        try {
            val library = db.library()
            val first = WatchProgress(1, "Тест один", null, "1:1", 1.0, 30.0, 100.0, "AniDUB",
                source = "AnimeGo", sourceId = "/anime/one-1", titleYear = 2021, shikimoriId = 1001)
            val another = first.copy(releaseId = 2, sourceId = "/anime/two-2", title = "Тест два", shikimoriId = 1002)
            library.saveAndShow(first)
            library.saveAndShow(first.copy(episodeId = "1:2", episodeNumber = 2.0))
            library.saveAndShow(another)
            library.updateHistory(listOf(first), hidden = true)
            assertEquals(2, library.history().first().count { it.hidden })
            assertEquals(another.card(), library.history().first().historyCards().single())
            library.saveAndShow(first.copy(position = 90.0))
            assertTrue(library.history().first().none { it.hidden })
            assertEquals(2, library.history().first().historyCards().size)
            val saved = Favorite(first.card(), category = BookmarkCategory.PLANNED)
            library.add(saved)
            assertEquals(saved, library.favorites().first().single())
            library.updateBookmark(listOf(first.card()), saved.copy(category = BookmarkCategory.WATCHING))
            assertEquals(BookmarkCategory.WATCHING, library.favorites().first().single().category)
            library.updateHistory(listOf(first), hidden = null)
            assertEquals(another, library.history().first().single())
            assertEquals(1, library.favorites().first().size)
        } finally { db.close() }
    }

    /** Explicitly opt in via am instrument -e live true. Reads metadata only. */
    @Test fun connectedAccountsReturnTheirOwnLibraryWithoutAnyWrites() {
        assumeTrue(InstrumentationRegistry.getArguments().getString("readLibrary") == "true")
        AppDataStore.initDataStore(context)
        runBlocking {
            val liberty = requireNotNull(AppDataStore.anilibriaToken.first())
            val key = requireNotNull(AppDataStore.yummyAppKey.first())
            val yummy = requireNotNull(AppDataStore.yummyToken.first())
            val releases = RemoteBookmarks(PlaybackProviderID.ANILIBERTY, liberty, null).fetch()
            val lists = RemoteBookmarks(PlaybackProviderID.YUMMY, yummy, key).fetch()
            assertTrue(releases.all { it.card.source == PlaybackProviderID.ANILIBERTY })
            assertTrue(lists.all { it.card.source == PlaybackProviderID.YUMMY })
            Log.i("SmotriDeviceTest", "Remote library Liberty=${releases.size}, stars=${releases.count { it.category == BookmarkCategory.FAVORITES }}, " +
                "Yummy=${lists.count { it.category == BookmarkCategory.FAVORITES }}, lists=${lists.size}")
        }
    }

    @Test fun threeServicesContributeToTheSameTitle() {
        assumeTrue(InstrumentationRegistry.getArguments().getString("live") == "true")
        AppDataStore.initDataStore(context)
        runBlocking {
            withTimeout(85_000) {
                val catalog = CatalogRepository()
                catalog.yummy.updateAppKey(AppDataStore.yummyAppKey.first())
                catalog.go.session = AppDataStore.animeGoSession.first()
                assertNotNull("Configure YummyAnime in TV settings first", catalog.yummy.appKey.value)
                val expected = setOf("AniLiberty", "AnimeGo", "YummyAnime")
                val results = catalog.search("Aoashi")
                assertTrue("Unavailable catalogs ${results.failedProviders}", results.failedProviders.isEmpty())
                val first = results.cards.single { it.year == 2022 && it.subtitle.contains("AOASHI", ignoreCase = true) }
                assertTrue(expected.all { it in first.subtitle })
                val unified = UnifiedCatalog(catalog)
                val session = unified.open(first.source, first.id)
                val providers = session.sources.map { it.source.suggestion.metadata.provider }.toSet()
                Log.i("SmotriDeviceTest", "Search ${results.cards.size}, sources $providers, episodes ${session.available.size}")
                assertEquals(expected, providers)
                assertEquals((1..24).map(Int::toDouble), session.available.map { it.number })
                val covers = session.sources.associate { it.source.suggestion.metadata.let { meta -> meta.provider to meta.posterUrl } }
                assertEquals(covers["AniLiberty"], session.card.posterUrl)
                val decoded = covers.mapValues { (_, poster) ->
                    val request = ImageRequest.Builder(context).data(poster).size(240, 340)
                        .allowHardware(false).memoryCachePolicy(CachePolicy.DISABLED)
                        .diskCachePolicy(CachePolicy.DISABLED).build()
                    val result = context.imageLoader.execute(request)
                    result is SuccessResult && result.drawable.intrinsicHeight > 0
                }
                Log.i("SmotriDeviceTest", "Posters $decoded")
                assertTrue("Poster decoding $decoded", decoded.values.all { it })
                for (number in listOf(1.0, 2.0)) {
                    val basic = unified.options(session, number)
                    val extra = unified.additionalOptions(session, number)
                    val options = orderedPlaybackOptions(basic + extra)
                    val bySource = options.groupingBy { it.providerId }.eachCount()
                    val groups = playbackVoiceGroups(options)
                    Log.i("SmotriDeviceTest", "Episode $number $bySource, groups ${groups.size}, extra ${extra.size}")
                    assertEquals(basic.size + extra.size, options.size)
                    assertEquals(expected, bySource.keys)
                    assertEquals(options.size, options.distinctBy { it.id }.size)
                    assertEquals(groups.size, groups.distinctBy { it.id }.size)
                    assertTrue(options.isNotEmpty())
                    assertTrue(options.all { it.yummyEpisode == null || it.yummyEpisode == number.toInt() })
                    if (number == 1.0 && InstrumentationRegistry.getArguments().getString("sourceHeaders") == "true") {
                        assertEquals("Native streams responding to HEAD", expected, inspectHeaders(unified, options))
                    }
                }
                val recommendations = catalog.recommendations.load(session.genres, session.identities)
                val suggestions = recommendations.cards.groupingBy { it.source }.eachCount()
                Log.i("SmotriDeviceTest", "Recommendations $suggestions, failures ${recommendations.failedProviders}")
                assertTrue("Recommendation failures ${recommendations.failedProviders}", recommendations.failedProviders.isEmpty())
                assertEquals(expected, suggestions.keys)
                assertTrue(recommendations.cards.none { session.matches(it) })
            }
        }
    }

    // Explicit smoke check. No playlists, segments, embeds or credentials are written to the report.
    private suspend fun inspectHeaders(unified: UnifiedCatalog, options: List<PlaybackOption>) =
        withContext(Dispatchers.IO) {
            val client = OkHttpClient.Builder().callTimeout(8, TimeUnit.SECONDS).followRedirects(false).build()
            val available = mutableSetOf<String>()
            for (choice in options.distinctBy { Triple(it.providerId, it.engine, it.voiceKey) }) {
                var phase = "metadata"
                val info = try {
                    val resolved = unified.resolve(choice)
                    phase = "HEAD"
                    val request = Request.Builder().url(resolved.url).head().build()
                    assertTrue(request.url.isHttps)
                    client.newCall(request).execute().use { result ->
                        val type = result.header("Content-Type").orEmpty().substringBefore(';').take(50)
                        val mediaType = type.lowercase()
                        val playlist = resolved.isHls && ("mpegurl" in mediaType ||
                            request.url.encodedPath.endsWith(".m3u8", ignoreCase = true) && "html" !in mediaType)
                        if (result.isSuccessful && (playlist || mediaType.startsWith("video/"))) {
                            available += choice.providerId
                        }
                        "HTTP ${result.code}, $type, hlsExtension=${request.url.encodedPath.endsWith(".m3u8")}"
                    }
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    e.javaClass.simpleName + if (e is com.smotri.tv.network.ApiException) " ${e.code}" else ""
                }
                Log.i("SmotriDeviceTest", "$phase ${choice.providerId} ${choice.engine} ${choice.studio} — $info")
            }
            available.toSet()
        }
}
