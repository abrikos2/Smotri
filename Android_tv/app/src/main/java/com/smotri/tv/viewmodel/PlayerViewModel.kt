package com.smotri.tv.viewmodel

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.smotri.tv.db.AppDataStore
import com.smotri.tv.db.PlaybackStore
import com.smotri.tv.model.*
import com.smotri.tv.network.ApiException
import com.smotri.tv.playback.*
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.sync.Semaphore
import kotlinx.coroutines.sync.withPermit
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

// A CVH restriction belongs to the playlist, not to an individual studio.
private fun PlaybackOption.cvhPlaylist(): Pair<String, Int>? {
    val url = (location as? PlaybackLocation.Cvh)?.url?.toHttpUrlOrNull() ?: return null
    val anime = url.queryParameter("anime_id") ?: return null
    val number = url.queryParameter("episode")?.toIntOrNull() ?: return null
    return anime to number
}

data class PlayerState(
    val episodeNumber: Double,
    val card: TitleCardItem? = null,
    val episodeNumbers: List<Double> = emptyList(),
    val episodeProgress: Map<Double, WatchProgress> = emptyMap(),
    val options: List<PlaybackOption> = emptyList(),
    val option: PlaybackOption? = null,
    val mediaUrl: String? = null,
    val isHls: Boolean = false,
    val audioLabel: String? = null,
    val startMs: Long = 0,
    val markers: PlaybackSkipMarkers? = null,
    val error: String? = null,
    val notice: String? = null,
    val autoplay: Boolean = true,
    val finishedBefore: Boolean = false,
    val preferenceId: String = "",
    val qualityHeight: Int? = null,
    val failed: Set<String> = emptySet(),
    val genres: List<String> = emptyList(),
    val fallbackUrls: List<String> = emptyList(),
    val streamsByQuality: Map<Int, String> = emptyMap(),
    val voiceTestResults: Map<String, Boolean> = emptyMap(),
    val voiceTesting: Boolean = false
)

internal fun preferredPlayback(
    options: List<PlaybackOption>, provider: String, priorities: PlaybackPriorities,
    manual: VoicePreference?, saved: VoicePreference?, previous: VoicePreference?, last: WatchProgress?
): PlaybackOption? {
    val native = options
    return manual?.match(native)
        ?: priorities.takeIf { it.enabled }?.ordered(native)?.firstOrNull()
        ?: saved?.match(native)
        ?: previous?.match(native)
        ?: last?.voice?.let { voice -> native.firstOrNull { it.historyVoice == voice || it.studio == voice } }
        ?: native.firstOrNull { it.providerId == provider }
        ?: native.firstOrNull()
}

class PlayerViewModel(
    private val source: String,
    private val titleId: String,
    episodeNumber: Double,
    playbackOptionId: String?,
    private val unifiedCatalog: PlayerCatalog,
    private val store: PlaybackStore = AppDataStore
) : ViewModel() {
    private val _state = MutableStateFlow(PlayerState(episodeNumber))
    val state = _state.asStateFlow()
    private var job: Job? = null
    private var testVoiceJob: Job? = null
    private var manual: VoicePreference? = null
    private var lastChoice: VoicePreference? = null
    private var requestedId: String? = null
    private var session: TitleSession? = null
    private var rememberSelection = false
    private var recoveryCount = 0
    private var ready = false
    private var restoreOnFailure: PlayerState? = null

    init { load(episodeNumber, playbackOptionId) }

    fun retry() {
        val current = state.value
        load(current.episodeNumber, requestedId, current.startMs, current.autoplay, refresh = true)
    }

    fun select(option: PlaybackOption, positionMs: Long, autoplay: Boolean) {
        val current = state.value
        if (option.id == current.option?.id && current.error == null) return
        if (current.options.none { it.id == option.id }) return
        load(current.episodeNumber, option.id, positionMs, autoplay, manualChoice = true)
    }

    fun load(
        number: Double, id: String? = null, positionMs: Long? = null, autoplay: Boolean = true,
        refresh: Boolean = false, manualChoice: Boolean = false
    ) {
        job?.cancel()
        testVoiceJob?.cancel()
        restoreOnFailure = state.value.takeIf { manualChoice && ready && it.mediaUrl != null && it.episodeNumber == number }
            ?.copy(startMs = positionMs?.coerceAtLeast(0) ?: 0L, autoplay = autoplay, voiceTesting = false)
        ready = false
        recoveryCount = 0
        requestedId = id
        rememberSelection = manualChoice
        val old = state.value
        val sameEpisode = old.episodeNumber == number && !refresh
        val base = PlayerState(number, card = old.card, episodeNumbers = old.episodeNumbers,
            startMs = positionMs?.coerceAtLeast(0) ?: 0L, autoplay = autoplay)
        _state.value = base
        job = viewModelScope.launch {
            try {
                val title = if (!refresh && session != null) requireNotNull(session)
                    else unifiedCatalog.open(source, titleId, refresh)
                ensureActive()
                session = title
                val episode = title.available.firstOrNull { it.number == number }
                val progress = title.records(store.watchHistory.first())
                    .distinctBy { it.episodeNumber }.associateBy { it.episodeNumber }
                val record = progress[number]
                val start = base.copy(card = title.card, episodeNumbers = title.available.map { it.number },
                    episodeProgress = progress,
                    finishedBefore = positionMs == null && record != null &&
                        record.duration > 0 && record.position >= record.duration,
                    startMs = positionMs?.coerceAtLeast(0) ?: record?.resumeMs ?: 0L,
                    preferenceId = title.preferenceId, genres = title.genres)
                _state.value = start
                if (episode == null) {
                    _state.value = start.copy(error = title.liberty?.denial ?: "Серия пока недоступна")
                    return@launch
                }

                val extra = async { optional { unifiedCatalog.additionalOptions(title, number, refresh) }.orEmpty() }
                val initial = if (sameEpisode && old.options.isNotEmpty()) old.options
                    else unifiedCatalog.options(title, number, refresh)
                ensureActive()
                val pref = store.loadVoice(title.preferenceId, "$source:$titleId")
                val priorities = store.priorities.first()
                // Discovery runs alongside the primary sources. Only wait if it might be necessary
                // to play this episode or to honor a preset that is missing from those sources.
                val wanted = manual ?: pref
                val needVoice = wanted != null && wanted.match(initial) == null
                val firstPriority = priorities.voices.firstOrNull()?.let(::dubbingIdentity)
                val wait = extra.isCompleted || initial.isEmpty() ||
                    (id == null && (needVoice || firstPriority != null && initial.none { it.voiceKey == firstPriority }))
                val options = if (wait) orderedPlaybackOptions(initial + extra.await()) else initial
                store.rememberStudios(options)
                val choice = options.firstOrNull { it.id == id } ?: preferredPlayback(
                    options, source, priorities, manual, pref, lastChoice, record
                )
                val preferred = manual ?: pref
                val height = preferred?.takeIf { choice != null && it.studio == choice.voiceKey &&
                    it.provider == choice.providerId && it.player == choice.playerName }?.quality
                val readyState = start.copy(options = options, qualityHeight = choice?.quality ?: height,
                    failed = if (sameEpisode) old.failed.filterNot { it == id }.toSet() else emptySet(),
                    voiceTestResults = if (sameEpisode) old.voiceTestResults else emptyMap())
                if (choice == null) {
                    _state.value = readyState.copy(error = "Для этой серии нет доступного видео. Попробуйте другую серию")
                    return@launch
                }
                prepare(readyState, episode, choice)
                if (!wait) {
                    val more = extra.await()
                    if (more.isNotEmpty()) {
                        store.rememberStudios(more)
                        _state.update { it.copy(options = orderedPlaybackOptions(it.options + more)) }
                        val current = state.value
                        if (current.error != null && requestedId == null && manual == null) {
                            val added = more.firstOrNull { it.id !in current.failed }
                            if (added != null) prepare(current.copy(error = null), episode, added)
                        }
                    }
                }
                ensureActive()
                startVoiceTest(refresh = false)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                ensureActive()
                val message = when {
                    e is ApiException && e.code == 404 -> "Серия не найдена"
                    e is ApiException && e.code in listOf(401, 403, 451) -> "Сервис ограничил доступ к серии"
                    else -> "Не удалось открыть серию. Проверьте подключение"
                }
                if (!restorePrevious(id)) _state.update { it.copy(error = message) }
            }
        }
    }

    private suspend fun prepare(base: PlayerState, episode: CatalogEpisode, choice: PlaybackOption) {
        val failed = base.failed.toMutableSet()
        val candidates = playbackCandidates(choice, base.options, failed,
            allowOtherVoices = requestedId == null && manual == null)
        var regionDenied = false
        var attempts = 0
        for (option in candidates) {
            if (option.id in failed) continue
            if (restoreOnFailure != null && !regionDenied && option.id != choice.id) break
            if (++attempts > 6) break
            currentCoroutineContext().ensureActive()
            _state.value = base.copy(option = option, failed = failed.toSet())
            val media = try { resolve(option) } catch (_: CvhRegionUnavailable) {
                regionDenied = true
                val key = option.cvhPlaylist()
                failed += option.id
                if (key != null) base.options.filter { it.cvhPlaylist() == key }.forEach { failed += it.id }
                continue
            }
            currentCoroutineContext().ensureActive()
            if (media == null || media.url.isBlank()) {
                failed += option.id
                continue
            }
            val markers = media.markers?.takeIf { it.hasMarkers }
                ?: option.skipMarkers?.takeIf { it.hasMarkers }
                ?: if (option.providerId == PlaybackProviderID.ANILIBERTY)
                    PlaybackSkipMarkers(episode.opening?.opening, episode.ending?.ending) else null
            val selectedHeight = option.quality ?: base.qualityHeight.takeIf { option.samePlayer(choice) }
            val streams = media.streamsByQuality
            val url = selectedHeight?.let { streams[it] } ?: media.url
            _state.value = base.copy(option = option, mediaUrl = url, isHls = media.isHls, audioLabel = media.audioLabel, markers = markers,
                streamsByQuality = streams,
                qualityHeight = selectedHeight?.takeIf { streams.isEmpty() || it in streams }, failed = failed.toSet(),
                notice = if (regionDenied) "CVH недоступен в регионе. Выбран ${option.playerName} · ${option.studio}" else base.notice,
                fallbackUrls = (if (streams.isEmpty()) media.alternateVideoUrls else
                    streams.filterKeys { it < (selectedHeight ?: Int.MAX_VALUE) }.toSortedMap(reverseOrder()).values
                ).distinct().filter { it != url })
            return
        }
        val restriction = if (regionDenied) "CVH недоступен в вашем регионе" else null
        if (restorePrevious(choice.id, restriction)) return
        _state.value = base.copy(option = null, mediaUrl = null, failed = failed,
            error = restriction ?: "Не удалось воспроизвести серию. Попробуйте другую озвучку")
    }

    private suspend fun resolve(option: PlaybackOption): ResolvedNativeMedia? = try {
        val budget = when (option.location) {
            is PlaybackLocation.Cvh, is PlaybackLocation.Kodik -> 24_000L
            else -> 12_000L
        }
        withTimeoutOrNull(budget) { unifiedCatalog.resolve(option) }
    } catch (e: CancellationException) {
        throw e
    } catch (e: CvhRegionUnavailable) {
        throw e
    } catch (_: Exception) {
        null
    }

    /** A manual change is committed only after the new stream has actually prepared. */
    private fun restorePrevious(failedId: String?, reason: String? = null): Boolean {
        val prior = restoreOnFailure ?: return false
        restoreOnFailure = null
        requestedId = prior.option?.id
        rememberSelection = false
        val failures = if (failedId == null) prior.failed else prior.failed + failedId
        _state.value = prior.copy(failed = failures, finishedBefore = false,
            notice = reason ?: "Видео недоступно. Восстановлен предыдущий вариант")
        return true
    }

    /** Keep position and pause state through bounded, untried native candidates. */
    fun recover(playing: PlayerState, positionMs: Long, autoplay: Boolean) {
        val current = state.value
        if (!current.sameStream(playing)) return
        val choice = current.option ?: return
        val episode = session?.available?.firstOrNull { it.number == current.episodeNumber } ?: return
        val resume = if (ready) positionMs.coerceAtLeast(0) else current.startMs
        ready = false
        val base = current.copy(startMs = resume, autoplay = autoplay, mediaUrl = null, notice = null, finishedBefore = false)
        if (++recoveryCount <= 5 && current.fallbackUrls.isNotEmpty()) {
            val url = current.fallbackUrls.first()
            _state.value = base.copy(mediaUrl = url, fallbackUrls = current.fallbackUrls.drop(1),
                isHls = choice.location is PlaybackLocation.AniBoom || url.substringBefore('?').endsWith(".m3u8", true),
                qualityHeight = current.streamsByQuality.entries.firstOrNull { it.value == url }?.key)
            return
        }
        job?.cancel()
        testVoiceJob?.cancel()
        if (restorePrevious(choice.id.takeUnless { restoreOnFailure?.option?.id == it })) {
            startVoiceTest(refresh = false)
            return
        }
        val retry = base.copy(failed = base.failed + choice.id, markers = null, voiceTesting = false,
            voiceTestResults = base.voiceTestResults + (choice.id to false), fallbackUrls = emptyList())
        if (recoveryCount > 5) {
            _state.value = retry.copy(error = "Плеер не смог открыть видео")
            return
        }
        _state.value = retry
        job = viewModelScope.launch {
            prepare(retry, episode, choice)
            startVoiceTest(refresh = false)
        }
    }

    fun onReady(media: PlayerState) {
        val current = state.value
        if (!current.sameStream(media)) return
        val option = current.option ?: return
        ready = true
        restoreOnFailure = null
        lastChoice = option.preference().copy(quality = current.qualityHeight)
        _state.update { it.copy(voiceTestResults = it.voiceTestResults + (option.id to true)) }
        if (rememberSelection && current.options.any { it.id == requestedId && it.voiceKey == option.voiceKey }) {
            rememberQuality(current, current.qualityHeight)
            rememberSelection = false
        }
    }

    fun switchStreamQuality(media: PlayerState, height: Int?, positionMs: Long, autoplay: Boolean) {
        val current = state.value
        if (!current.sameStream(media) || current.streamsByQuality.isEmpty()) return
        val streams = current.streamsByQuality.toSortedMap(reverseOrder())
        val target = height ?: streams.firstKey()
        val url = streams[target] ?: return
        if (url == current.mediaUrl) {
            rememberQuality(current, height)
            return
        }
        restoreOnFailure = current.copy(startMs = positionMs, autoplay = autoplay)
        recoveryCount = 0
        ready = false
        requestedId = current.option?.id
        rememberSelection = true
        _state.value = current.copy(mediaUrl = url, startMs = positionMs, autoplay = autoplay,
            qualityHeight = height, finishedBefore = false,
            fallbackUrls = streams.filterKeys { it < target }.values.distinct().filter { it != url })
    }

    fun rememberQuality(media: PlayerState, height: Int?) {
        val option = media.option ?: return
        if (!state.value.sameStream(media)) return
        val selected = option.preference().copy(quality = height)
        manual = selected
        _state.update { it.copy(qualityHeight = height) }
        store.rememberVoice(media.preferenceId, selected)
    }

    fun dismissNotice() {
        _state.update { it.copy(notice = null) }
    }

    /** Verify published playback metadata without fetching video or replacing the current stream. */
    fun startVoiceTest(refresh: Boolean = true) {
        testVoiceJob?.cancel()
        val snapshot = state.value
        val active = snapshot.option?.id?.takeIf { snapshot.mediaUrl != null }
        val known = if (refresh) emptyMap() else snapshot.voiceTestResults
        val pending = snapshot.options.filterNot {
            it.id == active || it.id in known || (!refresh &&
                (it.id in snapshot.failed || it.location is PlaybackLocation.Kodik))
        }.groupBy { it.location }.values
        val initial = if (active == null) known else known + (active to true)
        _state.update { it.copy(voiceTestResults = initial, voiceTesting = pending.isNotEmpty()) }
        if (pending.isEmpty()) return
        testVoiceJob = viewModelScope.launch {
            val permits = Semaphore(3)
            coroutineScope {
                pending.groupBy { it.first().cvhPlaylist() ?: it.first().location }.values.forEach { playlist ->
                    launch {
                        var denied = false
                        for (options in playlist) {
                            val ok = !denied && permits.withPermit {
                                try { !resolve(options.first())?.url.isNullOrBlank() }
                                catch (_: CvhRegionUnavailable) { denied = true; false }
                            }
                            ensureActive()
                            val checked = options.associate { it.id to ok }
                            _state.update { current ->
                                val failures = if (refresh && ok) current.failed - checked.keys else current.failed
                                current.copy(voiceTestResults = current.voiceTestResults + checked, failed = failures)
                            }
                        }
                    }
                }
            }
            ensureActive()
            _state.update { it.copy(voiceTesting = false) }
        }
    }

    fun saveProgress(media: PlayerState, positionMs: Long, durationMs: Long) {
        val card = media.card ?: return
        if (durationMs <= 0 || positionMs <= 0) return
        val releaseId = titleNumber(source, titleId)
        val epId = "$titleId:${media.episodeNumber.episodeLabel()}"
        val end = positionMs.coerceAtMost(durationMs)
        val progress = WatchProgress(
            releaseId = releaseId, title = card.title, poster = card.posterUrl,
            episodeId = epId, episodeNumber = media.episodeNumber,
            position = end / 1000.0, duration = durationMs / 1000.0,
            completedEpisodeIds = if (end >= durationMs * COMPLETION_THRESHOLD)
                Json.encodeToString(listOf(epId)) else "[]",
            voice = media.option?.historyVoice, source = source, sourceId = titleId,
            titleYear = card.year, shikimoriId = card.shikimoriId, genreNames = media.genres.joinToString("\n")
        )
        store.saveWatchProgress(progress)
        if (store === AppDataStore) media.option?.let { option ->
            AppDataStore.uploadProgress(option, media.options, progress)
        }
        // The episode menu can open before Room delivers its asynchronous write.
        _state.update { current ->
            if (!current.sameStream(media)) current
            else current.copy(episodeProgress = current.episodeProgress + (media.episodeNumber to progress))
        }
    }
}

internal fun PlayerState.sameStream(other: PlayerState): Boolean = mediaUrl != null &&
    mediaUrl == other.mediaUrl && episodeNumber == other.episodeNumber && option?.id == other.option?.id
