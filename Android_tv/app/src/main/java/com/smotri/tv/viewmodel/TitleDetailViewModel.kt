package com.smotri.tv.viewmodel

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.smotri.tv.db.AppDataStore
import com.smotri.tv.model.*
import com.smotri.tv.network.ApiException
import com.smotri.tv.playback.*
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import java.text.NumberFormat

data class TitleDetailState(
    val card: TitleCardItem? = null,
    val original: String? = null,
    val extra: String = "",
    val announcement: String? = null,
    val favoriteCount: String? = null,
    val description: String? = null,
    val episodes: List<CatalogEpisode> = emptyList(),
    val loading: Boolean = true,
    val failures: List<String> = emptyList(),
    val related: List<TitleCardItem> = emptyList(),
    val recommendations: List<TitleCardItem> = emptyList(),
    val error: String? = null
)

class TitleDetailViewModel(
    private val titleId: String,
    private val source: String,
    private val unifiedCatalog: UnifiedCatalog
) : ViewModel() {
    private val _state = MutableStateFlow(TitleDetailState())
    val state = _state.asStateFlow()
    private val session = MutableStateFlow<TitleSession?>(null)
    private var request: Job? = null

    val history = combine(AppDataStore.watchHistory, session) { rows, title ->
        title?.records(rows).orEmpty()
    }.distinctUntilChanged().flowOn(Dispatchers.Default)

    val visit = combine(AppDataStore.visits, session) { visits, title ->
        visits.firstOrNull { title?.matches(it.card) == true }
    }.distinctUntilChanged()

    val bookmark = combine(AppDataStore.bookmarks, session) { bookmarks, title ->
        bookmarks.firstOrNull { title?.matches(it.card) == true }?.category
    }.distinctUntilChanged()

    init { request(false) }
    fun load() = request(true)

    private fun request(refresh: Boolean) {
        request?.cancel()
        _state.value = TitleDetailState()
        session.value = null
        request = viewModelScope.launch {
            try {
                val loaded = unifiedCatalog.open(source, titleId, refresh) { part ->
                    if (isActive) publish(part)
                }
                ensureActive()
                publish(loaded)
                AppDataStore.recordVisit(loaded)
                val api = unifiedCatalog.catalog.liberty
                val libertyId = loaded.liberty?.id
                val related = async { libertyId?.let { optional { api.related(it) } }.orEmpty() }
                val picks = optional { unifiedCatalog.catalog.recommendations.load(loaded.genres, loaded.identities) }
                    ?.cards.orEmpty()
                val series = related.await().map { it.card() }.filterNot(loaded::matches)
                _state.update { state -> state.copy(
                    related = series,
                    recommendations = picks.filterNot { card ->
                        loaded.matches(card) || series.any { it.libraryKey == card.libraryKey }
                    }
                ) }
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                val message = when {
                    source == PlaybackProviderID.YUMMY && unifiedCatalog.catalog.yummy.appKey.value == null ->
                        "Добавьте ключ YummyAnime в настройках"
                    e is ApiException && e.code == 404 -> "Релиз не найден"
                    e is ApiException && e.code in listOf(401, 403, 451) -> "Сервис ограничил доступ к релизу"
                    else -> "Не удалось загрузить релиз. Проверьте подключение"
                }
                _state.value = TitleDetailState(loading = false, error = message)
            }
        }
    }

    private fun publish(s: TitleSession) {
        val release = s.liberty
        val first = s.available.firstOrNull()?.number
        val last = s.available.lastOrNull()?.number
        val range = when {
            first == null || last == null -> release?.seriesLabel
            first == last -> first.episodeLabel()
            else -> "${first.episodeLabel()}-${last.episodeLabel()}"
        }
        val type = release?.let {
            val kind = when (it.type?.value?.lowercase()) {
                "tv" -> "ТВ"
                "movie" -> "Фильм"
                else -> it.type?.description ?: it.type?.value?.uppercase()
            }
            val count = it.episodesTotal?.takeIf { total -> total > 1 }?.let { total -> "($total эп.)" }
            val duration = it.duration?.takeIf { minutes -> minutes > 0 }?.let { minutes -> "$minutes мин." }
            val episodes = listOfNotNull(kind, count).joinToString(" ").ifBlank { null }
            listOfNotNull(episodes, duration).joinToString(", ").ifBlank { null }
        }
        val extra = listOfNotNull(
            release?.genreNames?.firstOrNull() ?: s.genres.firstOrNull(),
            release?.yearSeason?.takeIf(String::isNotBlank) ?: s.metadata.year,
            type, range?.let { "Серии: $it" }
        ).joinToString(" • ")
        val days = listOf("в понедельник", "во вторник", "в среду", "в четверг", "в пятницу", "в субботу", "в воскресенье")
        val day = release?.publishDay?.value?.let { days.getOrNull(it - 1) }
        val notice = when {
            release?.denial != null -> release.denial
            !s.complete && s.available.isEmpty() -> "Загружаем серии…"
            s.available.isEmpty() && s.failures.isNotEmpty() -> "Не удалось загрузить серии"
            s.available.isEmpty() -> "Нет доступных для просмотра серий"
            release?.isOngoing == false -> "Релиз завершен"
            day != null -> "Серии выходят $day"
            else -> null
        }
        session.value = s
        _state.value = TitleDetailState(
            card = s.card, original = s.metadata.originalTitle ?: release?.name?.english,
            extra = extra,
            announcement = notice, description = s.synopsis ?: release?.description,
            episodes = s.available, loading = !s.complete, failures = s.failures,
            favoriteCount = release?.favorites?.takeIf { it > 0 }?.let { NumberFormat.getIntegerInstance().format(it) }
        )
    }

    suspend fun prefetch(number: Double) {
        val current = session.value ?: return
        if (current.complete) coroutineScope {
            launch { optional { unifiedCatalog.additionalOptions(current, number) } }
            optional { unifiedCatalog.options(current, number) }
        }
    }

    fun setBookmark(category: BookmarkCategory?) {
        val current = session.value ?: return
        AppDataStore.editBookmark(current, category)
    }

    fun setHidden(value: Boolean) = changeHistory(value)
    fun forget() = changeHistory(null)
    private fun changeHistory(hidden: Boolean?) {
        val current = session.value ?: return
        AppDataStore.updateHistory(current, hidden)
    }
}
