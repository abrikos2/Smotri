package com.smotri.tv.network

import com.smotri.tv.model.*
import com.smotri.tv.playback.denial
import com.smotri.tv.playback.streams
import kotlinx.coroutines.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.time.Year
import kotlin.time.TimeSource

private val genreSlugs = mapOf(
    "Комедия" to "comedy", "Фэнтези" to "fantasy", "Экшен" to "action", "Приключения" to "adventure",
    "Романтика" to "romance", "Драма" to "drama", "Спорт" to "sports", "Фантастика" to "sci-fi",
    "Повседневность" to "slice-of-life", "Сверхъестественное" to "supernatural", "Тайна" to "mystery",
    "Ужасы" to "horror", "Триллер" to "suspense"
)

internal val AniLibertyRelease.announced: Boolean get() {
    val first = episodes?.singleOrNull()
    if (first?.ordinal == 1.0) return first.streams.isEmpty() && denial == null && freshAt == null
    if ((latestEpisodeNumber ?: 0.0) > 0 || freshAt != null) return false
    return (year != null && year > Year.now().value) ||
        (createdAt != null && isOngoing == false && (episodesTotal ?: 0) == 0)
}

/** The home shelf and title pages share catalog pages, not individual viewing histories. */
class RecommendationCatalog internal constructor(private val catalog: CatalogRepository) {
    private data class Key(val revision: Int, val source: String, val names: List<String>, val page: Int)
    private data class Page(val items: List<Suggestion>, val fetched: TimeSource.Monotonic.ValueTimeMark = TimeSource.Monotonic.markNow())
    private val cache = linkedMapOf<Key, Page>()
    private val locks = Array(16) { Mutex() }
    private val known = linkedMapOf<String, List<String>>()
    private val genres = mutableMapOf<String, Map<String, Int>>()

    @Synchronized internal fun clear() {
        cache.clear()
        known.clear()
        genres.clear()
    }

    @Synchronized internal fun remember(item: Suggestion) {
        if (item.genres.isNotEmpty()) known[item.metadata.stableKey] = item.genres
        if (known.size > 2048) known.remove(known.keys.first())
    }

    internal suspend fun preferences(history: List<ViewedTitle>): List<String> = withContext(Dispatchers.IO) {
        fun lookup(item: ViewedTitle): List<String> = item.genres.ifEmpty {
            synchronized(this@RecommendationCatalog) { known[libraryKey(item.source, item.id)] }.orEmpty()
        }
        val missing = history.filter { it.source == PlaybackProviderID.ANILIBERTY && lookup(it).isEmpty() }
            .mapNotNull { it.id.toIntOrNull()?.takeIf { id -> id > 0 } }
        for (ids in missing.chunked(20)) {
            attempt { catalog.liberty.releasesByIds(ids) }?.forEach { remember(it.suggestion()) }
        }
        mostFrequentGenres(history.map(::lookup))
    }

    private suspend fun ids(source: String, names: List<String>): List<Int> {
        if (names.isEmpty()) return emptyList()
        val index = synchronized(this) { genres[source] } ?: when (source) {
            PlaybackProviderID.YUMMY -> catalog.yummy.genreIds()
            else -> catalog.liberty.genres().mapNotNull { genre -> genre.id?.let { matchKey(genre.name) to it } }.toMap()
        }.also { synchronized(this) { genres[source] = it } }
        return names.mapNotNull { index[matchKey(it)] }.distinct()
    }

    private suspend fun fetch(key: Key): List<Suggestion> = when (key.source) {
        PlaybackProviderID.ANILIBERTY -> {
            val genres = ids(key.source, key.names)
            suspend fun load(selected: List<Int>) = catalog.liberty.popular(selected, key.page)
                .filter { it.denial == null && !it.announced }.map { it.suggestion() }
            val all = load(genres)
            if (all.isEmpty() && genres.size == 3 && key.page == 1) load(genres.take(2)) else all
        }
        PlaybackProviderID.ANIMEGO -> catalog.go.popular(key.names.firstNotNullOfOrNull { genreSlugs[it] }, key.page)
            .filterNot { it.announced }.map { it.suggestion() }
        else -> catalog.yummy.popular(ids(key.source, key.names), key.page)
            .filterNot { it.animeStatus?.alias == "announcement" }.map { it.suggestion() }
    }

    private suspend fun page(key: Key): List<Suggestion> = locks[key.hashCode() and 15].withLock {
        val existing = synchronized(this) { cache[key] }
        if (existing != null && existing.fetched.elapsedNow().inWholeSeconds < 600) return@withLock existing.items
        val rows = fetch(key)
        currentCoroutineContext().ensureActive()
        check(catalog.revision.value == key.revision)
        rows.forEach { remember(it); catalog.remember(it.metadata) }
        synchronized(this) {
            cache[key] = Page(rows)
            if (cache.size > 96) cache.remove(cache.keys.first())
        }
        rows
    }

    suspend fun load(
        names: List<String>, excluding: List<CatalogTitleMetadata> = emptyList(), page: Int = 1
    ): CatalogResults = withContext(Dispatchers.IO) {
        val providers = catalog.availableProviders
        val revision = catalog.revision.value
        val byProvider = providers.map { source ->
            async {
                withTimeoutOrNull(12_000) {
                    attempt { page(Key(revision, source, names.distinct().take(3), page)) }
                }
            }
        }.awaitAll()
        ensureActive()
        val combined = interleavedFeed(byProvider.filterNotNull())
        val filtered = distinctRecommendations(combined, excluding)
        CatalogResults(filtered.map { it.card }, providers.filterIndexed { i, _ -> byProvider[i] == null },
            byProvider.all { it == null })
    }
}
