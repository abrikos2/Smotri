package com.smotri.tv.viewmodel

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.smotri.tv.db.AppDataStore
import com.smotri.tv.db.CachedRow
import com.smotri.tv.model.*
import com.smotri.tv.network.*
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.serialization.encodeToString
import kotlinx.serialization.json.Json

data class CardList(
    val items: List<TitleCardItem> = emptyList(),
    val loading: Boolean = true,
    val failed: Boolean = false,
    val warning: String? = null
)

class MainViewModel(private val directory: CatalogRepository) : ViewModel() {
    internal suspend fun importLiberty(token: String) = optional {
        AniLibertyAccount.history(token).collect { AppDataStore.importHistory(it) }
    }

    internal suspend fun importYummy(key: String, token: String) = optional {
        YummyAccount.history(key, token).collect { AppDataStore.importHistory(it) }
    }

    internal suspend fun importGo(session: String) = optional {
        val rows = AnimeGoAccount.watchHistory(session)
        AppDataStore.importHistory(rows)
        val missing = AppDataStore.watchHistory.first().filter {
            it.source == PlaybackProviderID.ANIMEGO && (it.poster == null || it.poster.contains("/episode/"))
        }.distinctBy { it.libraryKey }
        for (row in missing) {
            val path = row.sourceId ?: continue
            val cover = optional { directory.go.detail(path).first.posterUrl } ?: continue
            AppDataStore.importHistory(listOf(row.copy(poster = cover)))
        }
    }

    private val api = directory.liberty
    private val _latest = MutableStateFlow(CardList())
    private val _today = MutableStateFlow(CardList())
    private val _recommended = MutableStateFlow(CardList())
    val latest = _latest.asStateFlow()
    val today = _today.asStateFlow()
    val recommended = _recommended.asStateFlow()
    private val _week = MutableStateFlow<Map<Int, List<TitleCardItem>>?>(null)
    val week = _week.asStateFlow()
    private val _genres = MutableStateFlow<List<AniLibertyRelease.AniLibertyGenre>>(emptyList())
    val genres = _genres.asStateFlow()
    private val _catalog = MutableStateFlow(CardList())
    val catalog = _catalog.asStateFlow()
    private val _filter = MutableStateFlow(CatalogFilter())
    val filter = _filter.asStateFlow()
    private val _search = MutableStateFlow(CardList())
    val search = _search.asStateFlow()
    private var completedQuery: String? = null
    private var catalogJob: Job? = null
    private var nextPage = 1
    private var more = true
    private var refreshJob: Job? = null
    private val recommendationRefresh = MutableStateFlow(0)

    init {
        viewModelScope.launch {
            directory.revision.collectLatest {
                completedQuery = null
                loadRow("latest", _latest) { feed() }.join()
            }
        }
        viewModelScope.launch {
            combine(
                AppDataStore.watchHistory.map { it.viewedTitles() }.distinctUntilChanged().flowOn(Dispatchers.Default),
                directory.revision, recommendationRefresh
            ) { titles, _, _ -> titles }.collectLatest { titles ->
                loadRow("recommended", _recommended) {
                    val names = directory.recommendations.preferences(titles)
                    val result = directory.recommendations.load(names)
                    check(!result.completeFailure)
                    result.cards
                }.join()
            }
        }
        refresh()
    }

    private suspend fun feed(): List<TitleCardItem> {
        val result = directory.releases()
        check(!result.completeFailure)
        return result.cards
    }

    fun refresh() {
        if (refreshJob?.isActive == true) return
        refreshJob = viewModelScope.launch {
            if (!_latest.value.loading) loadRow("latest", _latest) { feed() }
            loadRow("today", _today) { api.today().map { it.card() } }
            if (!_recommended.value.loading) recommendationRefresh.value++
        }
    }

    private fun CoroutineScope.loadRow(
        name: String, target: MutableStateFlow<CardList>, fetch: suspend () -> List<TitleCardItem>
    ) = launch(Dispatchers.IO) {
        val dao = AppDataStore.library
        target.update { it.copy(loading = true, failed = false) }
        if (target.value.items.isEmpty()) {
            val cached = optional { dao.cached(name)?.let { Json.decodeFromString<List<TitleCardItem>>(it.cards) } }
            if (!cached.isNullOrEmpty()) target.value = CardList(cached, loading = true)
        }
        val items = optional { fetch() }
        if (items == null) {
            target.update { it.copy(loading = false, failed = true) }
        } else {
            target.value = CardList(items, loading = false)
            optional { dao.cache(CachedRow(name, Json.encodeToString(items))) }
        }
    }

    fun loadWeek() {
        viewModelScope.launch {
            _week.value = null
            _week.value = optional {
                api.week().groupBy { it.publishDay?.value ?: 0 }
                    .filterKeys { it in 1..7 }.toSortedMap()
                    .mapValues { (_, releases) -> releases.map { it.card() } }
            }.orEmpty()
        }
    }

    fun openCatalog() {
        if (_genres.value.isEmpty()) viewModelScope.launch {
            _genres.value = optional { api.genres() }.orEmpty()
        }
        if (_catalog.value.items.isEmpty()) loadMore()
    }

    fun applyFilter(filter: CatalogFilter) {
        catalogJob?.cancel()
        _filter.value = filter
        _catalog.value = CardList()
        nextPage = 1
        more = true
        loadMore()
    }

    fun loadMore() {
        if (catalogJob?.isActive == true || !more) return
        catalogJob = viewModelScope.launch {
            _catalog.update { it.copy(loading = true, failed = false) }
            val page = optional { api.getCatalog(nextPage, 30, _filter.value) }
            if (page == null) {
                _catalog.update { it.copy(loading = false, failed = true) }
            } else {
                nextPage++
                more = page.size == 30
                _catalog.update { CardList((it.items + page.map { it.card() }).distinctBy { it.id }, false) }
            }
        }
    }

    // Called inside LaunchedEffect(query), so old searches cannot replace a newer result.
    suspend fun searchFor(query: String) {
        val text = query.trim()
        if (text == completedQuery && _search.value.items.isNotEmpty()) return
        completedQuery = null
        _search.value = CardList()
        if (text.length < 3) return
        delay(1000)
        val results = directory.search(text)
        currentCoroutineContext().ensureActive()
        val warning = results.failedProviders.takeIf { it.isNotEmpty() }?.let {
            "Не удалось выполнить поиск в " + it.joinToString()
        }
        _search.value = CardList(results.cards, false, results.completeFailure, warning)
        completedQuery = text
    }
}

internal suspend fun <T> optional(block: suspend () -> T): T? = try {
    block()
} catch (e: CancellationException) {
    throw e
} catch (e: Exception) {
    null
}
