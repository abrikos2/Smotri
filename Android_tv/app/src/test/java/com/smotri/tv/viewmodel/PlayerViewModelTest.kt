package com.smotri.tv.viewmodel

import com.smotri.tv.db.PlaybackStore
import com.smotri.tv.model.*
import com.smotri.tv.playback.*
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.test.*
import org.junit.After
import org.junit.Assert.*
import org.junit.Before
import org.junit.Test

@OptIn(ExperimentalCoroutinesApi::class)
class PlayerViewModelTest {
    private val dispatcher = StandardTestDispatcher()
    private val store = MemoryStore()
    private val catalog = Fixture()
    private val path = "/anime/fixture-501"

    @Before fun init() = Dispatchers.setMain(dispatcher)
    @After fun done() = Dispatchers.resetMain()

    private fun player() = PlayerViewModel("AnimeGo", path, 1.0, null, catalog, store)

    @Test fun failedManualResolutionReturnsPausedToLastReadyStream() = runTest {
        val vm = player()
        advanceUntilIdle()
        val original = vm.state.value
        vm.onReady(original)
        val choice = original.options.last()
        catalog.breakId = choice.id
        vm.select(choice, 17_302, false)
        advanceUntilIdle()
        val restored = vm.state.value
        assertTrue(restored.sameStream(original))
        assertEquals(17_302L, restored.startMs)
        assertFalse(restored.autoplay)
        assertNotNull(restored.notice)
        assertTrue(choice.id in restored.failed)
        assertNull(store.saved)
    }

    @Test fun failedPreparationDoesNotChangeTheSavedVoiceOrAcceptStaleCallbacks() = runTest {
        val vm = player()
        advanceUntilIdle()
        val first = vm.state.value
        vm.onReady(first)
        vm.select(first.options.last(), 14_500, true)
        advanceUntilIdle()
        val pending = vm.state.value
        assertNotEquals(first.mediaUrl, pending.mediaUrl)
        vm.onReady(first)
        vm.recover(pending, 0, true)
        advanceUntilIdle()
        assertTrue(vm.state.value.sameStream(first))
        assertEquals(14_500L, vm.state.value.startMs)
        vm.onReady(pending)
        vm.recover(pending, 300, true)
        advanceUntilIdle()
        assertNull(store.saved)
        assertTrue(vm.state.value.sameStream(first))
    }

    @Test fun newVoiceIsCommittedOnlyWhenReadyAndFollowsTheNextEpisode() = runTest {
        val vm = player()
        advanceUntilIdle()
        val original = vm.state.value
        vm.onReady(original)
        val choice = original.options.last()
        vm.select(choice, 12_345, false)
        advanceUntilIdle()
        assertNull(store.saved)
        assertFalse(vm.state.value.autoplay)
        vm.onReady(vm.state.value)
        assertEquals(choice.preference(), store.saved)
        vm.load(2.0)
        advanceUntilIdle()
        assertEquals(choice.voiceKey, vm.state.value.option?.voiceKey)
        assertEquals(0L, vm.state.value.startMs)
        assertEquals(2.0, vm.state.value.episodeNumber, 0.0)
    }

    @Test fun autoTestIncludesLateStudiosAndCancelsPriorEpisode() = runTest {
        catalog.extraDelay = 100
        catalog.slow = "1-alt"
        val vm = player()
        runCurrent()
        assertNotNull(vm.state.value.mediaUrl)
        advanceTimeBy(150)
        assertTrue(vm.state.value.voiceTesting)
        assertTrue(vm.state.value.options.any { it.id == "1-extra" })
        vm.load(2.0)
        advanceUntilIdle()
        val state = vm.state.value
        assertTrue(catalog.cancelled)
        assertFalse(state.voiceTesting)
        assertEquals(setOf("2-primary", "2-alt", "2-extra"), state.voiceTestResults.keys)
        assertTrue(state.voiceTestResults.values.all { it })
    }

    @Test fun progressIsVisibleToThePanelBeforeExitAndResumesFromRoomValues() = runTest {
        val vm = player()
        advanceUntilIdle()
        val current = vm.state.value
        vm.onReady(current)
        vm.saveProgress(current, 26_746, 65_000)
        assertEquals(26_746L, vm.state.value.episodeProgress[1.0]?.resumeMs)
        assertEquals("$path:1", store.watchHistory.value.single().episodeId)
        val recreated = player()
        advanceUntilIdle()
        assertEquals(26_746L, recreated.state.value.startMs)
        recreated.saveProgress(recreated.state.value, 63_000, 65_000)
        val again = player()
        advanceUntilIdle()
        assertEquals(0L, again.state.value.startMs)
        assertTrue(again.state.value.episodeProgress[1.0]?.completed == true)
    }

    @Test fun alternateUrlsAreUsedOnceBeforeChangingPlayers() = runTest {
        catalog.backup = true
        val vm = player()
        advanceUntilIdle()
        val one = vm.state.value
        vm.onReady(one)
        vm.recover(one, 11_411, false)
        assertEquals("https://example.org/backup.mp4", vm.state.value.mediaUrl)
        assertFalse(vm.state.value.isHls)
        assertFalse(vm.state.value.autoplay)
        assertTrue(vm.state.value.fallbackUrls.isEmpty())
        vm.recover(vm.state.value, 0, false)
        advanceUntilIdle()
        assertEquals("1-alt", vm.state.value.option?.id)
        assertEquals(11_411L, vm.state.value.startMs)
        assertFalse(vm.state.value.autoplay)
        assertTrue("1-primary" in vm.state.value.failed)
    }

    @Test fun afterARealSeekToZeroRecoveryDoesNotReuseTheOldPosition() = runTest {
        val vm = player()
        advanceUntilIdle()
        vm.saveProgress(vm.state.value, 32_000L, 65_000L)
        val recreated = player()
        advanceUntilIdle()
        val current = recreated.state.value
        assertEquals(32_000L, current.startMs)
        recreated.onReady(current)
        recreated.recover(current, 0, false)
        advanceUntilIdle()
        assertEquals(0L, recreated.state.value.startMs)
    }

    @Test fun unavailableMetadataIsNotRetestedUntilAnExplicitRefresh() = runTest {
        catalog.breakId = "1-primary"
        val vm = player()
        advanceUntilIdle()
        val current = vm.state.value
        assertEquals("1-alt", current.option?.id)
        assertEquals(1, catalog.requests.count { it == "1-primary" })
        assertTrue("1-primary" in current.failed)
        catalog.breakId = null
        vm.startVoiceTest()
        advanceUntilIdle()
        assertTrue(vm.state.value.failed.isEmpty())
        assertEquals(true, vm.state.value.voiceTestResults["1-primary"])
        assertEquals(2, catalog.requests.count { it == "1-primary" })
    }

    @Test fun regionDenialSwitchesToTheSameStudioAndRemembersWorkingPlayer() = runTest {
        catalog.withCvh = true
        val vm = player()
        advanceUntilIdle()
        vm.onReady(vm.state.value)
        val cvh = vm.state.value.options.single { it.playerName == "CVH" }
        vm.select(cvh, 175000L, false)
        advanceUntilIdle()
        val playing = vm.state.value
        assertEquals("1-alt", playing.option?.id)
        assertEquals(cvh.voiceKey, playing.option?.voiceKey)
        assertEquals(175000L, playing.startMs)
        assertFalse(playing.autoplay)
        assertTrue(cvh.id in playing.failed)
        assertNull(store.saved)
        vm.onReady(playing)
        assertEquals("AniBoom", store.saved?.player)
        val reopened = player()
        advanceUntilIdle()
        assertEquals("1-alt", reopened.state.value.option?.id)
    }

    @Test fun separateHlsQualitiesResumeAndRestoreWithoutMarkingTheStudioBroken() = runTest {
        catalog.multiQuality = true
        val vm = player()
        advanceUntilIdle()
        val high = vm.state.value
        assertNotNull(high.mediaUrl)
        vm.onReady(high)
        vm.switchStreamQuality(high, 480, 47000L, false)
        val low = vm.state.value
        assertEquals(47000L, low.startMs)
        assertFalse(low.autoplay)
        assertEquals("https://example.org/480.m3u8", low.mediaUrl)
        assertNull(store.saved)
        vm.recover(low, 0, false)
        assertTrue(vm.state.value.sameStream(high))
        assertTrue(vm.state.value.failed.isEmpty())
        vm.onReady(vm.state.value)
        vm.switchStreamQuality(vm.state.value, 480, 49000L, true)
        vm.onReady(vm.state.value)
        assertEquals(480, store.saved?.quality)
        val next = player()
        advanceUntilIdle()
        assertEquals(low.mediaUrl, next.state.value.mediaUrl)
    }

    private class MemoryStore : PlaybackStore {
        override val watchHistory = MutableStateFlow(emptyList<WatchProgress>())
        override val priorities = MutableStateFlow(PlaybackPriorities())
        var saved: VoicePreference? = null
        override suspend fun loadVoice(key: String, legacyKey: String) = saved
        override fun rememberStudios(options: List<PlaybackOption>) = Unit
        override fun rememberVoice(key: String, pref: VoicePreference) { saved = pref }
        override fun saveWatchProgress(progress: WatchProgress) {
            watchHistory.value = listOf(progress) + watchHistory.value.filterNot { it.episodeId == progress.episodeId }
        }
    }

    private inner class Fixture : PlayerCatalog {
        private fun variant(n: Int, name: String) = PlaybackOption(
            "$n-$name", "AnimeGo", name, PlaybackLocation.Direct("https://example.org/$n-$name.m3u8"),
            providerId = "AnimeGo", studio = if (name == "primary") "AniDUB" else "Studio $name",
            playerName = "AniBoom"
        )
        private val episodes = (1..2).map {
            CatalogEpisode(it.toString(), it.toDouble(), listOf(variant(it, "primary"), variant(it, "alt")))
        }
        var breakId: String? = null
        var slow: String? = null
        var multiQuality = false
        var withCvh = false
        var backup = false
        var cancelled = false
        var extraDelay = 0L
        val requests = mutableListOf<String>()
        override suspend fun open(provider: String, id: String, refresh: Boolean, publish: (TitleSession) -> Unit): TitleSession {
            val src = CatalogPlaybackSource.AnimeGo(AnimeGoTitle(id, "Тестовый тайтл", null, 2025, null))
            return TitleSession(src, null, listOf(SourceEpisodes(src, episodes)), true)
        }
        override suspend fun options(session: TitleSession, number: Double, refresh: Boolean) =
            episodes.single { it.number == number }.options.let { options ->
                if (!withCvh) options else options + options.last().copy(id = "cvh", playerName = "CVH",
                    providerId = "YummyAnime", location = PlaybackLocation.Cvh(
                        "https://ru.yummyani.me/iframeCVH.html?anime_id=54492&episode=1&dubbing_code=alt"))
            }
        override suspend fun additionalOptions(session: TitleSession, number: Double, refresh: Boolean): List<PlaybackOption> {
            if (extraDelay == 0L) return emptyList()
            delay(extraDelay)
            return listOf(variant(number.toInt(), "extra"))
        }
        override suspend fun resolve(option: PlaybackOption): ResolvedNativeMedia {
            requests.add(option.id)
            if (option.id == "cvh") throw CvhRegionUnavailable()
            if (option.id == breakId) error("Unavailable")
            if (option.id == slow) try { awaitCancellation() } finally { cancelled = true }
            val url = (option.location as PlaybackLocation.Direct).url
            if (multiQuality) return ResolvedNativeMedia(url, streamsByQuality =
                sortedMapOf(reverseOrder<Int>(), 720 to url, 480 to "https://example.org/480.m3u8"))
            val alternates = if (backup && option.id == "1-primary")
                listOf(url, "https://example.org/backup.mp4", "https://example.org/backup.mp4") else emptyList()
            return ResolvedNativeMedia(url, alternateVideoUrls = alternates)
        }
    }
}
