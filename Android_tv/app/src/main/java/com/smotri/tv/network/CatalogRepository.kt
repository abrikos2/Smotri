package com.smotri.tv.network

import com.smotri.tv.model.*
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import java.util.LinkedHashMap

data class CatalogResults(val cards: List<TitleCardItem>, val failedProviders: List<String>, val completeFailure: Boolean)

internal suspend inline fun <T> attempt(block: () -> T): T? = try {
    block()
} catch (e: CancellationException) {
    throw e
} catch (_: Exception) {
    currentCoroutineContext().ensureActive()
    null
}

/** Source metadata is a hint, never a proof that two episode lists can be combined. */
class CatalogRepository(
    val liberty: AniLibertyClient = createAniLibertyClient(),
    val go: AnimeGoClient = createAnimeGoClient(),
    val yummy: YummyAnimeClient = createYummyClient(null)
) {
    private val _revision = MutableStateFlow(0)
    val revision = _revision.asStateFlow()
    val recommendations = RecommendationCatalog(this)
    private val hints = object : LinkedHashMap<String, CatalogTitleMetadata>(512, .75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, CatalogTitleMetadata>) = size > 600
    }
    @Volatile private var lastSearch: List<CatalogTitleMetadata> = emptyList()

    @Synchronized fun remember(metadata: CatalogTitleMetadata) {
        val old = hints[metadata.key]
        if (old?.year == null || metadata.year != null) hints[metadata.key] = metadata
    }

    @Synchronized fun hint(source: String, id: String) = hints["$source:$id"]

    fun matchingHint(provider: String, title: CatalogTitleMetadata) =
        lastSearch.singleOrNull { it.provider == provider && it.confirmsIdentity(title) }

    @Synchronized fun clear() {
        lastSearch = emptyList()
        hints.clear()
        recommendations.clear()
        _revision.value++
    }

    suspend fun releases() = aggregate(null)
    suspend fun search(query: String) = aggregate(query)

    private suspend fun aggregate(term: String?): CatalogResults = withContext(Dispatchers.IO) {
        val providers = availableProviders
        val rows = providers.map { provider ->
            async {
                attempt {
                    when (provider) {
                        PlaybackProviderID.ANILIBERTY -> (if (term == null) liberty.getLatestReleases()
                            else liberty.searchReleases(term)).map { it.suggestion() }
                        PlaybackProviderID.ANIMEGO -> if (term == null) go.updates()
                            else go.searchTitles(term).map { it.suggestion() }
                        else -> if (term == null) yummy.updates() else yummy.search(term).map { it.suggestion() }
                    }
                }
            }
        }.awaitAll()
        ensureActive()
        val groups = rows.filterNotNull()
        val suggestions = groups.flatten()
        suggestions.forEach { remember(it.metadata); recommendations.remember(it) }
        val cards = if (term == null) {
            interleavedFeed(groups).map { it.card }
        } else {
            val matches = groupedSearchSuggestions(suggestions, term)
            ensureActive()
            lastSearch = suggestions.map { it.metadata }
            matches.map { it.card() }
        }
        CatalogResults(cards, providers.filterIndexed { i, _ -> rows[i] == null }, groups.isEmpty())
    }

    internal val availableProviders get() =
        listOf(PlaybackProviderID.ANILIBERTY, PlaybackProviderID.ANIMEGO, PlaybackProviderID.YUMMY)
            .filter { it != PlaybackProviderID.YUMMY || yummy.appKey.value != null }
}
